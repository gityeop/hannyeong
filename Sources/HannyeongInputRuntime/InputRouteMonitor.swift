import AppKit
import ApplicationServices
import os
import Security

/// Caches AX focus on a serial worker. An unclassified OpenAI composer can also be
/// identified synchronously when its own process receives its first letter.
final class InputRouteMonitor: NSObject, @unchecked Sendable {
    enum RefreshReason: String {
        case routeChanged
        case keyWhileChecking
        case decisionUnread
        case startup
        case sourceResumed
        case appActivated
        case keyboardSourcesChanged
        case keyboardTargetChanged
        case inputClientChanged
        case accessibilityChanged
        case menuOpened
        case menuClosed
        case invalidated
    }

    private struct RouteNote: Equatable {
        let pid: pid_t?
        let activePID: pid_t?
        let blocked: DirectFocus.Blocked?
        let menu: Bool
    }

    private struct ProbeTiming {
        var keyboardSourcesUs: UInt64 = 0
        var focusUs: UInt64 = 0
        var observersUs: UInt64 = 0

        static func measure<T>(_ elapsed: inout UInt64, _ operation: () throws -> T) rethrows -> T {
            let start = DispatchTime.now().uptimeNanoseconds
            defer { elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000 }
            return try operation()
        }
    }

    private let queue = DispatchQueue(label: "com.yeop.Hannyeong.InputRoute", qos: .userInitiated)
    private let changed: (DirectFocus?, Bool, Set<Int64>) -> Void
    private let checking: () -> Void
    private let foregroundChanged: (NSRunningApplication?) -> Void
    private let logger: Logger
    private var generation = 0
    private var refreshReason: RefreshReason = .startup
    private var probing = false
    private var stopped = true
    /// Focus reads that have failed in a row. A busy app can fail the read made when a field takes
    /// the focus and then send no further notification, which would leave the field unknown until
    /// the first key arrived and passed through as English.
    private var failedProbes = 0
    private static let probeRetryDelays: [TimeInterval] = [0.15, 0.4, 1]
    /// Menus announced as opened and not yet closed. One of them blocks the editor behind it.
    private var openMenus: [AXUIElement] = []
    /// Menu-closed notifications that named no open menu, until the worker has read what closed.
    private var unmatchedMenuCloses: [AXUIElement] = []
    private var lastRouteCode: StaticString = "unknown"
    private var lastTextRoute: Bool?
    private var lastRouteNote: RouteNote?
    private var activePID: pid_t?
    private var foreignKeyboardPID: pid_t?
    private var textTarget: DirectFocus?
    /// The process last found to have no text field for its keys.
    private(set) var nonTextPID: pid_t?
    // Worker-only ownership. Sources are installed on the main run loop.
    private var observers: [pid_t: AXObserver] = [:]
    private var keyboardSources: [pid_t: Bool] = [:]
    private var systemKeyboardPIDs: Set<Int64> = []

    init(sourceID: String, checking: @escaping () -> Void,
         foregroundChanged: @escaping (NSRunningApplication?) -> Void = { _ in },
         changed: @escaping (DirectFocus?, Bool, Set<Int64>) -> Void) {
        self.checking = checking
        self.foregroundChanged = foregroundChanged
        self.changed = changed
        logger = Logger(subsystem: sourceID, category: "InputRoute")
    }

    func start() {
        stopped = false
        let app = NSWorkspace.shared.frontmostApplication
        activePID = app?.processIdentifier
        foregroundChanged(app)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activationChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(producersChanged), name: name, object: nil)
        }
        refresh(.startup)
    }

    func invalidate() {
        textTarget = nil
        generation += 1
        refreshReason = .invalidated
        changed(nil, false, systemKeyboardPIDs)
    }

    func setForeignKeyboardTarget(_ pid: pid_t?) {
        guard !stopped, foreignKeyboardPID != pid else { return }
        foreignKeyboardPID = pid
        generation += 1
        refreshReason = .keyboardTargetChanged
        if !probing { probe() }
    }

    @objc private func producersChanged() { refresh(.keyboardSourcesChanged) }

    func resume() {
        if !openMenus.isEmpty { logger.notice("Input source resumed; clearing menu state depth=\(self.openMenus.count)") }
        clearMenus("input-source-resumed")
        refresh(.sourceResumed)
    }

    /// The last route result written to the diagnostic log.
    var routeCode: StaticString { lastRouteCode }

    private func clearMenus(_ reason: StaticString) {
        if !openMenus.isEmpty { DiagnosticLog.shared.record("menu", ["state": "cleared", "reason": .code(reason), "open": 0]) }
        openMenus.removeAll()
        unmatchedMenuCloses.removeAll()
    }

    /// What the worker read about the open menus and the unmatched menu-closed notifications.
    private struct MenuReview {
        var passive: [(menu: AXUIElement, kind: DirectFocus.MenuKind)] = []
        var closes: [(element: AXUIElement, inWebContent: Bool)] = []
    }

    private func reviewMenus(_ menus: [AXUIElement], closes: [AXUIElement],
                             read: (AXUIElement, String) -> (AXError, CFTypeRef?)) -> MenuReview {
        var review = MenuReview()
        for menu in menus {
            let kind = DirectFocus.menuKind(menu, read: read)
            if kind != .ownsKeyboard { review.passive.append((menu, kind)) }
        }
        for element in closes {
            review.closes.append((element, DirectFocus.menuKind(element, read: read) == .webContent))
        }
        return review
    }

    /// A web page's own menu does not take the keyboard from the page's focused field, and a web
    /// view can announce one as opened without ever announcing it closed.
    private func apply(_ review: MenuReview) {
        for (menu, kind) in review.passive {
            guard let index = openMenus.firstIndex(where: { CFEqual($0, menu) }) else { continue }
            openMenus.remove(at: index)
            DiagnosticLog.shared.record("menu", ["state": "ignored", "reason": kind == .gone ? "gone" : "web-content",
                                                 "open": .number(openMenus.count)])
        }
        for (element, inWebContent) in review.closes {
            guard let index = unmatchedMenuCloses.firstIndex(where: { CFEqual($0, element) }) else { continue }
            unmatchedMenuCloses.remove(at: index)
            // Any other close ends the newest menu, as a count of open menus did.
            if !inWebContent, !openMenus.isEmpty { openMenus.removeLast() }
            DiagnosticLog.shared.record("menu", ["state": "closed", "matched": false, "webContent": .flag(inWebContent),
                                                 "open": .number(openMenus.count)])
        }
    }

    private func eligibleTarget(_ target: DirectFocus?) -> DirectFocus? {
        // A menu blocks the editor behind it, but can own a search editor itself.
        !openMenus.isEmpty && target?.isMenuInput != true ? nil : target
    }

    func initialOpenAIRoute(for pid: pid_t) throws -> DirectFocus? {
        guard !stopped, openMenus.isEmpty, activePID == pid, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == pid, app.bundleIdentifier == TypingEngine.openAIKeyboardBundleID
        else { return nil }
        let target = try DirectFocus.initialOpenAIComposer(pid: pid)
        // An older worker probe must not supersede the focus just confirmed for this key.
        generation += 1
        textTarget = target
        return target
    }

    #if DIRECT_INPUT_QA
    private var captureForQA: (() throws -> DirectFocus.Probe)?
    private var readMenuForQA: ((AXUIElement, String) -> (AXError, CFTypeRef?))?

    func startForQA(readMenu: ((AXUIElement, String) -> (AXError, CFTypeRef?))? = nil,
                    capture: @escaping () throws -> DirectFocus.Probe) {
        captureForQA = capture
        readMenuForQA = readMenu
        stopped = false
        refresh(.startup)
    }

    func menuOpenedForQA() { openMenus.append(AXUIElementCreateSystemWide()) }
    func receiveForQA(_ name: String, element: AXUIElement) { received(name, element: element) }
    func targetForQA(_ target: DirectFocus?) -> DirectFocus? { eligibleTarget(target) }
    #endif

    @objc private func activationChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        activePID = app?.processIdentifier
        foreignKeyboardPID = nil
        foregroundChanged(app)
        clearMenus("app-activated")
        refresh(.appActivated)
    }

    func refresh(_ reason: RefreshReason = .routeChanged) {
        guard !stopped else { return }
        // The read in progress answers these.
        if probing && (reason == .keyWhileChecking || reason == .decisionUnread) { return }
        generation += 1
        refreshReason = reason
        failedProbes = 0
        if foreignKeyboardPID == nil || textTarget?.usesOpenAIKeyboardRoute != true { checking() }
        guard !probing else { return }
        probe()
    }

    private func probe() {
        probing = true
        let epoch = generation
        let reason = refreshReason
        let activePID = self.activePID
        let requestedKeyboardPID = foreignKeyboardPID
        let menus = openMenus, menuCloses = unmatchedMenuCloses
        let enqueuedAt = DispatchTime.now().uptimeNanoseconds
        queue.async { [self] in
            let startedAt = DispatchTime.now().uptimeNanoseconds
            var timing = ProbeTiming()
            var focusPID: pid_t?
            var stage = "keyboardSources"
            var readMenu = DirectFocus.readMenuAttribute
            #if DIRECT_INPUT_QA
            if let readMenuForQA { readMenu = readMenuForQA }
            #endif
            let menuReview = menus.isEmpty && menuCloses.isEmpty ? MenuReview()
                : reviewMenus(menus, closes: menuCloses, read: readMenu)
            let result = Result<(DirectFocus.Probe, Set<Int64>), Error> {
                #if DIRECT_INPUT_QA
                if let captureForQA {
                    stage = "focus"
                    let focus = try ProbeTiming.measure(&timing.focusUs, captureForQA)
                    focusPID = focus.pid
                    return (focus, [])
                }
                #endif
                let keyboardPIDs = try ProbeTiming.measure(&timing.keyboardSourcesUs, inspectKeyboardSources)
                stage = "focus"
                let focus = try ProbeTiming.measure(&timing.focusUs) { try DirectFocus.probe(for: requestedKeyboardPID) }
                focusPID = focus.pid
                stage = "observers"
                try ProbeTiming.measure(&timing.observersUs) {
                    try watch(Set([activePID, focus.pid].compactMap { $0 }))
                }
                return (focus, keyboardPIDs)
            }
            let finishedAt = DispatchTime.now().uptimeNanoseconds
            let failedStage: String
            switch result {
            case .success: failedStage = "none"
            case .failure: failedStage = stage
            }
            DispatchQueue.main.async { [self, timing, focusPID] in
                let deliveredAt = DispatchTime.now().uptimeNanoseconds
                func logProbe(_ outcome: String) {
                    logger.notice("Input route probe; id=\(epoch) latest=\(self.generation) reason=\(reason.rawValue, privacy: .public) outcome=\(outcome, privacy: .public) failedStage=\(failedStage, privacy: .public) activePID=\(activePID ?? 0) focusPID=\(focusPID ?? 0) queueUs=\((startedAt - enqueuedAt) / 1_000) keyboardSourcesUs=\(timing.keyboardSourcesUs) focusUs=\(timing.focusUs) observersUs=\(timing.observersUs) mainQueueUs=\((deliveredAt - finishedAt) / 1_000) totalUs=\((deliveredAt - enqueuedAt) / 1_000)")
                }
                probing = false
                guard !stopped else { return }
                // What an element is does not depend on which probe read it.
                apply(menuReview)
                guard generation == epoch else {
                    logProbe("superseded")
                    probe()
                    return
                }
                switch result {
                case .success(let (focus, keyboardPIDs)):
                    logProbe("applied")
                    failedProbes = 0
                    systemKeyboardPIDs = keyboardPIDs
                    let target = eligibleTarget(focus.target)
                    // A foreign non-editor can own a shortcut while the OpenAI field keeps its word.
                    if requestedKeyboardPID != nil, target == nil, textTarget?.usesOpenAIKeyboardRoute == true { return }
                    let isText = target != nil
                    if lastTextRoute != isText {
                        logger.notice("Input route classified; text=\(isText)")
                        lastTextRoute = isText
                    }
                    textTarget = target
                    nonTextPID = target != nil || focus.blocked == .otherKeyboardOwner ? nil : focus.pid ?? activePID
                    noteRoute(focus.pid, blocked: focus.blocked, menu: focus.target != nil && target == nil)
                    changed(target, true, keyboardPIDs)
                case .failure(let error):
                    logProbe("failed")
                    lastRouteNote = nil
                    DiagnosticLog.shared.record("route", ["result": "inspection-failed", "active": .app(activePID), "error": .error(error)])
                    if let failure = error as? DirectFocus.RouteError { logger.error("Input route inspection failed: \(failure.detail, privacy: .public) id=\(epoch)") }
                    else if let failure = error as? DirectFailure { logger.error("Input route inspection failed: \(failure.detail, privacy: .public) id=\(epoch)") }
                    else { logger.error("Input route inspection failed: \(String(describing: error), privacy: .private) id=\(epoch)") }
                    if requestedKeyboardPID == nil || textTarget?.usesOpenAIKeyboardRoute != true { checking() }
                    retryFailedProbe(epoch)
                }
            }
        }
    }

    /// Reads the focus again on the worker, off the key path. A newer refresh replaces the retry,
    /// and an app that keeps failing is left until its next focus, key or activation event.
    private func retryFailedProbe(_ epoch: Int) {
        guard failedProbes < Self.probeRetryDelays.count else { return }
        let delay = Self.probeRetryDelays[failedProbes]
        failedProbes += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            guard !stopped, !probing, generation == epoch else { return }
            probe()
        }
    }

    /// Source-role discovery runs on the route worker, never inside a key callback.
    /// Trust Apple's HID dispatcher entitlement, rather than the destination app's name.
    private func inspectKeyboardSources() throws -> Set<Int64> {
        let apps = NSWorkspace.shared.runningApplications
        let running = Set(apps.map(\.processIdentifier))
        keyboardSources = keyboardSources.filter { running.contains($0.key) }
        for app in apps where keyboardSources[app.processIdentifier] == nil {
            guard let url = app.bundleURL, url.path.hasPrefix("/System/") else {
                keyboardSources[app.processIdentifier] = false
                continue
            }
            var code: SecStaticCode?
            var requirement: SecRequirement?
            var info: CFDictionary?
            var status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
            guard status == errSecSuccess, let code else { throw DirectFailure(detail: "Inspecting keyboard source code failed (\(status)).") }
            status = SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement)
            guard status == errSecSuccess, let requirement else { throw DirectFailure(detail: "Creating the system keyboard requirement failed (\(status)).") }
            status = SecStaticCodeCheckValidity(code, [], requirement)
            guard status == errSecSuccess else { throw DirectFailure(detail: "Verifying system keyboard code failed (\(status)).") }
            status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
            guard status == errSecSuccess, let info else { throw DirectFailure(detail: "Reading keyboard source entitlements failed (\(status)).") }
            let entitlements = (info as NSDictionary)[kSecCodeInfoEntitlementsDict] as? [String: Any]
            keyboardSources[app.processIdentifier] = entitlements?["com.apple.private.hid.client.event-dispatch"] as? Bool == true
        }
        return Set(keyboardSources.compactMap { $0.value ? Int64($0.key) : nil })
    }

    private func watch(_ pids: Set<pid_t>) throws {
        for pid in Array(observers.keys) where !pids.contains(pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observers.removeValue(forKey: pid)!), .commonModes)
        }
        for pid in pids where observers[pid] == nil {
            var observer: AXObserver?
            let status = AXObserverCreate(pid, { _, element, notification, context in
                guard let context else { return }
                let monitor = Unmanaged<InputRouteMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.received(notification as String, element: element)
            }, &observer)
            guard status == .success, let observer else {
                throw DirectFailure(detail: "Creating an input route observer failed (AX \(status.rawValue)).")
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.1)
            for name in [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
                         kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
                         kAXMenuOpenedNotification, kAXMenuClosedNotification] {
                let subscribed = AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(self).toOpaque())
                // These notifications are optional AX capabilities, not another input transport.
                guard subscribed == .success || subscribed == .notificationUnsupported || subscribed == .notImplemented else {
                    throw DirectFailure(detail: "Subscribing to input route changes failed (AX \(subscribed.rawValue)).")
                }
            }
            observers[pid] = observer
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    /// Whether the focused element can be composed in, and if not, why keys pass through as English.
    private func noteRoute(_ pid: pid_t?, blocked: DirectFocus.Blocked?, menu: Bool) {
        let note = RouteNote(pid: pid, activePID: activePID, blocked: blocked, menu: menu)
        guard lastRouteNote != note else { return }
        lastRouteNote = note
        let result: DiagnosticValue
        var role: String?
        switch blocked {
        case nil: result = menu ? "menu-open" : "text-field"
        case .noFocusedElement: result = "no-focused-element"
        case .otherProcess: result = "other-process-focused"
        case .notTextField(let name): result = "not-a-text-field"; role = name
        case .disabledField: result = "disabled-field"
        case .passwordField: result = "password-field"
        case .otherKeyboardOwner: result = "other-keyboard-owner"
        }
        if case .code(let code) = result { lastRouteCode = code }
        DiagnosticLog.shared.record("route", ["result": result, "role": .system(role), "focus": .app(pid), "active": .app(activePID)])
    }

    private func received(_ name: String, element: AXUIElement) {
        guard !stopped else { return }
        if name == kAXUIElementDestroyedNotification {
            // Search suggestions are destroyed on every edit. Only losing the owned
            // field or its window invalidates the keyboard route.
            guard let target = textTarget,
                  CFEqual(element, target.field) || target.window.map({ CFEqual(element, $0) }) == true ||
                  target.sheet.map({ CFEqual(element, $0) }) == true else { return }
        }
        if name == kAXMenuOpenedNotification {
            openMenus.append(element)
            DiagnosticLog.shared.record("menu", ["state": "opened", "open": .number(openMenus.count)])
            if lastTextRoute != false { logger.notice("Input route classified; text=false menu=true") }
            lastTextRoute = false
            noteRoute(activePID, blocked: nil, menu: true)
            generation += 1
            textTarget = nil
            nonTextPID = activePID
            changed(nil, true, systemKeyboardPIDs)
            refresh(.menuOpened)
        } else if name == kAXMenuClosedNotification {
            if let index = openMenus.firstIndex(where: { CFEqual($0, element) }) {
                openMenus.remove(at: index)
                DiagnosticLog.shared.record("menu", ["state": "closed", "matched": true, "open": .number(openMenus.count)])
            } else if !openMenus.isEmpty {
                // A web view names its page, not the menu. The worker reads which one closed.
                unmatchedMenuCloses.append(element)
            }
            refresh(.menuClosed)
        } else { refresh(.accessibilityChanged) }
    }

    func stop() {
        stopped = true
        invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        queue.async { [self] in
            for observer in observers.values {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
            observers.removeAll()
        }
    }
}
