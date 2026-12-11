import AppKit
import ApplicationServices
import Carbon
import HannyeongCore
import os

/// Main-run-loop key owner. IMK-owned hosts emit through their input client.
final class DirectInputTap {
    private let decide: (DirectSession.Snapshot) async throws -> DirectSession.Decision
    private let changed: (Bool) -> Void
    private let failure: (Error) -> Void
    private let captureFocus: (pid_t?) throws -> DirectFocus?
    private let validateFocus: (DirectFocus) throws -> Bool
    private let foreignOpenAIKeyboardTarget: (pid_t?) -> Void
    private let initialOpenAIRoute: (pid_t) throws -> DirectFocus?
    private let invalidateRoute: () -> Void
    private let refreshRoute: (InputRouteMonitor.RefreshReason) -> Void
    private let post: (CGEvent, CGEventTapProxy) -> Void
    private let wake: () throws -> Void
    private let keyboard: KeyboardInput
    private let showFeedback: ([String], CGRect) -> Void
    private let caretBounds: (DirectFocus) throws -> CGRect
    private let hideFeedback: () -> Void
    private let feedbackCommand: (Int64, String) -> Bool
    private let feedbackContains: (CGEvent) -> Bool
    private let correct: (DirectSession.FeedbackTarget, String) async throws -> Void
    private let previewChanged: (String, String) -> Void
    private let sourceID: String
    private let managesInputSource: Bool
    private let replaceNativeSheet: ((String, String) throws -> Void)?
    private let replaceNativeText: ((Int, String) throws -> Void)?
    private let resetNativeText: (NativeCaretReset) -> Void
    private let advanceNativeText: (Int) -> Void
    private let convertSelection: () -> Bool?
    private let readCaret: (DirectFocus) -> DirectFocus.CaretNeighbors?
    private let readCaretLater: @Sendable (DirectFocus) async -> DirectFocus.CaretNeighbors?
    private let latencyLogger: Logger
    private var lastRoutingState: String?
    private var observedFirstCommand = false
    private var liveDetection = true
    private var fixedLanguage: DirectBackfill.Language?
    private var autoClosePairs = false
    /// Closers this tap inserted, innermost last. Each sits right of the caret until a reset.
    private var autoCloseStack: [Character] = []
    /// The last character typed at this caret since the last reset; nil when unknown.
    private var lastTyped: Character?
    /// Counts key and mouse presses. A deferred closer applies only if none arrived after its opener.
    private var inputToken = 0
    private struct DeferredCloser {
        let token: Int
        let generation: Int
        let route: DirectFocus
        let closer: Character
        let routingEvent: CGEvent
    }
    private var readyCloser: DeferredCloser?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var commandTap: CFMachPort?
    private var commandSource: CFRunLoopSource?
    private var textRoute: DirectFocus?
    private var openAIKeyboardIsElsewhere = false
    private var unclassifiedForeignWordPID: Int64?
    private var nativeClientOwner: TypingEngine.ClientOwner?
    private var nativeClientRoute: Bool { nativeClientOwner != nil }
    private var routeKnown = false
    private var routeChecking = false
    private var passthroughWord = false
    private var passthroughPID: Int64?
    private var functionKeysHeld: Set<Int64> = []
    private var session = DirectSession()
    private var focus: DirectFocus?
    private var routingEvent: CGEvent?
    private var generation = 0
    private var modelTask: Task<Void, Never>?
    private var ready: (DirectSession.Snapshot, DirectSession.Decision, DirectFocus)?
    private var lastDecided: DirectSession.Snapshot?
    private var basicDecision: (DirectSession.Snapshot, DirectSession.Projection)?
    /// The rest of a Notion Backspace, applied once Notion has removed its own character.
    private var nativeRepair: DirectSession.Edit?
    private var rightCommand = DirectRightCommandTap()
    private var singleTimer: DispatchWorkItem?
    private var singleReady = false
    private var feedbackTarget: DirectSession.FeedbackTarget?
    private var feedbackProjections: [DirectSession.Projection] = []
    private var feedbackFocus: DirectFocus?
    private enum FeedbackResult {
        case candidates(DirectSession.FeedbackTarget, [DirectSession.Projection], DirectFocus, CGRect)
        case selection(DirectSession.FeedbackTarget, DirectSession.Projection, DirectFocus)
    }
    private var readyFeedback: FeedbackResult?
    private var consumed: Set<Int64> = []
    private var previousSource: String?
    private let preferencesQueue = DispatchQueue(label: "com.yeop.HannyeongDirectPrototype.Preferences", qos: .utility)
    private(set) var enabled = false
    var systemKeyboardPIDs: Set<Int64> = []
    var openAIKeyboardPID: pid_t?
    var clientOwnedPID: pid_t? {
        didSet {
            if oldValue != nil, clientOwnedPID != oldValue { setNativeClientOwner(nil) }
        }
    }

    init(decide: @escaping (DirectSession.Snapshot) async throws -> DirectSession.Decision,
         changed: @escaping (Bool) -> Void, failure: @escaping (Error) -> Void,
         captureFocus: @escaping (pid_t?) throws -> DirectFocus? = DirectFocus.capture(for:),
         validateFocus: ((DirectFocus) throws -> Bool)? = nil,
         post: @escaping (CGEvent, CGEventTapProxy) -> Void = { $0.tapPostEvent($1) },
         wake: @escaping () throws -> Void = { try KeyboardOutput.wake().post(tap: KeyboardOutput.tapLocation) },
         showFeedback: @escaping ([String], CGRect) -> Void = { _, _ in },
         caretBounds: @escaping (DirectFocus) throws -> CGRect = { try $0.caretBounds() },
         hideFeedback: @escaping () -> Void = {},
         feedbackCommand: @escaping (Int64, String) -> Bool = { _, _ in false },
         feedbackContains: @escaping (CGEvent) -> Bool = { _ in false },
         correct: @escaping (DirectSession.FeedbackTarget, String) async throws -> Void = { _, _ in },
         previewChanged: @escaping (String, String) -> Void = { _, _ in },
         sourceID: String = DirectInputSource.direct, managesInputSource: Bool = true,
         replaceNativeSheet: ((String, String) throws -> Void)? = nil,
         replaceNativeText: ((Int, String) throws -> Void)? = nil,
         resetNativeText: @escaping (NativeCaretReset) -> Void = { _ in },
         advanceNativeText: @escaping (Int) -> Void = { _ in },
         convertSelection: @escaping () -> Bool? = { nil },
         readCaret: @escaping (DirectFocus) -> DirectFocus.CaretNeighbors? = { $0.caretNeighbors() },
         readCaretLater: @escaping @Sendable (DirectFocus) async -> DirectFocus.CaretNeighbors? = { $0.caretNeighbors(timeout: 0.25) },
         foreignOpenAIKeyboardTarget: @escaping (pid_t?) -> Void = { _ in },
         initialOpenAIRoute: @escaping (pid_t) throws -> DirectFocus? = { _ in nil },
         invalidateRoute: @escaping () -> Void = {},
         refreshRoute: @escaping (InputRouteMonitor.RefreshReason) -> Void = { _ in }) throws {
        keyboard = try KeyboardInput()
        self.decide = decide
        self.changed = changed
        self.failure = failure
        self.captureFocus = captureFocus
        self.validateFocus = validateFocus ?? { try $0.validate() }
        self.foreignOpenAIKeyboardTarget = foreignOpenAIKeyboardTarget
        self.initialOpenAIRoute = initialOpenAIRoute
        self.invalidateRoute = invalidateRoute
        self.refreshRoute = refreshRoute
        self.post = post
        self.wake = wake
        self.showFeedback = showFeedback
        self.caretBounds = caretBounds
        self.hideFeedback = hideFeedback
        self.feedbackCommand = feedbackCommand
        self.feedbackContains = feedbackContains
        self.correct = correct
        self.previewChanged = previewChanged
        self.sourceID = sourceID
        self.managesInputSource = managesInputSource
        self.replaceNativeSheet = replaceNativeSheet
        self.replaceNativeText = replaceNativeText
        self.resetNativeText = resetNativeText
        self.advanceNativeText = advanceNativeText
        self.convertSelection = convertSelection
        self.readCaret = readCaret
        self.readCaretLater = readCaretLater
        self.latencyLogger = Logger(subsystem: sourceID, category: "TypingLatency")
    }

    func configure(live: Bool, fixedEnglish: Bool?, backfill: Bool, autoClosePairs: Bool = false) {
        if self.autoClosePairs != autoClosePairs {
            self.autoClosePairs = autoClosePairs
            autoCloseStack.removeAll()
        }
        let language: DirectBackfill.Language? = fixedEnglish.map { $0 ? .english : .korean }
        guard liveDetection != live || fixedLanguage != language || session.backfillEnabled != backfill else { return }
        reset()
        liveDetection = live
        fixedLanguage = language
        session.backfillEnabled = backfill
    }

    #if DIRECT_INPUT_QA
    func enableForQA(keyboardTap: CFMachPort? = nil, observerTap: CFMachPort? = nil) {
        tap = keyboardTap
        commandTap = observerTap
        enabled = true
        let element = AXUIElementCreateApplication(getpid() + 1234)
        updateRoute(DirectFocus(pid: getpid() + 1234, field: element, window: element, commands: .keyBindings), known: true)
    }
    func completeSingleTapForQA() { singleReady = true; try! wake() }
    #endif

    func start(restoring sourceToRestore: String? = nil) throws {
        guard TypingEngine.hasKeyboardAccess else {
            throw DirectFailure(detail: "Accessibility permission is required for Hannyeong Direct.")
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.hebbian.catchtype").isEmpty,
              NSWorkspace.shared.runningApplications.allSatisfy({ $0.localizedName != "Catchtype" }) else {
            throw DirectFailure(detail: "Quit Catchtype before enabling Hannyeong Direct.")
        }
        if let tap {
            try Self.resumeEventTap(tap, failure: "The keyboard tap could not be re-enabled.")
        }
        if let commandTap {
            try Self.resumeEventTap(commandTap, failure: "The command-boundary observer could not be re-enabled.")
        }
        if tap == nil {
            let types: [CGEventType] = [.null, .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                        .leftMouseUp, .rightMouseUp, .otherMouseUp]
            let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
            // Read the final application target after global handlers and session routing.
            guard let tap = CGEvent.tapCreate(tap: KeyboardOutput.tapLocation, place: .tailAppendEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: { proxy, type, event, context in
                    let owner = Unmanaged<DirectInputTap>.fromOpaque(context!).takeUnretainedValue()
                    return owner.receive(proxy, type, event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
                throw DirectFailure(detail: "The direct-input keyboard tap could not be created.")
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)!
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            self.tap = tap
            self.source = source
        }
        if commandTap == nil {
            let mask = [CGEventType.keyDown, .keyUp].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
            guard let observer = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, context in
                    let owner = Unmanaged<DirectInputTap>.fromOpaque(context!).takeUnretainedValue()
                    owner.observeCommand(type, event)
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
                throw DirectFailure(detail: "The command-boundary observer could not be created.")
            }
            let runSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, observer, 0)!
            CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
            commandTap = observer
            commandSource = runSource
        }
        let previous = DirectInputSource.current()
        let language: DirectBackfill.Language
        if let fixedLanguage { language = fixedLanguage }
        else if !managesInputSource, let saved = UserDefaults.standard.string(forKey: "direct.preferredLanguage"),
                let preferred = DirectBackfill.Language(rawValue: saved) { language = preferred }
        else { language = try DirectInputSource.initialLanguage(for: previous) }
        latencyLogger.notice("Typing start; selectedSource=\(previous, privacy: .public) initialLanguage=\(language.rawValue, privacy: .public) managesSource=\(self.managesInputSource)")
        if managesInputSource {
            try DirectInputSource.select(sourceID)
            previousSource = sourceToRestore ?? previous
        } else {
            guard previous == sourceID else { throw DirectFailure(detail: "The native typing source is not selected.") }
        }
        session.setInitialLanguage(language)
        enabled = true
        lastRoutingState = nil
        observedFirstCommand = false
        functionKeysHeld.removeAll()
        changed(true)
    }

    static func resumeEventTap(_ tap: CFMachPort, failure: String,
                               isEnabled: (CFMachPort) -> Bool = CGEvent.tapIsEnabled(tap:),
                               enable: (CFMachPort, Bool) -> Void = CGEvent.tapEnable(tap:enable:)) throws {
        guard !isEnabled(tap) else { return }
        enable(tap, true)
        guard isEnabled(tap) else { throw DirectFailure(detail: failure) }
    }

    func pause() throws {
        enabled = false
        reset()
        consumed.removeAll()
        functionKeysHeld.removeAll()
        changed(false)
        let previous = previousSource
        previousSource = nil
        if managesInputSource, DirectInputSource.current() == sourceID, let previous {
            try DirectInputSource.select(previous)
        }
    }

    func close() throws {
        try pause()
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let commandTap { CFMachPortInvalidate(commandTap) }
        if let commandSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), commandSource, .commonModes) }
        tap = nil
        source = nil
        commandTap = nil
        commandSource = nil
    }

    /// Focus/navigation invalidates old corrections. Host commands are never retained.
    func reset(afterHostKey event: CGEvent? = nil) {
        cancelRightCommand()
        closeFeedback()
        generation += 1
        // Let the one in-flight job finish and discard its generation. Canceling a Task
        // does not cancel worker pipe I/O and would allow new jobs to pile up behind it.
        ready = nil
        lastDecided = nil
        basicDecision = nil
        nativeRepair = nil
        session.reset()
        autoCloseStack.removeAll()
        lastTyped = nil
        readyCloser = nil
        if let event, hostDeletesOnBackspace, event.getIntegerValueField(.keyboardEventKeycode) == kVK_Delete {
            resetNativeText(.hostBackspace)
        } else {
            resetNativeText(.newContext)
        }
        focus = nil
        routingEvent = nil
        passthroughWord = false
        passthroughPID = nil
        openAIKeyboardIsElsewhere = false
        unclassifiedForeignWordPID = nil
        previewChanged("", "")
    }

    func dismissCandidates() { closeFeedback(); requestDecision() }

    func setNativeClientOwner(_ owner: TypingEngine.ClientOwner?) {
        guard nativeClientOwner != owner else { return }
        reset()
        nativeClientOwner = owner
        if owner != nil { session.setInitialLanguage(.korean) }
    }

    func beginRouteCheck() {
        routeChecking = true
        guard !nativeClientRoute else { return }
        cancelRightCommand()
        closeFeedback()
    }

    func updateRoute(_ target: DirectFocus?, known: Bool) {
        if nativeClientRoute {
            textRoute = target
            routeKnown = known
            routeChecking = false
            return
        }
        let unchanged: Bool
        if let current = textRoute, let target { unchanged = current.matches(target) }
        else { unchanged = false }
        if !unchanged || !known {
            // Never start replacing the middle of a word whose first keys were passed through.
            let foreignWord = unclassifiedForeignWordPID.flatMap { pid in
                target?.acceptsKeyboardTarget(pid) == true ? pid : nil
            }
            let preservePassedWord = foreignWord != nil || (!routeKnown && passthroughWord && target != nil)
            let passedPID = foreignWord ?? passthroughPID
            reset()
            if target?.usesOpenAIKeyboardRoute == true { session.setInitialLanguage(.korean) }
            passthroughWord = preservePassedWord
            if preservePassedWord { passthroughPID = passedPID }
        }
        textRoute = target
        routeKnown = known
        routeChecking = false
        if enabled, known, target != nil {
            if ready != nil { do { try wake() } catch { stop(error) } }
            else { requestDecision() }
        }
    }

    /// Listen-only: see command openers even if an earlier shortcut handler consumes them.
    func observeCommand(_ type: CGEventType, _ event: CGEvent) {
        guard enabled else { return }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabled(type, tap: commandTap, name: "command-boundary observer")
            return
        }
        let marker = event.getIntegerValueField(.eventSourceUserData)
        guard marker != KeyboardOutput.outputMarker, marker != KeyboardOutput.wakeMarker else { return }
        if type == .keyDown, let route = textRoute, route.usesOpenAIKeyboardRoute {
            let target = event.getIntegerValueField(.eventTargetUnixProcessID)
            if target > 0, !route.acceptsKeyboardTarget(target) { return }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let modifiers = event.flags.intersection([.maskShift, .maskAlternate, .maskCommand, .maskControl])
            if code == kVK_Delete || (code == kVK_ANSI_A && modifiers == .maskCommand) { return }
        }
        if type == .keyDown, yieldsKeyToInputClient(event) {
            return
        }
        if type == .keyDown, !observedFirstCommand {
            observedFirstCommand = true
            latencyLogger.notice("Keyboard observer received first key after resume; sourcePID=\(event.getIntegerValueField(.eventSourceUnixProcessID))")
        }
        guard !isSoftwareText(event) else { return }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if KeyboardInput.isFunctionKey(code) {
            if type == .keyDown {
                functionKeysHeld.insert(code)
                reset()
                updateRoute(nil, known: false)
                invalidateRoute()
            } else if type == .keyUp {
                functionKeysHeld.remove(code)
                refreshRoute(.routeChanged)
            }
        } else if type == .keyDown, !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty {
            reset()
            // A shortcut may edit the same field (e.g. Select All). Keep its identity
            // while checking; passed keys are owned only if that exact field is confirmed.
            beginRouteCheck()
            refreshRoute(.routeChanged)
        } else if type == .keyDown, routeChecking || !routeKnown {
            refreshRoute(.keyWhileChecking)
        }
    }

    private func stop(_ error: Error) {
        do { try pause() }
        catch { failure(error) }
        failure(error)
    }

    private func handleTapDisabled(_ type: CGEventType, tap: CFMachPort?, name: String) {
        guard enabled else { return }
        guard type == .tapDisabledByTimeout else {
            stop(DirectFailure(detail: "The system disabled the \(name)."))
            return
        }
        latencyLogger.error("Event tap timed out; tap=\(name, privacy: .public)")
        do {
            guard let tap else { throw DirectFailure(detail: "The \(name) is unavailable after a timeout.") }
            try Self.resumeEventTap(tap, failure: "The \(name) could not be re-enabled after a timeout.")
            consumed.removeAll()
            functionKeysHeld.removeAll()
            if nativeClientRoute { reset() }
            invalidateRoute()
            refreshRoute(.routeChanged)
            latencyLogger.notice("Event tap resumed; tap=\(name, privacy: .public)")
        } catch { stop(error) }
    }

    private func routeFailed(_ error: DirectFocus.RouteError) {
        latencyLogger.error("Input target inspection failed: \(error.detail, privacy: .public)")
        beginRouteCheck()
        // A fresh focus/menu/command/key event may classify a new route. Never retry AX here.
    }

    private func isSoftwareText(_ event: CGEvent) -> Bool {
        let targetPID = event.getIntegerValueField(.eventTargetUnixProcessID)
        return KeyboardInput.isSoftwareText(event, systemKeyboardPIDs: systemKeyboardPIDs,
            distinguishVirtualKeys: openAIKeyboardPID.map { Int64($0) == targetPID } == true)
    }

    private func traceRouting(_ type: CGEventType, _ event: CGEvent) {
        guard enabled, type == .keyDown else { return }
        let state: String
        if isSoftwareText(event) { state = "software-text" }
        else if IsSecureEventInputEnabled() { state = "secure-input" }
        else if event.getIntegerValueField(.eventTargetUnixProcessID) > 0,
                let route = textRoute, !route.acceptsKeyboardTarget(event.getIntegerValueField(.eventTargetUnixProcessID)) { state = "target-mismatch" }
        else if textRoute == nil { state = "no-text-route" }
        else if !functionKeysHeld.isEmpty { state = "function-key-held" }
        else if passthroughWord { state = "unowned-word" }
        else if routeChecking { state = "checking-route" }
        else { state = "composing" }
        guard lastRoutingState != state else { return }
        lastRoutingState = state
        latencyLogger.notice("Typing route state=\(state, privacy: .public) known=\(self.routeKnown) checking=\(self.routeChecking) sourcePID=\(event.getIntegerValueField(.eventSourceUnixProcessID)) targetPID=\(event.getIntegerValueField(.eventTargetUnixProcessID)) routePID=\(self.textRoute?.pid ?? 0) sheet=\(self.textRoute?.sheet != nil)")
    }

    private var usesNativeText: Bool { nativeClientRoute || (!managesInputSource && textRoute?.hostBundleID == "notion.id") }
    private var hostDeletesOnBackspace: Bool { usesNativeText && !nativeClientRoute }

    private func yieldsKeyToInputClient(_ event: CGEvent) -> Bool {
        nativeClientRoute || targetsForegroundInputClient(event)
    }

    private func targetsForegroundInputClient(_ event: CGEvent) -> Bool {
        guard let clientOwnedPID else { return false }
        let target = event.getIntegerValueField(.eventTargetUnixProcessID)
        return target <= 0 || target == Int64(clientOwnedPID)
    }

    /// The IMK callback owns the key once the input client is bound.
    func receiveNative(_ event: CGEvent) -> Bool {
        guard usesNativeText else { return false }
        do { try applyNativeRepair() } catch { stop(error); return false }
        return receive(nil, event.type, event, nativeClient: true) == nil
    }

    func receive(_ proxy: CGEventTapProxy?, _ type: CGEventType, _ event: CGEvent,
                 nativeClient: Bool = false) -> Unmanaged<CGEvent>? {
        let began = DispatchTime.now().uptimeNanoseconds
        defer {
            let elapsed = (DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
            if type == .keyDown, elapsed >= 16 {
                latencyLogger.notice("Key callback slow; ms=\(elapsed) enabled=\(self.enabled)")
            }
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabled(type, tap: tap, name: "direct-input keyboard tap")
            return Unmanaged.passUnretained(event)
        }
        let marker = event.getIntegerValueField(.eventSourceUserData)
        if marker == KeyboardOutput.outputMarker { return Unmanaged.passUnretained(event) }
        if type == .keyDown || type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown { inputToken &+= 1 }
        if marker == KeyboardOutput.wakeMarker {
            if usesNativeText {
                // IMK IPC must not run while the event tap holds the host's key queue.
                let epoch = generation
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == epoch else { return }
                    self.applyWake(nil)
                }
            } else { applyWake(proxy) }
            return nil
        }
        if !nativeClient, type == .keyDown, yieldsKeyToInputClient(event) {
            return Unmanaged.passUnretained(event)
        }
        traceRouting(type, event)
        if isSoftwareText(event) {
            if enabled, type == .keyDown { reset() }
            return Unmanaged.passUnretained(event)
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate])
        if managesInputSource, type == .keyDown, code == 13, modifiers == [.maskControl, .maskAlternate] {
            do { if enabled { try pause() } else { try start() } }
            catch { stop(error) }
            consumed.insert(code)
            return nil
        }
        if type == .keyUp, consumed.remove(code) != nil { return nil }
        guard enabled else { return Unmanaged.passUnretained(event) }
        if !nativeClient, usesNativeText, type == .keyDown,
           textRoute!.acceptsKeyboardTarget(event.getIntegerValueField(.eventTargetUnixProcessID)) {
            return Unmanaged.passUnretained(event)
        }
        if type == .leftMouseUp || type == .rightMouseUp || type == .otherMouseUp {
            if feedbackProjections.isEmpty || !feedbackContains(event) { refreshRoute(.routeChanged) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventTargetUnixProcessID) == Int64(getpid()),
           type == .keyDown || type == .keyUp || type == .flagsChanged {
            reset()
            return Unmanaged.passUnretained(event)
        }
        if IsSecureEventInputEnabled() {
            reset()
            return Unmanaged.passUnretained(event)
        }
        if KeyboardInput.isFunctionKey(code) {
            return Unmanaged.passUnretained(event)
        }
        let targetPID = event.getIntegerValueField(.eventTargetUnixProcessID)
        if let openAIKeyboardPID, let target = pid_t(exactly: targetPID), target > 0,
           type == .keyDown || type == .flagsChanged {
            foreignOpenAIKeyboardTarget(target == openAIKeyboardPID ? nil : target)
        }
        if !nativeClient, type == .keyDown, modifiers.isEmpty, !passthroughWord,
           let openAIKeyboardPID, targetPID == Int64(openAIKeyboardPID),
           textRoute.map({ $0.pid != openAIKeyboardPID }) ?? (routeChecking || !routeKnown) {
            do {
                let text = try keyboard.text(event)
                if KeyboardInput.isWordKey(text) {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let target = try initialOpenAIRoute(openAIKeyboardPID)
                    updateRoute(target, known: true)
                    let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000
                    latencyLogger.notice("OpenAI first letter focus check; target=\(target != nil) elapsedUs=\(elapsed)")
                }
            } catch let error as DirectFocus.RouteError {
                updateRoute(nil, known: false)
                routeFailed(error)
            } catch {
                stop(error)
                return Unmanaged.passUnretained(event)
            }
        }
        if let route = textRoute, route.usesOpenAIKeyboardRoute,
           type == .keyDown || type == .keyUp || (type == .flagsChanged && targetPID > 0) {
            if !route.acceptsKeyboardTarget(targetPID) {
                if type == .keyDown {
                    do {
                        let text = try keyboard.text(event)
                        let continuesWord = modifiers.isEmpty && KeyboardInput.isWordKey(text)
                        unclassifiedForeignWordPID = continuesWord && targetPID > 0 ? targetPID : nil
                    } catch {
                        failure(error)
                        unclassifiedForeignWordPID = nil
                    }
                }
                if type != .keyUp {
                    autoCloseStack.removeAll()
                    lastTyped = nil
                    openAIKeyboardIsElsewhere = true
                    cancelRightCommand()
                    closeFeedback()
                    generation += 1
                    ready = nil
                    lastDecided = nil
                }
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown {
                openAIKeyboardIsElsewhere = false
                unclassifiedForeignWordPID = nil
            }
        }
        if !nativeClientRoute, type == .keyDown, let route = textRoute, !route.acceptsKeyboardTarget(targetPID) {
            // A command panel may own the keyboard while AX still reports a text field behind it.
            updateRoute(nil, known: false)
            refreshRoute(.routeChanged)
        }
        if !nativeClientRoute, routeChecking, textRoute != nil, !passthroughWord {
            if type == .keyDown {
                autoCloseStack.removeAll()
                lastTyped = nil
                if !modifiers.isEmpty || [36, 76, 48, 51, 53, 117, 115, 119, 116, 121, 123, 124, 125, 126].contains(code) {
                    reset(afterHostKey: event)
                } else {
                    do {
                        let text = try keyboard.text(event)
                        let letters = KeyboardInput.isWordKey(text)
                        if letters {
                            try rememberRoute(event)
                            session.recordPassedLetters(text)
                            if nativeClient { advanceNativeText(text.utf16.count) }
                        }
                        else if !session.raw.isEmpty, !text.isEmpty {
                            session.beginBoundary(text)
                            if nativeClient { advanceNativeText(text.utf16.count) }
                        } else if !text.isEmpty {
                            session.recordSeparator(text)
                            if nativeClient { advanceNativeText(text.utf16.count) }
                        }
                    } catch { stop(error) }
                }
            } else if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
                updateRoute(nil, known: false)
                invalidateRoute()
            }
            return Unmanaged.passUnretained(event)
        }
        if passthroughWord, let passedPID = passthroughPID, passedPID > 0, targetPID > 0, targetPID != passedPID {
            passthroughWord = false
            passthroughPID = nil
        }
        if (!nativeClientRoute && (textRoute == nil || passthroughWord)) || !functionKeysHeld.isEmpty {
            cancelRightCommand()
            if type == .keyDown { autoCloseStack.removeAll(); lastTyped = nil }
            if type == .keyDown, modifiers.isEmpty {
                do {
                    let text = try keyboard.text(event)
                    let letters = KeyboardInput.isWordKey(text)
                    if !routeKnown, letters { passthroughWord = true; passthroughPID = targetPID }
                    if !letters { passthroughWord = false; passthroughPID = nil }
                } catch { stop(error) }
            }
            if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
                reset()
                refreshRoute(.routeChanged)
            }
            return Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged, code == 54 {
            guard event.flags.intersection([.maskShift, .maskControl, .maskAlternate]).isEmpty,
                  event.flags.rawValue & 0x08 == 0 else {
                reset()
                return Unmanaged.passUnretained(event)
            }
            if event.flags.contains(.maskCommand) {
                closeFeedback()
                generation += 1
                ready = nil
                lastDecided = nil
            }
            switch rightCommand.handle(event) {
            case .waiting:
                singleTimer?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.singleReady = true
                    do { try self.wake() } catch { self.stop(error) }
                }
                singleTimer = work
                DispatchQueue.main.asyncAfter(deadline: .now() + DirectRightCommandTap.interval, execute: work)
            case .correction:
                singleTimer?.cancel()
                singleReady = false
                requestFeedback()
            case nil: break
            }
            if !rightCommand.isPressed { requestDecision() }
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown, modifiers.isEmpty {
            do { try applySingleTap(proxy) } catch { stop(error); return Unmanaged.passUnretained(event) }
            if feedbackTarget != nil {
                if !feedbackProjections.isEmpty {
                    if code == 53 { closeFeedback(); requestDecision(); consumed.insert(code); return nil }
                    let text: String
                    do { text = try keyboard.text(event) } catch { stop(error); return Unmanaged.passUnretained(event) }
                    if feedbackCommand(code, text) { consumed.insert(code); return nil }
                }
                closeFeedback()
            }
        }
        if type == .leftMouseDown, !feedbackProjections.isEmpty, feedbackContains(event) {
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown || type == .flagsChanged || type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            cancelRightCommand()
        }
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown || !modifiers.isEmpty {
            reset()
            if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
                updateRoute(nil, known: false)
                invalidateRoute()
            }
            return Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged { return Unmanaged.passUnretained(event) }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        do {
            if try handle(event, proxy) {
                if !nativeClient { consumed.insert(code) }
                return nil
            }
            return Unmanaged.passUnretained(event)
        } catch {
            stop(error)
            // The failed physical key was never synthesized. The original reaches the host once.
            return Unmanaged.passUnretained(event)
        }
    }

    private func applyWake(_ proxy: CGEventTapProxy?) {
        guard enabled, !openAIKeyboardIsElsewhere,
              nativeClientRoute || (textRoute != nil && !routeChecking), functionKeysHeld.isEmpty else { return }
        if (nativeClientRoute || textRoute?.usesOpenAIKeyboardRoute == true) && IsSecureEventInputEnabled() {
            reset()
            return
        }
        do {
            if singleReady { singleReady = false; try applySingleTap(proxy) }
            try applyFeedbackReady(proxy)
            try applyReady(proxy)
            try applyReadyCloser(proxy)
        } catch { stop(error) }
    }

    /// Only locally composed letters/Delete are consumed. Boundaries reach the host immediately.
    private func handle(_ event: CGEvent, _ proxy: CGEventTapProxy?) throws -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if code == 51, !session.raw.isEmpty {
            let previous = session.displayed
            if usesNativeText, !nativeClientRoute, previous.count == 1,
               "ㄳㄵㄶㄺㄻㄼㄽㄾㄿㅀㅄ".contains(previous) {
                // Notion deletes a standalone compound jamo in one host edit.
                // Discard both composing keys so the first cannot be inserted again.
                reset(afterHostKey: event)
                return false
            }
            let edit = try session.backspace()
            if hostDeletesOnBackspace, let removed = previous.last {
                // Chromium deletes a character even when IMK consumes Backspace.
                advanceNativeText(-String(removed).utf16.count)
                nativeRepair = DirectSession.difference(from: String(previous.dropLast()), to: session.displayed)
                let epoch = generation
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == epoch else { return }
                    do { try self.applyNativeRepair() } catch { self.stop(error) }
                }
                previewChanged(session.raw, session.displayed)
                requestDecision()
                return false
            }
            if usesNativeText, edit.text.isEmpty, edit.deleteCount == 1 {
                // KakaoTalk ignores an empty IMK commit, so its own Backspace removes
                // the owned trailing character.
                advanceNativeText(-edit.deleteUTF16Count)
                previewChanged(session.raw, session.displayed)
                requestDecision()
                return false
            }
            lastTyped = nil
            try emit(edit, proxy)
            requestDecision()
            return true
        }
        if code == 51 {
            if try deleteAutoClosedPair(event, proxy) { return true }
            // Backspace removes text left of the caret; inserted closers stay right of it.
            let closers = autoCloseStack
            reset(afterHostKey: event)
            autoCloseStack = closers
            return false
        }
        if code == 53 {
            if !session.raw.isEmpty { try emit(session.restoreRaw(), proxy) }
            reset()
            return false
        }
        if [36, 76, 48, 117, 115, 119, 116, 121, 123, 124, 125, 126].contains(code) {
            if code == 36 || code == 76 { try applyBasicDecision(proxy) }
            reset()
            return false
        }
        let text = try keyboard.text(event)
        let letters = KeyboardInput.isWordKey(text)
        if letters {
            try rememberRoute(event)
            if session.raw.isEmpty, let fixedLanguage { session.setInitialLanguage(fixedLanguage) }
            try emit(session.append(text), proxy)
            lastTyped = text.last
            requestDecision()
            return true
        }
        let pair = autoCloseAction(for: text, proxy: proxy)
        if !text.isEmpty { lastTyped = text.last }
        if !session.raw.isEmpty {
            try applyBasicDecision(proxy)
            session.beginBoundary(text)
            if usesNativeText { advanceNativeText(text.utf16.count) }
            previewChanged("", "")
            requestDecision()
            return try applyAutoClose(pair, typed: text, event, proxy)
        }
        if !text.isEmpty {
            session.recordSeparator(text)
            if usesNativeText { advanceNativeText(text.utf16.count) }
            requestDecision()
        }
        return try applyAutoClose(pair, typed: text, event, proxy)
    }

    private enum AutoCloseAction {
        case open(Character)
        /// Step over a closer this tap inserted instead of typing a second one.
        case overtype
        /// The caret did not answer within the key callback. The opener passes now; a worker reads the caret again.
        case later(opener: Character, closer: Character, before: Character?)
    }

    private static func characterClass(_ character: Character?) -> String {
        guard let character else { return "edge" }
        if character.isNewline { return "newline" }
        if character.isWhitespace { return "space" }
        if character.isLetter { return "letter" }
        if character.isNumber { return "digit" }
        if ")]},;".contains(character) { return "closer" }
        return "other"
    }

    /// Reason codes and character classes only; never the text.
    /// The bracket or quote key being decided; the typed punctuation itself is not private.
    private var autoCloseKey: Character?

    private func logAutoClose(_ outcome: String, _ neighbors: DirectFocus.CaretNeighbors? = nil) {
        latencyLogger.notice("Auto-close decision; key=\(self.autoCloseKey.map(String.init) ?? "?", privacy: .public) outcome=\(outcome, privacy: .public) before=\(Self.characterClass(neighbors?.before), privacy: .public) after=\(Self.characterClass(neighbors?.after), privacy: .public) app=\(self.textRoute?.hostBundleID ?? "unknown", privacy: .public)")
    }

    /// Only AX text fields reached through key events. IMK clients, save sheets and menus keep the plain key.
    private var autoCloseRoute: DirectFocus? {
        guard autoClosePairs, !usesNativeText, let route = textRoute, route.sheet == nil, !route.isMenuInput else { return nil }
        return route
    }

    /// The character the key stream put left of the caret since the last reset, before a busy host's AX reports it.
    private var expectedBefore: Character? { session.raw.isEmpty ? lastTyped : session.displayed.last }

    /// AX neighbors and whether they include the keys this tap already sent. nil when the caret is unreadable.
    private func caret(_ route: DirectFocus) -> (neighbors: DirectFocus.CaretNeighbors, current: Bool)? {
        guard let neighbors = readCaret(route) else { return nil }
        return (neighbors, expectedBefore.map { neighbors.before == $0 } ?? true)
    }

    private func autoCloseAction(for text: String, proxy: CGEventTapProxy?) -> AutoCloseAction? {
        guard proxy != nil, text.count == 1, let character = text.first, let route = autoCloseRoute,
              autoCloseStack.last == character || PairAutoClose.closer(for: character) != nil else { return nil }
        autoCloseKey = character
        guard let (neighbors, current) = caret(route) else {
            // Every caret move clears the stack, so an inserted closer is still right of the caret.
            if autoCloseStack.last == character { logAutoClose("overtype-unread"); return .overtype }
            autoCloseStack.removeAll()
            // Chromium apps can take over 100 ms to answer AX right after reactivation.
            guard let closer = PairAutoClose.closer(for: character) else { return nil }
            logAutoClose("deferred")
            return .later(opener: character, closer: closer, before: expectedBefore)
        }
        if autoCloseStack.last == character {
            // A lagging read predates the closer; the stack still places it right of the caret.
            if neighbors.after == character || !current { logAutoClose("overtype", neighbors); return .overtype }
            autoCloseStack.removeAll()
        }
        // Insertions at the caret leave the following character unchanged, so a lagging read still decides it.
        guard let closer = PairAutoClose.closer(for: character),
              PairAutoClose.shouldClose(character, before: expectedBefore ?? neighbors.before, after: neighbors.after) else {
            logAutoClose("kept", neighbors)
            return nil
        }
        logAutoClose("opened", neighbors)
        return .open(closer)
    }

    private func applyAutoClose(_ action: AutoCloseAction?, typed: String, _ event: CGEvent, _ proxy: CGEventTapProxy?) throws -> Bool {
        guard let action else { return false }
        guard let textRoute, let proxy else { throw DirectFailure(detail: "Pair auto-close has no owned text field.") }
        if case .later(let opener, let closer, let before) = action {
            deferCloser(opener: opener, closer: closer, before: before, route: textRoute, event: event)
            return false
        }
        try rememberRoute(event)
        let events: [CGEvent]
        switch action {
        case .later: return false
        case .open(let closer):
            events = try KeyboardOutput.events(for: .init(deleteCount: 0, text: typed + String(closer), deleteUTF16Count: 0),
                                               routingEvent: routingEvent!, commands: textRoute.commands)
                + KeyboardOutput.caretMove(left: true, routingEvent: routingEvent!, commands: textRoute.commands)
            autoCloseStack.append(closer)
        case .overtype:
            events = try KeyboardOutput.caretMove(left: false, routingEvent: routingEvent!, commands: textRoute.commands)
            autoCloseStack.removeLast()
        }
        for event in events { post(event, proxy) }
        return true
    }

    private func deferCloser(opener: Character, closer: Character, before: Character?, route: DirectFocus, event: CGEvent) {
        guard let routing = event.copy() else { return }
        let token = inputToken, epoch = generation, read = readCaretLater
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let neighbors = await read(route)
            await MainActor.run {
                guard self.enabled, self.generation == epoch, self.inputToken == token else { return }
                self.autoCloseKey = opener
                // The opener must already be left of the caret, so the following character is current.
                guard let neighbors, neighbors.before == opener,
                      PairAutoClose.shouldClose(opener, before: before ?? neighbors.previous, after: neighbors.after) else {
                    self.logAutoClose(neighbors == nil ? "unreadable" : "kept-later", neighbors)
                    return
                }
                self.readyCloser = DeferredCloser(token: token, generation: epoch, route: route, closer: closer, routingEvent: routing)
                do { try self.wake() } catch { self.stop(error) }
            }
        }
    }

    private func applyReadyCloser(_ proxy: CGEventTapProxy?) throws {
        guard let ready = readyCloser else { return }
        readyCloser = nil
        guard let proxy, ready.generation == generation, ready.token == inputToken, autoClosePairs,
              let route = textRoute, route.matches(ready.route) else { return }
        let events = try KeyboardOutput.events(for: .init(deleteCount: 0, text: String(ready.closer), deleteUTF16Count: 0),
                                               routingEvent: ready.routingEvent, commands: route.commands)
            + KeyboardOutput.caretMove(left: true, routingEvent: ready.routingEvent, commands: route.commands)
        for event in events { post(event, proxy) }
        autoCloseStack.append(ready.closer)
        logAutoClose("opened-later")
    }

    /// Backspace between a pair this tap closed removes both characters.
    private func deleteAutoClosedPair(_ event: CGEvent, _ proxy: CGEventTapProxy?) throws -> Bool {
        guard let proxy, let closer = autoCloseStack.last, let route = autoCloseRoute,
              let opener = PairAutoClose.opener(for: closer) else { return false }
        let read = caret(route)
        if let (neighbors, current) = read, current {
            guard neighbors.before == opener && neighbors.after == closer else { return false }
        } else {
            // A lagging or missing read: the stack and the last typed key still place the caret inside the pair.
            guard expectedBefore == opener else { return false }
        }
        try rememberRoute(event)
        let events = try KeyboardOutput.caretMove(left: false, routingEvent: routingEvent!, commands: route.commands)
            + KeyboardOutput.events(for: .init(deleteCount: 2, text: "", deleteUTF16Count: 2),
                                    routingEvent: routingEvent!, commands: route.commands)
        for event in events { post(event, proxy) }
        let outer = autoCloseStack.dropLast()
        // Deleting text ends the owned words, as a host Backspace does.
        reset()
        autoCloseStack = Array(outer)
        return true
    }

    private func rememberRoute(_ event: CGEvent) throws {
        guard let routing = event.copy() else { throw DirectFailure(detail: "The input event routing metadata could not be retained.") }
        routingEvent = routing
    }

    private func emit(_ edit: DirectSession.Edit, _ proxy: CGEventTapProxy?) throws {
        // Each host has one output transport. Errors never retry through a second path.
        guard let routingEvent else { throw DirectFailure(detail: "The output batch has no owned keyboard route.") }
        if usesNativeText {
            try applyNativeRepair()
            if !edit.isEmpty {
                guard let replaceNativeText else { throw DirectFailure(detail: "The IMK text transport is unavailable.") }
                try replaceNativeText(edit.deleteUTF16Count, edit.text)
            }
            previewChanged(session.raw, session.displayed)
            return
        }
        guard let textRoute else { throw DirectFailure(detail: "The output batch has no owned text field.") }
        guard let proxy else { throw DirectFailure(detail: "Keyboard output requires an event-tap proxy.") }
        let events = try KeyboardOutput.events(for: edit, routingEvent: routingEvent, commands: textRoute.commands)
        for event in events { post(event, proxy) }
        previewChanged(session.raw, session.displayed)
    }

    private func applyNativeRepair() throws {
        guard let edit = nativeRepair else { return }
        nativeRepair = nil
        guard !edit.isEmpty else { return }
        guard let replaceNativeText else { throw DirectFailure(detail: "The IMK text transport is unavailable.") }
        try replaceNativeText(edit.deleteUTF16Count, edit.text)
    }

    private func requestDecision() {
        guard enabled, !openAIKeyboardIsElsewhere,
              nativeClientRoute || (textRoute != nil && !routeChecking && !passthroughWord), functionKeysHeld.isEmpty,
              !rightCommand.isPressed, !rightCommand.hasPending, feedbackTarget == nil,
              session.hasDecision, modelTask == nil, ready == nil, session.snapshot != lastDecided else { return }
        let request = session.snapshot, epoch = generation, clientOwned = nativeClientRoute
        let decide = self.decide, captureFocus = self.captureFocus, validateFocus = self.validateFocus
        let keyboardPID = textRoute?.keyboardOwnerForFocus ?? textRoute?.pid
        modelTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let began = DispatchTime.now().uptimeNanoseconds
            do {
                // AX messaging and candidate/model work must never run inside the key tap.
                let target = clientOwned ? nil : try captureFocus(keyboardPID)
                if target == nil && !clientOwned {
                    await MainActor.run {
                        self.modelTask = nil
                        guard self.enabled else { return }
                        if self.generation == epoch { self.beginRouteCheck(); self.refreshRoute(.routeChanged) }
                        else { self.requestDecision() }
                    }
                    return
                }
                let capturedAt = DispatchTime.now().uptimeNanoseconds
                let text = try await decide(request)
                let decidedAt = DispatchTime.now().uptimeNanoseconds
                if let target, try !validateFocus(target) {
                    await MainActor.run {
                        self.modelTask = nil
                        guard self.enabled else { return }
                        if self.generation == epoch { self.beginRouteCheck(); self.refreshRoute(.routeChanged) }
                        else { self.requestDecision() }
                    }
                    return
                }
                let validatedAt = DispatchTime.now().uptimeNanoseconds
                let elapsed = (validatedAt - began) / 1_000_000
                if elapsed >= 100 {
                    self.latencyLogger.notice("Background decision/focus slow; ms=\(elapsed) focusPID=\(target?.pid ?? 0) captureMs=\((capturedAt - began) / 1_000_000) decisionMs=\((decidedAt - capturedAt) / 1_000_000) validationMs=\((validatedAt - decidedAt) / 1_000_000)")
                }
                await MainActor.run {
                    self.modelTask = nil
                    guard self.enabled else { return }
                    guard self.generation == epoch, self.session.snapshot == request else { self.requestDecision(); return }
                    do {
                        if let target {
                            self.ready = (request, text, target)
                            if !self.routeChecking { try self.wake() }
                        } else {
                            guard !IsSecureEventInputEnabled() else { self.reset(); return }
                            try self.applyDecision(text, for: request, proxy: nil)
                        }
                    } catch { self.stop(error) }
                }
            } catch {
                await MainActor.run {
                    self.modelTask = nil
                    guard self.enabled else { return }
                    guard self.generation == epoch else { self.requestDecision(); return }
                    if let routeError = error as? DirectFocus.RouteError { self.routeFailed(routeError) }
                    else { self.stop(error) }
                }
            }
        }
    }

    private func cancelRightCommand() {
        rightCommand.cancel()
        singleTimer?.cancel()
        singleTimer = nil
        singleReady = false
    }

    private func applyBasicDecision(_ proxy: CGEventTapProxy?) throws {
        guard !liveDetection else { return }
        try applyReady(proxy)
        guard let (request, projection) = basicDecision, session.snapshot == request,
              let edit = session.accept(projection, for: request) else { return }
        basicDecision = nil
        try emit(edit, proxy)
    }

    private func applySingleTap(_ proxy: CGEventTapProxy?) throws {
        guard rightCommand.takeSingle() else { return }
        singleTimer?.cancel()
        singleReady = false
        generation += 1
        ready = nil
        lastDecided = nil
        // Selecting text resets the word, so a selection means "convert what I selected".
        if session.raw.isEmpty, let korean = convertSelection() {
            reset()
            // The next word starts in the language the selection was converted to.
            session.setInitialLanguage(korean ? .korean : .english)
            return
        }
        let previous = session.feedbackTarget.map { $0.text + $0.separator }
        if let edit = try session.toggleLanguage() {
            #if !DIRECT_INPUT_QA
            UsageStats.shared.record(.commandToggle, app: UsageStats.frontmostApp)
            #endif
            if !managesInputSource, let route = textRoute, route.sheet != nil, let routingEvent,
               route.keyboardTargets.contains(routingEvent.getIntegerValueField(.eventTargetUnixProcessID)),
               let replaceNativeSheet, edit.deleteCount > 0 {
                guard let previous, previous.count >= edit.deleteCount else {
                    throw DirectFailure(detail: "The save-field language reversal has no owned suffix.")
                }
                try replaceNativeSheet(String(previous.suffix(edit.deleteCount)), edit.text)
                previewChanged(session.raw, session.displayed)
            } else {
                try emit(edit, proxy)
            }
        }
        requestDecision()
    }

    private func closeFeedback() {
        let visible = !feedbackProjections.isEmpty
        feedbackTarget = nil
        feedbackProjections.removeAll()
        feedbackFocus = nil
        readyFeedback = nil
        if visible { hideFeedback() }
    }

    private func requestFeedback() {
        closeFeedback()
        guard let target = session.feedbackTarget else { requestDecision(); return }
        feedbackTarget = target
        let epoch = generation, captureFocus = self.captureFocus, validateFocus = self.validateFocus, caretBounds = self.caretBounds
        let keyboardPID = textRoute?.keyboardOwnerForFocus ?? textRoute?.pid
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                guard let focus = try captureFocus(keyboardPID) else {
                    await MainActor.run { if self.generation == epoch { self.beginRouteCheck(); self.refreshRoute(.routeChanged) } }
                    return
                }
                let candidates = try CandidateBuilder.candidates(for: target.raw, includeSplits: true)
                let projections = try candidates.map { try DirectSession.Projection(text: $0.text, raw: target.raw) }
                let bounds = try caretBounds(focus)
                guard try validateFocus(focus) else {
                    await MainActor.run { if self.generation == epoch { self.beginRouteCheck(); self.refreshRoute(.routeChanged) } }
                    return
                }
                await MainActor.run {
                    guard self.enabled, self.generation == epoch, self.feedbackTarget == target,
                          self.session.feedbackTarget == target else { return }
                    self.readyFeedback = .candidates(target, projections, focus, bounds)
                    do { try self.wake() } catch { self.stop(error) }
                }
            } catch {
                await MainActor.run {
                    guard self.generation == epoch, self.feedbackTarget == target else { return }
                    if let routeError = error as? DirectFocus.RouteError { self.routeFailed(routeError) }
                    else { self.stop(error) }
                }
            }
        }
    }

    func chooseFeedback(_ index: Int) {
        guard let target = feedbackTarget, let focus = feedbackFocus,
              feedbackProjections.indices.contains(index) else { return }
        let projection = feedbackProjections[index], epoch = generation, validateFocus = self.validateFocus
        feedbackProjections.removeAll()
        hideFeedback()
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                guard try validateFocus(focus) else {
                    await MainActor.run { if self.generation == epoch { self.beginRouteCheck(); self.refreshRoute(.routeChanged) } }
                    return
                }
                await MainActor.run {
                    guard self.enabled, self.generation == epoch, self.feedbackTarget == target,
                          self.session.feedbackTarget == target else { return }
                    self.readyFeedback = .selection(target, projection, focus)
                    do { try self.wake() } catch { self.stop(error) }
                }
            } catch {
                await MainActor.run {
                    guard self.generation == epoch, self.feedbackTarget == target else { return }
                    if let routeError = error as? DirectFocus.RouteError { self.routeFailed(routeError) }
                    else { self.stop(error) }
                }
            }
        }
    }

    private func applyFeedbackReady(_ proxy: CGEventTapProxy?) throws {
        guard let result = readyFeedback else { return }
        readyFeedback = nil
        switch result {
        case .candidates(let target, let projections, let focus, let bounds):
            guard feedbackTarget == target, session.feedbackTarget == target else { return }
            guard focus.pid != getpid() else { reset(); return }
            feedbackFocus = focus
            feedbackProjections = projections
            showFeedback(projections.map { $0.text + target.separator }, bounds)
        case .selection(let target, let projection, _):
            guard feedbackTarget == target, let edit = session.applyFeedback(projection, for: target) else { return }
            try emit(edit, proxy)
            #if !DIRECT_INPUT_QA
            UsageStats.shared.record(.candidateCorrection, app: UsageStats.frontmostApp)
            #endif
            closeFeedback()
            let correct = self.correct
            Task.detached { [weak self] in
                guard let self else { return }
                do { try await correct(target, projection.text) }
                catch { await MainActor.run { self.stop(error) } }
            }
            requestDecision()
        }
    }

    private func applyReady(_ proxy: CGEventTapProxy?) throws {
        guard !routeChecking else { return }
        guard let (request, text, target) = ready else { return }
        ready = nil
        guard session.snapshot == request else { requestDecision(); return }
        guard let route = textRoute, route.matches(target) else { beginRouteCheck(); refreshRoute(.routeChanged); return }
        if let focus, !focus.matches(target) {
            beginRouteCheck()
            refreshRoute(.routeChanged)
            return
        }
        guard target.pid != getpid() else { reset(); return }
        focus = target
        try applyDecision(text, for: request, proxy: proxy)
    }

    private func applyDecision(_ text: DirectSession.Decision, for request: DirectSession.Snapshot, proxy: CGEventTapProxy?) throws {
        if case .live(let current) = text {
            if !liveDetection {
                basicDecision = (request, current)
                lastDecided = session.snapshot
                return
            }
            guard let edit = session.accept(current, for: request) else { requestDecision(); return }
            try emit(edit, proxy)
            lastDecided = session.snapshot
            return
        }
        guard case .boundary(let result) = text else {
            throw DirectFailure(detail: "The completed-word decision is missing.")
        }
        let previousText = request.recent?.text
        guard let edit = try session.finish(result, for: request) else { return }
        try emit(edit, proxy)
        #if !DIRECT_INPUT_QA
        let app = UsageStats.frontmostApp
        UsageStats.shared.recordWord(korean: UsageStats.isKorean(result.text), automatic: request.manualText == nil, app: app)
        if let replacement = result.replacement, let previousText, replacement != previousText + result.text {
            UsageStats.shared.record(.priorWordCorrection, app: app)
        }
        let language = session.preferredLanguage.rawValue
        preferencesQueue.async { UserDefaults.standard.set(language, forKey: "direct.preferredLanguage") }
        #endif
        requestDecision()
    }
}

#if !DIRECT_INPUT_QA
extension UsageStats {
    /// The app receiving keys. Only its bundle ID is recorded.
    static var frontmostApp: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
}
#endif
