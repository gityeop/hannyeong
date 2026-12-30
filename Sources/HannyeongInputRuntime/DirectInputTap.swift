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
    private let selectPaneText: (DirectFocus, String, Int?) -> Int?
    /// Where the last edit in a System Settings pane field left the caret, until a key reaches the host.
    private var paneCaret: Int?
    private let checkPassedWord: (DirectFocus, String) -> PassedWord.Check
    private let replaceNativeText: ((Int, String) throws -> Void)?
    private let resetNativeText: (NativeCaretReset) -> Void
    private let advanceNativeText: (Int) -> Void
    private let convertSelection: () -> Bool?
    private let commitForClick: (CGEvent) -> (() -> Void)?
    private let releaseHeld: (CGEvent) -> Void
    /// A click or ⌘ shortcut kept from its app until the word being composed there is committed, and what follows it.
    private var heldEvents: [CGEvent]?
    /// The committed text and the click travel to the iPhone separately, so the click or shortcut waits this long.
    static let clickHold: TimeInterval = 0.06
    private let latencyLogger: Logger
    private var lastRoutingState: String?
    /// How the tap routed the latest key: the reason a passed key was not composed.
    private(set) var keyState: StaticString = "none"
    /// The last key route written to the diagnostic log, and the letters and other keys it has taken since.
    private var loggedRoute: (state: String, target: Int64, keys: Int)?
    private var decisionStarted: TimeInterval = 0
    private var observedFirstCommand = false
    private var liveDetection = true
    private var fixedLanguage: DirectLanguage?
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
    /// The Codex composer was looked for at the first letter of the word being passed.
    private var composerChecked = false
    private var passthroughWord = false
    private var passthroughPID: Int64?
    private var passedWord: PassedWord?
    private var passedWordTask: Task<Void, Never>?
    /// A Backspace the host handled while its field was being rechecked, and the keys typed since.
    /// Until the field is seen to show the recorded text, keys pass and nothing is edited.
    private struct PassedDeletion {
        var keys: [String] = []
        var failedChecks = 0
    }
    private var passedDeletion: PassedDeletion?
    private var passedDeletionTask: Task<Void, Never>?
    private var functionKeysHeld: Set<Int64> = []
    private var session = DirectSession()
    private var focus: DirectFocus?
    private var routingEvent: CGEvent?
    private var generation = 0
    private var modelTask: Task<Void, Never>?
    private var ready: (DirectSession.Snapshot, DirectSession.Decision, DirectFocus)?
    private var lastDecided: DirectSession.Snapshot?
    /// The last decision whose field could not be read, and how many times in a row that failed.
    private var unreadDecision: (request: DirectSession.Snapshot, failures: Int)?
    private static let rereadDelays: [TimeInterval] = [0, 0.15, 0.4]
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
    var recorder = TrainingDataRecorder.shared
    /// Set only where words are learned: receives a word that stayed as right Command switched it.
    var learnSwitch: ((DirectSession.FeedbackTarget) -> Void)?
    private var switchedWord: SwitchedWord?
    var systemKeyboardPIDs: Set<Int64> = []
    /// The process whose focused element was last found to take no text. Letters sent to it are its
    /// own commands or lost, not the start of a word in a field that opens next.
    var nonTextPID: pid_t?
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
         selectPaneText: @escaping (DirectFocus, String, Int?) -> Int? = {
             SettingsPane.select($1, expectedCaret: $2, in: $0.paneField)
         },
         checkPassedWord: @escaping (DirectFocus, String) -> PassedWord.Check = { PassedWord.check($1, in: $0.paneField) },
         replaceNativeText: ((Int, String) throws -> Void)? = nil,
         resetNativeText: @escaping (NativeCaretReset) -> Void = { _ in },
         advanceNativeText: @escaping (Int) -> Void = { _ in },
         convertSelection: @escaping () -> Bool? = { nil },
         commitForClick: @escaping (CGEvent) -> (() -> Void)? = { _ in nil },
         releaseHeld: @escaping (CGEvent) -> Void = { $0.post(tap: KeyboardOutput.tapLocation) },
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
        self.selectPaneText = selectPaneText
        self.checkPassedWord = checkPassedWord
        self.replaceNativeText = replaceNativeText
        self.resetNativeText = resetNativeText
        self.advanceNativeText = advanceNativeText
        self.convertSelection = convertSelection
        self.commitForClick = commitForClick
        self.releaseHeld = releaseHeld
        self.latencyLogger = Logger(subsystem: sourceID, category: "TypingLatency")
    }

    func configure(live: Bool, fixedEnglish: Bool?) {
        let language: DirectLanguage? = fixedEnglish.map { $0 ? .english : .korean }
        guard liveDetection != live || fixedLanguage != language else { return }
        reset()
        liveDetection = live
        fixedLanguage = language
    }

    #if DIRECT_INPUT_QA
    func enableForQA(keyboardTap: CFMachPort? = nil, observerTap: CFMachPort? = nil) {
        tap = keyboardTap
        commandTap = observerTap
        enabled = true
        let element = AXUIElementCreateApplication(getpid() + 1234)
        updateRoute(DirectFocus(pid: getpid() + 1234, field: element, window: element, commands: .keyBindings), known: true)
    }
    var checksPassedWordForQA: Bool { passedWordTask != nil }
    var checksPassedDeletionForQA: Bool { passedDeletionTask != nil }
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
        let language: DirectLanguage
        if let fixedLanguage { language = fixedLanguage }
        else if !managesInputSource, let saved = UserDefaults.standard.string(forKey: "direct.preferredLanguage"),
                let preferred = DirectLanguage(rawValue: saved) { language = preferred }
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
        loggedRoute = nil
        observedFirstCommand = false
        functionKeysHeld.removeAll()
        DiagnosticLog.shared.record("typing", ["state": "on", "source": .system(previous),
                                               "startsIn": language == .korean ? "korean" : "english"])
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
        if enabled { DiagnosticLog.shared.record("typing", ["state": "off"]) }
        enabled = false
        reset()
        recorder.flushSoon()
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
    func reset(afterHostKey event: CGEvent? = nil, end: String = "context-left") {
        recordUnfinishedWords(end: end)
        finishSwitchedWord(escaped: end == "escape")
        passedDeletion = nil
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
        if let event, hostDeletesOnBackspace, event.getIntegerValueField(.keyboardEventKeycode) == kVK_Delete {
            resetNativeText(.hostBackspace)
        } else {
            resetNativeText(.newContext)
        }
        focus = nil
        routingEvent = nil
        paneCaret = nil
        composerChecked = false
        passthroughWord = false
        passthroughPID = nil
        leavePassedWord()
        openAIKeyboardIsElsewhere = false
        unclassifiedForeignWordPID = nil
        previewChanged("", "")
    }

    private var hostApp: String? {
        textRoute?.hostBundleID ?? nativeClientOwner?.rawValue ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    private func trainingEvent(_ kind: TrainingEvent.Kind, word: UUID?) -> TrainingEvent {
        var event = TrainingEvent(kind)
        event.conversionID = word?.uuidString
        event.sessionID = session.contextID.uuidString
        event.appBundleID = hostApp
        return event
    }

    /// The last word before Return, a click or a focus change has no boundary decision. It is recorded
    /// only when a decision already confirmed this field, so letters that followed the focus into
    /// another field, such as a password field, are left out.
    private func recordUnfinishedWords(end: String) {
        guard recorder.isEnabled, fieldIsConfirmed else { return }
        for word in session.unfinishedWords {
            var event = trainingEvent(.word, word: word.id)
            event.raw = word.raw
            event.selected = word.text
            event.separator = word.separator
            event.mode = TrainingDataRecorder.mode(of: word.text, raw: word.raw)
            event.source = word.manual || end == "escape" ? "manual" : "live"
            event.end = end
            event.learned = word.learned
            recorder.record(event)
        }
    }

    private var fieldIsConfirmed: Bool { nativeClientRoute || (focus != nil && !routeChecking && passedDeletion == nil) }

    private func rememberSwitchedWord(from first: DirectSession.FeedbackTarget) {
        guard learnSwitch != nil, let target = session.feedbackTarget else { return }
        if switchedWord?.target.wordID != target.wordID { finishSwitchedWord() }
        guard recorder.allowed(hostApp) else { switchedWord = nil; return }
        let recorder = self.recorder, host = textRoute?.pid
        switchedWord = SwitchedWord(first: switchedWord?.first ?? first, target: target, fixed: session.feedbackParts.fixed,
            fieldConfirmed: switchedWord?.fieldConfirmed == true || fieldIsConfirmed,
            passwordPrompt: Task.detached(priority: .utility) { recorder.isPasswordPrompt(host: host) })
    }

    /// Nothing can switch the word again: another word ended, or the context was left.
    private func finishSwitchedWord(escaped: Bool = false) {
        guard var word = switchedWord else { return }
        switchedWord = nil
        if session.feedbackTarget?.wordID == word.target.wordID {
            guard !escaped || session.raw.isEmpty else { return }
            let parts = session.feedbackParts
            // Without a decision the letters that followed may still be in the wrong language.
            guard parts.fixed.isEmpty || !parts.isPending || lastDecided == session.snapshot else { return }
            word.target = session.feedbackTarget!
            word.fixed = parts.fixed
            word.fieldConfirmed = word.fieldConfirmed || fieldIsConfirmed
        }
        guard let fix = word.fix, word.fieldConfirmed, recorder.allowed(hostApp), let learnSwitch else { return }
        Task { if await !word.passwordPrompt.value { learnSwitch(fix) } }
    }

    /// A change the user made to a word: what it was, who chose that, and what it became.
    private func recordChange(_ kind: TrainingEvent.Kind, of target: DirectSession.FeedbackTarget, source: String,
                              selected: String?, candidates: [String]? = nil) {
        guard recorder.isEnabled else { return }
        var event = trainingEvent(kind, word: target.wordID)
        event.raw = target.raw
        event.before = target.before
        event.previous = target.text
        event.previousSource = source
        event.selected = selected
        event.mode = selected.map { TrainingDataRecorder.mode(of: $0, raw: target.raw) }
        event.candidates = candidates
        recorder.record(event)
    }

    private func recordDelete(_ modifiers: CGEventFlags) {
        guard recorder.isEnabled, nativeClientRoute || (textRoute != nil && !routeChecking) else { return }
        recorder.recordDelete(unit: modifiers.contains(.maskCommand) ? "line" : modifiers.contains(.maskAlternate) ? "word" : "character",
                              conversionID: session.feedbackTarget?.wordID, sessionID: session.contextID, app: hostApp)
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
            // Letters sent to the process of the field that is left, or while nothing took text, stay as typed.
            var passed = passedWord
            if let word = passed, (known && target == nil) || textRoute?.acceptsKeyboardTarget(word.pid) == true { passed = nil }
            if passed != nil { passedWord = nil }
            let preservePassedWord = foreignWord != nil || passed != nil || (!routeKnown && passthroughWord && target != nil)
            let passedPID = foreignWord ?? passed?.pid ?? passthroughPID
            reset()
            passedWord = passed
            if target?.usesOpenAIKeyboardRoute == true { session.setInitialLanguage(.korean) }
            passthroughWord = preservePassedWord
            if preservePassedWord { passthroughPID = passedPID }
        }
        textRoute = target
        routeKnown = known
        routeChecking = false
        if enabled, known, target != nil {
            if passedDeletion != nil { checkPassedDeletion() }
            else if ready != nil { do { try wake() } catch { stop(error) } }
            else if passedWord != nil { checkPassedLetters() }
            else { requestDecision() }
        }
    }

    /// Remembers a letter the host is given before its field is known. It is never held back.
    private func rememberPassedLetters(_ text: String, _ event: CGEvent) {
        let pid = event.getIntegerValueField(.eventTargetUnixProcessID)
        if passedWord?.pid != pid { leavePassedWord() }
        guard pid > 0, functionKeysHeld.isEmpty, let event = event.copy() else { leavePassedWord(); return }
        if passedWord == nil { passedWord = PassedWord(text, pid: pid, event: event) }
        else { passedWord!.append(text, event: event) }
        checkPassedLetters()
    }

    private func leavePassedWord() {
        guard let word = passedWord else { return }
        passedWord = nil
        DiagnosticLog.shared.record("first-word", ["state": "left-as-typed", "reason": .code(word.status.code),
                                                   "app": .app(pid_t(exactly: word.pid))])
    }

    /// Composes the passed letters once the confirmed field is seen to hold them. The field is read
    /// on a worker, and the letters typed meanwhile start another read.
    private func checkPassedLetters() {
        guard enabled, passthroughWord, passedWordTask == nil, let word = passedWord,
              let route = textRoute, !routeChecking, route.acceptsKeyboardTarget(word.pid) else { return }
        // A terminal does not show its line as the field's text. Notion replaces text through its input client.
        guard route.commands == .keyBindings, !usesNativeText else { passedWord!.status = .unsupportedField; return }
        let check = checkPassedWord
        passedWordTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let result = check(route, word.letters)
            await MainActor.run {
                self.passedWordTask = nil
                guard let current = self.passedWord else { return }
                guard current.pid == word.pid, current.letters == word.letters, !self.routeChecking,
                      self.textRoute?.matches(route) == true else { self.checkPassedLetters(); return }
                switch result {
                case .failed(let failure):
                    self.passedWord!.status = failure
                    // A busy app shows the last letter late, and no key may follow it.
                    if self.passedWord!.canCheckAgain() { self.checkPassedLetters() }
                case .found: self.composePassedWord(current)
                }
            }
        }
    }

    private func composePassedWord(_ word: PassedWord) {
        passedWord = nil
        passthroughWord = false
        passthroughPID = nil
        routingEvent = word.event
        session.recordPassedLetters(word.letters)
        recorder.wordBegan(session.currentWordID, host: textRoute?.pid)
        DiagnosticLog.shared.record("first-word", ["state": "composed", "app": .app(pid_t(exactly: word.pid))])
        requestDecision()
    }

    /// A Backspace while the field is rechecked. The host has it already and deletes a whole syllable.
    private func rememberPassedDeletion() -> Bool {
        // A terminal does not show its line as the field's text. Notion replaces text through its input client.
        guard session.takesPassedBackspace, let route = textRoute, route.commands == .keyBindings, !usesNativeText else { return false }
        session.recordPassedBackspace()
        passedDeletion = PassedDeletion()
        ready = nil
        lastDecided = nil
        previewChanged(session.raw, session.displayed)
        checkPassedDeletion()
        return true
    }

    /// A key the host is given while its field is rechecked.
    private func recordPassedKey(_ text: String, nativeClient: Bool = false) {
        if KeyboardInput.isWordKey(text) {
            let began = session.raw.isEmpty
            session.recordPassedLetters(text)
            if began { recorder.wordBegan(session.currentWordID, host: textRoute?.pid) }
        }
        else if text.isEmpty { return }
        else if !session.raw.isEmpty { session.beginBoundary(text) }
        else { session.recordSeparator(text) }
        if nativeClient { advanceNativeText(text.utf16.count) }
    }

    /// Goes on with the word once the confirmed field shows exactly the recorded text at its caret. A
    /// selection, another text or a field that cannot be read leaves what the host shows.
    private func checkPassedDeletion() {
        guard enabled, passedDeletion != nil, passedDeletionTask == nil, !routeChecking, let route = textRoute else { return }
        let check = checkPassedWord, expected = session.ownedText, revision = session.revision
        passedDeletionTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let result = check(route, expected)
            await MainActor.run {
                self.passedDeletionTask = nil
                guard self.enabled, let deletion = self.passedDeletion else { return }
                guard self.session.revision == revision, !self.routeChecking,
                      self.textRoute?.matches(route) == true else { self.checkPassedDeletion(); return }
                switch result {
                case .found:
                    self.passedDeletion = nil
                    DiagnosticLog.shared.record("backspace", ["state": "kept-word", "app": .app(route.pid)])
                    // The answer for an earlier word may have come meanwhile.
                    if self.ready != nil { do { try self.wake() } catch { self.stop(error) } }
                    else { self.requestDecision() }
                case .failed(let failure):
                    self.passedDeletion!.failedChecks += 1
                    // A busy app shows the last key late, and no key may follow it.
                    if self.passedDeletion!.failedChecks < 3, failure != .textSelected { self.checkPassedDeletion(); return }
                    DiagnosticLog.shared.record("backspace", ["state": "left-as-shown", "reason": .code(failure.code), "app": .app(route.pid)])
                    let routing = self.routingEvent
                    self.reset()
                    self.routingEvent = routing
                    for key in deletion.keys { self.recordPassedKey(key) }
                    self.requestDecision()
                }
            }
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
        if error is SettingsPane.EditFailure {
            // The field is left as it is. Its keys now pass to the input client, which composes them.
            SettingsPane.abandonInPlaceEditing()
            reset()
            updateRoute(nil, known: false)
            refreshRoute(.routeChanged)
            return
        }
        do { try pause() }
        catch { failure(error) }
        failure(error)
    }

    private func handleTapDisabled(_ type: CGEventType, tap: CFMachPort?, name: String) {
        guard enabled else { return }
        DiagnosticLog.shared.record("event-tap", ["state": type == .tapDisabledByTimeout ? "disabled-by-timeout" : "disabled-by-user-input",
                                                  "tap": tap === self.tap ? "keyboard" : "command-observer"])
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
            DiagnosticLog.shared.record("event-tap", ["state": "resumed"])
        } catch { stop(error) }
    }

    private func routeFailed(_ error: DirectFocus.RouteError) {
        latencyLogger.error("Input target inspection failed: \(error.detail, privacy: .public)")
        beginRouteCheck()
        // A fresh focus/menu/command/key event may classify a new route. Never retry AX here.
    }

    /// An app that is still busy with the last key fails the decision's read of its field and sends no
    /// notification afterwards. Until the route is read again, the letters that follow stay as typed
    /// beside the ones already composed. An app that keeps failing is left until the next key.
    private func rereadRoute(for request: DirectSession.Snapshot) {
        let failures = unreadDecision?.request == request ? unreadDecision!.failures : 0
        guard failures < Self.rereadDelays.count else { return }
        unreadDecision = (request, failures + 1)
        let epoch = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rereadDelays[failures]) { [weak self] in
            guard let self, self.enabled, self.routeChecking, self.generation == epoch else { return }
            self.refreshRoute(.decisionUnread)
        }
    }

    private func isSoftwareText(_ event: CGEvent) -> Bool {
        let targetPID = event.getIntegerValueField(.eventTargetUnixProcessID)
        return KeyboardInput.isSoftwareText(event, systemKeyboardPIDs: systemKeyboardPIDs,
            distinguishVirtualKeys: openAIKeyboardPID.map { Int64($0) == targetPID } == true)
    }

    private func traceRouting(_ type: CGEventType, _ event: CGEvent) {
        guard enabled, type == .keyDown else { return }
        let state: StaticString
        if isSoftwareText(event) { state = "software-text" }
        else if IsSecureEventInputEnabled() { state = "secure-input" }
        else if event.getIntegerValueField(.eventTargetUnixProcessID) > 0,
                let route = textRoute, !route.acceptsKeyboardTarget(event.getIntegerValueField(.eventTargetUnixProcessID)) { state = "target-mismatch" }
        else if textRoute == nil { state = "no-text-route" }
        else if !functionKeysHeld.isEmpty { state = "function-key-held" }
        else if passthroughWord { state = "unowned-word" }
        else if routeChecking { state = "checking-route" }
        else { state = "composing" }
        keyState = state
        let name = "\(state)", target = event.getIntegerValueField(.eventTargetUnixProcessID)
        if loggedRoute?.state == name, loggedRoute?.target == target { loggedRoute!.keys += 1 }
        else {
            DiagnosticLog.shared.record("keys", ["state": .code(state), "target": .app(pid_t(exactly: target)),
                                                 "from": .app(pid_t(exactly: event.getIntegerValueField(.eventSourceUnixProcessID))),
                                                 "previousKeys": .number(loggedRoute?.keys ?? 0)])
            loggedRoute = (name, target, 1)
        }
        guard lastRoutingState != name else { return }
        lastRoutingState = name
        latencyLogger.notice("Typing route state=\(name, privacy: .public) known=\(self.routeKnown) checking=\(self.routeChecking) sourcePID=\(event.getIntegerValueField(.eventSourceUnixProcessID)) targetPID=\(event.getIntegerValueField(.eventTargetUnixProcessID)) routePID=\(self.textRoute?.pid ?? 0) sheet=\(self.textRoute?.sheet != nil)")
    }

    /// Why a key that reached the input controller was not composed here.
    var passedKeyReason: StaticString {
        if IsSecureEventInputEnabled() { return "secure-input" }
        guard enabled, let tap else { return "typing-off" }
        if !CGEvent.tapIsEnabled(tap: tap) { return "event-tap-disabled" }
        return "passed-by-event-tap"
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
        let passed = route(proxy, type, event, nativeClient: nativeClient)
        // A key the host handles itself can move the caret.
        if passed != nil, type == .keyDown, event.getIntegerValueField(.eventSourceUserData) != KeyboardOutput.outputMarker {
            paneCaret = nil
        }
        return passed.flatMap { nativeClient || !holds(type, $0.takeUnretainedValue()) ? $0 : nil }
    }

    /// iPhone Mirroring never tells the input client about a click, and a word committed after the
    /// click pulls the caret back to the word's end. A ⌘ shortcut overtakes the word it commits, so
    /// ⌘⌫ deletes only the marked word. So the word is committed first, outside this
    /// callback, and the click and everything after it follow in their original order.
    private func holds(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard type != .null, type != .tapDisabledByTimeout, type != .tapDisabledByUserInput,
              event.getIntegerValueField(.eventSourceUserData) != KeyboardOutput.outputMarker else { return false }
        if heldEvents == nil {
            guard enabled, type == .leftMouseDown || (type == .keyDown && event.flags.contains(.maskCommand)),
                  let commit = commitForClick(event), let copy = event.copy() else { return false }
            heldEvents = [copy]
            // IMK IPC must not run while the event tap holds the host's key queue.
            DispatchQueue.main.async { [self] in
                commit()
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.clickHold) { [self] in
                    let events = heldEvents ?? []
                    heldEvents = nil
                    for event in events {
                        event.setIntegerValueField(.eventSourceUserData, value: KeyboardOutput.outputMarker)
                        releaseHeld(event)
                    }
                }
            }
            return true
        }
        guard let copy = event.copy() else { return false }
        heldEvents!.append(copy)
        return true
    }

    private func route(_ proxy: CGEventTapProxy?, _ type: CGEventType, _ event: CGEvent,
                       nativeClient: Bool) -> Unmanaged<CGEvent>? {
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
        if type == .keyDown, code == 51 { recordDelete(modifiers) }
        let targetPID = event.getIntegerValueField(.eventTargetUnixProcessID)
        if let openAIKeyboardPID, let target = pid_t(exactly: targetPID), target > 0,
           type == .keyDown || type == .flagsChanged {
            foreignOpenAIKeyboardTarget(target == openAIKeyboardPID ? nil : target)
        }
        if type == .keyDown, !modifiers.isEmpty { composerChecked = false }
        // Codex can answer once that its composer is no text field and send no notification when it is
        // one again, so the first letter of each word asks again even when the answer is known.
        if !nativeClient, type == .keyDown, modifiers.isEmpty, !passthroughWord,
           let openAIKeyboardPID, targetPID == Int64(openAIKeyboardPID),
           textRoute.map({ $0.pid != openAIKeyboardPID }) ?? (routeChecking || !routeKnown || !composerChecked) {
            do {
                let text = try keyboard.text(event)
                if KeyboardInput.isWordKey(text) {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let target = try initialOpenAIRoute(openAIKeyboardPID)
                    updateRoute(target, known: true)
                    composerChecked = target == nil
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
                        if continuesWord { rememberPassedLetters(text, event) } else { leavePassedWord() }
                    } catch {
                        failure(error)
                        unclassifiedForeignWordPID = nil
                        leavePassedWord()
                    }
                }
                if type != .keyUp {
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
                if passedWord?.pid != targetPID { leavePassedWord() }
            }
        }
        if !nativeClientRoute, type == .keyDown, let route = textRoute, !route.acceptsKeyboardTarget(targetPID) {
            // A command panel may own the keyboard while AX still reports a text field behind it.
            updateRoute(nil, known: false)
            refreshRoute(.routeChanged)
        }
        // The observer leaves this to the tap when the app behind a panel owns its own keys.
        if !nativeClientRoute, type == .keyDown, routeChecking || !routeKnown { refreshRoute(.keyWhileChecking) }
        if passthroughWord, let passedPID = passthroughPID, passedPID > 0, targetPID > 0, targetPID != passedPID {
            passthroughWord = false
            passthroughPID = nil
            leavePassedWord()
        }
        if !nativeClientRoute, routeChecking || passedDeletion != nil, textRoute != nil, !passthroughWord {
            if type == .keyDown {
                if code == 51, modifiers.isEmpty, rememberPassedDeletion() {}
                else if !modifiers.isEmpty || [36, 76, 48, 51, 53, 117, 115, 119, 116, 121, 123, 124, 125, 126].contains(code) {
                    reset(afterHostKey: event)
                } else {
                    do {
                        let text = try keyboard.text(event)
                        if KeyboardInput.isWordKey(text) { try rememberRoute(event) }
                        recordPassedKey(text, nativeClient: nativeClient)
                        if passedDeletion != nil {
                            passedDeletion!.keys.append(text)
                            passedDeletion!.failedChecks = 0
                            checkPassedDeletion()
                        }
                    } catch { stop(error) }
                }
            } else if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
                updateRoute(nil, known: false)
                invalidateRoute()
            }
            return Unmanaged.passUnretained(event)
        }
        if (!nativeClientRoute && (textRoute == nil || passthroughWord)) || !functionKeysHeld.isEmpty {
            cancelRightCommand()
            if type == .keyDown, modifiers.isEmpty {
                do {
                    let text = try keyboard.text(event)
                    let letters = KeyboardInput.isWordKey(text)
                    if letters, !routeKnown || passthroughWord || (textRoute == nil && nonTextPID.map(Int64.init) != targetPID) {
                        passthroughWord = true
                        passthroughPID = targetPID
                        rememberPassedLetters(text, event)
                    }
                    if !letters { composerChecked = false; passthroughWord = false; passthroughPID = nil; leavePassedWord() }
                } catch { stop(error) }
            } else if type == .keyDown { leavePassedWord() }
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
              nativeClientRoute || (textRoute != nil && !routeChecking && passedDeletion == nil), functionKeysHeld.isEmpty else { return }
        if (nativeClientRoute || textRoute?.usesOpenAIKeyboardRoute == true) && IsSecureEventInputEnabled() {
            reset()
            return
        }
        do {
            if singleReady { singleReady = false; try applySingleTap(proxy) }
            try applyFeedbackReady(proxy)
            try applyReady(proxy)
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
            if editsPaneField(event), edit.text.isEmpty, edit.deleteCount == 1 {
                // The pane field's own Backspace removes the last character.
                previewChanged(session.raw, session.displayed)
                requestDecision()
                return false
            }
            try emit(edit, proxy)
            requestDecision()
            return true
        }
        if code == 51 {
            reset(afterHostKey: event)
            return false
        }
        if code == 53 {
            if !session.raw.isEmpty {
                let target = session.feedbackTarget!, source = session.feedbackSource
                try emit(session.restoreRaw(), proxy)
                if target.text != target.raw { recordChange(.forceOriginal, of: target, source: source, selected: target.raw) }
            }
            reset(end: "escape")
            return false
        }
        if [36, 76, 48, 117, 115, 119, 116, 121, 123, 124, 125, 126].contains(code) {
            if code == 36 || code == 76 { try applyBasicDecision(proxy) }
            reset(end: code == 36 || code == 76 ? "return" : code == 48 ? "tab" : "navigation")
            return false
        }
        let text = try keyboard.text(event)
        let letters = KeyboardInput.isWordKey(text)
        if letters {
            try rememberRoute(event)
            if session.raw.isEmpty, let fixedLanguage { session.setInitialLanguage(fixedLanguage) }
            let began = session.raw.isEmpty
            try emit(session.append(text), proxy)
            if began { recorder.wordBegan(session.currentWordID, host: textRoute?.pid) }
            requestDecision()
            return true
        }
        if !session.raw.isEmpty {
            try applyBasicDecision(proxy)
            session.beginBoundary(text)
            if usesNativeText { advanceNativeText(text.utf16.count) }
            previewChanged("", "")
            requestDecision()
            return false
        }
        if !text.isEmpty {
            session.recordSeparator(text)
            if usesNativeText { advanceNativeText(text.utf16.count) }
            requestDecision()
        }
        return false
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
        var output = edit, commands = textRoute.commands
        if editsPaneField(routingEvent) {
            if edit.deleteCount > 0 {
                guard let caret = selectPaneText(textRoute, edit.deleted, paneCaret) else { throw SettingsPane.EditFailure() }
                paneCaret = caret - edit.deleteUTF16Count + edit.text.utf16.count
                // The inserted text replaces the selection. With no text, one Backspace removes it.
                output = .init(deleteCount: edit.text.isEmpty ? 1 : 0, text: edit.text, deleteUTF16Count: 0)
                commands = .backspaces
            } else if let caret = paneCaret {
                paneCaret = caret + edit.text.utf16.count
            }
        }
        let events = try KeyboardOutput.events(for: output, routingEvent: routingEvent, commands: commands)
        for event in events { post(event, proxy) }
        previewChanged(session.raw, session.displayed)
    }

    private func editsPaneField(_ event: CGEvent) -> Bool {
        textRoute?.settingsPaneTargets.contains(event.getIntegerValueField(.eventTargetUnixProcessID)) == true
    }

    private func applyNativeRepair() throws {
        guard let edit = nativeRepair else { return }
        nativeRepair = nil
        guard !edit.isEmpty else { return }
        guard let replaceNativeText else { throw DirectFailure(detail: "The IMK text transport is unavailable.") }
        try replaceNativeText(edit.deleteUTF16Count, edit.text)
    }

    private func requestDecision() {
        if modelTask != nil, ProcessInfo.processInfo.systemUptime - decisionStarted > 5 {
            DiagnosticLog.shared.record("model", ["state": "no-answer-for-5s"])
        }
        guard enabled, !openAIKeyboardIsElsewhere,
              nativeClientRoute || (textRoute != nil && !routeChecking && !passthroughWord && passedDeletion == nil), functionKeysHeld.isEmpty,
              !rightCommand.isPressed, !rightCommand.hasPending, feedbackTarget == nil,
              session.hasDecision, modelTask == nil, ready == nil, session.snapshot != lastDecided else { return }
        let request = session.snapshot, epoch = generation, clientOwned = nativeClientRoute
        let decide = self.decide, captureFocus = self.captureFocus, validateFocus = self.validateFocus
        let keyboardPID = textRoute?.keyboardOwnerForFocus ?? textRoute?.pid
        decisionStarted = ProcessInfo.processInfo.systemUptime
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
                    if let routeError = error as? DirectFocus.RouteError {
                        self.routeFailed(routeError)
                        self.rereadRoute(for: request)
                    }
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
            DiagnosticLog.shared.record("right-command", ["action": "selection", "nextWord": korean ? "korean" : "english"])
            // The next word starts in the language the selection was converted to.
            session.setInitialLanguage(korean ? .korean : .english)
            return
        }
        let changed = session.feedbackTarget, changedSource = session.feedbackSource
        let previous = changed.map { $0.text + $0.separator }
        if let edit = try session.toggleLanguage() {
            DiagnosticLog.shared.record("right-command", ["action": "word"])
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
            if let changed { recordChange(.languageToggle, of: changed, source: changedSource, selected: session.feedbackTarget?.text) }
            if let changed { rememberSwitchedWord(from: changed) }
        }
        requestDecision()
    }

    private func closeFeedback() {
        let visible = !feedbackProjections.isEmpty
        if visible, let feedbackTarget { recordChange(.correctionCancelled, of: feedbackTarget, source: session.feedbackSource, selected: nil) }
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
            recordChange(.correctionRequested, of: target, source: session.feedbackSource, selected: nil, candidates: projections.map(\.text))
        case .selection(let target, let projection, _):
            let source = session.feedbackSource
            guard feedbackTarget == target, let edit = session.applyFeedback(projection, for: target) else { return }
            try emit(edit, proxy)
            recordChange(.correctionSelected, of: target, source: source, selected: projection.text)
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
        guard !routeChecking, passedDeletion == nil else { return }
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
        let wordID = session.finishingWordID
        guard let edit = try session.finish(result, for: request) else { return }
        try emit(edit, proxy)
        if let word = switchedWord {
            if word.target.wordID != wordID { finishSwitchedWord() }
            else {
                // Letters may have followed the switch, so the word is taken as it ended.
                switchedWord!.target = .init(revision: 0, raw: request.raw, before: request.before, text: result.text,
                                             separator: request.separator!, wordID: word.target.wordID)
                switchedWord!.fixed = request.fixed
                switchedWord!.fieldConfirmed = word.fieldConfirmed || fieldIsConfirmed
            }
        }
        if recorder.isEnabled {
            var event = trainingEvent(.word, word: wordID)
            event.raw = request.raw
            event.selected = result.text
            event.separator = request.separator
            event.mode = TrainingDataRecorder.mode(of: result.text, raw: request.raw)
            event.source = result.basis?.source ?? (request.manualText == nil ? "model" : "manual")
            event.score = result.basis?.score
            event.englishScore = result.basis?.englishScore
            event.koreanScore = result.basis?.koreanScore
            event.learned = result.basis?.learned
            recorder.record(event)
        }
        #if !DIRECT_INPUT_QA
        let app = UsageStats.frontmostApp
        UsageStats.shared.recordWord(korean: UsageStats.isKorean(result.text), automatic: request.manualText == nil && request.fixed.isEmpty, app: app)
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
