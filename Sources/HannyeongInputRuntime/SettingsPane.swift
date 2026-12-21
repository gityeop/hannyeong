import AppKit
import ApplicationServices

/// System Settings draws each pane in its own extension process. Accessibility reports a pane's
/// field under System Settings, but its keys go to the extension. The field takes inserted text
/// and ignores the Shift-Left keys that select a word before it is replaced, so the event tap
/// selects there through accessibility and lets the inserted text replace the selection.
public enum SettingsPane {
    struct EditFailure: Error {}

    /// What a selection needs from a field. Locations are UTF-16 offsets.
    struct Field {
        /// Nil when the field cannot be read.
        var selection: () -> NSRange?
        var string: (NSRange) -> String?
        var select: (NSRange) -> Bool
    }

    private static let lock = NSLock()
    private static var abandoned = false

    /// False once a pane field did not apply a replacement. Pane fields then compose as marked
    /// text through their input client until the input method restarts.
    public static var editsInPlace: Bool {
        lock.lock(); defer { lock.unlock() }
        return !abandoned
    }

    static func abandonInPlaceEditing() {
        lock.lock(); abandoned = true; lock.unlock()
        DiagnosticLog.shared.record("pane-edit", ["state": "abandoned"])
    }

    #if DIRECT_INPUT_QA
    static func restoreInPlaceEditingForQA() { lock.lock(); abandoned = false; lock.unlock() }
    #endif

    public static func contains(bundle: URL?, extensionPoint: (URL) -> String? = { bundle in
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        return (info?["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String
    }) -> Bool {
        guard let bundle, bundle.path.hasPrefix("/System/Library/ExtensionKit/Extensions/") else { return false }
        return extensionPoint(bundle) == "com.apple.Settings.extension.ui"
    }

    /// The pane processes that receive the keys of a System Settings field.
    static func keyboardTargets(host: String?, running: () -> [(pid: pid_t, bundle: URL?)] = {
        NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleURL) }
    }, isPane: (URL?) -> Bool = { contains(bundle: $0) }) -> Set<Int64> {
        guard host == "com.apple.systempreferences", editsInPlace else { return [] }
        return Set(running().filter { isPane($0.bundle) }.map { Int64($0.pid) })
    }

    /// Selects `deleted` where it ends at the caret and returns the caret. Text sent just before
    /// may not have arrived yet, so the field is read until it shows `deleted` there. Nil when it
    /// never does, when the caret is not where the last edit left it, or when the selection is
    /// not applied: the field did not make the last replacement, or something else changed it.
    static func select(_ deleted: String, expectedCaret: Int?, in field: Field, timeout: TimeInterval = 0.05,
                       wait: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Int? {
        let length = deleted.utf16.count
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        while true {
            if let caret = field.selection(), caret.length == 0, caret.location >= length,
               expectedCaret == nil || expectedCaret == caret.location {
                let range = NSRange(location: caret.location - length, length: length)
                if field.string(range) == deleted {
                    guard field.select(range), field.selection() == range else { return nil }
                    return caret.location
                }
            }
            guard DispatchTime.now().uptimeNanoseconds < deadline else { return nil }
            wait(0.002)
        }
    }
}

extension DirectFocus {
    var paneField: SettingsPane.Field {
        let field = self.field
        func selection() -> NSRange? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            var range = CFRange()
            guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
            return NSRange(location: range.location, length: range.length)
        }
        return .init(selection: selection, string: { range in
            var span = CFRange(location: range.location, length: range.length)
            var text: CFTypeRef?
            guard let parameter = AXValueCreate(.cfRange, &span),
                  AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                             parameter, &text) == .success else { return nil }
            return text as? String
        }, select: { range in
            var span = CFRange(location: range.location, length: range.length)
            guard let value = AXValueCreate(.cfRange, &span) else { return false }
            return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
        })
    }
}
