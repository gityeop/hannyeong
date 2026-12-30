import AppKit
import ApplicationServices
import Carbon

struct DirectFocus {
    struct RouteError: LocalizedError, DiagnosticError {
        /// Like `DirectFailure.detail`, this reaches the logs.
        let detail: String
        var errorDescription: String? { detail }
        var diagnosticCode: String { detail }
    }
    let pid: pid_t
    let field: AXUIElement
    // The system save panel exposes its filename field without an AXWindow value.
    // Field identity and process ownership remain mandatory even on that surface.
    let window: AXUIElement?
    let commands: KeyboardOutput.Commands
    var sheet: AXUIElement?
    var keyboardTargets: Set<Int64> = []
    /// The System Settings pane processes whose fields this route may edit.
    var settingsPaneTargets: Set<Int64> = []
    var hostBundleID: String?
    var isMenuInput = false
    var usesOpenAIKeyboardRoute = false
    var keyboardOwnerForFocus: pid_t?

    struct Probe {
        let pid: pid_t?
        let target: DirectFocus?
        /// Why the focused element takes no Korean composition.
        var blocked: Blocked?
    }

    enum Blocked: Equatable {
        case noFocusedElement, otherProcess, notTextField(role: String?), disabledField, passwordField, otherKeyboardOwner
    }

    static func capture(for keyboardPID: pid_t?) throws -> DirectFocus? { try probe(for: keyboardPID).target }

    static func probe(for keyboardPID: pid_t? = nil) throws -> Probe {
        let application = NSWorkspace.shared.frontmostApplication
        let openAIPID = application?.bundleIdentifier == TypingEngine.openAIKeyboardBundleID ? application?.processIdentifier : nil
        let scopedPID = keyboardPID == nil || keyboardPID == openAIPID ? openAIPID : nil
        let root = scopedPID.map(AXUIElementCreateApplication) ?? AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(root, 0.1)
        var value: CFTypeRef?
        let focused = AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &value)
        if focused == .noValue { return .init(pid: nil, target: nil, blocked: .noFocusedElement) }
        guard focused == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw RouteError(detail: "Reading the input route failed (AX \(focused.rawValue)).")
        }
        let focusedField = value as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(focusedField, &pid) == .success, pid > 0 else {
            throw RouteError(detail: "The focused input field has no process owner.")
        }
        if let scopedPID, scopedPID != pid { return .init(pid: pid, target: nil, blocked: .otherProcess) }
        var focusedRole: String?
        let found = try inputField(for: focusedField) { element, name in
            let value = try readAttribute(element, name)
            // The focused element's own role is read first.
            if name == kAXRoleAttribute, focusedRole == nil { focusedRole = value as? String }
            return value
        }
        guard let field = found else {
            return .init(pid: pid, target: nil, blocked: .notTextField(role: focusedRole))
        }
        AXUIElementSetMessagingTimeout(field, 0.1)
        var role: CFTypeRef?
        let roleStatus = AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role)
        guard roleStatus == .success else {
            throw RouteError(detail: "Reading the input route role failed (AX \(roleStatus.rawValue)).")
        }
        guard let roleName = role as? String, [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(roleName)
        else { return .init(pid: pid, target: nil, blocked: .notTextField(role: role as? String)) }
        var enabled: CFTypeRef?
        let enabledStatus = AXUIElementCopyAttributeValue(field, kAXEnabledAttribute as CFString, &enabled)
        guard enabledStatus == .success || enabledStatus == .attributeUnsupported || enabledStatus == .noValue else {
            throw RouteError(detail: "Reading the input route enabled state failed (AX \(enabledStatus.rawValue)).")
        }
        if enabled as? Bool == false { return .init(pid: pid, target: nil, blocked: .disabledField) }
        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        guard status == .success || status == .attributeUnsupported || status == .noValue else {
            throw RouteError(detail: "Reading the focused field role failed (AX \(status.rawValue)).")
        }
        guard subrole as? String != kAXSecureTextFieldSubrole else { return .init(pid: pid, target: nil, blocked: .passwordField) }
        var valueWritable: DarwinBoolean = false
        let capabilityStatus = AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &valueWritable)
        guard capabilityStatus == .success || capabilityStatus == .attributeUnsupported else {
            throw RouteError(detail: "Reading input editing capabilities failed (AX \(capabilityStatus.rawValue)).")
        }
        let window = try inputWindow(for: field)
        let owner = NSRunningApplication(processIdentifier: pid)
        let host = owner?.bundleIdentifier
        var target = DirectFocus(pid: pid, field: field, window: window,
                                 commands: commands(role: roleName, writable: valueWritable.boolValue, host: host,
                                                    webTerminal: try isWebTerminal(field)))
        target.hostBundleID = host
        target.usesOpenAIKeyboardRoute = scopedPID != nil
        target.isMenuInput = try inputIsInMenu(field)
        if window == nil, let sheet = try inputSheet(for: field) {
            target.sheet = sheet
            // AX represents the sheet under its host app, while AppKit sends keys
            // to its system panel service. Discover that transport off the key tap.
            let serviceID = "com.apple.appkit.xpc.openAndSavePanelService"
            let servicePath = "/System/Library/Frameworks/AppKit.framework/Versions/C/XPCServices/\(serviceID).xpc"
            target.keyboardTargets = Set(NSRunningApplication.runningApplications(withBundleIdentifier: serviceID)
                .filter { $0.bundleURL?.path == servicePath }.map { Int64($0.processIdentifier) })
        }
        target.settingsPaneTargets = SettingsPane.keyboardTargets(host: host, bundle: owner?.bundleURL)
        if let keyboardPID {
            guard target.acceptsKeyboardTarget(Int64(keyboardPID)) else { return .init(pid: pid, target: nil, blocked: .otherKeyboardOwner) }
            target.keyboardOwnerForFocus = keyboardPID
        }
        return .init(pid: pid, target: target)
    }

    /// Slack's emoji and GIF pickers take Left and Right from their search field, so a word there
    /// cannot be selected before it is replaced. Slack's message editor is a text area and can.
    /// A web terminal (xterm.js, as in Codex, Orca and VS Code) sends Shift-Left to its shell as an
    /// escape sequence, which zsh types as "D" in front of every replacement. Backspace reaches the
    /// shell as its own erase character.
    static func commands(role: String, writable: Bool, host: String?, webTerminal: Bool = false) -> KeyboardOutput.Commands {
        guard writable else { return .controlCharacters }
        if webTerminal { return .backspaces }
        return host == "com.tinyspeck.slackmacgap" && role == kAXTextFieldRole ? .backspaces : .keyBindings
    }

    /// xterm.js takes its keys in a hidden textarea with this class. Native fields have no class list.
    static func isWebTerminal(_ field: AXUIElement,
                              read: (AXUIElement, String) throws -> CFTypeRef? = readAttribute) throws -> Bool {
        isWebTerminal(classes: try read(field, "AXDOMClassList"))
    }

    static func isWebTerminal(classes: Any?) -> Bool {
        (classes as? [String])?.contains("xterm-helper-textarea") == true
    }

    /// Cold key admission only needs the foreground OpenAI composer's writable text area.
    static func initialOpenAIComposer(pid: pid_t) throws -> DirectFocus? {
        let messagingTimeout: Float = 0.012
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        var value: CFTypeRef?
        let focused = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value)
        if focused == .noValue { return nil }
        guard focused == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw RouteError(detail: "Reading the OpenAI composer focus failed (AX \(focused.rawValue)).")
        }
        let field = value as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(field, &owner) == .success, owner == pid else { return nil }
        AXUIElementSetMessagingTimeout(field, messagingTimeout)
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute, kAXWindowAttribute, "AXDOMClassList"]
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(field, names as CFArray, [], &values)
        guard result == .success, let attributes = values as? [AnyObject], attributes.count == names.count else {
            throw RouteError(detail: "Reading the OpenAI composer attributes failed (AX \(result.rawValue)).")
        }
        guard attributes[0] as? String == kAXTextAreaRole,
              attributes[1] as? String != kAXSecureTextFieldSubrole,
              attributes[2] as? Bool == true, CFGetTypeID(attributes[3]) == AXUIElementGetTypeID() else { return nil }
        var writable: DarwinBoolean = false
        let capability = AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &writable)
        guard capability == .success else {
            throw RouteError(detail: "Reading the OpenAI composer's editing capability failed (AX \(capability.rawValue)).")
        }
        guard writable.boolValue else { return nil }
        return DirectFocus(pid: pid, field: field, window: (attributes[3] as! AXUIElement),
                           commands: commands(role: kAXTextAreaRole, writable: true, host: TypingEngine.openAIKeyboardBundleID,
                                              webTerminal: isWebTerminal(classes: attributes[4])),
                           hostBundleID: TypingEngine.openAIKeyboardBundleID,
                           usesOpenAIKeyboardRoute: true)
    }

    /// aria-activedescendant gives AX focus to a suggestion while the editor keeps keyboard focus.
    /// Resolve the editor through its explicit aria-controls / AXLinkedUIElements relationship.
    static func inputField(for focused: AXUIElement,
                           read: (AXUIElement, String) throws -> CFTypeRef? = readAttribute) throws -> AXUIElement? {
        func isText(_ element: AXUIElement) throws -> Bool {
            let role = try read(element, kAXRoleAttribute) as? String
            return [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role ?? "")
        }
        if try isText(focused) { return focused }

        var ancestors: [AXUIElement] = [], node: AXUIElement? = focused
        while let current = node, !ancestors.contains(where: { CFEqual($0, current) }) {
            ancestors.append(current)
            let role = try read(current, kAXRoleAttribute) as? String
            if role == "AXWebArea" || role == kAXWindowRole { break }
            node = try read(current, kAXParentAttribute) as! AXUIElement?
        }
        // Ordinary menus and other non-text controls do not own a web autocomplete editor.
        guard try ancestors.contains(where: { try read($0, kAXRoleAttribute) as? String == kAXListRole }),
              try ancestors.contains(where: { try read($0, kAXRoleAttribute) as? String == "AXWebArea" }) else { return nil }
        var visited: [AXUIElement] = []
        func editor(in element: AXUIElement) throws -> AXUIElement? {
            guard !visited.contains(where: { CFEqual($0, element) }) else { return nil }
            visited.append(element)
            if try isText(element),
               let linked = try read(element, kAXLinkedUIElementsAttribute) as? [AXUIElement],
               linked.contains(where: { link in ancestors.contains { CFEqual($0, link) } }),
               try read(element, kAXSelectedTextRangeAttribute) != nil {
                return element
            }
            for child in try read(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let result = try editor(in: child) { return result }
            }
            return nil
        }
        for ancestor in ancestors {
            if let result = try editor(in: ancestor) { return result }
        }
        return nil
    }

    private static func readAttribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 0.1)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if status == .attributeUnsupported || status == .noValue { return nil }
        guard status == .success else {
            throw RouteError(detail: "Reading autocomplete input \(name) failed (AX \(status.rawValue)).")
        }
        return value
    }

    static func inputIsInMenu(_ field: AXUIElement,
                              read: (AXUIElement, String) throws -> CFTypeRef? = readAttribute) throws -> Bool {
        var node: AXUIElement? = field
        var visited: [AXUIElement] = []
        while let current = node, !visited.contains(where: { CFEqual($0, current) }) {
            visited.append(current)
            let role = try read(current, kAXRoleAttribute) as? String
            if role == kAXMenuRole { return true }
            if role == kAXWindowRole || role == kAXApplicationRole { return false }
            node = try read(current, kAXParentAttribute) as! AXUIElement?
        }
        return false
    }

    enum MenuKind { case ownsKeyboard, webContent, gone }

    /// A menu inside a web page (ARIA `role="menu"`) leaves the keyboard with the page's focused
    /// element. It is a DOM element under a web area; a context menu opened over a page is not a
    /// DOM element. Anything that cannot be read is treated as a menu that owns the keyboard.
    static func menuKind(_ menu: AXUIElement,
                         read: (AXUIElement, String) -> (AXError, CFTypeRef?) = readMenuAttribute) -> MenuKind {
        var node: AXUIElement? = menu
        var visited: [AXUIElement] = []
        while let current = node, visited.count < 64, !visited.contains(where: { CFEqual($0, current) }) {
            let (status, role) = read(current, kAXRoleAttribute)
            if status == .invalidUIElement, visited.isEmpty { return .gone }
            guard status == .success, let role = role as? String else { return .ownsKeyboard }
            if role == "AXWebArea" { return .webContent }
            // Chromium and WebKit give every DOM element a class list; an NSMenu has no such value.
            if visited.isEmpty, read(current, "AXDOMClassList").0 != .success { return .ownsKeyboard }
            if role == kAXWindowRole || role == kAXApplicationRole { return .ownsKeyboard }
            visited.append(current)
            let (parentStatus, parent) = read(current, kAXParentAttribute)
            guard parentStatus == .success, let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return .ownsKeyboard }
            node = (parent as! AXUIElement)
        }
        return .ownsKeyboard
    }

    static func readMenuAttribute(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        AXUIElementSetMessagingTimeout(element, 0.1)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (status, value)
    }

    func validate() throws -> Bool {
        guard let current = try Self.capture(for: keyboardOwnerForFocus ?? pid) else { return false }
        // System-wide focus covers non-activating panels such as Spotlight.
        guard matches(current) else { return false }
        // AX validation runs on a worker. TIS property access requires the main
        // queue; the tap's enabled/generation guards reject source changes there.
        return true
    }

    func matches(_ other: DirectFocus) -> Bool {
        guard pid == other.pid, CFEqual(field, other.field) else { return false }
        switch (sheet, other.sheet) {
        case (nil, nil): break
        case let (sheet?, otherSheet?): if !CFEqual(sheet, otherSheet) { return false }
        default: return false
        }
        switch (window, other.window) {
        case (nil, nil): return true
        case let (window?, otherWindow?): return CFEqual(window, otherWindow)
        default: return false
        }
    }

    func acceptsKeyboardTarget(_ targetPID: Int64) -> Bool {
        (!usesOpenAIKeyboardRoute && targetPID <= 0) || targetPID == Int64(pid) || keyboardTargets.contains(targetPID) ||
            settingsPaneTargets.contains(targetPID)
    }

    static func inputSheet(for field: AXUIElement,
                           read: (AXUIElement, String) throws -> CFTypeRef? = readAttribute) throws -> AXUIElement? {
        var node: AXUIElement? = field
        var visited: [AXUIElement] = []
        while let current = node, !visited.contains(where: { CFEqual($0, current) }) {
            visited.append(current)
            let role = try read(current, kAXRoleAttribute) as? String
            if role == kAXSheetRole { return current }
            if role == kAXWindowRole || role == kAXApplicationRole { return nil }
            guard let parent = try read(current, kAXParentAttribute) else { return nil }
            guard CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                throw RouteError(detail: "The input sheet parent is not an accessibility element.")
            }
            node = (parent as! AXUIElement)
        }
        return nil
    }

    /// AX uses screen coordinates with a top-left origin. Called only on the candidate worker.
    func caretBounds() throws -> CGRect {
        var selected: CFTypeRef?
        let selectionStatus = AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &selected)
        guard selectionStatus == .success, let selected, CFGetTypeID(selected) == AXValueGetTypeID() else {
            throw RouteError(detail: "Reading the candidate caret range failed (AX \(selectionStatus.rawValue)).")
        }
        var range = CFRange()
        guard AXValueGetValue(selected as! AXValue, .cfRange, &range) else {
            throw RouteError(detail: "The candidate caret range is invalid.")
        }
        range.location += range.length
        range.length = 0
        let parameter = AXValueCreate(.cfRange, &range)!
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                              parameter, &value)
        var bounds = CGRect.zero
        guard status == .success, let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgRect, &bounds) else {
            throw RouteError(detail: "Reading the candidate caret bounds failed (AX \(status.rawValue)).")
        }
        return bounds
    }

    static func inputWindow(for field: AXUIElement,
                            read: (AXUIElement, String) -> (AXError, CFTypeRef?) = { element, name in
                                var value: CFTypeRef?
                                let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
                                return (status, value)
                            }) throws -> AXUIElement? {
        let (status, value) = read(field, kAXWindowAttribute)
        if status == .noValue { return nil }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw RouteError(detail: "Reading the input window failed (AX \(status.rawValue)).")
        }
        return (value as! AXUIElement)
    }
}

/// 한녕 declares one input mode because the macOS input menu lists only input modes and keyboard
/// layouts; a modeless input method is dropped from the menu and its icon is not redrawn.
/// The rest of the app keeps using the bundle ID, and only TIS calls see the mode ID.
public enum HannyeongSourceID {
    public static let bundle = "com.yeop.inputmethod.Hannyeong"
    public static let mode = "com.yeop.inputmethod.Hannyeong.Korean"
    public static func normalized(_ id: String) -> String { id == mode ? bundle : id }
    public static func selectable(_ id: String) -> String { id == bundle ? mode : id }
}

enum DirectInputSource {
    static let direct = "com.yeop.inputmethod.HannyeongDirectSource"
    static func initialLanguage(for id: String, defaults: UserDefaults = .standard) throws -> DirectLanguage {
        if id == direct {
            if let saved = defaults.string(forKey: "direct.preferredLanguage"), let language = DirectLanguage(rawValue: saved) { return language }
            return .korean
        }
        if id == "com.yeop.inputmethod.Hannyeong" {
            // This domain can reject init(suiteName:), including from its own IME process.
            // Read the existing preference directly; an absent preference means the defined Korean default.
            return try nativeLanguage(CFPreferencesCopyAppValue("composition.previewEnglish" as CFString, id as CFString))
        }
        let matches = TISCreateInputSourceList([kTISPropertyInputSourceID: id] as CFDictionary, true).takeRetainedValue() as! [TISInputSource]
        guard let source = matches.first, let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else {
            throw DirectFailure(detail: "The previous input language could not be read.")
        }
        let languages = Unmanaged<CFArray>.fromOpaque(value).takeUnretainedValue() as! [String]
        return languages.contains("ko") ? .korean : .english
    }
    static func nativeLanguage(_ preference: CFPropertyList?) throws -> DirectLanguage {
        guard let preference else { return .korean }
        guard let english = preference as? Bool else {
            throw DirectFailure(detail: "The native input language preference is not a Boolean.")
        }
        return english ? .english : .korean
    }
    static func current() -> String {
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)!
        return HannyeongSourceID.normalized(Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String)
    }
    static func select(_ id: String) throws {
        let sources = TISCreateInputSourceList([kTISPropertyInputSourceID: HannyeongSourceID.selectable(id)] as CFDictionary, false).takeRetainedValue() as! [TISInputSource]
        guard let source = sources.first else { throw DirectFailure(detail: "The requested keyboard source is unavailable.") }
        let status = TISSelectInputSource(source)
        guard status == noErr else { throw DirectFailure(detail: "Keyboard source selection failed (\(status)).") }
    }
}
