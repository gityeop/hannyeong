import AppKit
import ApplicationServices
import HannyeongCore
@testable import HannyeongInputRuntime

private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw DirectFailure(detail: message) }
}

private final class FocusChecks: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var shouldBlock = false
    private var isValid = true
    private var onMain = false
    private var isText = true
    private var captures = 0
    private var routeError = false
    private var windowPresent = true
    private var remoteSheet = false
    var hostBundleID: String?
    /// Accessibility reports the field under the app at `pid + 1`, while its keys go to `pid`.
    var keysGoToPaneProcess = false
    var usesRemoteSheet: Bool {
        get { lock.lock(); defer { lock.unlock() }; return remoteSheet }
        set { lock.lock(); defer { lock.unlock() }; remoteSheet = newValue }
    }
    var hasWindow: Bool {
        get { lock.lock(); defer { lock.unlock() }; return windowPresent }
        set { lock.lock(); defer { lock.unlock() }; windowPresent = newValue }
    }
    var failsAX: Bool {
        get { lock.lock(); defer { lock.unlock() }; return routeError }
        set { lock.lock(); defer { lock.unlock() }; routeError = newValue }
    }
    var captureCount: Int { lock.lock(); defer { lock.unlock() }; return captures }
    private var element: pid_t = 0
    /// Moves the focus to another field of the same app.
    var fieldOffset: pid_t {
        get { lock.lock(); defer { lock.unlock() }; return element }
        set { lock.lock(); defer { lock.unlock() }; element = newValue }
    }
    var textEligible: Bool {
        get { lock.lock(); defer { lock.unlock() }; return isText }
        set { lock.lock(); defer { lock.unlock() }; isText = newValue }
    }
    var valid: Bool {
        get { lock.lock(); defer { lock.unlock() }; return isValid }
        set { lock.lock(); defer { lock.unlock() }; isValid = newValue }
    }
    var usedMainThread: Bool { lock.lock(); defer { lock.unlock() }; return onMain }
    func blockFirstCapture() { lock.lock(); defer { lock.unlock() }; shouldBlock = true }
    func releaseCapture() { gate.signal() }
    func capture(_ pid: pid_t) throws -> DirectFocus? {
        lock.lock()
        captures += 1
        onMain = onMain || Thread.isMainThread
        let block = shouldBlock; shouldBlock = false
        let text = isText
        let failed = routeError
        lock.unlock()
        if block, gate.wait(timeout: .now() + 2) == .timedOut {
            throw DirectFailure(detail: "QA blocked AX capture was not released")
        }
        guard text else { return nil }
        if failed { throw DirectFocus.RouteError(detail: "QA AX communication failure") }
        let element = AXUIElementCreateApplication(pid + fieldOffset)
        var focus = DirectFocus(pid: usesRemoteSheet || keysGoToPaneProcess ? pid + 1 : pid, field: element,
                                window: hasWindow ? element : nil, commands: .keyBindings)
        focus.hostBundleID = hostBundleID
        if keysGoToPaneProcess, SettingsPane.editsInPlace { focus.settingsPaneTargets = [Int64(pid)] }
        if usesRemoteSheet {
            focus.sheet = AXUIElementCreateApplication(pid + 2)
            focus.keyboardTargets = [Int64(pid)]
        }
        return focus
    }
    func caretBounds() -> CGRect {
        lock.lock(); onMain = onMain || Thread.isMainThread; lock.unlock()
        return CGRect(x: 321, y: 456, width: 1, height: 20)
    }
    func validate() throws -> Bool {
        lock.lock(); onMain = onMain || Thread.isMainThread; let valid = isValid; lock.unlock()
        return valid
    }
}

@MainActor
private final class CachedEditorClient: NativeInputClient {
    var cachedSelection: NSRange?
    override func selectedRange() -> NSRange { cachedSelection ?? view.selectedRange() }
}

@MainActor
private final class Harness {
    let nativeMode: Bool
    let runtime: DirectRuntime?
    private(set) var runtimeBoundaryCount = 0
    private let editor: CachedSelectionTextView?
    let editorClient = CachedEditorClient()
    private lazy var nativeOutput = editor.map { _ in
        NativeNotionOutput(client: editorClient, clientOwner: TypingEngine.clientOwner(for: focusChecks.hostBundleID))
    }
    init(nativeMode: Bool = false, runtime: DirectRuntime? = nil, editor: CachedSelectionTextView? = nil) {
        self.editor = editor
        editorClient.view = editor
        self.nativeMode = nativeMode
        self.runtime = runtime
    }
    let proxy = CGEventTapProxy(bitPattern: 1)!
    let pid = getpid() + 1234
    private var buffer = ""
    var text: String {
        get { editor?.string ?? buffer }
        set {
            if let editor {
                editor.string = newValue
                editor.setSelectedRange(NSRange(location: newValue.utf16.count, length: 0))
            } else {
                buffer = newValue
            }
        }
    }
    var submitted: [String] = []
    var commitForClick: (() -> Void)?
    var released: [CGEvent] = []
    var errors: [Error] = []
    var wakeCount = 0
    var routeRefreshes = 0
    var routeMonitor: InputRouteMonitor?
    var keyDurations: [TimeInterval] = []
    var inlineCompletionVisible = false
    var mutations: [String] = []
    private var backwardMoves = 0
    private var selectedSuffix = 0
    var hostEditable = true
    /// The query Slack's emoji picker has results for. Until the first results arrive, its arrow keys
    /// move through the emoji grid and never reach the search field.
    var emojiPickerQuery: String?
    var deliveredPhysical: [String] = []
    var outputEventCount = 0
    /// What the focus read at a first letter in the Codex app finds, when it is not the field of `focusChecks`.
    var readComposer: (() throws -> DirectFocus?)?
    var composerReads = 0
    /// The host never handles this one of the events that Hannyeong posts.
    var lostOutput: Int?
    /// System Settings pane fields take inserted text but not the Shift-Left that selects a word.
    var ignoresSelectionKeys = false
    /// A web terminal passes Shift-Left to its shell as an escape sequence, and zsh types its last letter.
    var shellTypesSelectionKeys = false
    /// How a pane field can fail to take a replacement.
    var ignoresSynthesizedBackspace = false
    var ignoresAccessibilitySelection = false
    var insertionKeepsSelectedText = false
    /// Output reaches the field only while the input method waits for it, or never.
    enum OutputDelay { case none, untilRead, forever }
    var outputDelay = OutputDelay.none
    private var delayedOutput: [CGEvent] = []
    func settleOutput() {
        let events = delayedOutput
        delayedOutput = []
        for event in events { host(event) }
    }
    func deliver(_ event: CGEvent) {
        if let lostOutput, outputEventCount == lostOutput { return }
        if outputDelay == .none { host(event) } else { delayedOutput.append(event) }
    }
    private func utf16Range(_ range: NSRange) -> Range<String.Index>? {
        let units = text.utf16
        guard range.location >= 0, range.length >= 0, range.location + range.length <= units.count else { return nil }
        let start = units.index(units.startIndex, offsetBy: range.location)
        return start..<units.index(start, offsetBy: range.length)
    }
    /// The field as accessibility shows it: the caret is at the end, before any selected suffix.
    func selectPaneText(_ deleted: String, expectedCaret: Int?) -> Int? {
        let field = SettingsPane.Field(selection: { [self] in
            let selected = String(text.suffix(selectedSuffix)).utf16.count
            return NSRange(location: text.utf16.count - selected, length: selected)
        }, string: { [self] range in
            utf16Range(range).map { String(text[$0]) }
        }, select: { [self] range in
            guard let span = utf16Range(range), span.upperBound == text.endIndex else { return false }
            if !ignoresAccessibilitySelection { selectedSuffix = text[span].count }
            return true
        })
        let caret = SettingsPane.select(deleted, expectedCaret: expectedCaret, in: field, wait: { [self] _ in
            if outputDelay == .untilRead { settleOutput() }
        })
        return caret
    }
    /// What the field shows to the check of a word that was passed before the field was known.
    enum PassedWordField { case shown, selected, unreadable }
    var passedWordField = PassedWordField.shown
    /// The field shows a typed letter only after it has been read this many times.
    var passedWordReadsUntilShown = 0
    var passedWordChecks = 0
    /// The field shows a typed letter only after this many whole checks have given up.
    var passedWordChecksUntilShown = 0
    private nonisolated func onMain<T>(_ read: @MainActor () -> T) -> T {
        DispatchQueue.main.sync { MainActor.assumeIsolated(read) }
    }
    nonisolated func checkPassedWord(_ letters: String) -> PassedWord.Check {
        onMain { passedWordChecks += 1 }
        return PassedWord.check(letters, in: .init(selection: { [self] in
            onMain {
                if passedWordField == .unreadable { return nil }
                if passedWordChecks <= passedWordChecksUntilShown { return NSRange(location: 0, length: 0) }
                if passedWordReadsUntilShown > 0 { passedWordReadsUntilShown -= 1; return NSRange(location: 0, length: 0) }
                return passedWordField == .selected ? NSRange(location: text.utf16.count, length: 3)
                    : NSRange(location: text.utf16.count, length: 0)
            }
        }, string: { [self] range in onMain { utf16Range(range).map { String(text[$0]) } } }, select: { _ in false }))
    }
    /// Waits until every started check has been answered.
    func settlePassedWord() async throws {
        for _ in 0..<400 {
            if !input.checksPassedWordForQA { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw DirectFailure(detail: "The check of the passed word did not finish")
    }
    var inEventTap = false
    var nativeReplacements = 0
    var nativeHostDeletionResets = 0
    var failNativeReplacement = false
    var ignoredEmptyNativeCommits = 0
    var nativeSheetReplacements = 0
    var failsNativeSheetReplacement = false
    var feedback: [String] = []
    var feedbackShowCount = 0
    var feedbackBounds = CGRect.zero
    var corrections: [(DirectSession.FeedbackTarget, String)] = []
    let focusChecks = FocusChecks()
    var focusValid: Bool {
        get { focusChecks.valid }
        set { focusChecks.valid = newValue }
    }
    var requests: [(DirectSession.Snapshot, CheckedContinuation<DirectSession.Decision, Error>)] = []
    var remoteKeyboardPID: Int64?
    var virtualKeyboardSource: CGEventSource?
    var observerTargetPID: pid_t?
    lazy var input: DirectInputTap = try! DirectInputTap(decide: { [self] request in
        try await decision(request)
    }, changed: { _ in }, failure: { [self] in errors.append($0) }, captureFocus: { [self] _ in
        try focusChecks.capture(pid)
    }, validateFocus: { [self] _ in
        try focusChecks.validate()
    }, post: { [self] event, _ in outputEventCount += 1; deliver(event) }, wake: { [self] in wakeCount += 1 },
    showFeedback: { [self] candidates, bounds in feedback = candidates; feedbackBounds = bounds; feedbackShowCount += 1 },
    caretBounds: { [self] _ in focusChecks.caretBounds() },
    hideFeedback: { [self] in feedback = [] },
    feedbackCommand: { [self] code, text in
        if code == 36 { input.chooseFeedback(0); return true }
        if let number = Int(text), (1...9).contains(number) { input.chooseFeedback(number - 1); return true }
        return false
    }, correct: { [self] target, preferred in await MainActor.run { corrections.append((target, preferred)) } },
    sourceID: nativeMode ? "com.yeop.inputmethod.Hannyeong" : DirectInputSource.direct, managesInputSource: !nativeMode,
    replaceNativeSheet: nativeMode ? { [self] expected, replacement in
        if failsNativeSheetReplacement { throw DirectFailure(detail: "QA native save-field replacement failed") }
        try require(text.hasSuffix(expected), "The native save-field replacement lost its owned suffix")
        text.removeLast(expected.count)
        text += replacement
        nativeSheetReplacements += 1
        mutations.append(text)
    } : nil,
    selectPaneText: { [self] _, deleted, expectedCaret in selectPaneText(deleted, expectedCaret: expectedCaret) },
    checkPassedWord: { [self] _, letters in checkPassedWord(letters) },
    replaceNativeText: nativeMode ? { [self] count, replacement in
        try require(!inEventTap, "Notion IPC ran while the event tap held the host queue")
        if let nativeOutput {
            try nativeOutput.replace(deletingUTF16: count, with: replacement)
            nativeReplacements += 1
            return
        }
        if failNativeReplacement { throw DirectFailure(detail: "QA Notion replacement failed") }
        // Observed in KakaoTalk 2026-11-12: insertText("") with a replacement range changes nothing.
        if replacement.isEmpty { ignoredEmptyNativeCommits += 1; return }
        let previous = text as NSString
        try require(previous.length >= count, "Notion replacement exceeded the UTF16 suffix")
        text = previous.substring(to: previous.length - count) + replacement
        nativeReplacements += 1
    } : nil, resetNativeText: { [self] reason in
        nativeOutput?.reset(reason)
        if reason == .hostBackspace { nativeHostDeletionResets += 1 }
    }, advanceNativeText: { [self] in nativeOutput?.advance(utf16: $0) },
    commitForClick: { [self] _ in commitForClick }, releaseHeld: { [self] in released.append($0) },
    initialOpenAIRoute: { [self] pid in
        composerReads += 1
        if let readComposer { return try readComposer() }
        var route = try focusChecks.capture(pid)
        route?.usesOpenAIKeyboardRoute = true
        return route
    }, refreshRoute: { [self] reason in
        routeRefreshes += 1
        routeMonitor?.refresh(reason)
    })

    func focusOpenAI(confirmed: Bool = true) throws {
        focusChecks.hostBundleID = TypingEngine.openAIKeyboardBundleID
        try require(TypingEngine.clientOwner(for: focusChecks.hostBundleID) == nil,
                    "The OpenAI editor registered two keyboard owners")
        input.enableForQA()
        input.openAIKeyboardPID = pid
        input.updateRoute(nil, known: false)
        guard confirmed else { return }
        guard var route = try focusChecks.capture(pid) else { throw DirectFailure(detail: "Missing editor in QA") }
        route.usesOpenAIKeyboardRoute = true
        input.updateRoute(route, known: true)
    }

    func decision(_ request: DirectSession.Snapshot) async throws -> DirectSession.Decision {
        if let runtime {
            let decision = try await runtime.decide(request)
            if case .boundary = decision { runtimeBoundaryCount += 1 }
            return decision
        }
        return try await withCheckedThrowingContinuation { requests.append((request, $0)) }
    }

    func settle() async throws {
        for _ in 0..<100 {
            if wakeCount > 0 || !requests.isEmpty || !input.enabled { return }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func host(_ event: CGEvent, physicalText: String? = nil) {
        guard event.type == .keyDown else { return }
        guard hostEditable else { return }
        let original = text
        defer { if text != original { mutations.append(text) } }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if emojiPickerQuery == "", (123...126).contains(code) { return }
        if let editor {
            if code == 0 && event.flags.contains(.maskCommand) {
                editor.selectAll(nil)
            } else if code == 123 && event.flags.contains(.maskShift) {
                editor.moveLeftAndModifySelection(nil)
            } else if code == 51 {
                if event.flags.contains(.maskCommand) { editor.deleteToBeginningOfLine(nil) }
                else if event.flags.contains(.maskAlternate) { editor.deleteWordBackward(nil) }
                else { editor.deleteBackward(nil) }
            } else if !event.flags.contains(.maskCommand) {
                editor.insertText(physicalText ?? KeyboardOutput.text(event), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            return
        }
        if event.flags.contains(.maskCommand) { return }
        if code == 123, event.flags.contains(.maskShift) {
            if ignoresSelectionKeys { return }
            if shellTypesSelectionKeys { text += "D"; return }
            inlineCompletionVisible = false
            selectedSuffix = min(selectedSuffix + 1, text.count)
            return
        }
        let synthesized = event.getIntegerValueField(.eventSourceUserData) == KeyboardOutput.outputMarker
        if code == 51, synthesized, ignoresSynthesizedBackspace { return }
        if selectedSuffix > 0 {
            if !insertionKeepsSelectedText || code == 51 { text.removeLast(selectedSuffix) }
            selectedSuffix = 0
            if code == 51 { return }
        }
        if (code == 51 || (code == 4 && event.flags.contains(.maskControl))), inlineCompletionVisible, event.flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift]).isEmpty {
            inlineCompletionVisible = false
            return // Aside's first plain Backspace dismisses its suggestion without deleting text.
        }
        if code == 11, event.flags.contains(.maskControl) {
            inlineCompletionVisible = false
            backwardMoves = min(backwardMoves + 1, text.count)
        }
        else if code == 2, event.flags.contains(.maskControl) {
            if backwardMoves > 0 { text.remove(at: text.index(text.endIndex, offsetBy: -backwardMoves)); backwardMoves -= 1 }
        }
        else if code == 51 || (code == 4 && event.flags.contains(.maskControl)) { if !text.isEmpty { text.removeLast() } }
        else if code == 36 { submitted.append(text); text = "" }
        else if code == 49 { text += " " }
        else { text += physicalText ?? KeyboardOutput.text(event) }
    }
    func key(_ text: String, code: CGKeyCode? = nil, flags: CGEventFlags = [], targetPID: pid_t? = nil) {
        let letterKeys: [Character: CGKeyCode] = ["a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,"q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,"6":22,"5":23,"9":25,"7":26,"8":28,"0":29,"o":31,"u":32,"i":34,"p":35,"l":37,"j":38,"k":40,"n":45,"m":46,".":47," ":49]
        let physicalCode = code ?? letterKeys[text.lowercased().first!]!
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: virtualKeyboardSource, virtualKey: physicalCode, keyDown: down)!
            event.timestamp = DispatchTime.now().uptimeNanoseconds
            event.flags = flags
            event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(targetPID ?? pid))
            if virtualKeyboardSource == nil {
                event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
                event.keyboardSetUnicodeString(stringLength: 0, unicodeString: nil)
            }
            if let remoteKeyboardPID {
                event.setIntegerValueField(.eventSourceUnixProcessID, value: remoteKeyboardPID)
                let units = Array(text.utf16)
                units.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            }
            let began = CFAbsoluteTimeGetCurrent()
            let observed = event.copy()!
            if let observerTargetPID { observed.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(observerTargetPID)) }
            input.observeCommand(observed.type, observed)
            inEventTap = true
            let wasMarked = editor?.hasMarkedText() == true
            let reachedHost = input.receive(proxy, event.type, event) != nil
            var delivered = reachedHost
            inEventTap = false
            if delivered, down, nativeMode, targetPID == nil,
               focusChecks.hostBundleID == "notion.id" || TypingEngine.clientOwner(for: focusChecks.hostBundleID) != nil {
                delivered = !input.receiveNative(event)
            }
            keyDurations.append(CFAbsoluteTimeGetCurrent() - began)
            if delivered {
                if down { deliveredPhysical.append(text) }
                host(event, physicalText: text)
            } else if reachedHost, down, nativeMode, physicalCode == 51,
                      focusChecks.hostBundleID == "notion.id",
                      !wasMarked, editor?.hasMarkedText() != true {
                // Chromium dispatches the raw Backspace when no composition handled the key.
                host(event, physicalText: text)
            }
        }
    }
    func type(_ text: String) { for c in text { key(String(c)) } }
    func softwareText(_ text: String, code: CGKeyCode = 0) throws {
        let source = CGEventSource(stateID: .privateState)!
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
            event.flags = []
            event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
            let units = Array(text.utf16)
            units.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            input.observeCommand(event.type, event)
            let delivered = input.receive(proxy, event.type, event)?.takeUnretainedValue()
            try require(delivered === event, "Software Unicode down/up was consumed or replaced")
            try require(KeyboardOutput.text(event) == text, "Software Unicode payload was modified")
            host(event)
        }
    }
    func modifier(code: Int64 = 54, down: Bool, time: CGEventTimestamp, extra: CGEventFlags = [], targetPID: pid_t? = nil) {
        let event = CGEvent(source: nil)!
        event.type = .flagsChanged
        event.timestamp = time
        if let targetPID { event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(targetPID)) }
        event.setIntegerValueField(.keyboardEventKeycode, value: code)
        event.flags = (down ? CGEventFlags.maskCommand : []).union(extra)
        _ = input.receive(proxy, .flagsChanged, event)
    }
    func rightTap(time: CGEventTimestamp = 1_000_000_000) {
        modifier(down: true, time: time)
        modifier(down: false, time: time + 50_000_000)
        input.completeSingleTapForQA()
        flushWake()
    }
    func doubleRightTap() {
        modifier(down: true, time: 1_000_000_000)
        modifier(down: false, time: 1_050_000_000)
        modifier(down: true, time: 1_150_000_000)
        modifier(down: false, time: 1_200_000_000)
    }
    func waitForFeedback() async throws {
        for _ in 0..<100 {
            flushWake()
            if !feedback.isEmpty { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw DirectFailure(detail: "The correction candidates did not appear")
    }
    func waitForWake() async throws {
        for _ in 0..<100 {
            if wakeCount > 0 { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw DirectFailure(detail: "The correction selection did not wake the tap")
    }
    func waitForRequest() async throws {
        for _ in 0..<100 {
            if !requests.isEmpty { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw DirectFailure(detail: "The decision request did not start")
    }
    func resolve(_ value: String) async throws {
        try await waitForRequest()
        let (request, continuation) = requests.removeFirst()
        if request.separator != nil {
            if let manual = request.manualText {
                continuation.resume(returning: .boundary(.init(text: manual)))
                try await settle()
                return
            }
            if !request.fixed.isEmpty {
                continuation.resume(returning: .boundary(.init(text: value, basis: .init(source: "manual"))))
                try await settle()
                return
            }
            let reading = DirectReading(text: value, probabilities: [value: 1])
            continuation.resume(returning: .boundary(.init(text: value, confirmedLanguage: try reading.confirmedLanguage(raw: request.raw))))
        } else if request.fixed.isEmpty { continuation.resume(returning: .live(try .init(text: value, raw: request.raw))) }
        else {
            let readings = try ([nil] + (0...request.raw.count).map { $0 }).map {
                try DirectSession.Projection(raw: request.raw, fixed: request.fixed, koreanStart: $0)
            }
            guard let reading = readings.first(where: { $0.text == value }) else {
                continuation.resume(returning: .live(readings[0]))
                throw DirectFailure(detail: "\(value) does not keep the switched part of \(request.raw)")
            }
            continuation.resume(returning: .live(reading))
        }
        try await settle()
    }
    /// Answers every open request by its keys, keeping unlisted keys as typed, until none follows.
    func answer(_ readings: [String: String]) async throws {
        var idle = 0
        while idle < 4 {
            guard let request = requests.first?.0 else {
                idle += 1
                flushWake()
                try await Task.sleep(for: .milliseconds(1))
                continue
            }
            idle = 0
            try await resolve(readings[request.raw] ?? request.raw)
            flushWake()
        }
    }
    func flushWake() {
        while wakeCount > 0 {
            wakeCount -= 1
            let event = try! KeyboardOutput.wake()
            inEventTap = true
            _ = input.receive(proxy, event.type, event)
            inEventTap = false
        }
    }
}

@main
struct DirectInputQA {
    @MainActor static func main() async {
        do {
            if CommandLine.arguments.dropFirst().elementsEqual(["--codex-source-switch"]) {
                try await codexSourceSwitchChecks()
                return
            }
            if CommandLine.arguments.dropFirst().elementsEqual(["--brief-secure-input"]) {
                try await briefSecureInputChecks()
                return
            }
            // Tries about 4,500 interruptions, so it runs on its own, in parts side by side.
            // Optional: the word (0 or 1), a part and the number of parts, to run parts side by side.
            if CommandLine.arguments.dropFirst().first == "--codex-jamo-loss" {
                try await codexJamoLossChecks(CommandLine.arguments.dropFirst(2).compactMap { Int($0) })
                return
            }
            if CommandLine.arguments.dropFirst().elementsEqual(["--native-editing"]) {
                try await diagnosticRouteChecks()
                try await briefSecureInputChecks()
                try await webMenuChecks()
                try await slackEmojiSearchChecks()
                try await webTerminalChecks()
                try await settingsPaneChecks()
                try remoteScreenChecks()
                try await remoteClickChecks()
                try await freeformChecks()
                try await failedInspectionChecks()
                try await codexSourceSwitchChecks()
                try await busyFieldChecks()
                try await passedBackspaceChecks()
                try await firstWordChecks()
                try await switchedWordChecks()
                try await acronymDisplayChecks()
                try await typingRecordChecks()
                try typingRecordFileChecks()
                try await learnedWordChecks()
                try await learnedWordStoreChecks()
                try await nativeBackspaceChecks()
                try await clientCommandDeleteChecks()
                try await clientOwnedDeliveryChecks()
                return
            }
            if CommandLine.arguments.contains("--typing-record-cost") {
                try await typingRecordCost()
                return
            }
            if CommandLine.arguments.contains("--event-tap-recovery") {
                try processEventTapRecoveryChecks()
                return
            }
            if CommandLine.arguments.contains("--inspect-menu-focus") {
                let focus = try DirectFocus.probe()
                try require(focus.target?.isMenuInput == true, "The focused input is not a menu editor")
                print("PASS live menu input focus; pid=\(focus.pid ?? 0) window=\(focus.target?.window != nil)")
                return
            }
            try await run(); print("PASS direct input QA (isolated events only; no event tap, posting, or input-source switch)")
        }
        catch { fputs("Direct input QA failed: \(error)\n", stderr); exit(1) }
    }

    private struct RecordFixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hannyeong-typing-record-" + UUID().uuidString)
        let suite = "HannyeongTypingRecordQA." + UUID().uuidString
        let defaults: UserDefaults
        init(enabled: Bool = true) {
            defaults = UserDefaults(suiteName: suite)!
            if enabled { defaults.set(true, forKey: TrainingDataRecorder.enabledKey) }
        }
        func remove() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        func lines() throws -> [TrainingDataRecorder.Line] {
            guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
                .flatMap { try Data(contentsOf: $0).split(separator: 10).map { try JSONDecoder().decode(TrainingDataRecorder.Line.self, from: $0) } }
        }
    }

    /// Typed words, switches and the user's fixes are linked; passwords are not recorded.
    @MainActor static func typingRecordChecks() async throws {
        var secure = false, prompt = false
        func recording(_ fixture: RecordFixture, build: String = "1") -> (TrainingDataRecorder, Harness) {
            let recorder = TrainingDataRecorder(directory: fixture.directory, defaults: fixture.defaults, isSecure: { secure }, passwordPrompt: { _ in prompt })
            recorder.start(appBuild: build, modelID: "qa-model")
            let h = Harness()
            h.focusChecks.hostBundleID = "com.example.Editor"
            h.input.enableForQA()
            h.input.recorder = recorder
            return (recorder, h)
        }
        func word(_ h: Harness, _ keys: String, _ text: String) async throws {
            h.type(keys)
            try await h.answer([keys: text])
            h.key(" ")
            try await h.answer([keys: text])
        }
        let fixture = RecordFixture(); defer { fixture.remove() }
        let (recorder, h) = recording(fixture)
        try await word(h, "dkssud", "안녕")
        try await word(h, "so", "so")
        h.rightTap()
            try await h.answer([:])
        h.key("", code: 51); h.key("", code: 51)
        h.type("rk")
        try await h.answer(["rk": "가"])
        h.key("\r", code: 36)
        recorder.flush()
        var events = try fixture.lines().map(\.event)
        try require(events.map(\.kind) == [.word, .word, .languageToggle, .delete, .word] ||
                    events.map(\.kind) == [.word, .word, .languageToggle, .word, .delete, .word], "Typing record order: \(events.map(\.kind))")
        try require(events[0].raw == "dkssud" && events[0].selected == "안녕" && events[0].mode == .korean && events[0].autoSwitch == nil,
                    "The first word was not recorded as Korean")
        try require(events[1].selected == "so" && events[1].autoSwitch == true && events[1].previousMode == .korean,
                    "An automatic switch to English was not marked")
        try require(events[2].conversionID == events[1].conversionID && events[2].previous == "so" && events[2].selected == "내"
                    && events[2].correctsAutoSwitch == true && events[2].before == "안녕 ", "The user's fix is not linked to the automatic switch")
        try require(events.first { $0.kind == .delete }?.count == 2, "Backspaces were not counted")
        try require(events.last?.selected == "가" && events.last?.end == "return", "The word before Return was lost")
        try require(Set(events.map(\.appBundleID)).count == 1 && events.allSatisfy { !$0.timestamp.isEmpty }, "An event has no app or time")

        // A word switched part way is one word: its keys, what it became and the switch stay together.
        let switched = RecordFixture(); defer { switched.remove() }
        let (switchedRecorder, switchedHost) = recording(switched)
        switchedHost.type("cmd")
        try await switchedHost.answer(["cmd": "층"])
        switchedHost.rightTap()
        switchedHost.type("fmf")
        try await switchedHost.answer(["cmdf": "cmdㄹ", "cmdfm": "cmd르", "cmdfmf": "cmd를"])
        switchedHost.key(" ", code: 49)
        try await switchedHost.answer(["cmdfmf": "cmd를"])
        try await word(switchedHost, "dkssud", "안녕")
        switchedHost.key("\r", code: 36)
        switchedRecorder.flush()
        let parts = try switched.lines().map(\.event)
        try require(parts.map(\.kind) == [.languageToggle, .word, .word] && parts[0].conversionID == parts[1].conversionID
                    && parts[0].raw == "cmd" && parts[0].previous == "층" && parts[0].selected == "cmd"
                    && parts[1].raw == "cmdfmf" && parts[1].selected == "cmd를" && parts[1].mode == .mixed && parts[1].source == "manual"
                    && parts[1].separator == " " && parts[2].selected == "안녕" && parts[2].source != "manual",
                    "A word switched part way was recorded as \(parts.map { "\($0.kind) \($0.raw ?? "") \($0.selected ?? "") \($0.source ?? "")" })")

        // Secure input, a terminal password prompt, an unconfirmed field and the off switch.
        for (name, prepare) in [("secure input", { secure = true }), ("terminal prompt", { prompt = true })] as [(String, () -> Void)] {
            let fixture = RecordFixture(); defer { fixture.remove() }
            let (recorder, h) = recording(fixture)
            prepare()
            try await word(h, "gksrmf", "한글")
            h.rightTap()
            try await h.answer([:])
            h.key("", code: 51)
            h.key("\r", code: 36)
            recorder.flush()
            try require(try fixture.lines().allSatisfy { $0.event.raw == nil && $0.event.selected == nil }, "\(name) reached the typing record")
            secure = false; prompt = false
        }
        let moved = RecordFixture(); defer { moved.remove() }
        let (movedRecorder, movedHost) = recording(moved)
        movedHost.type("vmffkrm")
        movedHost.input.beginRouteCheck()
        movedHost.type("secret")
        movedHost.input.updateRoute(nil, known: true)
        movedHost.type("secret")
        movedRecorder.flush()
        try require(try moved.lines().isEmpty, "Letters typed into an unconfirmed or password field were recorded")
        let found = RecordFixture(); defer { found.remove() }
        let (foundRecorder, foundHost) = recording(found)
        try await word(foundHost, "gksrmf", "한글")
        foundRecorder.setSudoPrompt(true)
        try await word(foundHost, "dkssud", "안녕")
        foundRecorder.flush()
        try require(try found.lines().isEmpty, "Words typed at a sudo prompt stayed in the record")
        let off = RecordFixture(enabled: false); defer { off.remove() }
        let (offRecorder, offHost) = recording(off)
        try await word(offHost, "dkssud", "안녕")
        offRecorder.flush()
        try require(!offRecorder.isEnabled && !FileManager.default.fileExists(atPath: off.directory.path), "Recording is not off by default")

        // A release has no switch for the setting, and follows the one a diagnostic build left behind.
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/Hannyeong/Info.plist").standardizedFileURL
        var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as! [String: Any]
        try require(!TrainingDataRecorder.showsSetting(in: info) && !TrainingDataRecorder.showsSetting(in: nil), "A release shows the typing record setting")
        info[TrainingDataRecorder.diagnosticBuildKey] = true
        try require(TrainingDataRecorder.showsSetting(in: info), "A diagnostic build hides the typing record setting")
        let updated = RecordFixture(); defer { updated.remove() }
        for build in ["194.7", "195"] {
            let (recorder, h) = recording(updated, build: build)
            try await word(h, "dkssud", "안녕")
            recorder.flush()
        }
        try require(try updated.lines().map(\.appBuild) == ["194.7", "195"] && updated.defaults.bool(forKey: TrainingDataRecorder.enabledKey),
                    "Recording stopped after a diagnostic build was updated to a release")
        print("PASS typing record setting: hidden in a release, shown in a diagnostic build, kept on across the update")
        print("PASS typing record: words, automatic switches, linked fixes and Backspace; off by default; secure input, password prompts and unconfirmed fields left out")
    }

    /// Which switches count as a fix. The model is not involved: `learnSwitch` hands over the word as it stayed.
    @MainActor static func learnedWordChecks() async throws {
        var secure = false, prompt = false
        let fixture = RecordFixture(enabled: false); defer { fixture.remove() }
        func run(_ name: String, expects expected: [String], _ steps: (Harness) async throws -> Void) async throws {
            let h = Harness()
            h.focusChecks.hostBundleID = "com.example.Editor"
            h.input.enableForQA()
            h.input.recorder = TrainingDataRecorder(directory: fixture.directory, defaults: fixture.defaults,
                                                    isSecure: { secure }, passwordPrompt: { _ in prompt })
            var learned: [String] = []
            h.input.learnSwitch = { learned.append("\($0.before)|\($0.raw)|\($0.text)") }
            try await steps(h)
            for _ in 0..<20 where learned.count < max(1, expected.count) { try await Task.sleep(for: .milliseconds(5)) }
            try require(learned == expected, "\(name): learned \(learned) instead of \(expected)")
            secure = false; prompt = false
        }
        func word(_ h: Harness, _ keys: String, _ text: String) async throws {
            h.type(keys)
            try await h.answer([keys: text])
            h.key(" ")
            try await h.answer([keys: text])
        }
        try await run("a finished word, once the next one ends", expects: ["안녕 |gid|gid"]) { h in
            try await word(h, "dkssud", "안녕")
            try await word(h, "gid", "향")
            h.rightTap()
            try await word(h, "hello", "hello")
        }
        try await run("the other way, at Return", expects: ["|so|내"]) { h in
            try await word(h, "so", "so")
            h.rightTap()
            h.key("\r", code: 36)
        }
        try await run("a word being typed", expects: ["|gid|gid"]) { h in
            h.type("gid")
            try await h.answer(["gid": "향"])
            h.rightTap()
            h.key(" ")
            try await h.answer([:])
            h.key("\r", code: 36)
        }
        try await run("letters that followed the switch belong to the word", expects: ["|gids|gids"]) { h in
            h.type("gid")
            try await h.answer(["gid": "향"])
            h.rightTap()
            h.type("s")
            h.key(" ")
            try await h.answer([:])
            h.key("\r", code: 36)
        }
        let parts = ["cmd": "층", "cmdf": "cmdㄹ", "cmdfm": "cmd르", "cmdfmf": "cmd를", "dkssuda": "안녕a", "dkssudap": "안녕ap", "dkssudapp": "안녕app"]
            .merging(try ["gks", "gksr", "gksrm", "gksrmf"].map { ($0, try HangulComposer.compose($0)) }) { $1 }
        /// Types `first`, switches it, and types `rest` letter by letter, each letter decided.
        func followed(_ h: Harness, _ first: String, presses: Int = 1, _ rest: String) async throws {
            h.type(first)
            try await h.answer(["cmd": "층"])
            for press in 0..<presses { h.rightTap(time: CGEventTimestamp(press * 2 + 1) * 1_000_000_000) }
            for count in stride(from: 1, through: rest.count, by: 1) {
                let keys = first + rest.prefix(count)
                h.type(String(rest.prefix(count).suffix(1)))
                try await h.answer(presses == 2 ? [keys: try HangulComposer.compose(keys)] : parts)
            }
        }
        for end in ["Space", "Return"] {
            func finish(_ h: Harness, _ readings: [String: String]? = nil) async throws {
                if end == "Space" { h.key(" "); try await h.answer(readings ?? parts) }
                h.key("\r", code: 36)
            }
            try await run("a particle after the switch counts the switched part (\(end))", expects: ["|cmd|cmd"]) { h in
                try await followed(h, "cmd", "fmf")
                try await finish(h)
            }
            try await run("Korean that goes on with the switched syllable counts the word (\(end))", expects: ["|gksrmf|한글"]) { h in
                try await followed(h, "gk", "srmf")
                try await finish(h)
            }
            try await run("English after a switch to Korean counts the switched part (\(end))", expects: ["|dkssud|안녕"]) { h in
                try await followed(h, "dkssud", "app")
                try await finish(h)
            }
            try await run("pressed twice before a particle (\(end))", expects: []) { h in
                try await followed(h, "cmd", presses: 2, "fmf")
                try await finish(h, ["cmdfmf": "층를"])
            }
        }
        try await run("the letters that followed were switched too", expects: ["|cmdfmf|cmdfmf"]) { h in
            try await followed(h, "cmd", "fmf")
            h.rightTap(time: 9_000_000_000)
            h.key("\r", code: 36)
        }
        try await run("the letters that followed were deleted and the part switched back", expects: []) { h in
            try await followed(h, "cmd", "f")
            h.key("\u{08}", code: 51)
            h.rightTap(time: 9_000_000_000)
            h.key("\r", code: 36)
        }
        try await run("Return before the letters that followed were read", expects: []) { h in
            try await followed(h, "cmd", "")
            h.type("fmf")
            h.key("\r", code: 36)
            try await Task.sleep(for: .milliseconds(20))
        }
        // The field is read again, and by then the letters may have gone to another one.
        for (name, press) in [("letters typed while the field was read again", false), ("letters switched while the field was read again", true)] {
            try await run(name, expects: []) { h in
                try await followed(h, "cmd", "")
                h.input.beginRouteCheck()
                h.type("fmf")
                if press { h.rightTap(time: 9_000_000_000) }
                let other = AXUIElementCreateApplication(h.pid + 77)
                h.input.updateRoute(.init(pid: h.pid, field: other, window: other, commands: .keyBindings), known: true)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await run("the same field after it was read again", expects: ["|cmd|cmd"]) { h in
            try await followed(h, "cmd", "")
            h.input.beginRouteCheck()
            h.type("fmf")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await h.answer(parts)
            h.key("\r", code: 36)
        }
        try await run("pressed twice, back to the first text", expects: []) { h in
            try await word(h, "gid", "향")
            h.rightTap()
            h.rightTap(time: 3_000_000_000)
            try await word(h, "hello", "hello")
        }
        try await run("Escape", expects: []) { h in
            h.type("gid")
            try await h.answer(["gid": "향"])
            h.key("", code: 53)
        }
        for (keys, text) in [("so", "so"), ("gid", "향")] {
            try await run("Escape after switching \(text)", expects: []) { h in
                h.type(keys)
                try await h.answer([keys: text])
                h.rightTap()
                h.key("", code: 53)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await run("secure input only while the word was switched", expects: []) { h in
            try await word(h, "gid", "향")
            secure = true
            h.rightTap()
            secure = false
            h.key("\r", code: 36)
            try await Task.sleep(for: .milliseconds(20))
        }
        for (name, prepare) in [("secure input", { secure = true }), ("a terminal password prompt", { prompt = true })] as [(String, () -> Void)] {
            try await run(name, expects: []) { h in
                try await word(h, "gid", "향")
                prepare()
                h.rightTap()
                h.key("\r", code: 36)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await run("a field no decision confirmed", expects: []) { h in
            h.type("gid")
            h.rightTap()
            h.key("\r", code: 36)
        }
        try await run("Hannyeong stopped at a sudo prompt", expects: []) { h in
            try await word(h, "gid", "향")
            h.rightTap()
            h.input.recorder.setSudoPrompt(true)
            h.key("\r", code: 36)
        }
        print("PASS learned words: finished, live and extended words, and the switched part of a mixed one; not a double press, Escape, secure input, password prompts or unconfirmed fields")
    }

    /// The release's own Info.plist: words are learned in it, and the typing record stays hidden.
    @MainActor static func learnedWordStoreChecks() async throws {
        let fixture = RecordFixture(enabled: false); defer { fixture.remove() }
        let manager = FileManager.default, file = fixture.directory.appendingPathComponent("learned-words.json")
        func store(today: Int = 20_000) -> LearnedWordStore {
            .installed(modelID: "qa-model", directory: fixture.directory, defaults: fixture.defaults, today: { today })
        }
        func mode(_ url: URL) throws -> Int { try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as! Int }
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/Hannyeong/Info.plist").standardizedFileURL
        let release = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as! [String: Any]
        try require(!TrainingDataRecorder.showsSetting(in: release), "A release shows the typing record")

        // A new user: on without a setting, and no file until a word is switched.
        let words = store()
        try require(words.isEnabled && words.isReadable && words.entries.isEmpty && !manager.fileExists(atPath: fixture.directory.path),
                    "Learning is not on for a new user, or opening it wrote a file")
        for _ in 0..<2 { try words.record(raw: "gid", towardEnglish: true, gap: 5) }
        try require(try mode(file) == 0o600 && mode(fixture.directory) == 0o700 &&
                    manager.contentsOfDirectory(atPath: fixture.directory.path) == ["learned-words.json"],
                    "The learned words are readable by others, or a second file was left")
        try require(store().word("gid")?.count == 2, "The learned words did not survive a restart")

        // An updating user keeps the files that were there.
        let corrections = fixture.directory.appendingPathComponent("corrections.json")
        try Data("{}".utf8).write(to: corrections)
        try Data(#"{"entries":[{"raw":"gid","count":2,"gap":5,"modelID":"qa-model"}]}"#.utf8).write(to: file)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let updated = store()
        try require(try updated.word("gid")?.count == 2 && mode(file) == 0o600 && Data(contentsOf: corrections) == Data("{}".utf8),
                    "An earlier file was not taken over, or stayed readable by others")

        // Used words stay; the rest leave the file after half a year.
        try updated.record(raw: "so", towardEnglish: false, gap: -5)
        try store(today: 20_100).use("gid")
        let later = store(today: 20_000 + LearnedWords.keepDays + 1)
        try require(later.entries.map(\.raw) == ["gid"] && !String(decoding: Data(contentsOf: file), as: UTF8.self).contains("\"so\""),
                    "A word unused for half a year is still saved")

        fixture.defaults.set(false, forKey: LearnedWordStore.enabledKey)
        try require(!later.isEnabled && later.word("gid") == nil && later.entries.count == 1, "The off switch still applies a word, or forgot it")
        fixture.defaults.set(true, forKey: LearnedWordStore.enabledKey)
        try later.remove(later.entries)
        try require(store().entries.isEmpty, "A deleted word came back")

        // An unreadable file is left alone and nothing is learned until everything is deleted.
        let broken = Data("{".utf8)
        try broken.write(to: file)
        let unreadable = store()
        do { try unreadable.record(raw: "gid", towardEnglish: true, gap: 5); throw DirectFailure(detail: "A word was learned over an unreadable file") }
        catch LearnedWordStore.Failure.unreadable {}
        try require(try !unreadable.isEnabled && !unreadable.isReadable && Data(contentsOf: file) == broken, "An unreadable file was used or changed")
        try unreadable.removeAll()
        try require(unreadable.isEnabled && !manager.fileExists(atPath: file.path), "Deleting everything left the file, or did not start again")
        try unreadable.record(raw: "gid", towardEnglish: true, gap: 5)
        try unreadable.removeAll()
        try require(try unreadable.entries.isEmpty && manager.contentsOfDirectory(atPath: fixture.directory.path) == ["corrections.json"],
                    "Deleting everything left words, or touched another file")
        print("PASS learned words store: on in a release, owner-only file, earlier and unreadable files, off switch, half a year unused, deletion; the typing record stays hidden")
    }

    static func typingRecordFileChecks() throws {
        let fixture = RecordFixture(); defer { fixture.remove() }
        let manager = FileManager.default
        try manager.createDirectory(at: fixture.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func file(_ name: String) -> URL { fixture.directory.appendingPathComponent(name) }
        let old = Data("{\"schemaVersion\":1,\"appBuild\":\"103\",\"modelID\":\"m\",\"event\":{\"kind\":\"language_toggle\"}}\n".utf8)
        try old.write(to: file("events-2026-10-16.jsonl"))
        let line = Data("{\"appBuild\":\"1\",\"event\":{\"kind\":\"word\"},\"modelID\":\"m\",\"schemaVersion\":2}\n".utf8)
        for day in ["2026-11-01", "2026-11-02", "2026-11-03"] {
            // Random bytes keep the compressed size close to the original.
            let noise = Data((0..<3_000).map { _ in UInt8.random(in: 33...126) })
            try (line + noise).write(to: file("events-\(day).jsonl"))
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file("events-\(day).jsonl").path)
        }
        let recorder = TrainingDataRecorder(directory: fixture.directory, defaults: fixture.defaults, totalLimit: 6_500,
                                            isSecure: { false }, passwordPrompt: { _ in false })
        recorder.start(appBuild: "1", modelID: "qa-model")
        var event = TrainingEvent(.word); event.raw = "dkssud"; event.selected = "안녕"
        recorder.record(event)
        recorder.flush()
        let names = try manager.contentsOfDirectory(atPath: fixture.directory.path).sorted()
        try require(names.filter { $0.hasSuffix(".gz") } == ["events-2026-11-02.jsonl.gz", "events-2026-11-03.jsonl.gz"] && names.count == 4,
                    "Finished days were not compressed, or the oldest was not removed: \(names)")
        try require(try Data(contentsOf: file("events-2026-10-16.jsonl")) == old, "An earlier version's file changed")
        for name in names where name != "events-2026-10-16.jsonl" {
            let mode = try manager.attributesOfItem(atPath: file(name).path)[.posixPermissions] as! Int
            try require(mode == 0o600, "\(name) is readable by others")
        }

        var parent: Int32 = 0, child: Int32 = 0
        try require(openpty(&parent, &child, nil, nil, nil) == 0, "No pseudo-terminal for the password prompt check")
        defer { close(parent); close(child) }
        let path = String(cString: ttyname(child))
        var mode = termios()
        tcgetattr(child, &mode)
        let usual = mode
        try require(!TerminalPasswordPrompt.isPrompt(path), "An ordinary terminal looked like a password prompt")
        mode.c_lflag &= ~tcflag_t(ECHO)
        tcsetattr(child, TCSANOW, &mode)
        try require(TerminalPasswordPrompt.isPrompt(path) && TerminalPasswordPrompt.anyPrompt(), "A hidden line prompt was not recognized")
        mode = usual
        mode.c_lflag &= ~tcflag_t(ECHO | ICANON)
        tcsetattr(child, TCSANOW, &mode)
        try require(!TerminalPasswordPrompt.isPrompt(path), "A full-screen program looked like a password prompt")
        print("PASS typing record files: version 1 kept, finished days compressed, size limit, owner-only, terminal prompt detection")
    }

    /// The same words through the same input path with recording off and on. Prints numbers only.
    @MainActor static func typingRecordCost() async throws {
        func usage() -> (cpu: Double, written: UInt64, memory: UInt64) {
            var info = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
            }
            var time = timespec(); clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time)
            return (Double(time.tv_sec) * 1_000 + Double(time.tv_nsec) / 1_000_000, info.ri_diskio_byteswritten, info.ri_phys_footprint)
        }
        // The recorder alone, so the harness does not hide its cost.
        for (host, prompt) in [("editor", { _ in false }), ("terminal", { _ in TerminalPasswordPrompt.anyPrompt() })] as [(String, (pid_t) -> Bool)] {
            let fixture = RecordFixture(); defer { fixture.remove() }
            let recorder = TrainingDataRecorder(directory: fixture.directory, defaults: fixture.defaults, passwordPrompt: prompt)
            recorder.start(appBuild: "1", modelID: String(repeating: "a", count: 64))
            let count = 10_000, before = usage()
            for _ in 0..<count {
                let id = UUID()
                recorder.wordBegan(id, host: 1)
                var event = TrainingEvent(.word)
                event.conversionID = id.uuidString; event.sessionID = id.uuidString; event.appBundleID = "com.example.Editor"
                event.raw = "dkssud"; event.selected = "안녕"; event.separator = " "; event.mode = .korean; event.source = "model"
                event.score = 0.99; event.englishScore = 0.01; event.koreanScore = 0.99
                recorder.record(event)
            }
            recorder.flush()
            let after = usage()
            print(String(format: "recorder host=%@ words=%d cpuUsPerWord=%.0f diskWrittenKB=%llu footprintGrowthMB=%.1f", host, count,
                         (after.cpu - before.cpu) * 1_000 / Double(count), (after.written - before.written) / 1024,
                         (Double(after.memory) - Double(before.memory)) / 1_048_576))
        }
        let words = 1_500
        for round in 1...3 {
            for enabled in [false, true] {
                let fixture = RecordFixture(enabled: enabled); defer { fixture.remove() }
                let recorder = TrainingDataRecorder(directory: fixture.directory, defaults: fixture.defaults, flushDelay: 30)
                recorder.start(appBuild: "1", modelID: String(repeating: "a", count: 64))
                let h = Harness()
                h.input.enableForQA()
                h.input.recorder = recorder
                let before = usage()
                for index in 0..<words {
                    let (keys, text) = index % 5 == 4 ? ("chrome", "chrome") : ("dkssud", "안녕")
                    h.type(keys)
                    try await h.answer([keys: text])
                    h.key(" ")
                    try await h.answer([keys: text])
                }
                recorder.flush()
                let after = usage()
                let size = enabled ? try fixture.lines().count : 0
                let bytes = try enabled ? FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: [.fileSizeKey])
                    .reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) } : 0
                let keys = h.keyDurations.sorted()
                print(String(format: "round=%d recording=%@ words=%d cpuMs=%.0f diskWrittenKB=%llu footprintMB=%.1f keyP50us=%.0f keyP99us=%.0f events=%d fileKB=%d",
                             round, enabled ? "on" : "off", words, after.cpu - before.cpu, (after.written - before.written) / 1024,
                             Double(after.memory) / 1_048_576, keys[keys.count / 2] * 1e6, keys[keys.count * 99 / 100] * 1e6, size, bytes / 1024))
            }
        }
    }

    /// Letters typed with and without a text field reach the diagnostic log as states, never as text.
    /// Issue #92: brief secure input turns typing off and on again in the middle of a word. Each time the
    /// tap, the session and the field must take the next word as before.
    @MainActor static func briefSecureInputChecks() async throws {
        for (host, owner) in [("com.googlecode.iterm2", nil), (TypingEngine.ClientOwner.kakaoTalk.rawValue, .kakaoTalk)]
            as [(String, TypingEngine.ClientOwner?)] {
            let h = Harness(nativeMode: true)
            h.focusChecks.hostBundleID = host
            let field = AXUIElementCreateApplication(h.pid)
            var route = DirectFocus(pid: h.pid, field: field, window: field,
                                    commands: DirectFocus.commands(role: kAXTextAreaRole, writable: owner != nil, host: host))
            route.hostBundleID = host
            // The IMK controller binds its client again at the first key after typing is back.
            func bind() { if let owner { h.input.clientOwnedPID = h.pid; h.input.setNativeClientOwner(owner) } }
            h.input.enableForQA()
            // start() begins in Korean; the harness turns typing on without it.
            h.input.configure(live: true, fixedEnglish: false)
            h.input.updateRoute(route, known: true)
            var expected = ""
            for pulse in 1...6 {
                bind()
                h.type("dk")
                expected += "아"
                try require(h.text == expected, "\(host) did not compose before secure input \(pulse): \(h.text)")
                h.input.reset()
                if owner != nil { h.input.setNativeClientOwner(nil) }
                try h.input.pause()
                // The field is read again while the English layout is selected, or only after 한녕 is back.
                if pulse.isMultiple(of: 2) { h.input.beginRouteCheck() }
                h.type("dk")
                expected += "dk"
                try require(h.text == expected, "\(host) changed letters typed on the English layout: \(h.text)")
                h.input.enableForQA()
                h.input.beginRouteCheck()
                h.input.updateRoute(route, known: true)
                bind()
                h.type("dkssud")
                expected += "안녕"
                try require(h.text == expected && h.errors.isEmpty, "\(host) stayed in English after secure input \(pulse): \(h.text)")
                h.key(" ")
                expected += " "
            }
        }
        print("PASS brief secure input: iTerm2 and KakaoTalk compose the next letters each time typing is turned back on")
    }

    @MainActor static func diagnosticRouteChecks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hannyeong-diagnostic-\(getpid())")
        defer { try? FileManager.default.removeItem(at: directory) }
        DiagnosticLog.shared.open(directory: directory)
        let h = Harness()
        h.input.enableForQA()
        h.type("dkssud")
        h.input.updateRoute(nil, known: true)
        h.type("gksrmf")
        for shown in ["dkssud", "secret"] {
            let first = Harness()
            first.input.enableForQA()
            first.input.updateRoute(nil, known: false)
            first.type("dkssud")
            first.text = shown
            let field = AXUIElementCreateApplication(first.pid)
            first.input.updateRoute(.init(pid: first.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await first.settlePassedWord()
            first.input.reset()
        }
        DiagnosticLog.shared.recordWord(korean: false, source: "model")
        DiagnosticLog.shared.record("model", ["state": "load-failed",
            "error": .error(LocalDecisionError(detail: "dkssud 안녕", code: "model-worker-error"))])
        DiagnosticLog.shared.flush()
        let log = try String(contentsOf: directory.appendingPathComponent("diagnostic.log"), encoding: .utf8)
        try require(log.contains("keys state=composing") && log.contains("keys state=no-text-route") && log.contains("previousKeys=6"),
                    "The diagnostic log missed a key route: \(log)")
        try require(log.contains("word language=english source=model") && log.contains("error=\"model-worker-error\""),
                    "The diagnostic log missed a decision or a model error: \(log)")
        try require(log.contains("first-word state=composed") && log.contains("first-word state=left-as-typed reason=text-differs"),
                    "The diagnostic log missed how a first word ended: \(log)")
        try require(!log.contains("dkssud") && !log.contains("gksrmf") && log.allSatisfy(\.isASCII),
                    "Typed text reached the diagnostic log: \(log)")
        print("PASS diagnostic log: key routes, decisions and model errors without typed text")
    }

    /// The accessibility tree a browser reports, read by the route worker.
    private final class MenuTree: @unchecked Sendable {
        private let lock = NSLock()
        private var roles: [CFHashCode: String] = [:]
        private var parents: [CFHashCode: AXUIElement] = [:]
        private var removed: Set<CFHashCode> = []
        private var dom: Set<CFHashCode> = []
        func set(_ node: AXUIElement, role: String, parent: AXUIElement? = nil, dom isDOM: Bool = false) {
            lock.lock(); defer { lock.unlock() }
            if isDOM { dom.insert(CFHash(node)) }
            removed.remove(CFHash(node))
            roles[CFHash(node)] = role
            parents[CFHash(node)] = parent
        }
        func remove(_ node: AXUIElement) { lock.lock(); removed.insert(CFHash(node)); lock.unlock() }
        func read(_ node: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
            lock.lock(); defer { lock.unlock() }
            if removed.contains(CFHash(node)) { return (.invalidUIElement, nil) }
            if name == kAXRoleAttribute { return roles[CFHash(node)].map { (.success, $0 as CFString) } ?? (.cannotComplete, nil) }
            if name == "AXDOMClassList" { return dom.contains(CFHash(node)) ? (.success, [] as CFArray) : (.noValue, nil) }
            return parents[CFHash(node)].map { (.success, $0) } ?? (.noValue, nil)
        }
    }

    /// A web page's ARIA menu is announced as opened and, after the page navigates or drops the role,
    /// never as closed. The page's focused field keeps the keyboard, so it must keep composing.
    @MainActor static func webMenuChecks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hannyeong-menu-\(getpid())")
        defer { try? FileManager.default.removeItem(at: directory) }
        DiagnosticLog.shared.open(directory: directory)
        let nodes = (0..<9).map { AXUIElementCreateApplication(pid_t(21000 + $0)) }
        let (webMenu, group, page, window, nativeMenu, menuBar, application, closedMenu, contextMenu) =
            (nodes[0], nodes[1], nodes[2], nodes[3], nodes[4], nodes[5], nodes[6], nodes[7], nodes[8])
        let tree = MenuTree()
        tree.set(webMenu, role: kAXMenuRole, parent: group, dom: true)
        tree.set(group, role: kAXGroupRole, parent: page, dom: true)
        tree.set(page, role: "AXWebArea", parent: window, dom: true)
        tree.set(contextMenu, role: kAXMenuRole, parent: page)
        tree.set(window, role: kAXWindowRole)
        tree.set(nativeMenu, role: kAXMenuRole, parent: menuBar)
        tree.set(menuBar, role: kAXMenuBarRole, parent: application)
        tree.set(application, role: kAXApplicationRole)
        tree.set(closedMenu, role: kAXMenuRole, parent: application)
        try require(DirectFocus.menuKind(webMenu, read: tree.read) == .webContent
                    && DirectFocus.menuKind(page, read: tree.read) == .webContent
                    && DirectFocus.menuKind(nativeMenu, read: tree.read) == .ownsKeyboard
                    && DirectFocus.menuKind(contextMenu, read: tree.read) == .ownsKeyboard,
                    "A page menu, an application menu and a context menu over a page were not told apart")
        try require(DirectFocus.menuKind(webMenu, read: { _, _ in (.cannotComplete, nil) }) == .ownsKeyboard,
                    "A menu that could not be read stopped blocking the editor behind it")

        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            let pid = h.pid
            let field = AXUIElementCreateApplication(pid)
            var routes: [Bool] = []
            let monitor = InputRouteMonitor(sourceID: "QA", checking: { h.input.beginRouteCheck() }) { target, known, _ in
                if known { routes.append(target != nil) }
                h.input.updateRoute(target, known: known)
            }
            h.routeMonitor = monitor
            defer { monitor.stop(); h.routeMonitor = nil }
            monitor.startForQA(readMenu: tree.read) {
                .init(pid: pid, target: DirectFocus(pid: pid, field: field, window: field, commands: .keyBindings))
            }
            /// Waits for the route the focus check settles on after `change`.
            func route(after change: () -> Void) async throws -> Bool {
                change()
                var seen = -1, quiet = 0
                while quiet < 20 {
                    try await Task.sleep(for: .milliseconds(2))
                    quiet = routes.count == seen ? quiet + 1 : 0
                    seen = routes.count
                }
                return try routes.last ?? { throw DirectFailure(detail: "The focus check never finished") }()
            }
            func typesHangul() -> Bool {
                h.text = ""
                h.type("so")
                defer { h.input.reset(); h.text = "" }
                return h.text == "내"
            }
            /// The focused field composes exactly when no menu holds the keyboard.
            func expect(composing: Bool, _ message: String, after change: () -> Void = {}) async throws {
                let open = try await route(after: change)
                let hangul = typesHangul()
                try require(open == composing && hangul == composing, "\(message) (route=\(open) hangul=\(hangul))")
            }
            try await expect(composing: true, "The focused field did not compose before any menu")

            // The page shows a menu and navigates away: opened, never closed.
            try await expect(composing: true, "Keys passed through as English after a web page's menu opened and never closed") {
                monitor.receiveForQA(kAXMenuOpenedNotification, element: webMenu)
            }

            // An application menu still blocks the editor behind it, also while a page's menu closes.
            try await expect(composing: false, "An open application menu allowed text conversion") {
                monitor.receiveForQA(kAXMenuOpenedNotification, element: nativeMenu)
            }
            monitor.receiveForQA(kAXMenuOpenedNotification, element: webMenu)
            try await expect(composing: false, "A web page's menu-closed notification closed an application menu") {
                monitor.receiveForQA(kAXMenuClosedNotification, element: page)
            }
            try await expect(composing: true, "Closing the application menu did not resume Hangul typing") {
                monitor.receiveForQA(kAXMenuClosedNotification, element: nativeMenu)
            }

            // A context menu opened over the page is not the page's own menu.
            try await expect(composing: false, "A context menu over a web page allowed text conversion") {
                monitor.receiveForQA(kAXMenuOpenedNotification, element: contextMenu)
            }
            try await expect(composing: true, "Closing the context menu did not resume Hangul typing") {
                monitor.receiveForQA(kAXMenuClosedNotification, element: contextMenu)
            }

            // A close that names another element still ends the newest application menu.
            try await expect(composing: false, "An open application menu allowed text conversion") {
                monitor.receiveForQA(kAXMenuOpenedNotification, element: nativeMenu)
            }
            try await expect(composing: true, "A menu-closed notification for another element left the menu state open") {
                monitor.receiveForQA(kAXMenuClosedNotification, element: closedMenu)
            }

            // A popup menu that was destroyed without a close no longer blocks at the next focus check.
            try await expect(composing: false, "An open popup menu allowed text conversion") {
                monitor.receiveForQA(kAXMenuOpenedNotification, element: closedMenu)
            }
            tree.remove(closedMenu)
            try await expect(composing: true, "A destroyed menu kept blocking Hangul typing") { monitor.refresh() }
            tree.set(closedMenu, role: kAXMenuRole, parent: application)
            try require(h.errors.isEmpty && h.input.enabled, "Menu handling stopped the engine")
        }
        DiagnosticLog.shared.flush()
        let log = try String(contentsOf: directory.appendingPathComponent("diagnostic.log"), encoding: .utf8)
        try require(log.contains("menu state=opened open=1") && log.contains("menu state=ignored reason=web-content open=0")
                    && log.contains("menu state=closed matched=false webContent=true open=1")
                    && log.contains("menu state=ignored reason=gone open=0") && log.allSatisfy(\.isASCII),
                    "The diagnostic log missed a menu state: \(log)")
        print("PASS web page menus: a page menu that never closes keeps Hangul typing; application menus still block; menu states are logged")
    }

    @MainActor static func registeredEntityChecks(_ runtime: DirectRuntime, settings: RegisteredEntitySettings) async throws {
        let cases = [
            ("gptdms ", "gpt은 "), ("gptgkrh ", "gpt하고 "), ("gptrk ", "gpt가 "),
            ("tlcdhk ", "tlc와 "), ("chatgptrhk ", "chatgpt과 "), ("gptrlsmd ", "gpt기능 "),
            ("gptdpeh ", "gpt에도 "), ("tlcdlrh ", "tlc이고 "), ("tla+dptjsms ", "tla+에서는 "),
            ("gpt ", "gpt "), ("tlc ", "tlc "), ("chatgpt ", "chatgpt "),
            ("tla+", "tla+"), ("tla+fh ", "tla+로 "), ("tla+dptjeh ", "tla+에서도 "),
            ("1+2 ", "1+2 "), ("chrome.", "chrome."), ("gptrk.", "gpt가."),
        ]
        for (keys, expected) in cases {
            let h = Harness(runtime: runtime)
            h.input.enableForQA()
            for char in keys {
                if char == "+" {
                    if keys == "tla+fh " {
                        try await h.waitForWake()
                        h.flushWake()
                        try require(h.text == "심", "The ordinary live reading of tla was not applied before +")
                    }
                    h.key("+", code: 24, flags: .maskShift)
                } else {
                    h.key(String(char))
                }
            }
            let expectedBoundaries = keys == "1+2 " ? 0 : (keys.contains("+") && keys.last == " " ? 2 : 1)
            for _ in 0..<500 {
                h.flushWake()
                if (h.text == expected && h.runtimeBoundaryCount == expectedBoundaries) || !h.errors.isEmpty { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try require(h.text == expected && h.runtimeBoundaryCount == expectedBoundaries && h.errors.isEmpty,
                        "Direct registered entity \(keys.debugDescription) -> \(h.text.debugDescription), expected \(expected.debugDescription), errors: \(h.errors)")
            if keys.contains("+") {
                try require(h.deliveredPhysical.filter { $0 == "+" }.count == 1,
                            "Physical Shift+= did not reach the host exactly once")
            }
            h.input.reset()
        }
        let noSpace = Harness(runtime: runtime)
        noSpace.input.enableForQA()
        noSpace.type("gptrk")
        try await noSpace.waitForWake()
        noSpace.flushWake()
        noSpace.key("\r", code: 36)
        try require(noSpace.submitted == ["gpt가"] && noSpace.errors.isEmpty,
                    "Direct Return did not submit the decided entity without a separator")

        let preferred = try HangulComposer.compose("gptrk")
        var memory = CorrectionMemory()
        try memory.record(raw: "gptrk", before: "", rejected: "gpt가", preferred: preferred, scope: .always)
        let correctionURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: correctionURL) }
        try JSONEncoder().encode(memory).write(to: correctionURL)
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let correctedRuntime = DirectRuntime(client: runtime.client,
            frequencies: try WordFrequencies.load(resources.appendingPathComponent("rule-lexicon.json")),
            correctionsURL: correctionURL, memory: memory, entities: settings)
        let corrected = try await correctedRuntime.decide(.init(revision: 1, raw: "gptrk", before: "", separator: " "))
        guard case .boundary(let result) = corrected else {
            throw DirectFailure(detail: "The saved entity correction did not resolve its boundary")
        }
        try require(result.text == preferred,
                    "Direct registered rule overrode an explicit correction")
        print("PASS Direct registered spellings, physical Shift+=, Return and saved correction priority")
    }

    @MainActor static func chatJamoChecks(_ runtime: DirectRuntime) async throws {
        let samples = [
            ("rc", "ㄱㅊ", "배달 늦어도 나는 ", "We tagged the build as "),
            ("de", "ㅇㄷ", "나 역에 내렸어. 너 지금 ", "I flew to Rio "),
            ("re", "ㄱㄷ", "지금 주차 중이야. 1분만 ", "The melody goes do, "),
            ("cc", "ㅊㅊ", "대회에서 일등 했다며? ", "I took an extra 5 "),
            ("cz", "ㅊㅋ", "생일 ", "I set the country to "),
            ("rt", "ㄳ", "충전기 빌려줘서 ", "I shortened reaction time to "),
        ]
        for (raw, jamo, korean, english) in samples {
            for (before, expected) in [("", jamo), (korean, jamo), (english, raw)] {
                var session = DirectSession()
                session.recordSeparator(before)
                var host = before
                for letter in raw {
                    apply(try session.append(String(letter)), to: &host)
                }
                host += " "
                session.beginBoundary(" ")
                let snapshot = session.snapshot
                guard case .boundary(let reading) = try await runtime.decide(snapshot),
                      let edit = try session.finish(reading, for: snapshot) else {
                    throw DirectFailure(detail: "The chat jamo decision did not commit: \(raw)")
                }
                apply(edit, to: &host)
                try require(host == before + expected + " ",
                            "Chat jamo \(raw) after \(before.debugDescription): got \(host.debugDescription)")
            }
        }
        print("PASS 18 standalone, Korean and English chat-jamo input commits")
    }

    @MainActor static func notionStandaloneCompoundBackspace(_ runtime: DirectRuntime) async throws {
        for (keys, compound) in [("rt", "ㄳ"), ("qt", "ㅄ")] {
            let h = Harness(nativeMode: true, runtime: runtime)
            h.focusChecks.hostBundleID = "notion.id"
            h.input.enableForQA()
            h.input.updateRoute(try h.focusChecks.capture(h.pid), known: true)
            h.input.configure(live: true, fixedEnglish: false)
            h.text = "앞 "
            h.type(keys)
            try await h.waitForWake()
            h.flushWake()
            try await Task.sleep(for: .milliseconds(5))
            try require(h.text == "앞 " + compound, "Notion did not display \(compound): \(h.text.debugDescription)")
            let replacements = h.nativeReplacements
            let keysDelivered = h.deliveredPhysical.count
            let emitted = h.outputEventCount
            h.key("", code: 51)
            for _ in 0..<50 {
                h.flushWake()
                try await Task.sleep(for: .milliseconds(2))
            }
            try require(h.text == "앞 " && h.nativeReplacements == replacements &&
                        h.deliveredPhysical.count == keysDelivered + 1 && h.outputEventCount == emitted && h.errors.isEmpty,
                        "One Notion Backspace over \(compound) left \(h.text.debugDescription) with \(h.nativeReplacements - replacements) IMK replacements")
        }
        print("PASS Notion standalone compound jamo: one host Backspace deletes ㄳ/ㅄ without a new composition")
    }

    @MainActor static func userEntityChecks(_ runtime: DirectRuntime, settings: RegisteredEntitySettings,
                                             directory: URL, frequencies: WordFrequencies) async throws {
        let store = CorrectionStore(url: directory.appendingPathComponent("entity-corrections.json"))
        let integrated = DirectRuntime(client: runtime.client, frequencies: frequencies,
            correctionsURL: store.url, memory: CorrectionMemory(), entities: settings)

        func expect(_ raw: String, _ expected: String) async throws {
            let h = Harness(runtime: integrated)
            h.input.enableForQA()
            h.type(raw + " ")
            for _ in 0..<500 {
                h.flushWake()
                if (h.runtimeBoundaryCount == 1 && h.text == expected + " ") || !h.errors.isEmpty { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try require(h.runtimeBoundaryCount == 1 && h.text == expected + " " && h.errors.isEmpty,
                        "Direct user entity \(raw): got \(h.text.debugDescription), expected \(expected.debugDescription), errors: \(h.errors)")
            h.input.reset()
        }

        func expectModel(_ raw: String) async throws {
            let candidates = try CandidateBuilder.candidates(for: raw, includeSplits: true)
            let model = try await runtime.client.decide(raw: raw, before: "", candidates: candidates)
            try await expect(raw, model.predicted)
        }

        try await expectModel("codexrk")
        try settings.save("codex")
        try await expect("codexrk", "codex가")
        try await expect("codexdptj", "codex에서")
        try settings.save("codexrk")
        try await expect("codexrk", "codexrk")
        try await expect("codexrkrk", "codexrk가")
        try settings.remove("codexrk")
        let exact = try HangulComposer.compose("codex")
        let attached = try HangulComposer.compose("codexrk")
        try store.record(raw: "codex", before: "", rejected: "codex", preferred: exact, scope: .always)
        try store.record(raw: "codexrk", before: "", rejected: "codex가", preferred: attached, scope: .always)
        try await expect("codex", exact)
        try await expect("codexrk", attached)
        let corrections = try store.load().entries

        try settings.save("zpv", replacing: "codex")
        try await expectModel("codexdptj")
        try await expect("zpvrk", "zpv가")
        try settings.remove("zpv")
        try await expectModel("zpvrk")
        try await expect("codexrk", attached)
        try require(try store.load().entries == corrections, "Entity edits changed saved corrections")
        print("PASS Direct user entity add, rename, removal, and exact corrections")
    }

    /// A Backspace while the field is read again reaches the host, which deletes a whole syllable. The word
    /// goes on only in the same field, showing exactly the recorded text. Otherwise nothing is edited.
    @MainActor static func passedBackspaceChecks() async throws {
        @MainActor final class Field {
            let h: Harness
            let route: DirectFocus
            let english: Bool
            init(_ text: String = "", english: Bool = false, host: String? = nil, commands: KeyboardOutput.Commands = .keyBindings,
                 editor: CachedSelectionTextView? = nil) throws {
                h = Harness(nativeMode: true, editor: editor)
                self.english = english
                h.focusChecks.hostBundleID = host
                h.input.enableForQA()
                h.input.configure(live: true, fixedEnglish: false)
                let found = try h.focusChecks.capture(h.pid)!
                route = DirectFocus(pid: found.pid, field: found.field, window: found.window, commands: commands, hostBundleID: host)
                h.input.updateRoute(route, known: true)
                h.text = text
            }
            /// `<` is Backspace, an uppercase letter is typed with Shift.
            func type(_ keys: String) {
                for key in keys { if key == "<" { h.key("", code: 51) } else { h.key(String(key), flags: key.isUppercase ? .maskShift : []) } }
            }
            func answer() async throws {
                var idle = 0
                while idle < 6 {
                    if h.input.checksPassedDeletionForQA { try await Task.sleep(for: .milliseconds(2)); continue }
                    guard let request = h.requests.first?.0 else {
                        idle += 1
                        h.flushWake()
                        try await Task.sleep(for: .milliseconds(1))
                        continue
                    }
                    idle = 0
                    try await h.resolve(english ? request.raw : try HangulComposer.compose(request.raw))
                    h.flushWake()
                }
            }
            func start(_ keys: String) async throws { type(keys); try await answer(); h.input.beginRouteCheck() }
            func confirm(_ target: DirectFocus?) async throws { h.input.updateRoute(target, known: true); try await answer() }
            func close() {
                h.input.reset()
                for (_, pending) in h.requests { pending.resume(throwing: CancellationError()) }
                h.requests.removeAll()
            }
        }
        @MainActor func expect(_ field: Field, _ text: String, _ name: String) throws {
            try require(field.h.text == text && field.h.errors.isEmpty && field.h.input.enabled,
                        "\(name): \(field.h.text.debugDescription) instead of \(text.debugDescription) \(field.h.errors)")
            field.close()
        }

        // The word goes on: text before, keys before the check, keys during it, keys after it, result.
        let kept: [(name: String, before: String, typed: String, passed: String, after: String, english: Bool, result: String)] = [
            ("one Backspace", "", "vkdke", "<", "rgo", false, "파악해"),
            ("letters follow during the check", "", "vkdke", "<rgo", "", false, "파악해"),
            ("Backspace several times", "", "vkdke", "<<", "kr", false, "파악"),
            ("letters and Backspace take turns", "", "vkdke", "<e<r", "go", false, "파악해"),
            ("the first syllable of a word", "나는 ", "rke", "<", "r", false, "나는 각"),
            ("the only letter", "나는 ", "r", "<", "sk", false, "나는 나"),
            ("a space follows", "", "vkdke", "< ", "", false, "파아 "),
            ("the next word follows", "", "vkdke", "<r sk", "", false, "파악 나"),
            ("a word follows an earlier one", "", "rk vkdke", "<", "r", false, "가 파악"),
            ("an English word", "", "worfd", "<<ld", "", true, "world"),
            ("an English word, letters after", "", "helli", "<", "o", true, "hello")
        ]
        for test in kept {
            for late in [0, 3] {
                let field = try Field(test.before, english: test.english)
                field.h.passedWordReadsUntilShown = late
                try await field.start(test.typed)
                let edits = field.h.outputEventCount
                field.type(test.passed)
                try await field.answer()
                try require(field.h.outputEventCount == edits, "\(test.name): the field was edited while it was read again")
                try await field.confirm(field.route)
                field.type(test.after)
                try await field.answer()
                try expect(field, test.result, test.name)
            }
        }
        do { // The Backspace falls into the check of an earlier one, and the field is read again meanwhile.
            let field = try Field()
            try await field.start("vkdke")
            field.type("<")
            field.h.input.updateRoute(field.route, known: true)
            field.type("<k")
            field.h.input.beginRouteCheck()
            field.type("r")
            try await field.confirm(field.route)
            try expect(field, "파악", "a Backspace during the check of an earlier one")
        }

        // Nothing is edited: the text stays as the host left it.
        enum Outcome { case sameField, otherField, noField, neverRead }
        let left: [(name: String, before: String, typed: String, passed: String, outcome: Outcome, result: String)] = [
            ("no word is composed", "가나 ", "", "<", .sameField, "가나"),
            ("the word has ended", "", "rk ", "<", .sameField, "가"),
            ("another field took the focus", "", "vkdke", "<", .otherField, "파"),
            ("no text field has the focus", "", "vkdke", "<", .noField, "파"),
            ("the field cannot be read again", "", "vkdke", "<", .neverRead, "파"),
            ("letters go to another field", "", "vkdke", "<rgo", .otherField, "파rgo"),
            ("letters go to no text field", "", "vkdke", "<rgo", .noField, "파rgo"),
            // Held down: past the word's own text the host deletes on, and nothing comes back.
            ("Backspace is held past the word", "나는 ", "rksk", "<<<<", .sameField, "나"),
            ("Backspace is held past the word, other field", "나는 ", "rksk", "<<<<", .otherField, "나")
        ]
        for test in left {
            let field = try Field(test.before)
            try await field.start(test.typed)
            let edits = field.h.outputEventCount
            field.type(test.passed)
            switch test.outcome {
            case .sameField: try await field.confirm(field.route)
            case .otherField:
                field.h.focusChecks.fieldOffset = 77
                try await field.confirm(try field.h.focusChecks.capture(field.h.pid))
            case .noField: try await field.confirm(nil)
            case .neverRead: field.h.input.beginRouteCheck(); try await field.answer()
            }
            try require(field.h.outputEventCount == edits, "\(test.name): the host's text was edited")
            try expect(field, test.result, test.name)
        }
        // The field took the focus back, but it does not show the recorded text at its caret.
        for (name, passed, change, result): (String, String, @MainActor (Harness) -> Void, String) in [
            ("selected text", "<", { $0.passedWordField = .selected }, "파"),
            ("unreadable text", "<", { $0.passedWordField = .unreadable }, "파"),
            ("other text", "<", { $0.text = "바꾼 글" }, "바꾼 글"),
            ("a longer word", "<", { $0.text = "대파" }, "대파"),
            ("an empty field", "<", { $0.text = "" }, ""),
            // As before this check existed, the letters since are a word of their own.
            ("unreadable text, letters after", "<rk", { $0.passedWordField = .unreadable }, "파가"),
            ("unreadable text, a word and a letter after", "<rk s", { $0.passedWordField = .unreadable }, "파가 ㄴ")
        ] {
            let field = try Field()
            try await field.start("vkdke")
            let edits = field.h.outputEventCount
            field.type(passed)
            change(field.h)
            try await field.confirm(field.route)
            try require(passed.count > 1 || field.h.outputEventCount == edits, "\(name): the field was edited")
            try expect(field, result, name)
        }

        // Option- and Command-Backspace leave the word, during the check and while a Backspace waits for it.
        for (flags, first) in [(CGEventFlags.maskAlternate, ""), (.maskCommand, ""), (.maskAlternate, "<"), (.maskCommand, "<")] {
            let field = try Field("앞 ", editor: CachedSelectionTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 160)))
            try await field.start("vkdke")
            field.type(first)
            field.h.key("", code: 51, flags: flags)
            let shown = field.h.text, edits = field.h.outputEventCount
            try require(shown == (flags == .maskCommand ? "" : "앞 "), "The fixture did not delete a word or line: \(shown)")
            try await field.confirm(field.route)
            try require(field.h.outputEventCount == edits, "A deleted word came back")
            field.type("rk")
            try await field.answer()
            try expect(field, shown + "가", "a word or line deleted during the check")
        }

        // These keep what the host did: their text is not read, or the word was switched by hand.
        for (host, commands) in [("notion.id", KeyboardOutput.Commands.keyBindings), ("com.openai.codex", .backspaces),
                                 ("com.tinyspeck.slackmacgap", .backspaces), ("com.apple.Terminal", .controlCharacters)] {
            let field = try Field(host: host, commands: commands)
            try await field.start("vkdke")
            try require(field.h.text == "파앋", "\(host) did not compose: \(field.h.text)")
            field.type("<")
            try await field.confirm(field.route)
            try require(field.h.passedWordChecks == 0, "\(host) was read as an ordinary field")
            field.type("rk")
            try await field.answer()
            try expect(field, "파가", host)
        }

        // Through the monitor: the reads fail and then find the field, or never do.
        for failures in [1, 2, 99] {
            let field = try Field(), h = field.h, pid = h.pid, route = field.route
            let focus = FocusChecks()
            let monitor = InputRouteMonitor(sourceID: "QA", checking: { h.input.beginRouteCheck() }) { target, known, _ in
                h.input.updateRoute(target, known: known)
            }
            defer { monitor.stop(); h.routeMonitor = nil }
            field.type("vkdke")
            try await field.answer()
            monitor.startForQA {
                focus.failsAX = focus.captureCount < failures
                _ = try focus.capture(pid)
                return .init(pid: pid, target: route)
            }
            h.routeMonitor = monitor
            let edits = h.outputEventCount
            field.type("<")
            for _ in 0..<100 where h.text != "파아" { try await field.answer(); try await Task.sleep(for: .milliseconds(5)) }
            if failures == 99 { try require(h.outputEventCount == edits, "A field that was never read again was edited") }
            try expect(field, failures == 99 ? "파" : "파아", "\(failures) failed reads")
        }
        print("PASS a Backspace during a route check takes one letter from the same word, and edits no other text")
    }

    /// Issue 84: 파악해 was sent as 파ㄱ해 and 있는데 as 있는ㅔ. Looks for every interruption that leaves
    /// exactly that text, with the words typed straight through and with one wrong key taken back.
    @MainActor static func codexJamoLossChecks(_ part: [Int]) async throws {
        enum Interruption: String, CaseIterable {
            case none, recheck, routeUnknown, notTextField, reset, sourceOffOn, englishReading, lostOutput
        }
        let words = [(raw: "vkdkrgo", expected: "파악해", reported: "파ㄱ해"), (raw: "dlTsmsep", expected: "있는데", reported: "있는ㅔ")]
        @MainActor func answer(_ h: Harness, english: Bool = false) async throws {
            var idle = 0
            while idle < 3 {
                guard let request = h.requests.first?.0 else {
                    idle += 1
                    h.flushWake()
                    try await Task.sleep(for: .microseconds(500))
                    continue
                }
                idle = 0
                try await h.resolve(english ? request.raw : try HangulComposer.compose(request.raw))
                h.flushWake()
            }
        }
        @MainActor func press(_ key: Character, _ h: Harness) { if key == "<" { h.key("", code: 51) } else { h.key(String(key), flags: key.isUppercase ? .maskShift : []) } }
        @MainActor func close(_ h: Harness) {
            h.input.reset()
            for (_, pending) in h.requests { pending.resume(throwing: CancellationError()) }
            h.requests.removeAll()
        }
        @MainActor func run(_ keys: [Character], _ kind: Interruption, at start: Int, count: Int, answersEachKey: Bool) async throws -> String {
            let h = Harness(nativeMode: true)
            try h.focusOpenAI()
            var route = try h.focusChecks.capture(h.pid)!
            route.usesOpenAIKeyboardRoute = true
            if kind == .lostOutput { h.lostOutput = start + 1 }
            for (index, key) in keys.enumerated() {
                if index == start {
                    switch kind {
                    case .none, .englishReading, .lostOutput: break
                    case .recheck: h.input.beginRouteCheck()
                    case .routeUnknown: h.input.updateRoute(nil, known: false)
                    case .notTextField: h.input.updateRoute(nil, known: true)
                    case .reset: h.input.reset()
                    case .sourceOffOn:
                        try h.input.pause()
                        h.input.enableForQA()
                        h.input.updateRoute(route, known: true)
                    }
                }
                press(key, h)
                if index == start + count - 1, [.recheck, .routeUnknown, .notTextField].contains(kind) { h.input.updateRoute(route, known: true) }
                if answersEachKey {
                    try await answer(h, english: kind == .englishReading && (start..<(start + count)).contains(index))
                }
            }
            try await answer(h)
            let text = h.text
            close(h)
            return text
        }
        var found: [String] = [], runs = 0, all = 0
        for (index, word) in words.enumerated() where part.isEmpty || part[0] == index {
            let letters = Array(word.raw)
            var typed: [(keys: [Character], corrected: Bool)] = [(letters, false)]
            for position in 1..<letters.count {
                for wrong in ["e", "o"] as [Character] where wrong != letters[position] {
                    typed.append((Array(letters[..<position]) + [wrong, "<"] + Array(letters[position...]), true))
                }
            }
            var counts: [String: Int] = [:]
            for (keys, corrected) in typed {
                for kind in Interruption.allCases {
                    let starts = kind == .none ? 0...0 : kind == .lostOutput ? 0...(corrected ? 15 : 31) : 0...(keys.count - 1)
                    let spans = [.recheck, .routeUnknown, .notTextField, .englishReading].contains(kind) ? 3 : 1
                    for start in starts {
                        for count in 1...spans where start + count <= keys.count {
                            for each in [true, false] where !(each && corrected && count > 1) && (each || kind != .englishReading) {
                                all += 1
                                if part.count == 3, all % part[2] != part[1] { continue }
                                runs += 1
                                let text = try await run(keys, kind, at: start, count: count, answersEachKey: each)
                                if kind == .none { try require(text == word.expected, "Uninterrupted \(String(keys)) gave \(text)") }
                                guard text == word.reported else { continue }
                                let key = "\(word.expected) -> \(text): \(kind.rawValue), \(corrected ? "one wrong key taken back" : "typed straight through")"
                                if counts[key] == nil { found.append("\(key), e.g. keys=\(String(keys)) at key \(start + 1) for \(count), answers=\(each ? "each key" : "at the end")") }
                                counts[key, default: 0] += 1
                            }
                        }
                    }
                }
            }
            for (key, count) in counts.sorted(by: { $0.key < $1.key }) { print("COUNT \(count) \(key)") }
        }
        // The word is no longer recorded when the Backspace comes, so nothing tells what the host deleted.
        let limits: [Interruption] = [.routeUnknown, .notTextField, .reset, .sourceOffOn]
        let known = found.filter { line in limits.contains { line.contains(": \($0.rawValue), one wrong key taken back") } }
        for line in known { print("KNOWN LIMIT, not fixed: \(line)") }
        let lost = found.filter { !known.contains($0) }
        try require(lost.isEmpty, "Jamo were lost: \(lost.joined(separator: "; "))")
        print("PASS \(runs) interruptions of words typed in Codex lose jamo only in the known limits above (\(known.count))")

        if part.count == 3, part[1] != 0 { return }

        // The same through the route monitor: a focus notification arrives just before Backspace, and the
        // read of the focus takes 40 ms, about the median in one Mac's log.
        var failures: [String] = []
        for (keys, expected, _) in [("vkdke<rgo", "파악해", "파ㄱ해"), ("dlTsmseo<p", "있는데", "있는ㅔ")] {
            for notifies in [false, true] {
                let h = Harness(nativeMode: true)
                try h.focusOpenAI()
                let pid = h.pid
                var route = try h.focusChecks.capture(pid)!
                route.usesOpenAIKeyboardRoute = true
                let monitor = InputRouteMonitor(sourceID: "QA", checking: { h.input.beginRouteCheck() }) { target, known, _ in
                    h.input.updateRoute(target, known: known)
                }
                h.routeMonitor = monitor
                defer { monitor.stop(); h.routeMonitor = nil }
                let answerRoute = route
                monitor.startForQA { Thread.sleep(forTimeInterval: 0.04); return .init(pid: pid, target: answerRoute) }
                try await Task.sleep(for: .milliseconds(80))
                for key in keys {
                    if notifies, key == "<" { monitor.receiveForQA(kAXFocusedUIElementChangedNotification, element: route.field) }
                    press(key, h)
                    try await Task.sleep(for: .milliseconds(70))
                    try await answer(h)
                }
                // On a slow machine the check can still be running 70 ms after the last key. The word is
                // repaired when it ends; a jamo that is really lost stays lost.
                for _ in 0..<200 where h.text != expected {
                    try await Task.sleep(for: .milliseconds(10))
                    try await answer(h)
                }
                let text = h.text
                print("MONITOR \(keys) notification=\(notifies): \(text)")
                if text != expected { failures.append("\(keys) gave \(text) instead of \(expected)") }
                close(h)
            }
        }
        try require(failures.isEmpty, "A Backspace during a route check deleted a whole syllable: \(failures.joined(separator: "; "))")
        print("PASS a word typed in Codex keeps its jamo when Backspace falls into a route check")
    }

    /// Issue 84: type with Apple's Korean layout in the Codex composer, select Hannyeong in the same
    /// field, wait as long as the reporter's log shows (0.58 s) and go on typing. The answers of
    /// Codex's accessibility tree are simulated: which of them the reporter's Mac gave is not known.
    @MainActor static func codexSourceSwitchChecks() async throws {
        final class Composer: @unchecked Sendable {
            enum Answer { case field, group, failure }
            private let lock = NSLock()
            private var queue: [Answer] = [], readCount = 0
            var reads: Int { lock.lock(); defer { lock.unlock() }; return readCount }
            /// The next answers. After them the composer is found again.
            func next(_ answers: [Answer]) { lock.lock(); queue = answers; lock.unlock() }
            func read(_ pid: pid_t) throws -> DirectFocus.Probe {
                lock.lock()
                readCount += 1
                let answer = queue.isEmpty ? Answer.field : queue.removeFirst()
                lock.unlock()
                switch answer {
                case .failure: throw DirectFocus.RouteError(detail: "QA busy Codex")
                case .group: return .init(pid: pid, target: nil, blocked: .notTextField(role: kAXGroupRole))
                case .field:
                    let element = AXUIElementCreateApplication(pid)
                    var target = DirectFocus(pid: pid, field: element, window: element, commands: .keyBindings)
                    target.hostBundleID = TypingEngine.openAIKeyboardBundleID
                    target.usesOpenAIKeyboardRoute = true
                    return .init(pid: pid, target: target)
                }
            }
        }
        /// `notifies`: Codex announces a focus change after the first word.
        let cases: [(name: String, answers: [Composer.Answer], notifies: Bool)] = [
            ("the composer is found at the switch", [], false),
            ("one failed read at the switch", [.failure], false),
            ("reads fail until typing starts", Array(repeating: .failure, count: 4), false),
            ("one read at the switch finds a group, no notification", [.group], false),
            ("one read at the switch finds a group, a notification after the first word", [.group], true)
        ]
        var readings: [String: String] = [:]
        for word in ["dkssud", "rksk", "ekfk"] {
            for count in 1...word.count {
                let raw = String(word.prefix(count))
                readings[raw] = try HangulComposer.compose(raw)
            }
        }
        var failures: [String] = []
        for test in cases {
            let h = Harness(nativeMode: true)
            h.focusChecks.hostBundleID = TypingEngine.openAIKeyboardBundleID
            h.input.enableForQA()
            h.input.openAIKeyboardPID = h.pid
            let pid = h.pid, composer = Composer()
            h.readComposer = { try composer.read(pid).target }
            let monitor = InputRouteMonitor(sourceID: "QA", checking: { h.input.beginRouteCheck() }) { target, known, _ in
                h.input.updateRoute(target, known: known)
            }
            h.routeMonitor = monitor
            defer { monitor.stop(); h.routeMonitor = nil }
            monitor.startForQA { try composer.read(pid) }
            for _ in 0..<500 where composer.reads < 1 { try await Task.sleep(for: .milliseconds(2)) }
            try await Task.sleep(for: .milliseconds(10))

            // Apple's layout: Hannyeong is off and takes nothing.
            try h.input.pause()
            h.type("gksrmf")
            try require(h.deliveredPhysical.joined() == "gksrmf" && h.outputEventCount == 0, "Hannyeong took a key while it was off")
            h.text = "한글 "
            composer.next(test.answers)
            // As TypingEngine.start: typing goes on in Korean and the monitor reads the focus again.
            h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            monitor.resume()
            try await Task.sleep(for: .milliseconds(577))
            let readsBefore = composer.reads
            var firstKey = ""
            for (index, letter) in "dkssud rksk ekfk".enumerated() {
                h.key(String(letter))
                if index == 0 { firstKey = "\(h.input.keyState)" }
                try await Task.sleep(for: .milliseconds(40))
                if test.notifies, index == 6 { monitor.receiveForQA(kAXFocusedUIElementChangedNotification, element: AXUIElementCreateApplication(pid)) }
                try await h.answer(readings)
            }
            try await Task.sleep(for: .milliseconds(100))
            try await h.answer(readings)
            let result = "\(test.name): \(h.text.debugDescription) firstKey=\(firstKey) lastKey=\(h.input.keyState) readsWhileTyping=\(composer.reads - readsBefore)"
            print(h.text == "한글 안녕 가나 다라" ? "OK   \(result)" : "FAIL \(result)")
            if h.text != "한글 안녕 가나 다라" { failures.append(test.name) }
            h.input.reset()
            for (_, pending) in h.requests { pending.resume(throwing: CancellationError()) }
            h.requests.removeAll()
        }
        try require(failures.isEmpty, "Codex stayed in English after the switch: \(failures.joined(separator: "; "))")

        // Outside a text field the keys pass as typed, with one read for each word. No other app is read.
        for (codex, fails) in [(true, false), (true, true), (false, false)] {
            let h = Harness(nativeMode: true)
            h.input.enableForQA()
            if codex { h.input.openAIKeyboardPID = h.pid }
            h.input.nonTextPID = h.pid
            h.readComposer = { if fails { throw DirectFocus.RouteError(detail: "QA busy Codex") }; return nil }
            h.input.updateRoute(nil, known: true)
            h.type("jjj kk")
            h.key("a", flags: .maskCommand)
            h.key("n")
            try require(h.text == "jjj kkn" && h.outputEventCount == 0 && h.errors.isEmpty && h.input.enabled,
                        "Keys outside a text field were changed (codex=\(codex), fails=\(fails)): \(h.text)")
            let reads = codex ? 3 : 0
            try require(h.composerReads == reads, "\(h.composerReads) focus reads for three words (codex=\(codex), fails=\(fails))")
        }
        // A terminal in the Codex app found this way keeps the output its shell can take.
        try require(DirectFocus.isWebTerminal(classes: ["xterm-helper-textarea"]) && !DirectFocus.isWebTerminal(classes: nil) &&
                    !DirectFocus.isWebTerminal(classes: ["ProseMirror"]), "The class list of the Codex composer or terminal was misread")
        print("PASS Korean goes on in the Codex composer after switching from Apple's layout")
    }

    /// A busy app can fail the focus read made when a field takes the focus, and sends no further
    /// notification. The field must be found before the first key, not by it.
    @MainActor static func failedInspectionChecks() async throws {
        for failures in [1, 3] {
            let h = Harness(nativeMode: true)
            h.input.enableForQA()
            let pid = h.pid
            let focus = FocusChecks()
            var routeUpdates: [Bool] = []
            let monitor = InputRouteMonitor(sourceID: "QA", checking: { h.input.beginRouteCheck() }) { target, known, _ in
                if known { routeUpdates.append(target != nil) }
                h.input.updateRoute(target, known: known)
            }
            h.routeMonitor = monitor
            defer { monitor.stop(); h.routeMonitor = nil }
            monitor.startForQA {
                focus.failsAX = focus.captureCount < failures
                return .init(pid: pid, target: try focus.capture(pid))
            }
            for _ in 0..<1500 where routeUpdates.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
            try require(routeUpdates == [true] && focus.captureCount == failures + 1,
                        "A failed focus read was not read again: reads=\(focus.captureCount) routes=\(routeUpdates)")
            h.type("r")
            try await h.resolve("ㄱ")
            h.flushWake()
            try require(h.text == "ㄱ" && h.errors.isEmpty, "The first key after a failed focus read was not composed: \(h.text)")
        }
        do {
            let focus = FocusChecks()
            focus.failsAX = true
            let monitor = InputRouteMonitor(sourceID: "QA", checking: {}) { _, _, _ in }
            defer { monitor.stop() }
            monitor.startForQA { .init(pid: 1, target: try focus.capture(1)) }
            try await Task.sleep(for: .milliseconds(2500))
            try require(focus.captureCount == 4, "An app that never answers was read \(focus.captureCount) times")
        }
        print("PASS a failed focus read is read again before the first key; an app that never answers is left alone")
    }

    /// An app that is busy after each key can fail to answer accessibility in the middle of a word,
    /// also while its panel's input client activates late. The field stays the same, so the word must too.
    @MainActor static func busyFieldChecks() async throws {
        let korean = ["d": "ㅇ", "dk": "아", "dks": "안", "dkss": "안ㄴ", "dkssu": "안녀", "dkssud": "안녕",
                      "s": "ㄴ", "ss": "ㄴㄴ", "ssdl": "ㄴㄴ이", "cmd": "층", "cmdf": "cmdㄹ", "cmdfm": "cmd르", "cmdfmf": "cmd를"]
        let words = [(raw: "calendar", expected: "calendar", first: "ㅊ", passed: "ㅊalendar"),
                     (raw: "ssd", expected: "ssd", first: "ㄴ", passed: "ㄴsd"),
                     (raw: "ssdl", expected: "ㄴㄴ이", first: "ㄴ", passed: "ㄴsdl"),
                     (raw: "dkssud", expected: "안녕", first: "ㅇ", passed: "ㅇkssud")]
        /// What the route monitor reads after the first letters. `field` is the field being typed in.
        enum Found { case field, otherField, passwordField, menu }
        final class Route: @unchecked Sendable {
            private let lock = NSLock()
            private var found = Found.field, failures = 0, readCount = 0
            var reads: Int { lock.lock(); defer { lock.unlock() }; return readCount }
            func next(_ value: Found = .field, failures count: Int = 0) { lock.lock(); found = value; failures = count; lock.unlock() }
            func read(_ pid: pid_t) throws -> DirectFocus.Probe {
                lock.lock(); defer { lock.unlock() }
                readCount += 1
                if failures > 0 { failures -= 1; throw DirectFocus.RouteError(detail: "QA busy app") }
                guard found != .passwordField else { return .init(pid: pid, target: nil, blocked: .passwordField) }
                let element = AXUIElementCreateApplication(found == .otherField ? pid + 77 : pid)
                return .init(pid: pid, target: DirectFocus(pid: pid, field: element, window: element, commands: .keyBindings))
            }
        }
        @MainActor final class Panel {
            let h: Harness
            var monitor: InputRouteMonitor!
            let route = Route()
            init(native: Bool) async throws {
                let h = Harness(nativeMode: native)
                self.h = h
                h.input.enableForQA()
                h.input.configure(live: true, fixedEnglish: false)
                let pid = h.pid
                monitor = InputRouteMonitor(sourceID: "QA", checking: { h.input.beginRouteCheck() }) { target, known, _ in
                    h.input.updateRoute(target, known: known)
                }
                monitor.startForQA { [route] in try route.read(pid) }
                h.routeMonitor = monitor
                try await waitForRead(1)
                try await Task.sleep(for: .milliseconds(5))
            }
            func waitForRead(_ count: Int) async throws {
                for _ in 0..<1500 where route.reads < count { try await Task.sleep(for: .milliseconds(2)) }
                try require(route.reads >= count, "The input route was not read again")
            }
            /// The read that a decision makes of the field fails.
            func failDecision(after letter: String, recovers: Bool = true) async throws {
                h.focusChecks.failsAX = true
                let captures = h.focusChecks.captureCount
                h.type(letter)
                try await waitForDecisionRead(captures + 1)
                if recovers { h.focusChecks.failsAX = false }
            }
            func waitForDecisionRead(_ count: Int) async throws {
                for _ in 0..<1000 where h.focusChecks.captureCount < count { try await Task.sleep(for: .milliseconds(1)) }
                try require(h.focusChecks.captureCount >= count, "The decision did not read the field")
                try await Task.sleep(for: .milliseconds(3))
            }
            func close() { monitor.stop(); h.routeMonitor = nil; h.input.reset() }
        }
        /// Answers decisions until the field shows the word.
        @MainActor func finish(_ panel: Panel, _ expected: String) async throws {
            let h = panel.h
            for _ in 0..<300 where h.text != expected {
                try await h.answer(korean)
                try await Task.sleep(for: .milliseconds(5))
            }
            try require(h.text == expected && h.errors.isEmpty && h.input.enabled, "\(h.text) instead of \(expected) \(h.errors)")
            panel.close()
        }

        var cases: [(name: String, run: @MainActor () async throws -> Void)] = []
        for native in [false, true] {
            for word in words {
                let letters = word.raw.map(String.init)
                for letter in 1...letters.count {
                    for busyReads in [0, 1] {
                        cases.append(("decision read fails after letter \(letter), then \(busyReads) route reads", {
                            let panel = try await Panel(native: native), h = panel.h
                            for letter in letters.prefix(letter - 1) { h.type(letter); try await h.answer(korean) }
                            panel.route.next(failures: busyReads)
                            try await panel.failDecision(after: letters[letter - 1])
                            for letter in letters.dropFirst(letter) { h.type(letter) }
                            try await finish(panel, word.expected)
                        }))
                    }
                    cases.append(("recheck fails after letter \(letter), the panel's client activates later", {
                        let panel = try await Panel(native: native), h = panel.h
                        for letter in letters.prefix(letter) { h.type(letter) }
                        if letter == 1 { try require(h.text == word.first, "The first letter was not composed: \(h.text)") }
                        let reads = panel.route.reads, delivered = h.deliveredPhysical.count
                        panel.route.next(failures: 2)
                        panel.monitor.refresh(.inputClientChanged)
                        for letter in letters.dropFirst(letter).prefix(1) { h.type(letter) }
                        try require(h.deliveredPhysical.count == delivered + (letter < letters.count ? 1 : 0),
                                    "A key was held while the field was read again")
                        try await panel.waitForRead(reads + 1)
                        panel.monitor.refresh(.inputClientChanged)
                        for letter in letters.dropFirst(letter + 1) { h.type(letter) }
                        try await finish(panel, word.expected)
                    }))
                }
                // The rest of the word reaches the host while the field is unknown, and no key follows it.
                cases.append(("only the first letter is composed", {
                    let panel = try await Panel(native: native), h = panel.h
                    panel.route.next(failures: 1)
                    let captures = h.focusChecks.captureCount
                    try await panel.failDecision(after: letters[0], recovers: false)
                    h.type(letters.dropFirst().joined())
                    try require(h.text == word.passed, "The rest of the word was not passed as typed: \(h.text)")
                    // The route is confirmed again, but the read of the decision that follows fails too.
                    try await panel.waitForDecisionRead(captures + 2)
                    try require(h.text == word.passed, "The word was edited without its field being read: \(h.text)")
                    h.focusChecks.failsAX = false
                    try await finish(panel, word.expected)
                }))
            }
        }
        for word in words { // The app behind the panel owns its keys, so the observer leaves the panel's keys to it.
            for failures in [0, 4] {
                cases.append(("over an app that owns its keys, \(failures) route reads fail", {
                    let panel = try await Panel(native: true), h = panel.h
                    h.input.clientOwnedPID = getpid() + 4321
                    h.observerTargetPID = 0
                    panel.route.next(failures: failures)
                    let reads = panel.route.reads
                    try await panel.failDecision(after: String(word.raw.prefix(1)))
                    if failures > 0 { // The reads made without a key have run out; the next key starts another.
                        try await panel.waitForRead(reads + failures)
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    h.type(String(word.raw.dropFirst()))
                    // Without a failure the reread can end before or after these letters; only the word at the end is fixed.
                    try require(failures == 0 || h.text == word.passed, "The rest of the word was not passed as typed: \(h.text)")
                    try await finish(panel, word.expected)
                }))
            }
        }
        for word in words { // The immediate reread ends before the next letter: the letters are composed as they come.
            cases.append(("over an app that owns its keys, the reread ends first", {
                let panel = try await Panel(native: true), h = panel.h
                h.input.clientOwnedPID = getpid() + 4321
                h.observerTargetPID = 0
                let reads = panel.route.reads
                try await panel.failDecision(after: String(word.raw.prefix(1)))
                try await panel.waitForRead(reads + 1)
                try await Task.sleep(for: .milliseconds(100))
                h.type(String(word.raw.dropFirst()))
                try await finish(panel, word.expected)
            }))
        }
        for word in words { // The field did change: nothing typed so far is edited.
            for found in [Found.otherField, .passwordField, .menu] {
                cases.append(("the field changed to \(found)", {
                    let panel = try await Panel(native: true), h = panel.h
                    if found == .menu { panel.monitor.menuOpenedForQA() }
                    panel.route.next(found, failures: 1)
                    let reads = panel.route.reads
                    try await panel.failDecision(after: String(word.raw.prefix(1)))
                    h.type(String(word.raw.dropFirst()))
                    let outputs = h.outputEventCount
                    try require(h.text == word.passed, "The rest of the word was not passed as typed: \(h.text)")
                    try await panel.waitForRead(reads + 2)
                    try await Task.sleep(for: .milliseconds(20))
                    try await h.answer(korean)
                    try require(h.text == word.passed && h.outputEventCount == outputs && h.errors.isEmpty, "The word was edited: \(h.text)")
                    panel.close()
                }))
            }
        }
        // A switched word keeps its switched part, and the letters after it are still read as Korean.
        // The switched part is learned once; letters that went to another field are not.
        let fixture = RecordFixture(enabled: false); defer { fixture.remove() }
        var switched: [(name: String, run: @MainActor () async throws -> Void)] = []
        for end in [Found.field, .otherField, .passwordField] {
            for letter in 0...3 {
                for busyReads in [0, 1] {
                    switched.append(("a switched word, busy after \(letter) more letters, \(busyReads) route reads fail, then \(end)", {
                        let panel = try await Panel(native: true), h = panel.h
                        h.input.recorder = TrainingDataRecorder(directory: fixture.directory, defaults: fixture.defaults, isSecure: { false }, passwordPrompt: { _ in false })
                        var learned: [String] = []
                        h.input.learnSwitch = { learned.append("\($0.raw)|\($0.text)") }
                        for key in "cmd" { h.type(String(key)); try await h.answer(korean) }
                        h.rightTap()
                        try require(h.text == "cmd", "The word was not switched: \(h.text)")
                        let rest = "fmf".map(String.init), reads = panel.route.reads
                        for key in rest.prefix(max(0, letter - 1)) { h.type(key); try await h.answer(korean) }
                        panel.route.next(end, failures: busyReads)
                        if end == .otherField { h.focusChecks.fieldOffset = 77 }
                        if end == .passwordField { h.focusChecks.textEligible = false }
                        if letter == 0 { panel.monitor.refresh(.inputClientChanged) } else { try await panel.failDecision(after: rest[letter - 1]) }
                        for key in rest.dropFirst(letter) { h.type(key) }
                        if end == .field {
                            for _ in 0..<300 where h.text != "cmd를" { try await h.answer(korean); try await Task.sleep(for: .milliseconds(5)) }
                            // The local composition can be right before the last letter was decided.
                            for _ in 0..<60 { try await h.answer(korean); try await Task.sleep(for: .milliseconds(5)) }
                            h.key("\r", code: 36)
                            for _ in 0..<40 where learned.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
                            try require(h.submitted == ["cmd를"] && learned == ["cmd|cmd"], "submitted \(h.submitted), learned \(learned)")
                        } else {
                            try await panel.waitForRead(reads + 1 + busyReads)
                            try await h.answer(korean)
                            try await Task.sleep(for: .milliseconds(40))
                            // All that was decided before the field changed may count, never the letters after it.
                            try require(h.text.hasPrefix("cmd") && learned.allSatisfy { $0 == "cmd|cmd" }, "The switched part was edited: \(h.text), learned \(learned)")
                        }
                        try require(h.errors.isEmpty && h.input.enabled, "\(h.errors)")
                        panel.close()
                    }))
                }
            }
        }
        cases.append(("an app that never answers a decision", {
            let panel = try await Panel(native: true), h = panel.h
            h.focusChecks.failsAX = true
            h.type("d")
            try await Task.sleep(for: .milliseconds(1200))
            let captures = h.focusChecks.captureCount
            try await Task.sleep(for: .milliseconds(500))
            try require(captures == 4 && h.focusChecks.captureCount == captures && h.errors.isEmpty,
                        "The field was read \(h.focusChecks.captureCount) times for one letter")
            panel.close()
        }))
        // Each case has its own field and mostly waits, so a group runs together.
        @MainActor func failures(in cases: [(name: String, run: @MainActor () async throws -> Void)]) async -> [String] {
            await withTaskGroup(of: String?.self) { group in
                for (name, run) in cases {
                    group.addTask { @MainActor in
                        do { try await run(); return nil } catch { return "\(name): \((error as? DirectFailure)?.detail ?? "\(error)")" }
                    }
                }
                return await group.reduce(into: [String]()) { if let failure = $1 { $0.append(failure) } }
            }
        }
        let failed = await failures(in: cases) + failures(in: switched)
        try require(failed.isEmpty, "\(failed.count) of \(cases.count + switched.count) busy-field cases failed:\n" + failed.sorted().joined(separator: "\n"))
        print("PASS a word stays whole when its app is too busy to answer: failed decision reads, failed rechecks, a late input client; changed fields, password fields and menus stay untouched")
    }

    /// Letters typed into a field that has just opened reach it before the field is known.
    @MainActor static func firstWordChecks() async throws {
        let korean = ["sk": "나", "skan": "나무", "skanrk": "나무가", "rk": "가", "an": "무", "k": "ㅏ", "a": "ㅁ"]
        let other = getpid() + 4321
        func field(_ h: Harness, pid: pid_t? = nil, element: pid_t = 0, commands: KeyboardOutput.Commands = .keyBindings) -> DirectFocus {
            let pid = pid ?? h.pid
            let element = AXUIElementCreateApplication(pid + element)
            return DirectFocus(pid: pid, field: element, window: element, commands: commands)
        }
        /// A harness whose last known field belongs to the app that was in front.
        func opened(native: Bool = true) -> Harness {
            let h = Harness(nativeMode: native)
            h.input.enableForQA()
            h.input.updateRoute(field(h, pid: other), known: true)
            return h
        }
        func finish(_ h: Harness, _ readings: [String: String]? = nil) async throws {
            try await h.settlePassedWord()
            try await h.answer(readings ?? korean)
        }
        /// The passed letters stay as they are, and nothing is sent to the host.
        func expectUntouched(_ h: Harness, _ text: String, _ message: String) async throws {
            try await finish(h)
            try require(h.text == text && h.outputEventCount == 0 && h.errors.isEmpty && h.input.enabled,
                        "\(message): \(h.text) outputs=\(h.outputEventCount) errors=\(h.errors)")
            h.input.reset()
        }

        // The word is composed whichever way the previous app left the route.
        for native in [false, true] {
            for before in ["other-field", "other-non-text", "unknown"] {
                for (raw, expected) in [("skan", "나무"), ("sk", "나"), ("menu", "menu"), ("Slack", "Slack")] {
                    for known in 1...raw.count {
                        let h = opened(native: native)
                        if before == "other-non-text" { h.input.nonTextPID = other; h.input.updateRoute(nil, known: true) }
                        if before == "unknown" { h.input.updateRoute(nil, known: false) }
                        h.type(String(raw.prefix(known)))
                        try require(h.text == raw.prefix(known) && h.outputEventCount == 0, "A key was held or changed before its field was known")
                        h.input.updateRoute(field(h), known: true)
                        for letter in raw.dropFirst(known) {
                            h.type(String(letter))
                            try await finish(h)
                        }
                        try await finish(h)
                        try require(h.text == expected && h.errors.isEmpty,
                                    "The first word of an opened field (\(before), known after \(known)) was \(h.text) instead of \(expected)")
                        // The next words are decided as usual.
                        h.key(" ", code: 49)
                        h.type("rk")
                        try await finish(h)
                        try require(h.text == expected + " 가" && h.errors.isEmpty, "Typing did not go on after the first word: \(h.text)")
                        h.input.reset()
                    }
                }
            }
        }
        do { // Keys typed while the field is read are neither held nor lost.
            let h = opened()
            h.type("sk")
            h.input.updateRoute(field(h), known: true)
            h.type("anrk")
            try require(h.text == "skanrk" && h.outputEventCount == 0, "Reading the field held a key")
            try await finish(h)
            try require(h.text == "나무가" && h.errors.isEmpty, "Letters typed while the field was read were lost: \(h.text)")
            h.input.reset()
        }
        do { // The host shows the letters late.
            let h = opened()
            h.passedWordReadsUntilShown = 3
            h.type("skan")
            h.input.updateRoute(field(h), known: true)
            try await finish(h)
            try require(h.text == "나무", "A field that shows its text late kept the English letters: \(h.text)")
            h.input.reset()
        }
        // A busy host shows them after whole checks have given up, and no key follows. The third check is the last.
        for (hidden, expected) in [(2, "나무"), (3, "skan")] {
            let h = opened()
            h.passedWordChecksUntilShown = hidden
            h.input.updateRoute(nil, known: false)
            h.type("skan")
            h.input.updateRoute(field(h), known: true)
            try await finish(h)
            try require(h.text == expected && h.passedWordChecks == 3,
                        "A field that hid the letters for \(hidden) checks showed \(h.text) after \(h.passedWordChecks)")
            h.input.reset()
        }
        do { // Only the passed letters are replaced: the same letters before them are not.
            for existing in ["sk ", "나무 ", "1. "] {
                let h = opened()
                h.text = existing
                h.type("sk")
                h.input.updateRoute(field(h), known: true)
                try await finish(h)
                try require(h.text == existing + "나" && h.errors.isEmpty, "Text already in the field changed: \(h.text)")
                h.input.reset()
            }
        }

        // The field does not show exactly the passed letters before its caret.
        for (existing, message) in [("나무", "A word that began before the passed letters was split"),
                                    ("s", "A word in the field that ends in the passed letters was split")] {
            let h = opened()
            h.text = existing
            h.type("k")
            h.input.updateRoute(field(h), known: true)
            try await expectUntouched(h, existing + "k", message)
        }
        for shown in ["", "제목", "skate", "나", "SK"] { // Lost, sent elsewhere, completed or changed by the app.
            let h = opened()
            h.type("sk")
            h.text = shown
            h.input.updateRoute(field(h), known: true)
            try await expectUntouched(h, shown, "A field that does not hold the passed letters was edited")
        }
        for state in [Harness.PassedWordField.selected, .unreadable] {
            let h = opened()
            h.passedWordField = state
            h.type("sk")
            h.input.updateRoute(field(h), known: true)
            try await expectUntouched(h, "sk", "A field with a selection, or that cannot be read, was edited")
        }

        // The app, window or field changes before the check.
        do {
            let h = opened()
            h.type("sk")
            h.input.updateRoute(field(h), known: true)
            h.input.updateRoute(field(h, element: 1), known: true) // Another field of the same app, holding the same letters.
            try await expectUntouched(h, "sk", "The passed letters were taken over in another field")
        }
        do {
            let h = opened()
            h.type("sk")
            h.input.updateRoute(field(h, pid: other + 1), known: true)
            try await expectUntouched(h, "sk", "The passed letters were taken over in another app")
        }
        do { // The old app's field is reported once more before the new one.
            let h = opened()
            h.type("s")
            h.input.updateRoute(field(h, pid: other), known: true)
            h.type("k")
            h.input.updateRoute(field(h), known: true)
            try await finish(h)
            try require(h.text == "나" && h.errors.isEmpty, "A late report of the old field split the word: \(h.text)")
            h.input.reset()
        }
        do { // Letters typed on into another app are not joined.
            let h = opened()
            h.type("s")
            h.key("k", targetPID: other + 1)
            h.input.updateRoute(field(h), known: true)
            try await expectUntouched(h, "sk", "Letters sent to two apps were joined")
        }
        do { // The focus moves while the decision is made.
            let h = opened()
            h.type("sk")
            h.input.updateRoute(field(h), known: true)
            h.focusValid = false
            try await expectUntouched(h, "sk", "A word was replaced after the focus moved")
        }
        for blocked in [true, false] { // A menu, a password field or a list had the keyboard.
            let h = opened()
            if blocked { h.input.nonTextPID = h.pid; h.input.updateRoute(nil, known: true) }
            h.type("sk")
            if !blocked { h.input.updateRoute(nil, known: true) }
            h.input.updateRoute(field(h), known: true)
            try await expectUntouched(h, "sk", "Letters typed where no text is taken were replaced")
        }

        // Another key ends the word before its field is known.
        for (text, code, flags) in [("\u{08}", 51, []), ("\r", 36, []), ("\u{1b}", 53, []), ("\t", 48, []), ("\u{F702}", 123, []),
                                    (" ", 49, []), ("a", 0, .maskCommand), ("a", 0, .maskControl)] as [(String, CGKeyCode, CGEventFlags)] {
            let h = opened()
            h.type("sk")
            h.key(text, code: code, flags: flags)
            h.text = "sk"
            h.input.updateRoute(field(h), known: true)
            try await expectUntouched(h, "sk", "A word that key \(code) ended was taken over")
        }
        do {
            let h = opened()
            h.type("sk")
            let click = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
            _ = h.input.receive(h.proxy, .leftMouseDown, click)
            h.input.updateRoute(field(h), known: true)
            try await expectUntouched(h, "sk", "A word was taken over after a click")
        }
        do { // The word after a space is its own first word.
            let h = opened()
            h.type("sk")
            h.key(" ", code: 49)
            h.type("rk")
            h.input.updateRoute(field(h), known: true)
            try await finish(h)
            try require(h.text == "sk 가" && h.errors.isEmpty, "The word typed after a space was \(h.text)")
            h.input.reset()
        }

        // Fields whose text is not what the keys edit are never read.
        for commands in [KeyboardOutput.Commands.backspaces, .controlCharacters] {
            let h = opened()
            h.type("sk")
            h.input.updateRoute(field(h, commands: commands), known: true)
            try await expectUntouched(h, "sk", "A terminal's line was edited")
            try require(h.passedWordChecks == 0, "A terminal's text was read")
        }
        do {
            let h = opened()
            h.focusChecks.hostBundleID = "notion.id"
            h.type("sk")
            var route = field(h)
            route.hostBundleID = "notion.id"
            h.input.updateRoute(route, known: true)
            try await finish(h)
            try require(h.text == "sk" && h.nativeReplacements == 0 && h.passedWordChecks == 0, "Notion's text was replaced without its input client")
            h.input.reset()
        }
        do { // A System Settings pane replaces through its accessibility selection.
            let h = opened()
            h.focusChecks.keysGoToPaneProcess = true
            h.ignoresSelectionKeys = true
            h.type("sk")
            h.input.updateRoute(try h.focusChecks.capture(h.pid), known: true)
            try await finish(h)
            try require(h.text == "나" && h.errors.isEmpty && SettingsPane.editsInPlace, "The first word of a pane field was \(h.text)")
            h.input.reset()
        }
        do { // The launcher opens over the OpenAI app, whose field keeps the route until the launcher's is known.
            let h = Harness(nativeMode: true)
            try h.focusOpenAI()
            h.key("s", targetPID: other)
            h.key("k", targetPID: other)
            h.input.updateRoute(field(h, pid: other), known: true)
            try await h.settlePassedWord()
            try require("\(h.input.keyState)" == "target-mismatch" && h.passedWordChecks == 1, "The launcher's first word was not checked over the OpenAI app")
            h.input.reset()
        }
        // Which process the route worker found without a text field.
        for (blocked, expected) in [(.notTextField(role: kAXListRole), 7), (.passwordField, 7), (.otherKeyboardOwner, nil)] as [(DirectFocus.Blocked, pid_t?)] {
            var known = false
            let monitor = InputRouteMonitor(sourceID: "QA", checking: {}) { _, confirmed, _ in known = known || confirmed }
            defer { monitor.stop() }
            monitor.startForQA { .init(pid: 7, target: nil, blocked: blocked) }
            for _ in 0..<100 where !known { try await Task.sleep(for: .milliseconds(2)) }
            try require(known && monitor.nonTextPID == expected, "The process without a text field was \(String(describing: monitor.nonTextPID))")
        }
        do { // Over the OpenAI app, letters sent to two launchers are not joined either.
            let h = Harness(nativeMode: true)
            try h.focusOpenAI()
            h.key("s", targetPID: other + 1)
            h.key("k", targetPID: other)
            h.text = "sk"
            h.input.updateRoute(field(h, pid: other + 1), known: true)
            try await expectUntouched(h, "sk", "Letters sent to two launchers were joined")
            try require(h.passedWordChecks == 0, "A launcher's field was read for letters sent elsewhere")
        }
        print("PASS a word typed before its field is known is composed only when the field shows exactly its letters")
    }

    /// `ssd` turns English on its last key and Korean again when more letters follow, in every kind of field.
    @MainActor static func acronymDisplayChecks() async throws {
        let readings = ["s": "ㄴ", "ss": "ㄴㄴ", "ssd": "ssd", "ssdl": "ㄴㄴ이", "ssdlr": "ㄴㄴ익", "ssdlrj": "ㄴㄴ이거", "ssdd": "ㄴㄴㅇㅇ", "rk": "가"]
        for route in ["direct", "native", "kakaoTalk", "webTerminal", "terminal", "pane"] {
            func opened() throws -> Harness {
                let h = Harness(nativeMode: route != "direct")
                h.focusChecks.hostBundleID = route == "kakaoTalk" ? "com.kakao.KakaoTalkMac" : nil
                h.input.enableForQA()
                let field = AXUIElementCreateApplication(h.pid)
                if route == "kakaoTalk" { h.input.setNativeClientOwner(.kakaoTalk) }
                if route == "webTerminal" || route == "terminal" {
                    h.shellTypesSelectionKeys = true
                    h.input.updateRoute(nil, known: false)
                    h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: route == "terminal" ? .controlCharacters : .backspaces), known: true)
                }
                if route == "pane" {
                    h.focusChecks.keysGoToPaneProcess = true
                    h.ignoresSelectionKeys = true
                    h.input.updateRoute(try h.focusChecks.capture(h.pid), known: true)
                }
                h.text = "앞 글 "
                return h
            }
            func expect(_ h: Harness, _ text: String, _ step: String) throws {
                try require(h.text == "앞 글 " + text && h.errors.isEmpty && h.input.enabled, "\(route) \(step): \(h.text) instead of \(text); \(h.errors)")
            }
            let h = try opened()
            for (key, text) in [("s", "ㄴ"), ("s", "ㄴㄴ"), ("d", "ssd"), ("l", "ㄴㄴ이"), ("r", "ㄴㄴ익"), ("j", "ㄴㄴ이거")] {
                h.type(key); try await h.answer(readings); try expect(h, text, "after \(key)")
            }
            for text in ["ㄴㄴ익", "ㄴㄴ이", "ssd", "ㄴㄴ"] {
                h.key("\u{08}", code: 51); try await h.answer(readings); try expect(h, text, "Backspace")
            }
            h.type("dd"); try await h.answer(readings); try expect(h, "ㄴㄴㅇㅇ", "two keys at once")
            h.key(" ", code: 49); h.type("rk"); try await h.answer(readings); try expect(h, "ㄴㄴㅇㅇ 가", "the next word")
            h.input.reset()

            // Keys that come faster than the decisions.
            let fast = try opened()
            fast.type("ssd")
            try await fast.answer(readings)
            fast.type("lrj")
            try await fast.answer(readings); try expect(fast, "ㄴㄴ이거", "fast keys")
            fast.input.reset()

            // However the word ends, the acronym stays.
            for (key, code) in [("\r", 36), ("\t", 48)] as [(String, CGKeyCode)] {
                let h = try opened()
                h.type("ssd"); try await h.answer(readings)
                h.key(key, code: code); try await h.answer(readings)
                try require((code == 36 ? h.submitted.last ?? "" : h.text).hasPrefix("앞 글 ssd") && h.errors.isEmpty, "\(route) key \(code): \(h.submitted) \(h.text)")
                h.input.reset()
            }
            for end in ["click", "another app"] {
                let h = try opened()
                h.type("ssd"); try await h.answer(readings)
                if end == "click" {
                    let click = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
                    _ = h.input.receive(h.proxy, .leftMouseDown, click)
                } else { h.input.updateRoute(nil, known: true) }
                try await h.answer(readings); try expect(h, "ssd", end)
                h.input.reset()
            }
        }
        print("PASS an acronym that begins like chat shorthand is English from its last key and Korean again when letters follow, in every kind of field")
    }

    /// Letters that follow a word switched with right Command are read on their own; the switched part stays.
    @MainActor static func switchedWordChecks() async throws {
        let readings = ["cmdf": "cmdㄹ", "cmdfm": "cmd르", "cmdfmf": "cmd를", "cmds": "cmds", "gksgk": "한하",
                        "dkssuda": "안녕ㅁ", "dkssudap": "안녕ap", "dkssudapp": "안녕app",
                        "cmddl": "cmd이", "cmddlf": "cmd일", "cmdd": "cmdㅇ", "rk": "가"]
        enum Route: CaseIterable { case direct, native, kakaoTalk, webTerminal, terminal, pane }
        func opened(_ route: Route = .native, english: Bool = false) throws -> Harness {
            let h = Harness(nativeMode: route != .direct)
            h.focusChecks.hostBundleID = route == .kakaoTalk ? "com.kakao.KakaoTalkMac" : nil
            h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: english)
            let field = AXUIElementCreateApplication(h.pid)
            switch route {
            case .direct, .native: break
            case .kakaoTalk: h.input.setNativeClientOwner(.kakaoTalk)
            case .webTerminal, .terminal:
                h.shellTypesSelectionKeys = true
                h.input.updateRoute(nil, known: false)
                h.input.updateRoute(.init(pid: h.pid, field: field, window: field,
                                          commands: route == .terminal ? .controlCharacters : .backspaces), known: true)
            case .pane:
                h.focusChecks.keysGoToPaneProcess = true
                h.ignoresSelectionKeys = true
                h.input.updateRoute(try h.focusChecks.capture(h.pid), known: true)
            }
            return h
        }
        var time: CGEventTimestamp = 1_000_000_000
        /// An input client's text changes on the next turn of the main queue.
        func tap(_ h: Harness) async throws {
            time += 2_000_000_000
            h.rightTap(time: time)
            try await Task.sleep(for: .milliseconds(3))
        }
        func expect(_ h: Harness, _ text: String, _ step: String) throws {
            try require(h.text == text && h.errors.isEmpty && h.input.enabled, "\(step): \(h.text) instead of \(text); \(h.errors)")
        }
        func delete(_ h: Harness, _ expected: [String]) throws {
            for text in expected { h.key("\u{08}", code: 51); try expect(h, text, "Backspace") }
        }

        for route in Route.allCases {
            let h = try opened(route)
            func go(_ keys: String) async throws { for key in keys { h.type(String(key)); try await h.answer(readings) } }
            h.type("cmd"); try expect(h, "층", "\(route) before the switch")
            try await tap(h); try expect(h, "cmd", "\(route) switch")
            try await tap(h); try expect(h, "층", "\(route) switch back")
            try await tap(h); try expect(h, "cmd", "\(route) switch again")
            try await go("fmf"); try expect(h, "cmd를", "\(route) after the switched word")
            try await tap(h); try expect(h, "cmdfmf", "\(route) switch of the letters that followed")
            try await tap(h); try expect(h, "cmd를", "\(route) switch of those letters back")
            try delete(h, ["cmd르", "cmdㄹ", "cmd"])
            try await tap(h); try expect(h, "층", "\(route) switch after the later letters were deleted")
            try await tap(h); try expect(h, "cmd", "\(route) switch back after them")
            try delete(h, ["cm"])
            try await go("d"); try expect(h, "cmd", "\(route) a corrected letter of the switched part")
            try await go("fmf"); try expect(h, "cmd를", "\(route) letters after the corrected part")
            h.key(" ", code: 49); try await h.answer(readings); try expect(h, "cmd를 ", "\(route) Space")
            try await tap(h); try expect(h, "cmdfmf ", "\(route) switch of the finished word")
            try await tap(h); try expect(h, "cmd를 ", "\(route) switch of the finished word back")
            h.type("rk"); try await h.answer(readings); try expect(h, "cmd를 가", "\(route) next word")
            h.input.reset()
        }
        for route in Route.allCases {
            let h = try opened(route, english: true)
            func go(_ keys: String) async throws { for key in keys { h.type(String(key)); try await h.answer(readings) } }
            h.type("dkssud"); try await tap(h); try expect(h, "안녕", "\(route) switch to Korean")
            try await go("app"); try expect(h, "안녕app", "\(route) English after Korean")
            try await tap(h); try expect(h, "안녕메ㅔ", "\(route) switch of the English that followed")
            try await tap(h); try expect(h, "안녕app", "\(route) switch of it back")
            try delete(h, ["안녕ap", "안녕a", "안녕"])
            try await tap(h); try expect(h, "dkssud", "\(route) switch after the English was deleted")
            try await tap(h); try expect(h, "안녕", "\(route) switch back after it")
            try delete(h, ["안녀"])
            try await go("dapp"); try expect(h, "안녕app", "\(route) letters after the corrected part")
            h.key(" ", code: 49); try await h.answer(readings)
            try await tap(h); try expect(h, "안녕메ㅔ ", "\(route) switch of the finished word")
            try await tap(h); try expect(h, "안녕app ", "\(route) switch of the finished word back")
            h.input.reset()
        }
        // Korean keys that cannot stand alone go on with the last syllable.
        for (part, shown, rest, whole, switched) in [("gk", "하", "srmf", "한글", "하srmf"), ("gks", "한", "k", "하나", "한k"),
                                                     ("dkssu", "안녀", "d", "안녕", "안녀d")] {
            let h = try opened(english: true)
            h.type(part); try await tap(h); try expect(h, shown, "switch to Korean")
            for count in 1...rest.count {
                h.type(String(rest.dropFirst(count - 1).prefix(1)))
                let keys = part + rest.prefix(count)
                try await h.answer([keys: try HangulComposer.compose(keys)])
            }
            try expect(h, whole, "Korean that goes on with the switched syllable")
            try await tap(h); try expect(h, switched, "switch of the keys that followed")
            try await tap(h); try expect(h, whole, "switch of those keys back")
            h.input.reset()
        }
        for (part, shown, raw, start) in [("gk", "하", "gksrmf", 0), ("gks", "한", "gksk", 0), ("gk", "하", "gksk", 2),
                                          ("dkssud", "안녕", "dkssudapp", 6), ("dkssud", "안녕", "dkssudcs", 6)] {
            let fixed = [DirectSession.FixedPart(count: part.count, text: shown, koreanStart: 0)]
            try require(try DirectSession.koreanStart(raw, fixed: fixed) == start, "\(raw) after \(shown) is composed from the wrong key")
        }
        do { // What follows is read with the switched part as its context: a correction saved after cmd applies.
            var memory = CorrectionMemory()
            try memory.record(raw: "fmf", before: "이번에 cmd", rejected: "를", preferred: "fmf", scope: .context)
            let missing = URL(fileURLWithPath: "/nonexistent")
            let runtime = DirectRuntime(client: LocalDecisionClient(runtime: .init(python: missing.path, worker: "", model: ""), personalURL: missing),
                                        frequencies: try JSONDecoder().decode(WordFrequencies.self, from: Data("{\"english\":{},\"korean\":{}}".utf8)),
                                        correctionsURL: missing, memory: memory)
            let request = DirectSession.Snapshot(revision: 1, raw: "cmdfmf", before: "이번에 ", separator: " ",
                                                 fixed: [.init(count: 3, text: "cmd", koreanStart: nil)])
            guard case .boundary(let reading) = try await runtime.decide(request), reading.text == "cmdfmf" else {
                throw DirectFailure(detail: "The letters after a switched part were read without it")
            }
        }
        do { // Digits and punctuation are typed as they are, before and after the letters.
            for (mark, code) in [("1", 18), (".", 47)] as [(String, CGKeyCode)] {
                let h = try opened()
                h.type("cmd"); try await tap(h); h.key(mark, code: code); try await h.answer(readings)
                try expect(h, "cmd" + mark, "\(mark) after a switched word")
                h.type("rk"); try await h.answer(readings); try expect(h, "cmd" + mark + "가", "a word after \(mark)")
                h.input.reset()
                let after = try opened()
                after.type("cmd"); try await tap(after); after.type("fmf"); after.key(mark, code: code); try await after.answer(readings)
                try expect(after, "cmd를" + mark, "\(mark) before the letters were decided")
                after.input.reset()
            }
        }
        do { // The letters stay English when they are read as English.
            let h = try opened()
            h.type("cmd"); try await tap(h); h.type("s"); try await h.answer(readings); try expect(h, "cmds", "English after English")
            h.input.reset()
        }
        do { // Esc restores the keys; Option-Backspace and Return end the word.
            let h = try opened()
            h.type("cmd"); try await tap(h); h.type("fmf"); try await h.answer(readings)
            h.key("", code: 53); try require(h.text.hasPrefix("cmdfmf"), "Esc after a switched word: \(h.text)")
            for (text, code, flags) in [("\u{08}", 51, .maskAlternate), ("\r", 36, [])] as [(String, CGKeyCode, CGEventFlags)] {
                let h = try opened()
                h.type("cmd"); try await tap(h); h.type("fmf"); try await h.answer(readings)
                let count = h.outputEventCount
                h.key(text, code: code, flags: flags)
                if code == 36 { try require(h.submitted == ["cmd를"], "Return changed the word: \(h.submitted)") }
                h.text = ""
                h.input.updateRoute(.init(pid: h.pid, field: AXUIElementCreateApplication(h.pid), window: AXUIElementCreateApplication(h.pid),
                                          commands: .keyBindings), known: true)
                try await tap(h); try require(h.text.isEmpty && h.outputEventCount == count, "Right Command reached a word that had ended")
                h.type("rk"); try await h.answer(readings); try expect(h, "가", "the word after key \(code)")
                h.input.reset()
            }
        }
        do { // Two taps still offer and save readings of the word that is there.
            let h = try opened()
            h.type("cmd"); try await tap(h)
            h.doubleRightTap(); try await h.waitForFeedback()
            h.input.chooseFeedback(h.feedback.firstIndex(of: "cmd")!)
            try await h.waitForWake(); h.flushWake()
            for _ in 0..<100 where h.corrections.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
            try require(h.corrections.count == 1 && h.corrections[0].0.raw == "cmd" && h.corrections[0].1 == "cmd",
                        "The saved correction is not the switched word")
            h.type("fmf"); try await h.answer(readings); try expect(h, "cmd를", "letters after a chosen reading")
            h.doubleRightTap(); try await h.waitForFeedback()
            h.input.chooseFeedback(h.feedback.firstIndex(of: "cmdfmf")!)
            try await h.waitForWake(); h.flushWake()
            for _ in 0..<100 where h.corrections.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
            try require(h.text == "cmdfmf" && h.corrections[1].0.raw == "cmdfmf" && h.corrections[1].0.text == "cmd를" && h.errors.isEmpty,
                        "A reading of the whole word was not chosen: \(h.text)")
            try await tap(h); try expect(h, "cmd를", "switch back from the chosen reading")
            h.input.reset()
        }
        do { // Letters that pass while the field is being checked start their own part too.
            let h = try opened()
            h.type("cmd"); try await tap(h)
            h.input.beginRouteCheck()
            h.type("fmf"); try expect(h, "cmdfmf", "letters during a route check")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await h.answer(readings); try expect(h, "cmd를", "letters passed during a route check")
            h.input.reset()
        }
        print("PASS letters after a word switched with right Command are read on their own; Backspace, a second switch, Space, Esc and saved readings keep both parts")
    }

    /// The installed model reads what follows a switched word. Invented words only.
    @MainActor static func switchedWordModelChecks(_ runtime: DirectRuntime) async throws {
        var failures: [String] = [], count = 0
        func typed(_ part: String, english: Bool, _ rest: String, before: String) async throws -> String {
            var session = DirectSession(), host = before
            session.recordSeparator(before)
            func decide() async throws {
                let request = session.snapshot
                switch try await runtime.decide(request) {
                case .live(let reading): if let edit = session.accept(reading, for: request) { apply(edit, to: &host) }
                case .boundary(let reading): if let edit = try session.finish(reading, for: request) { apply(edit, to: &host) }
                }
            }
            session.setInitialLanguage(english ? .korean : .english)
            for key in part { apply(try session.append(String(key)), to: &host) }
            apply(try session.toggleLanguage()!, to: &host)
            for key in rest { apply(try session.append(String(key)), to: &host); try await decide() }
            host += " "
            session.beginBoundary(" ")
            try await decide()
            return host
        }
        func expect(_ part: String, english: Bool, _ rest: String, _ text: String) async throws {
            for before in ["", "이번에 ", "please "] {
                count += 1
                let result = try await typed(part, english: english, rest, before: before)
                if result != before + text + " " { failures.append("\(before)\(text) became \(result)") }
            }
        }
        for head in ["cmd", "app", "server", "PR", "API", "git"] {
            for tail in ["를", "을", "는", "은", "로", "으로", "에서", "에", "가", "이", "도", "만", "의", "하고", "까지", "입니다"] {
                try await expect(head, english: true, LayoutConversion.keys(for: tail), head + tail)
            }
        }
        for (head, tail) in [("wha", "t"), ("hel", "lo"), ("server", "s"), ("git", "hub"), ("Sla", "ck"), ("bran", "ch"), ("key", "board")] {
            try await expect(head, english: true, tail, head + tail)
        }
        for (head, tail) in [("안녕", "하세요"), ("한", "글"), ("서버", "에서"), ("오늘", "은")] {
            try await expect(LayoutConversion.keys(for: head), english: false, LayoutConversion.keys(for: tail), head + tail)
        }
        for (keys, rest, text) in [("gk", "srmf", "한글"), ("gks", "k", "하나"), ("dkssud", "app", "안녕app"), ("tjqj", "test", "서버test"),
                                   ("dhsmf", "commit", "오늘commit")] {
            try await expect(keys, english: false, rest, text)
        }
        try require(failures.isEmpty, "\(failures.count) of \(count) words after a switched part: \(failures.joined(separator: "; "))")
        print("PASS \(count) invented words that follow a part switched with right Command, with the installed model")
    }

    @MainActor private static func routeChecksDuringTyping() async throws {
        for focusChanged in [false, true] {
            let h = Harness(nativeMode: true)
            h.input.enableForQA()
            let pid = h.pid
            let first = FocusChecks()
            first.blockFirstCapture()
            let next = FocusChecks()
            next.blockFirstCapture()
            var routeUpdates: [Bool] = []
            let monitor = InputRouteMonitor(sourceID: "QA", checking: { h.input.beginRouteCheck() }) { target, known, _ in
                if known { routeUpdates.append(target != nil) }
                h.input.updateRoute(target, known: known)
            }
            h.routeMonitor = monitor
            defer {
                monitor.stop()
                h.routeMonitor = nil
                first.releaseCapture()
                next.releaseCapture()
            }
            monitor.startForQA {
                let capture = first.captureCount == 0 ? first : next
                return .init(pid: pid, target: try capture.capture(pid))
            }
            for _ in 0..<100 where first.captureCount == 0 {
                try await Task.sleep(for: .milliseconds(2))
            }
            try require(first.captureCount > 0, "The delayed focus check did not start")
            h.type("dkssud")
            try require(h.text == "dkssud", "The input route must be confirmed before converting")
            if focusChanged {
                next.textEligible = false
                monitor.refresh()
                next.releaseCapture()
            }
            first.releaseCapture()
            for _ in 0..<100 where routeUpdates.isEmpty {
                try await Task.sleep(for: .milliseconds(2))
            }
            if focusChanged {
                try require(routeUpdates == [false] && h.text == "dkssud" && h.outputEventCount == 0,
                            "A stale text route was accepted after focus moved")
            } else {
                try require(routeUpdates == [true], "Typing invalidated a valid in-flight focus check")
                try await h.resolve("안녕")
                h.flushWake()
                try require(h.text == "안녕" && h.errors.isEmpty, "The confirmed field did not convert the typed word")
            }
        }
        print("PASS typing leaves a pending focus check intact; a real focus change discards the stale route")
    }

    @MainActor static func run() async throws {
        try await routeChecksDuringTyping()
        try await failedInspectionChecks()
        try await busyFieldChecks()
        try await firstWordChecks()
        try await switchedWordChecks()
        try await nativeBackspaceChecks()
        try await clientCommandDeleteChecks()
        try await clientOwnedDeliveryChecks()
        try await eventTapRecoveryChecks()
        try await notionNativeDeliveryChecks()
        try await savePanelFocusChecks()
        try await settingsPaneChecks()
        try remoteScreenChecks()
        try await remoteClickChecks()
        try await freeformChecks()
        try autocompleteFocusChecks()
        try await slackEmojiSearchChecks()
        try await webTerminalChecks()
        try menuFocusChecks()
        try await webMenuChecks()
        do {
            let h = Harness(); h.input.enableForQA(); h.input.beginRouteCheck(); h.type("rmflrh")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            h.mutations.removeAll()
            try await h.resolve("그리고"); h.flushWake()
            try require(h.text == "그리고" && h.mutations == ["그리고"], "Correction exposed partially deleted words to the host")
            h.input.reset()
        }
        print("PASS owned suffix replacement exposes one text mutation without an input hold")
        for native in [false, true] {
            for (raw, expected) in [("so", "내"), ("oncast", "oncast"), ("dkssud", "안녕")] {
                let h = Harness(nativeMode: native); h.input.enableForQA()
                h.input.beginRouteCheck()
                h.type(raw)
                try require(h.text == raw && h.outputEventCount == 0 && h.requests.isEmpty,
                            "The first keys typed during rechecking were delayed or rewritten")
                let field = AXUIElementCreateApplication(h.pid)
                h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
                try await h.resolve(expected); h.flushWake()
                try require(h.text == expected && h.errors.isEmpty && h.input.enabled,
                            "A word started during rechecking lost its output route: \(h.errors)")
                h.input.reset()
            }
        }
        print("PASS native/Direct first-key-during-recheck: immediate raw delivery, English/Hangul correction, engine remains enabled")
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA(); h.input.beginRouteCheck()
            h.type("oncast so")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await h.resolve("oncast"); h.flushWake()
            try await h.resolve("내"); h.flushWake()
            try require(h.text == "oncast 내" && h.errors.isEmpty && h.input.enabled,
                        "A first word started during rechecking lost its route across Space")
            h.input.reset()
        }
        print("PASS native/Direct first-key-during-recheck retains routing across Space and a following Hangul word")
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            h.type("o"); try await h.waitForRequest()
            try require(h.text == "ㅐ", "The continuity fixture did not start with Korean O")
            h.input.beginRouteCheck()
            for character in "ncast" { h.input.beginRouteCheck(); h.key(String(character)) }
            try require(h.text == "ㅐncast", "Rechecking retained physical keys instead of passing them immediately")
            try await h.resolve("o")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await h.resolve("oncast"); h.flushWake()
            try require(h.text == "oncast" && h.errors.isEmpty && h.input.enabled,
                        "A same-field recheck orphaned the first Korean O")
            h.input.reset()
        }
        print("PASS native/Direct same-field recheck preserves the full oncast word with no retained keys")
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            h.type("o"); try await h.resolve("o")
            h.input.beginRouteCheck(); h.flushWake()
            try require(h.text == "ㅐ", "An unconfirmed route applied a ready correction")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true); h.flushWake()
            try require(h.text == "o", "A same-field result lost its wake during rechecking")
            h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            h.type("o"); try await h.waitForRequest(); h.input.beginRouteCheck()
            h.type("ncast so"); try await h.resolve("o")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await h.resolve("oncast"); h.flushWake()
            try await h.resolve("so"); h.flushWake()
            try require(h.text == "oncast so", "A recheck crossing Space lost word ownership or the following suffix")
            h.input.reset()
        }
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            h.type("o"); try await h.waitForRequest(); h.input.beginRouteCheck()
            h.text = "" // The host moved to a different field in the same application.
            h.type("n")
            let otherField = AXUIElementCreateApplication(h.pid + 77)
            h.input.updateRoute(.init(pid: h.pid, field: otherField, window: otherField, commands: .keyBindings), known: true)
            let outputs = h.outputEventCount
            try await h.resolve("o"); h.flushWake()
            try require(h.text == "n" && h.outputEventCount == outputs && h.errors.isEmpty,
                        "A real field change reused the previous field's word or ready decision")
            h.input.reset()
        }
        print("PASS rechecking suspends writes, resumes ready output, retains Space suffixes and cancels actual field changes")
        do {
            let h = Harness(); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            h.focusChecks.textEligible = false
            h.type("o"); try await h.settle()
            h.focusChecks.textEligible = true
            h.type("ncast")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await h.resolve("oncast"); h.flushWake()
            try require(h.text == "oncast" && h.errors.isEmpty, "A transient model focus check erased the owned prefix")
            h.input.reset()
        }
        print("PASS transient worker focus checks defer ownership decisions to the route monitor")
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            let physical = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
            physical.flags = []
            physical.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            physical.keyboardSetUnicodeString(stringLength: 0, unicodeString: nil)
            physical.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(h.pid))
            _ = h.input.receive(h.proxy, .keyDown, physical)
            try await h.waitForRequest()
            let count = h.outputEventCount
            let chunks = ["대시", "UI 디자인", "a", "🙂", "1234567890abcdef"]
            for text in chunks { try h.softwareText(text) }
            physical.type = .keyUp
            try require(h.input.receive(h.proxy, .keyUp, physical) == nil,
                        "Software keyup stole the physical A keyup ownership")
            try require(h.text == "a" + chunks.joined(), "Software text was decoded as physical A")
            try require(h.outputEventCount == count, "Software text generated conversion output")
            try await h.resolve("a")
            try require(h.wakeCount == 0, "A stale physical decision scheduled software text replacement")
            try require(h.text == "a" + chunks.joined(), "A stale physical decision overwrote software text")
            try require(h.errors.isEmpty && h.input.enabled, "Software text stopped the input engine")
            h.type("s"); try await h.resolve("s"); h.flushWake()
            h.type("o"); try await h.resolve("내"); h.flushWake()
            try require(h.text == "a" + chunks.joined() + "내", "Physical typing did not resume after software text")
            h.input.reset()
        }
        print("PASS native/Direct software Unicode down/up, mixed scripts, stale decision cancellation and physical resume")
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            h.remoteKeyboardPID = 12345
            h.input.systemKeyboardPIDs = [12345]
            h.type("s")
            try await h.settle()
            try require(h.text == "s" && !h.requests.isEmpty, "Remote keyboard Unicode bypassed the typing engine")
            try await h.resolve("s"); h.flushWake()
            h.type("o")
            try await h.resolve("내"); h.flushWake()
            try require(h.text == "내", "Remote keyboard correction did not replace the owned prefix")
            h.input.reset(); h.text = ""
            h.type("a")
            try await h.settle()
            try require(!h.requests.isEmpty, "A remote first A was mistaken for placeholder-key software text")
            try await h.resolve("ㅁ"); h.flushWake()
            try require(h.text == "ㅁ" && h.errors.isEmpty, "Remote first A failed to convert")
            h.input.reset()
        }
        print("PASS native/Direct remote Unicode keyboard input, prefix replacement and first A")
        for native in [false, true] {
            for sameField in [true, false] {
                let h = Harness(nativeMode: native); h.input.enableForQA()
                h.remoteKeyboardPID = 12345; h.input.systemKeyboardPIDs = [12345]
                h.key("a", flags: .maskCommand)
                h.type("akdma")
                try require(h.text == "akdma" && h.outputEventCount == 0 && h.requests.isEmpty,
                            "Typing immediately after a shortcut waited for or wrote to an unconfirmed field")
                let field = AXUIElementCreateApplication(h.pid + (sameField ? 0 : 77))
                h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
                if sameField {
                    try await h.resolve("마음"); h.flushWake()
                    try require(h.text == "마음", "A shortcut discarded the same field's first word")
                } else {
                    try await h.settle()
                    try require(h.text == "akdma" && h.requests.isEmpty, "A shortcut applied old field ownership to a different field")
                }
                try require(h.errors.isEmpty, "Shortcut route rechecking stopped typing")
                h.input.reset()
            }
        }
        print("PASS native/Direct immediate first-A word after Command-A: immediate delivery, same-field correction, changed-field cancellation")
        var session = DirectSession()
        _ = try session.append("dkssud")
        let old = session.snapshot
        let edit = session.accept(try .init(text: "안녕", raw: "dkssud"), for: old)!
        try require(edit == .init(deleteCount: 6, text: "안녕", deleteUTF16Count: 6, deleted: "dkssud"), "ASCII-to-Hangul edit did not own exactly six characters")
        let deletion = try session.backspace()
        try require(session.displayed == "안녀" && deletion == .init(deleteCount: 1, text: "녀", deleteUTF16Count: 1, deleted: "녕"), "Hangul Backspace used bytes or cells instead of characters")
        _ = try session.append("d")
        try require(session.displayed == "안녕", "Korean decision did not carry to the next physical key")
        session.beginBoundary(" ")
        _ = try session.finish(.init(text: "안녕"), for: session.snapshot)
        _ = try session.append("claude")
        try require(session.displayed == "claude", "The next English word inherited Korean mode")
        session.reset()
        _ = try session.append("dkssud")
        try require(session.accept(try .init(text: "안녕", raw: "dkssud"), for: old) == nil, "A canceled result edited a newer occurrence of the same word")
        let route = CGEvent(keyboardEventSource: nil, virtualKey: 2, keyDown: true)!
        route.setIntegerValueField(.eventTargetUnixProcessID, value: 12345)
        route.setIntegerValueField(.eventTargetProcessSerialNumber, value: 54321)
        var originalCharacter: UniChar = 100 // Real input events already carry the typed letter.
        route.keyboardSetUnicodeString(stringLength: 1, unicodeString: &originalCharacter)
        let events = try KeyboardOutput.events(for: edit, routingEvent: route)
        try require(events.allSatisfy { $0.getIntegerValueField(.eventTargetUnixProcessID) == 12345 }, "Output events lost the captured target route")
        try require(events.allSatisfy { $0.getIntegerValueField(.eventTargetProcessSerialNumber) == 54321 }, "Output events lost the captured target serial number")
        try require(events.count == 14 && events.prefix(12).allSatisfy {
            $0.getIntegerValueField(.keyboardEventKeycode) == 123 && $0.flags.contains(.maskShift)
        }, "The output batch did not select the owned suffix before replacement")
        try require(events.suffix(2).allSatisfy { KeyboardOutput.text($0) == edit.text }, "Replacement text was split across host mutations")
        try require(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == KeyboardOutput.outputMarker }, "Output events are not distinguishable from physical input")
        for event in events.prefix(12) {
            try require(NSEvent(cgEvent: event)?.charactersIgnoringModifiers == "\u{F702}", "An editing command retained the original Unicode letter")
        }
        let rawCommands = try KeyboardOutput.events(for: .init(deleteCount: 1, text: "", deleteUTF16Count: 1), routingEvent: route, commands: .controlCharacters)
        try require(rawCommands.map { NSEvent(cgEvent: $0)?.characters } == ["\u{02}", "\u{02}", "\u{04}", "\u{04}"], "Read-only text surfaces lost their terminal control characters")
        try require(rawCommands.allSatisfy { $0.getIntegerValueField(.eventTargetUnixProcessID) == 12345 && $0.getIntegerValueField(.eventTargetProcessSerialNumber) == 54321 }, "Terminal commands lost the captured route")
        print("PASS minimal suffix edits, Hangul deletion, retained language, stale result, and output event order")

        do {
            let keyboard = try KeyboardInput()
            let s = CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true)!
            s.flags = []; s.keyboardSetUnicodeString(stringLength: 0, unicodeString: nil)
            try require(try keyboard.text(s) == "s", "A physical S without explicit Unicode was lost")
            let differentPayload = Array("z".utf16)
            differentPayload.withUnsafeBufferPointer { s.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            s.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            try require(!KeyboardInput.isSoftwareText(s), "Hardware Unicode was mistaken for software text")
            try require(try keyboard.text(s) == "s", "The key decoder used the Unicode payload instead of the physical key")
            s.flags = .maskShift
            try require(try keyboard.text(s) == "S", "The physical-key decoder lost Shift")
            s.flags = .maskAlphaShift
            try require(try keyboard.text(s) == "S", "The physical-key decoder lost Caps Lock")
            let h = Harness(); h.input.enableForQA()
            h.type("s"); try await h.resolve("s"); h.flushWake()
            h.inlineCompletionVisible = true
            h.type("o"); try await h.resolve("내"); h.flushWake()
            try require(h.text == "내" && h.errors.isEmpty, "An inline completion consumed the correction's first deletion: s내")
            h.input.reset()
        }
        print("PASS physical keys without Unicode and inline-completion deletion: so → 내 with no leftover s")

        do {
            let h = Harness(); h.input.enableForQA(); h.type("so")
            h.rightTap()
            try require(h.text == "내", "Right Command waited for the model or failed to switch the current word")
            h.rightTap(time: 2_000_000_000)
            try require(h.text == "so", "Right Command did not reverse the exact current reading")
            try await h.resolve("s"); h.flushWake()
            try require(h.text == "so" && h.errors.isEmpty, "An old model result undid the manual switch")
            h.key(" ", code: 49)
            try await h.resolve("내"); h.flushWake()
            try require(h.text == "so ", "The boundary model ignored a manual selection")
            h.key(" ", code: 49)
            h.rightTap(time: 3_000_000_000)
            try require(h.text == "내  ", "Switching the last completed word lost trailing spaces")
            h.rightTap(time: 4_000_000_000)
            try require(h.text == "so  ", "Completed-word reversal lost the previous reading")
            h.key("\r", code: 36); h.rightTap(time: 5_000_000_000)
            try require(h.submitted == ["so  "] && h.text.isEmpty, "Right Command reached a submitted line")
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.text = "prompt $ "
            h.type("so"); h.key(" ", code: 49)
            h.rightTap()
            try require(h.text == "prompt $ 내 ", "Right Command waited for a completed-word model result")
            try await h.resolve("s"); try await h.resolve("so"); h.flushWake()
            try require(h.text == "prompt $ 내 ", "A pending boundary overwrote the manual completed word")
            h.input.reset()
        }
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA(); h.hostEditable = false
            // A nonactivating command panel owns the very first I; AX still names the old document.
            h.key("i", targetPID: h.pid + 1)
            try require(h.deliveredPhysical == ["i"] && h.outputEventCount == 0 && h.requests.isEmpty && h.errors.isEmpty,
                        "A keyboard owner different from the cached text field received synthesized input")
            let target = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: target, window: target, commands: .keyBindings), known: true)
            h.hostEditable = true; h.type("so")
            try await h.resolve("s"); try await h.resolve("내"); h.flushWake()
            try require(h.text == "내", "A command in another keyboard owner disabled subsequent normal typing")
            h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.type("chrome")
            try await h.resolve("c"); try await h.resolve("chrome")
            h.rightTap(); h.flushWake()
            try require(h.text == (try HangulComposer.compose("chrome")), "A ready result undid Right Command")
            h.type("s")
            try require(h.text == (try HangulComposer.compose("chromes")), "Typing after a manual switch lost the chosen language")
            h.input.reset()
        }
        for code: Int64 in [54, 55] {
            let h = Harness(); h.input.enableForQA(); h.type("so")
            h.modifier(code: code, down: true, time: 1_000_000_000)
            h.key("c", flags: .maskCommand)
            h.modifier(code: code, down: false, time: 1_100_000_000)
            try require(h.text == "so", "A Command shortcut also switched the word")
            try await h.resolve("s"); h.flushWake(); h.input.reset()
        }
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA(); h.type("so")
            h.modifier(down: true, time: 1_000_000_000)
            h.modifier(down: false, time: 1_050_000_000)
            try await Task.sleep(for: .milliseconds(300)); h.flushWake()
            try require(h.text == "내" && h.feedbackShowCount == 0, "The real single-tap timer failed or opened candidates")
            try require(h.corrections.isEmpty, "A single Command tap saved a correction")
            try await h.resolve("s"); h.flushWake(); h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.type("so")
            h.modifier(down: true, time: 1_000_000_000)
            h.modifier(down: false, time: 1_600_000_000)
            try require(h.text == "so", "Holding right Command acted as a short tap")
            try await h.resolve("s"); try await h.resolve("so"); h.flushWake(); h.input.reset()
        }
        print("PASS right Command: current/completed-word toggle, exact reversal, manual override, Space preservation, Enter cancellation and Command chords")

        do {
            let h = Harness(); h.input.enableForQA(); h.type("so")
            h.modifier(down: true, time: 1_000_000_000)
            h.modifier(down: false, time: 1_050_000_000)
            try require(h.text == "so" && h.corrections.isEmpty, "The first tap changed or saved the text before double-tap detection")
            h.key("s")
            try require(h.text == (try HangulComposer.compose("sos")), "Typing waited for the double-tap interval or lost the single toggle")
            try await h.resolve("s"); h.flushWake(); h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.text = "prompt $ "; h.type("so")
            h.doubleRightTap()
            try require(h.text == "prompt $ so", "Double tapping performed a single-tap toggle")
            try await h.waitForFeedback()
            try require(h.feedback.contains("내") && h.feedback.contains("so"), "The original engine candidates were not offered")
            try require(!h.focusChecks.usedMainThread, "Feedback AX work ran in the key callback")
            try require(h.feedbackBounds == CGRect(x: 321, y: 456, width: 1, height: 20), "The candidate panel did not receive the caret bounds")
            let number = h.feedback.firstIndex(of: "내")! + 1
            h.key(String(number))
            try await h.waitForWake(); h.flushWake()
            for _ in 0..<100 where h.corrections.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
            try require(h.text == "prompt $ 내" && h.corrections.count == 1 && h.corrections[0].0.text == "so",
                        "Selecting a candidate failed to replace exactly the owned word or retain the rejected reading")
            h.key(" ", code: 49)
            try await h.resolve("s"); try await h.resolve("so"); h.flushWake()
            try require(h.text == "prompt $ 내 " && h.errors.isEmpty, "An old model result undid the chosen correction")
            h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.type("so"); h.key(" ", code: 49); h.key(" ", code: 49)
            h.doubleRightTap(); try await h.waitForFeedback()
            let index = h.feedback.firstIndex(of: "내  ")!
            h.input.chooseFeedback(index)
            try await h.waitForWake(); h.flushWake()
            try require(h.text == "내  ", "Candidate selection lost completed-word trailing spaces")
            try await h.resolve("s"); try await h.resolve("so"); h.flushWake(); h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.type("so"); h.doubleRightTap()
            try await h.waitForFeedback(); h.key("", code: 53)
            try require(h.feedback.isEmpty && h.text == "so" && h.corrections.isEmpty, "Esc changed or learned the word")
            h.doubleRightTap(); try await h.waitForFeedback()
            h.input.chooseFeedback(h.feedback.firstIndex(of: "내")!)
            try await h.waitForWake()
            h.key("s"); h.flushWake()
            try require(h.text == "sos" && h.feedback.isEmpty && h.corrections.isEmpty, "A queued selection rewrote subsequent typing")
            try await h.resolve("s"); try await h.resolve("sos"); h.flushWake(); h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.type("so"); h.doubleRightTap(); h.key("\r", code: 36)
            try await Task.sleep(for: .milliseconds(20)); h.flushWake()
            try require(h.feedbackShowCount == 0 && h.submitted == ["so"], "A candidate panel crossed Enter")
            try await h.resolve("s"); h.flushWake(); h.input.reset()
        }
        print("PASS double right Command: original candidates, no intermediate toggle, selection/learning, suffix preservation, Esc and stale-selection cancellation; typing never waits")

        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA(); h.hostEditable = false
            h.key("", code: 122) // F1 is a function key, not an application-specific exception.
            h.input.updateRoute(nil, known: true)
            h.type("ka"); h.key("", code: 53)
            try require(h.deliveredPhysical == ["", "k", "a", ""] && h.outputEventCount == 0,
                        "A non-text command sequence was consumed or synthesized")
            try require(h.errors.isEmpty && h.input.enabled && h.requests.isEmpty,
                        "A normal non-text route stopped the engine or started the model")
            h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.type("so")
            let count = h.outputEventCount
            let function = CGEvent(keyboardEventSource: nil, virtualKey: 120, keyDown: true)!
            // A consuming upstream handler can hide the opener from the converter.
            h.input.observeCommand(.keyDown, function)
            function.type = .keyUp; h.input.observeCommand(.keyUp, function)
            try await h.resolve("s"); h.flushWake()
            try require(h.text == "so" && h.outputEventCount == count && h.errors.isEmpty && h.input.enabled,
                        "A command opener consumed upstream left an active late correction")
            h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.input.updateRoute(nil, known: false)
            h.type("s")
            let target = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: target, window: target, commands: .keyBindings), known: true)
            h.input.beginRouteCheck()
            h.type("o")
            h.input.updateRoute(.init(pid: h.pid, field: target, window: target, commands: .keyBindings), known: true)
            try require(h.text == "so" && h.outputEventCount == 0, "Route discovery converted the middle of a passed-through word")
            h.key(" ", code: 49); h.type("so")
            try await h.resolve("s"); try await h.resolve("내"); h.flushWake()
            try require(h.text == "so 내" && h.errors.isEmpty && h.input.enabled,
                        "Normal typing did not resume at the next word after route discovery")
            h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA(); h.focusChecks.textEligible = false
            h.type("so"); try await h.settle(); h.flushWake()
            try require(h.errors.isEmpty && h.input.enabled && h.requests.isEmpty && h.text == "so",
                        "A late non-text focus result became a fatal model error")
            h.input.reset()
        }
        print("PASS generic input routing in both sources: non-text keys pass unchanged, no model/popup/stop; command openers cancel late work; unknown routes never retain keys or split a word")

        do {
            let h = Harness(); h.input.enableForQA()
            h.focusChecks.textEligible = false; h.focusChecks.blockFirstCapture(); h.type("so")
            for _ in 0..<100 where h.focusChecks.captureCount == 0 { try await Task.sleep(for: .milliseconds(2)) }
            try require(h.focusChecks.captureCount > 0, "The delayed route inspection did not start")
            h.input.reset(); h.focusChecks.textEligible = true; h.type("chrome")
            h.focusChecks.releaseCapture(); try await h.waitForRequest()
            try require(h.requests[0].0.raw == "chrome", "An old non-text inspection suppressed the latest normal word")
            try await h.resolve("chrome"); h.flushWake(); h.input.reset()
        }
        print("PASS delayed non-text route result: latest normal word is scheduled after invalidation with no retained key")
        do {
            let h = Harness(); h.input.enableForQA(); h.focusChecks.failsAX = true
            h.type("so"); try await h.settle(); h.flushWake()
            try require(h.input.enabled && h.errors.isEmpty && h.requests.isEmpty, "An AX route error stopped the engine or started a decision")
            let count = h.outputEventCount
            let refreshes = h.routeRefreshes
            h.type("ka")
            try require(h.outputEventCount == count && h.deliveredPhysical == ["k", "a"], "Keys were retained after an AX route error")
            try require(h.routeRefreshes > refreshes, "New typing did not recheck the input field after an AX route error")
            h.input.reset()
        }
        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            h.focusChecks.failsAX = true
            h.type("d"); try await h.settle()
            let refreshes = h.routeRefreshes
            h.focusChecks.failsAX = false
            h.type("kssud")
            try require(h.routeRefreshes > refreshes, "Typing after secure login did not request a fresh route")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await h.resolve("안녕"); h.flushWake()
            try require(h.text == "안녕" && h.input.enabled && h.errors.isEmpty,
                        "Typing did not resume Hangul conversion after an AX route error")
            h.input.reset()
        }
        print("PASS AX routing failure: no retained keys; a new key rechecks the route and resumes Hangul in native/Direct")

        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            let monitor = InputRouteMonitor(sourceID: "QA", checking: {}, changed: { _, _, _ in })
            let field = AXUIElementCreateApplication(h.pid)
            let target = DirectFocus(pid: h.pid, field: field, window: field, commands: .keyBindings)
            monitor.menuOpenedForQA()
            h.input.updateRoute(monitor.targetForQA(target), known: true)
            h.type("so")
            try require(h.text == "so" && h.outputEventCount == 0, "An open menu allowed text conversion")
            h.input.reset(); h.text = ""
            // A source/password transition can omit the matching menu-closed notification.
            monitor.resume()
            h.input.updateRoute(monitor.targetForQA(target), known: true)
            h.type("so")
            try require(h.text == "내", "A stale menu state blocked Hangul typing after input-source restoration")
            try await h.resolve("s"); try await h.resolve("내"); h.flushWake()
            try require(h.text == "내" && h.input.enabled && h.errors.isEmpty,
                        "The resumed route did not keep Hangul conversion active")
            h.input.reset()
        }
        print("PASS native/Direct source restoration clears a stale menu gate and resumes real composition/output")

        for native in [false, true] {
            let h = Harness(nativeMode: native); h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            let monitor = InputRouteMonitor(sourceID: "QA", checking: {}, changed: { _, _, _ in })
            let field = AXUIElementCreateApplication(h.pid)
            var search = DirectFocus(pid: h.pid, field: field, window: nil, commands: .keyBindings)
            search.isMenuInput = true
            monitor.menuOpenedForQA()
            h.input.updateRoute(monitor.targetForQA(search), known: true)
            h.type("dkssud")
            try require(h.text == "안녕", "A focused menu search field passed Hangul keys through unchanged")
            try await h.resolve("d"); try await h.resolve("안녕"); h.flushWake()
            try require(h.text == "안녕" && h.errors.isEmpty && h.input.enabled,
                        "Menu search conversion stopped after its model decision")
            h.input.updateRoute(monitor.targetForQA(nil), known: true)
            let count = h.outputEventCount
            h.type("ka")
            try require(h.text == "안녕ka" && h.outputEventCount == count,
                        "Leaving the menu editor converted menu navigation keys")
            h.input.reset()
        }
        print("PASS native/Direct menu search converts Hangul; ordinary menu navigation and the editor behind the menu stay blocked")

        for live in [false, true] {
            let h = Harness(nativeMode: true); h.input.enableForQA()
            h.input.configure(live: live, fixedEnglish: live ? nil : false)
            h.focusChecks.blockFirstCapture()
            h.type("chrome"); h.key(" ", code: 49); h.type("claude"); h.key("\r", code: 36)
            let expected = live ? "chrome claude" : try HangulComposer.compose("chrome") + " " + HangulComposer.compose("claude")
            try require(h.submitted == [expected], "Native typing waited for focus/model work or swallowed Return")
            h.focusChecks.releaseCapture()
            try await h.resolve("c"); h.flushWake()
            try require(h.text.isEmpty && h.errors.isEmpty && !h.focusChecks.usedMainThread, "A native late result crossed Return or queried AX in the key callback")
            h.input.reset()
        }
        do {
            let h = Harness(nativeMode: true); h.input.enableForQA()
            h.input.configure(live: false, fixedEnglish: false)
            h.type("chrome"); try await h.resolve("c"); try await h.resolve("chrome"); h.flushWake()
            try require(h.text == (try HangulComposer.compose("chrome")), "Basic mode stopped using its configured preview")
            h.key("\r", code: 36)
            try require(h.submitted == ["chrome"] && h.errors.isEmpty, "Basic Return did not use an already prepared decision immediately")
            h.input.reset()
        }
        print("PASS native source in live/basic modes: suspended AX/model never retains Space, later keys or Return; basic preview and cached Return decision preserved")

        // A suspended model must not withhold Space, later letters, punctuation, or Enter.
        do {
            let h = Harness(); h.input.enableForQA()
            h.type("dkssud"); h.key(" ", code: 49); h.type("claude"); h.key(".", code: 47)
            try require(h.text == "dkssud claude.", "Typing waited for a suspended model")
            h.key("\r", code: 36)
            try require(h.submitted == ["dkssud claude."] && h.text.isEmpty, "Enter was retained or duplicated")
            try await h.resolve("d")
            h.flushWake()
            try require(h.submitted == ["dkssud claude."] && h.text.isEmpty && h.errors.isEmpty,
                        "A late correction crossed Enter")
        }
        // Space is already visible; a late correction must include the freshly typed suffix.
        do {
            let h = Harness(); h.input.enableForQA()
            h.type("dkssud"); h.key(" ", code: 49); h.type("claude")
            try require(h.text == "dkssud claude", "The next word waited behind Space")
            try await h.resolve("d")
            try await h.resolve("안녕")
            h.flushWake()
            try require(h.text == "안녕 claude", "A completed-word correction lost the current suffix")
            try await h.resolve("claude"); h.flushWake()
            h.key("\r", code: 36)
            try require(h.submitted == ["안녕 claude"] && h.errors.isEmpty, "Enter did not reach the host exactly once")
        }
        print("PASS suspended model: immediate Space, punctuation, later letters and Enter; late correction preserves current suffix")
        do {
            let h = Harness(); h.input.enableForQA()
            h.focusChecks.blockFirstCapture()
            h.type("chrome"); h.key(" ", code: 49); h.type("hello"); h.key("\r", code: 36)
            try require(h.submitted == ["chrome hello"], "Slow AX work blocked physical input")
            h.focusChecks.releaseCapture()
            try await h.resolve("c")
            try require(!h.focusChecks.usedMainThread, "AX capture or validation ran on the key event thread")
        }
        print("PASS slow AX capture: typing and Enter continue; focus checks run off the main/key thread")
        do {
            let h = Harness(); h.input.enableForQA()
            h.type("dkssud"); try await h.waitForRequest()
            h.input.reset(); h.type("chrome")
            try require(h.requests.count == 1, "Reset queued a second model job behind a suspended job")
            try await h.resolve("d")
            try await h.waitForRequest()
            try require(h.requests[0].0.raw == "chrome", "A stale job prevented the newest word from being scheduled")
            try await h.resolve("chrome"); h.flushWake()
            try require(h.text == "dkssudchrome" && h.errors.isEmpty, "A canceled result changed the newer input")
            h.input.reset()
        }
        do {
            let h = Harness(); h.input.enableForQA()
            h.type("dkssud"); h.key(" ", code: 49)
            h.focusValid = false
            try await h.resolve("d")
            try require(h.text == "dkssud " && h.errors.isEmpty && h.input.enabled,
                        "A normal focus change edited text, stopped the engine or swallowed Space")
        }
        do {
            let h = Harness(); h.input.enableForQA()
            h.type("dkssud"); h.key(" ", code: 49)
            try await h.waitForRequest()
            h.requests.removeFirst().1.resume(throwing: DirectFailure(detail: "QA model failure"))
            try await h.settle()
            try require(h.errors.count == 1 && !h.input.enabled && h.text == "dkssud ",
                        "Model failure retried or withheld physical input")
        }
        print("PASS one in-flight job across resets; focus loss and model failure do not replay or withhold keys")

        do {
            let h = Harness(); h.input.enableForQA()
            for _ in 0..<100 {
                h.type("to go home"); h.key(" ", code: 49); h.key("\r", code: 36)
            }
            try require(h.submitted == Array(repeating: "to go home ", count: 100),
                        "A suspended worker delayed or lost stress input")
            let timings = h.keyDurations.sorted()
            print(String(format: "KEY_CALLBACK isolated suspended worker: events=%d p95=%.3fms max=%.3fms", timings.count,
                         timings[Int(Double(timings.count - 1) * 0.95)] * 1000, timings.last! * 1000))
            try await h.resolve("t")
            try require(h.text.isEmpty && h.errors.isEmpty, "A stress result crossed the last Enter")
        }

        for pressEnterBeforeResult in [false, true] {
            let h = Harness(); h.input.enableForQA(); h.text = "prompt $ "
            h.type("to"); h.key(" ", code: 49); h.key(" ", code: 49); h.type("go"); h.key(" ", code: 49)
            h.type("home"); h.key(" ", code: 49)
            try require(h.text == "prompt $ to  go home ", "Three completed words blocked ongoing typing")
            try await h.resolve("t")
            try await h.resolve("새"); h.flushWake()
            try require(h.text == "prompt $ 새  go home ", "The first late result damaged later completed words")
            try await h.resolve("해"); h.flushWake()
            if pressEnterBeforeResult { h.key("\r", code: 36) } else { h.type("chr") }
            try await h.resolve("home"); h.flushWake()
            if pressEnterBeforeResult {
                try require(h.submitted == ["prompt $ 새  해 home "] && h.text.isEmpty && h.errors.isEmpty,
                            "A late result edited a submitted line")
            } else {
                try require(h.text == "prompt $ 새  해 home chr" && h.errors.isEmpty,
                            "A later word changed the words before it, the double space, or the letters after it")
                try await h.resolve("chr"); h.flushWake()
            }
            h.input.reset()
        }
        print("PASS late word results: prompt, double space and current suffix preserved; earlier words stay; Enter cancels late edits")

        try languageChecks()
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hannyeong-direct-qa-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "HannyeongDirectEntityQA." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RegisteredEntitySettings(defaults: defaults)
        let runtime = try DirectRuntime(resources: resources, personalDirectory: directory,
                                        memory: CorrectionMemory(), entities: settings)
        _ = try await runtime.client.prepare()
        try await chatJamoChecks(runtime)
        try await switchedWordModelChecks(runtime)
        try await notionStandaloneCompoundBackspace(runtime)
        try await registeredEntityChecks(runtime, settings: settings)
        try await userEntityChecks(runtime, settings: settings, directory: directory,
                                   frequencies: WordFrequencies.load(resources.appendingPathComponent("rule-lexicon.json")))
        try staleDecisionCheck()
        for (keys, expected) in [("to go home", "새 해 home "),
                                  ("so todo list qhk", "내 todo list 봐 "),
                                  ("so todo list", "내 todo list "),
                                  ("togo qhr aksgdl qkedmtpdy", "새해 복 많이 받으세요 "),
                                  ("Let's go home", "Let's go home ")] {
            // Alphabetic tokens exercise the same model path as the tap.
            // Apostrophes are delivered as separate boundaries below.
            var session = DirectSession(), host = ""
            for character in keys + " " {
                if character.isASCII && character.isLetter {
                    apply(try session.append(String(character)), to: &host)
                } else if !session.raw.isEmpty {
                    host += String(character)
                    session.beginBoundary(String(character))
                    let request = session.snapshot
                    guard case .boundary(let result) = try await runtime.decide(request) else {
                        throw DirectFailure(detail: "The real model did not resolve the word boundary")
                    }
                    guard let edit = try session.finish(result, for: request) else {
                        throw DirectFailure(detail: "The real model boundary went stale without input")
                    }
                    apply(edit, to: &host)
                } else {
                    session.recordSeparator(String(character))
                    host += String(character)
                }
            }
            print("MODEL_CONTINUATION \(keys) -> \(host)")
            try require(host == expected, "Real model continuation differed: \(keys) -> \(host)")
        }
        for (raw, before) in [("dkssud", ""), ("claude", ""), ("chrome", ""), ("gksrmf", ""), ("githubdp", ""), ("to", "Let's "),
                              ("qzxgkrh", ""), ("gptqzx", ""), ("gksrmfgptgkrh", ""), ("tla", ""),
                              ("fh", "tla +"), ("fh", "한글tla+"), ("fh", "tla+ ")] {
            let request = DirectSession.Snapshot(revision: 1, raw: raw, before: before)
            let direct = try await runtime.decide(request)
            let candidates = try CandidateBuilder.candidates(for: raw, includeSplits: true)
            let original = try await runtime.client.decide(raw: raw, before: before, candidates: candidates)
            try require(direct == .live(try .init(text: original.predicted, raw: raw)), "The direct prototype changed the existing model decision")
            if raw == "dkssud" { try require(direct == .live(try .init(text: "안녕", raw: raw)), "Existing model Korean sanity case failed") }
            if raw == "claude" || raw == "chrome" { try require(direct == .live(try .init(text: raw, raw: raw)), "Existing model English sanity case failed") }
        }
        print("PASS existing model/candidate preservation: same decisions for ordinary words and non-entity contexts")

        let correction = DirectSession.FeedbackTarget(revision: 1, raw: "so", before: "typing ", text: "so", separator: " ")
        try await runtime.correct(correction, preferred: "내")
        let correctionsURL = directory.appendingPathComponent("corrections.json")
        let saved = try JSONDecoder().decode(CorrectionMemory.self, from: Data(contentsOf: correctionsURL))
        try require(saved.entries.last?.scope == .always, "The Direct correction was not saved with always scope")
        let attributes = try FileManager.default.attributesOfItem(atPath: correctionsURL.path)
        try require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "The correction file permissions changed")
        let decision = try await runtime.decide(.init(revision: 2, raw: "so", before: "another context "))
        try require(decision == .live(try .init(text: "내", raw: "so")), "The runtime ignored the new correction in another context")
        print("PASS always correction: temporary private memory, permissions, model update and cross-context decision")

        // The integrated mode and the settings browser use the very same store and worker.
        let store = CorrectionStore(url: correctionsURL)
        let integrated = DirectRuntime(client: runtime.client,
            frequencies: try WordFrequencies.load(resources.appendingPathComponent("rule-lexicon.json")),
            correctionsURL: store.url, memory: try store.load(), entities: settings)
        let koreanChrome = try HangulComposer.compose("chrome")
        let target = DirectSession.FeedbackTarget(revision: 1, raw: "chrome", before: "shared settings ", text: "chrome", separator: "")
        try await integrated.correct(target, preferred: koreanChrome)
        let entry = try store.load().entries.first { $0.raw == "chrome" }!
        try require(entry.preferred == koreanChrome, "The settings store cannot see experimental-mode learning")
        let contextual = try await store.changeScope(of: entry, to: .context, local: runtime.client)
        let result = try await integrated.decide(.init(revision: 2, raw: "chrome", before: "shared settings "))
        try require(result == .live(try .init(text: koreanChrome, raw: "chrome")), "The experimental engine ignored the contextual correction")
        try require(try store.load().preferred(raw: "chrome", before: "another context ") == nil,
                    "Changing the scope left an always correction in the settings store")
        _ = try await runtime.client.forget([contextual])
        try store.remove(contextual)
        let removed = try await integrated.decide(.init(revision: 3, raw: "chrome", before: "another context "))
        try require(removed == .live(try .init(text: "chrome", raw: "chrome")), "Deleting a shared correction left a cached forced reading")
        print("PASS shared correction management: learning visible, scope change applied, deletion removes memory and personal adjustment")
    }
    @MainActor static func processEventTapRecoveryChecks() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for options in [CGEventTapOptions.defaultTap, .listenOnly] {
            let observer = options == .listenOnly
            guard let tap = CGEvent.tapCreateForPid(pid: getpid(), place: .tailAppendEventTap, options: options,
                eventsOfInterest: 1 << CGEventType.keyDown.rawValue,
                callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil) else {
                throw DirectFailure(detail: "QA could not create its process-local event tap (options=\(options.rawValue))")
            }
            defer { CFMachPortInvalidate(tap) }
            let h = Harness(nativeMode: true)
            h.focusChecks.hostBundleID = "com.kakao.KakaoTalkMac"
            h.input.enableForQA(keyboardTap: observer ? nil : tap, observerTap: observer ? tap : nil)
            h.input.clientOwnedPID = h.pid
            h.input.setNativeClientOwner(.kakaoTalk)
            let disabled = CGEvent(source: nil)!
            disabled.type = .tapDisabledByTimeout
            for _ in 0..<2 {
                CGEvent.tapEnable(tap: tap, enable: false)
                try require(!CGEvent.tapIsEnabled(tap: tap), "QA did not disable its real event tap")
                if observer { h.input.observeCommand(disabled.type, disabled) }
                else { _ = h.input.receive(h.proxy, disabled.type, disabled) }
                try require(CGEvent.tapIsEnabled(tap: tap) && h.input.enabled && h.errors.isEmpty,
                            "The timeout stopped typing instead of re-enabling the tap")
                let previous = h.text
                h.type("dkssud")
                try require(h.text == previous + "안녕", "Hangul did not compose after the timeout")
            }
            CGEvent.tapEnable(tap: tap, enable: false)
            disabled.type = .tapDisabledByUserInput
            if observer { h.input.observeCommand(disabled.type, disabled) }
            else { _ = h.input.receive(h.proxy, disabled.type, disabled) }
            try require(!CGEvent.tapIsEnabled(tap: tap) && !h.input.enabled && h.errors.count == 1,
                        "A tap disabled by user input should remain stopped")
        }
        print("PASS real process-local keyboard/observer taps resume and compose Hangul after timeout; user-disabled taps remain stopped")
    }

    @MainActor static func eventTapRecoveryChecks() async throws {
        guard let port = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil) else {
            throw DirectFailure(detail: "QA could not create its isolated Mach port")
        }
        defer { CFMachPortInvalidate(port) }
        for observer in [false, true] {
            let h = Harness(nativeMode: true)
            h.input.enableForQA()
            let disabled = CGEvent(source: nil)!
            disabled.type = .tapDisabledByTimeout
            if observer { h.input.observeCommand(disabled.type, disabled) }
            else { _ = h.input.receive(h.proxy, disabled.type, disabled) }
            try require(!h.input.enabled && h.errors.count == 1,
                        "A disabled tap did not stop typing and report the failure")
            h.key("x")
            try require(h.text == "x" && h.outputEventCount == 0, "Stopped typing consumed or rewrote a key")
            h.text = ""

            var enabled = false
            var enables = 0
            let resume = {
                try DirectInputTap.resumeEventTap(port, failure: "QA tap cannot resume", isEnabled: { _ in enabled },
                    enable: { _, value in enabled = value; enables += 1 })
            }
            try resume()
            try require(enabled && enables == 1, "Reselecting the source did not re-enable the disabled tap")
            try resume()
            try require(enables == 1, "An already enabled tap was unnecessarily restarted")
            h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            h.input.beginRouteCheck()
            h.type("dkssud")
            let field = AXUIElementCreateApplication(h.pid)
            h.input.updateRoute(.init(pid: h.pid, field: field, window: field, commands: .keyBindings), known: true)
            try await h.resolve("안녕"); h.flushWake()
            try require(h.input.enabled && h.text == "안녕" && h.errors.count == 1,
                        "Typing did not resume after tap recovery")
            h.input.reset()
        }
        var rejected = false
        do {
            try DirectInputTap.resumeEventTap(port, failure: "QA re-enable rejected", isEnabled: { _ in false }, enable: { _, _ in })
        } catch let failure as DirectFailure {
            rejected = failure.detail == "QA re-enable rejected"
        }
        try require(rejected, "A failed tap re-enable was silently accepted")
        print("PASS disabled keyboard/observer tap recovery: stop, explicit resume, Hangul typing, active tap unchanged, re-enable failure reported (mock tap state)")
    }

    @MainActor static func savePanelFocusChecks() async throws {
        let field = AXUIElementCreateApplication(21001)
        let otherField = AXUIElementCreateApplication(21002)
        let window = AXUIElementCreateApplication(21003)
        let otherWindow = AXUIElementCreateApplication(21004)
        let missing = try DirectFocus.inputWindow(for: field, read: { _, name in
            precondition(name == kAXWindowAttribute)
            return (.noValue, nil)
        })
        let filename = DirectFocus(pid: 2764, field: field, window: missing, commands: .keyBindings)
        try require(filename.matches(.init(pid: 2764, field: field, window: nil, commands: .keyBindings)),
                    "A save filename field without AXWindow could not retain its route")
        try require(!filename.matches(.init(pid: 2764, field: otherField, window: nil, commands: .keyBindings)),
                    "A missing AXWindow allowed a correction to cross input fields")
        try require(!filename.matches(.init(pid: 2765, field: field, window: nil, commands: .keyBindings)),
                    "A missing AXWindow allowed a correction to cross processes")
        let present = try DirectFocus.inputWindow(for: field, read: { _, _ in (.success, window) })
        let ordinary = DirectFocus(pid: 2764, field: field, window: present, commands: .keyBindings)
        try require(!filename.matches(ordinary), "A window identity change retained an old route")
        try require(ordinary.matches(.init(pid: 2764, field: field, window: window, commands: .keyBindings)),
                    "An ordinary window lost its existing route identity")
        try require(!ordinary.matches(.init(pid: 2764, field: field, window: otherWindow, commands: .keyBindings)),
                    "A correction crossed window identities")
        for status in [AXError.cannotComplete, .attributeUnsupported] {
            do {
                _ = try DirectFocus.inputWindow(for: field, read: { _, _ in (status, nil) })
                throw DirectFailure(detail: "A real AX failure was treated as an absent window")
            } catch is DirectFocus.RouteError {}
        }
        do {
            _ = try DirectFocus.inputWindow(for: field, read: { _, _ in (.success, "invalid" as CFString) })
            throw DirectFailure(detail: "A malformed AXWindow was accepted as a route")
        } catch is DirectFocus.RouteError {}
        let group = AXUIElementCreateApplication(21005)
        let sheet = AXUIElementCreateApplication(21006)
        let roles = [CFHash(field): kAXTextFieldRole, CFHash(group): kAXSplitGroupRole, CFHash(sheet): kAXSheetRole,
                     CFHash(window): kAXWindowRole]
        let parents = [CFHash(field): group, CFHash(group): sheet, CFHash(sheet): window]
        let containingSheet = try DirectFocus.inputSheet(for: field, read: { node, name in
            if name == kAXRoleAttribute { return roles[CFHash(node)]! as CFString }
            return parents[CFHash(node)]
        })
        try require(containingSheet.map { CFEqual($0, sheet) } == true,
                    "The observed filename/split-group/sheet hierarchy did not identify its sheet")
        try require(try DirectFocus.inputSheet(for: window, read: { _, _ in kAXWindowRole as CFString }) == nil,
                    "An ordinary window was classified as a hosted sheet")
        var proxy = DirectFocus(pid: 715, field: field, window: nil, commands: .keyBindings)
        proxy.sheet = sheet
        proxy.keyboardTargets = [2764]
        try require(proxy.acceptsKeyboardTarget(2764) && proxy.acceptsKeyboardTarget(715),
                    "The host's sheet rejected its declared AppKit keyboard transport")
        try require(!proxy.acceptsKeyboardTarget(9999) && !ordinary.acceptsKeyboardTarget(715),
                    "A keyboard PID mismatch outside the declared sheet transport was accepted")
        var changedSheet = proxy
        changedSheet.sheet = otherWindow
        try require(!proxy.matches(changedSheet), "A cached edit crossed hosted sheet identities")
        do {
            _ = try DirectFocus.inputSheet(for: field, read: { _, _ in throw DirectFocus.RouteError(detail: "QA AX failure") })
            throw DirectFailure(detail: "A sheet inspection error was ignored")
        } catch is DirectFocus.RouteError {}
        for native in [false, true] { for remote in [false, true] {
            let h = Harness(nativeMode: native)
            h.focusChecks.hasWindow = false
            h.focusChecks.usesRemoteSheet = remote
            h.input.enableForQA()
            let filenameField = AXUIElementCreateApplication(h.pid)
            var filenameRoute = DirectFocus(pid: remote ? h.pid + 1 : h.pid, field: filenameField,
                                            window: missing, commands: .keyBindings)
            if remote {
                filenameRoute.sheet = AXUIElementCreateApplication(h.pid + 2)
                filenameRoute.keyboardTargets = [Int64(h.pid)]
            }
            h.input.updateRoute(filenameRoute, known: true)
            h.type("s"); try await h.resolve("s"); h.flushWake()
            h.type("o"); try await h.resolve("내"); h.flushWake()
            try require(h.text == "내", "A filename route without AXWindow blocked automatic conversion")
            let outputBeforeReversal = h.outputEventCount
            h.rightTap()
            try require(h.text == "so" && h.errors.isEmpty, "A filename route without AXWindow blocked right Command")
            if native && remote {
                try require(h.nativeSheetReplacements == 1 && h.outputEventCount == outputBeforeReversal,
                            "The native save-field reversal still emitted character-selection events")
                h.failsNativeSheetReplacement = true
                h.rightTap(time: 2_000_000_000)
                try require(h.errors.count == 1 && !h.input.enabled && h.text == "so" && h.outputEventCount == outputBeforeReversal,
                            "A failed native replacement used another output path or changed the filename")
            }
            h.input.reset()
        } }
        do {
            let h = Harness(nativeMode: true)
            h.input.enableForQA()
            let field = AXUIElementCreateApplication(h.pid)
            var ordinarySheet = DirectFocus(pid: h.pid, field: field, window: nil, commands: .keyBindings)
            ordinarySheet.sheet = AXUIElementCreateApplication(h.pid + 2)
            ordinarySheet.keyboardTargets = [Int64(h.pid + 3)]
            h.input.updateRoute(ordinarySheet, known: true)
            h.type("so"); h.rightTap()
            try require(h.text == "내" && h.nativeSheetReplacements == 0 && h.errors.isEmpty,
                        "A normal app-owned sheet was sent to the AppKit save-field replacement")
            h.input.reset(); try await h.resolve("s")
        }
        print("PASS save filename/hosted sheet: missing AXWindow, AppKit keyboard transport, automatic conversion/right Command, native reversal without selection events, ordinary sheets unchanged, foreign PID and changed field/window/sheet rejection, AX errors propagate")
    }

    /// PER-70: System Settings' "menu title" field belongs to the Keyboard pane's extension process.
    /// It takes inserted text but ignores Shift-Left, so replacing a word by keys alone appends to it.
    @MainActor static func settingsPaneChecks() async throws {
        defer { SettingsPane.restoreInPlaceEditingForQA() }
        let extensions = "/System/Library/ExtensionKit/Extensions"
        let pane = URL(fileURLWithPath: "\(extensions)/KeyboardSettings.appex")
        let bundles = [
            "com.apple.Keyboard-Settings.extension": pane,
            "qa.settings.intents": URL(fileURLWithPath: "\(extensions)/KeyboardSettingsIntents.appex"),
            "qa.other.extension": URL(fileURLWithPath: "/Applications/Other.app/Contents/Extensions/KeyboardSettings.appex"),
            "com.apple.systempreferences": URL(fileURLWithPath: "/System/Applications/System Settings.app"),
        ]
        func point(_ bundle: URL) -> String? {
            bundle.lastPathComponent == "KeyboardSettingsIntents.appex" ? "com.apple.appintents-extension" : "com.apple.Settings.extension.ui"
        }
        func isPane(_ bundle: URL?) -> Bool { SettingsPane.contains(bundle: bundle, extensionPoint: point) }
        try require(isPane(pane) && !isPane(nil), "A System Settings pane extension was not recognised")
        for (id, bundle) in bundles where bundle != pane {
            try require(!isPane(bundle), "\(id) was taken for a System Settings pane")
        }
        let running: [(pid: pid_t, bundle: URL?)] = [(501, bundles["com.apple.systempreferences"]), (502, pane),
                                                     (503, bundles["qa.settings.intents"]), (504, nil)]
        try require(SettingsPane.keyboardTargets(host: "com.apple.systempreferences", bundle: bundles["com.apple.systempreferences"],
                                                 running: { running }, isPane: isPane) == [502] &&
                    SettingsPane.keyboardTargets(host: "com.apple.TextEdit", bundle: nil, running: { running }, isPane: isPane).isEmpty,
                    "The pane processes of System Settings were not exactly its keyboard targets")
        // The Sharing pane shows Media Sharing from a service extension: accessibility reports the
        // library name field under the pane's process, and its keys go to the service's.
        let sharing = URL(fileURLWithPath: "\(extensions)/Sharing.appex")
        let service = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/AMPSharing.framework/Versions/A/PlugIns/SharingPrefsExtension.appex")
        func servicePoint(_ bundle: URL) -> String? { bundle == service ? "com.apple.preference.sharing.service" : point(bundle) }
        func isPaneOrService(_ bundle: URL?) -> Bool { SettingsPane.contains(bundle: bundle, extensionPoint: servicePoint) }
        let moved = URL(fileURLWithPath: "/Applications/Other.app/Contents/PlugIns/SharingPrefsExtension.appex")
        try require(isPaneOrService(service) &&
                    !SettingsPane.contains(bundle: moved, extensionPoint: { _ in "com.apple.preference.sharing.service" }) &&
                    !SettingsPane.contains(bundle: service, extensionPoint: { _ in "com.apple.Settings.extension.ui" }),
                    "The Sharing pane's service extension was not recognised exactly")
        let withService: [(pid: pid_t, bundle: URL?)] = running + [(505, sharing), (506, service)]
        try require(SettingsPane.keyboardTargets(host: "com.apple.Sharing-Settings.extension", bundle: sharing,
                                                 running: { withService }, isPane: isPaneOrService) == [502, 505, 506] &&
                    SettingsPane.keyboardTargets(host: "com.apple.TextEdit", bundle: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                                 running: { withService }, isPane: isPaneOrService).isEmpty,
                    "A field owned by a pane's process did not take the keys of the pane's service")
        for real in [sharing, service, pane] where FileManager.default.fileExists(atPath: real.path) {
            try require(SettingsPane.contains(bundle: real), "\(real.lastPathComponent) on this Mac was not recognised")
        }
        let serviceID = "com.apple.preferences.sharing.SharingPrefsExtension"
        try require(!MarkedTextHost.contains(serviceID, bundleURL: { _ in service }) &&
                    MarkedTextHost.deletesWords(serviceID, bundleURL: { _ in service }),
                    "The Sharing pane's service left direct input while replacements still apply")
        let installed = "com.apple.Keyboard-Settings.extension"
        try require(!MarkedTextHost.contains(installed, bundleURL: { bundles[$0] }) &&
                    MarkedTextHost.deletesWords(installed, bundleURL: { bundles[$0] }),
                    "A pane that still takes replacements left direct input")

        enum Fault: CaseIterable { case none, late, selectionNotApplied, insertionAppends, outputLost }
        for native in [false, true] { for fault in Fault.allCases {
            SettingsPane.restoreInPlaceEditingForQA()
            let h = Harness(nativeMode: native)
            h.input.enableForQA()
            h.focusChecks.hostBundleID = "com.apple.systempreferences"
            h.focusChecks.keysGoToPaneProcess = true
            // The field never honours the keys other hosts are edited with.
            h.ignoresSelectionKeys = true
            h.ignoresSynthesizedBackspace = true
            switch fault {
            case .none: break
            case .late: h.outputDelay = .untilRead
            case .selectionNotApplied: h.ignoresAccessibilitySelection = true
            case .insertionAppends: h.insertionKeepsSelectedText = true
            case .outputLost: h.outputDelay = .forever
            }
            guard let route = try h.focusChecks.capture(h.pid) else { throw DirectFailure(detail: "QA focus has no text field") }
            try require(route.acceptsKeyboardTarget(Int64(h.pid)) && route.keyboardTargets.isEmpty,
                        "A pane process was not this field's keyboard target, or was taken for a save panel")
            h.input.updateRoute(route, known: true)
            h.type("r"); try await h.resolve("r"); h.flushWake()
            h.type("k"); try await h.resolve("가"); h.flushWake()
            switch fault {
            case .none, .late:
                h.type("s"); try await h.resolve("간"); h.flushWake()
                h.settleOutput()
                try require(h.text == "간" && h.errors.isEmpty && SettingsPane.editsInPlace,
                            "A pane field that takes replacements was left with \(h.text)")
                h.rightTap()
                h.settleOutput()
                try require(h.text == "rks" && h.errors.isEmpty, "Right Command did not turn the pane word back: \(h.text)")
                h.rightTap(time: 3_000_000_000)
                h.settleOutput()
                try require(h.text == "간" && SettingsPane.editsInPlace, "Right Command did not restore the pane word: \(h.text)")
            case .selectionNotApplied, .outputLost:
                // Nothing was replaced: the field keeps what it had and gets no more output.
                try require(!SettingsPane.editsInPlace && h.text == (fault == .outputLost ? "" : "rk") && h.errors.isEmpty && h.input.enabled,
                            "A selection that was not applied did not stop in-place editing: \(h.text)")
            case .insertionAppends:
                // The first replacement cannot be told from a good one until the next edit reads the caret.
                try require(h.text == "rk가" && SettingsPane.editsInPlace, "The appended replacement differs: \(h.text)")
                h.type("s")
                try require(!SettingsPane.editsInPlace && h.text == "rk가s" && h.errors.isEmpty && h.input.enabled,
                            "An appended replacement did not stop in-place editing: \(h.text)")
            }
            if !SettingsPane.editsInPlace {
                let output = h.outputEventCount, text = h.text
                try require(MarkedTextHost.contains(installed, bundleURL: { bundles[$0] }),
                            "A pane that lost a replacement does not compose through its input client")
                guard let fallback = try h.focusChecks.capture(h.pid) else { throw DirectFailure(detail: "QA focus has no text field") }
                for letter in "ek" {
                    // Accessibility keeps reporting the field between keys.
                    h.input.updateRoute(fallback, known: true)
                    h.type(String(letter))
                    try require("\(h.input.keyState)" == "target-mismatch", "The event tap composed a pane key after giving the field up")
                }
                h.flushWake()
                try require(h.outputEventCount == output && h.text == text + "ek" && h.errors.isEmpty,
                            "The event tap edited a pane field after giving it up: \(h.text)")
            }
            h.input.reset()
        } }

        // The pane field's own Backspace removes the last character of a word.
        SettingsPane.restoreInPlaceEditingForQA()
        let h = Harness(nativeMode: true)
        h.input.enableForQA()
        h.focusChecks.hostBundleID = "com.apple.systempreferences"
        h.focusChecks.keysGoToPaneProcess = true
        h.ignoresSelectionKeys = true
        h.ignoresSynthesizedBackspace = true
        guard let route = try h.focusChecks.capture(h.pid) else { throw DirectFailure(detail: "QA focus has no text field") }
        h.input.updateRoute(route, known: true)
        h.type("r"); try await h.resolve("ㄱ"); h.flushWake()
        let output = h.outputEventCount
        h.key("", code: 51)
        try require(h.text == "" && h.outputEventCount == output && SettingsPane.editsInPlace && h.errors.isEmpty,
                    "Backspace in a pane field left \(h.text)")
        h.input.reset()
        print("PASS System Settings pane fields: accessibility selects, inserted text replaces; late output awaited; an unapplied selection or an appended replacement hands the field to its input client")
    }

    /// iPhone Mirroring shows the iPhone's text field as a video frame: accessibility reports no text
    /// field there, so direct input finds no route and the keys would pass through as ABC.
    /// iPhone Mirroring: the word is committed, then the click and what followed it arrive in order.
    @MainActor static func remoteClickChecks() async throws {
        func mouse(_ type: CGEventType) -> CGEvent {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 7, y: 9), mouseButton: .left)!
        }
        let space = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true)!
        let h = Harness()
        h.input.enableForQA()
        h.input.updateRoute(nil, known: true)
        var releasedAtCommit: Int?
        h.commitForClick = { releasedAtCommit = h.released.count }
        for event in [mouse(.leftMouseDown), mouse(.leftMouseUp), space] {
            try require(h.input.receive(h.proxy, event.type, event) == nil && releasedAtCommit == nil,
                        "A click reached iPhone Mirroring before its word was committed")
        }
        for _ in 0..<1000 where h.released.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        try require(releasedAtCommit == 0 && h.released.map(\.type) == [.leftMouseDown, .leftMouseUp, .keyDown] &&
                    h.released[0].location == CGPoint(x: 7, y: 9), "The held click lost its order or place")
        for event in h.released {
            try require(h.input.receive(h.proxy, event.type, event) != nil, "A released event was held again")
        }
        // ⌘⌫ overtook the word it commits, so the iPhone deleted only that word and kept the line.
        let deleteLine = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true)!
        deleteLine.flags = .maskCommand
        h.released = []
        releasedAtCommit = nil
        try require(h.input.receive(h.proxy, .keyDown, deleteLine) == nil && releasedAtCommit == nil,
                    "Command-Backspace reached iPhone Mirroring before its word was committed")
        for _ in 0..<1000 where h.released.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        try require(releasedAtCommit == 0 && h.released.count == 1 && h.released[0].flags.contains(.maskCommand) &&
                    h.released[0].getIntegerValueField(.keyboardEventKeycode) == 51, "The held Command-Backspace changed")
        releasedAtCommit = nil
        try require(h.input.receive(h.proxy, .keyDown, space) != nil && releasedAtCommit == nil, "A plain key was held")
        h.released = []
        h.commitForClick = nil
        for event in [mouse(.leftMouseDown), mouse(.leftMouseUp), space, deleteLine] {
            try require(h.input.receive(h.proxy, event.type, event) != nil, "A click elsewhere was held")
        }
        try await Task.sleep(for: .milliseconds(100))
        try require(h.released.isEmpty && MarkedTextHost.missesClicks("com.apple.ScreenContinuity") &&
                    ["com.apple.TextEdit", "com.apple.freeform", "com.apple.iWork.Pages"].allSatisfy { !MarkedTextHost.missesClicks($0) },
                    "Clicks outside iPhone Mirroring changed")
        print("PASS a click or Command-Backspace in iPhone Mirroring follows its committed word; elsewhere both pass at once")
    }

    @MainActor static func remoteScreenChecks() throws {
        let mirroring = "com.apple.ScreenContinuity"
        let app = URL(fileURLWithPath: "/System/Applications/iPhone Mirroring.app")
        try require(MarkedTextHost.contains(mirroring, bundleURL: { _ in app }),
                    "iPhone Mirroring does not compose through its input client")
        // The iPhone deletes words itself, and what is typed on it is recorded only for a confirmed field.
        try require(MarkedTextHost.deletesWords(mirroring, bundleURL: { _ in app }) && !MarkedTextHost.isCanvasEditor(mirroring),
                    "iPhone Mirroring was taken for a game chat box or a canvas editor")
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        try require(!MarkedTextHost.contains("com.apple.TextEdit", bundleURL: { _ in textEdit }) &&
                    !MarkedTextHost.contains("com.apple.ScreenSharing", bundleURL: { _ in nil }),
                    "Another app left direct input")
        print("PASS iPhone Mirroring composes through its input client; other apps keep direct input")
    }

    /// Freeform edits a text box on its canvas, like iWork: the focused element is a bare AXScrollArea,
    /// so direct input finds no text field and passes every key through as ABC (PER-88).
    @MainActor static func freeformChecks() async throws {
        let h = Harness()
        h.input.enableForQA()
        let pid = h.pid
        var routeUpdates: [Bool] = []
        let monitor = InputRouteMonitor(sourceID: "QA", checking: { h.input.beginRouteCheck() }) { target, known, _ in
            if known { routeUpdates.append(target != nil) }
            h.input.updateRoute(target, known: known)
        }
        h.routeMonitor = monitor
        defer { monitor.stop(); h.routeMonitor = nil }
        monitor.startForQA { .init(pid: pid, target: nil, blocked: .notTextField(role: kAXScrollAreaRole)) }
        for _ in 0..<1500 where routeUpdates.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        h.type("dkssud")
        try require(routeUpdates == [false] && h.text == "dkssud" && h.outputEventCount == 0 && h.requests.isEmpty &&
                    "\(h.input.keyState)" == "no-text-route" && "\(monitor.routeCode)" == "not-a-text-field",
                    "Direct input did not leave a canvas as typed: \(h.text)")

        let freeform = "com.apple.freeform"
        let app = URL(fileURLWithPath: "/System/Applications/Freeform.app")
        try require(MarkedTextHost.contains(freeform, bundleURL: { _ in app }),
                    "Freeform does not compose through its input client, so its text boxes take only English")
        try require(MarkedTextHost.deletesWords(freeform, bundleURL: { _ in app }),
                    "Freeform was taken for a game chat box: Option-Backspace would delete past the line")
        try require(!MarkedTextHost.isCanvasEditor(freeform), "Words typed in Freeform would be recorded without a confirmed field")
        print("PASS Freeform's canvas gives direct input no text field, so it composes through its input client")
    }

    @MainActor static func nativeBackspaceChecks() async throws {
        for bundleID in ["com.kakao.KakaoTalkMac", "com.openai.codex", "notion.id"] {
            let editor = bundleID == "com.openai.codex" ? CachedSelectionTextView(frame: .zero) : nil
            editor?.clampsReplacementAtEnd = true
            editor?.commitsOnlyMarkedText = true
            let h = Harness(nativeMode: true, editor: editor)
            if bundleID == "com.openai.codex" {
                try h.focusOpenAI()
            } else {
                h.focusChecks.hostBundleID = bundleID
                h.input.enableForQA()
                if let owner = TypingEngine.clientOwner(for: bundleID) {
                    h.input.clientOwnedPID = h.pid
                    h.input.setNativeClientOwner(owner)
                } else {
                    h.input.updateRoute(try h.focusChecks.capture(h.pid), known: true)
                }
            }
            h.input.configure(live: true, fixedEnglish: false)
            h.text = "앞 "
            h.type("ajrdj"); h.key("T", flags: .maskShift); h.type("ekggg")
            try require(h.text == "앞 먹었닿ㅎㅎ", "\(bundleID) did not compose the fixture: \(h.text)")
            var seen: [String] = []
            for _ in 0..<5 {
                h.key("", code: 51)
                try await Task.sleep(for: .milliseconds(5))
                seen.append(h.text)
            }
            try require(seen == ["앞 먹었닿ㅎ", "앞 먹었닿", "앞 먹었다", "앞 먹었ㄷ", "앞 먹었"],
                        "\(bundleID) Backspace did not remove one trailing unit per press: \(seen)")
            h.type("djqhfrp")
            try require(h.text == "앞 먹었어볼게", "\(bundleID) did not compose the second fixture: \(h.text)")
            h.key("", code: 51)
            try await Task.sleep(for: .milliseconds(5))
            try require(h.text == "앞 먹었어볽", "\(bundleID) Backspace across two syllables lost text: \(h.text)")
            h.key("", code: 51); h.key("", code: 51); h.key("", code: 51); h.key("", code: 51)
            try await Task.sleep(for: .milliseconds(5))
            try require(h.text == "앞 먹었어" && h.ignoredEmptyNativeCommits == 0 && h.errors.isEmpty && h.input.enabled,
                        "\(bundleID) typing after Backspace left its owned caret: \(h.text)")
            try require(h.nativeHostDeletionResets == 0, "Owned Backspaces were treated as external deletions")
            h.input.reset()
            h.key("", code: 51)
            let expectedResets = bundleID == "notion.id" ? 1 : 0
            try require(h.nativeHostDeletionResets == expectedResets,
                        "\(bundleID) used the wrong caret anchor after a host Backspace")
        }
        print("PASS KakaoTalk, OpenAI and Notion Backspace removes one composing unit per press and typing resumes at the caret")
    }

    @MainActor static func clientCommandDeleteChecks() async throws {
        func deleteKey(_ h: Harness, down: Bool, flags: CGEventFlags, target: pid_t) throws {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: down)!
            event.timestamp = DispatchTime.now().uptimeNanoseconds
            event.flags = flags
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(target))
            event.keyboardSetUnicodeString(stringLength: 0, unicodeString: nil)
            h.input.observeCommand(event.type, event)
            try require(h.input.receive(h.proxy, event.type, event) != nil, "Command-Delete was consumed")
        }
        for releasedFlags: CGEventFlags in [[], .maskCommand] {
            let h = Harness(nativeMode: true)
            try h.focusOpenAI()
            h.key("d")
            try require(h.text == "ㅇ", "The foreign-event check did not start in Korean: \(h.text)")
            h.modifier(down: true, time: 1_000_000_000, targetPID: h.pid + 1)
            h.modifier(down: false, time: 1_050_000_000, targetPID: h.pid + 1)
            h.input.completeSingleTapForQA()
            h.flushWake()
            try require(h.text == "ㅇ", "Right Command in another app reversed the OpenAI word: \(h.text)")
            try deleteKey(h, down: true, flags: .maskCommand, target: h.pid + 1)
            try deleteKey(h, down: false, flags: releasedFlags, target: h.pid + 1)
            h.key("k")
            try require(h.text == "아", "Another app's Command-Delete interrupted Korean composition: \(h.text)")
            h.input.reset()
            try await h.resolve("d")
        }

        for (command, targeted): (Int64, Bool) in [(55, true), (54, true), (54, false)] {
            for commandReleasedFirst in [false, true] {
                let editor = CachedSelectionTextView(frame: .zero)
                editor.clampsReplacementAtEnd = true
                let h = Harness(nativeMode: true, editor: editor)
                let prefix = targeted ? "" : "📌 앞줄\n"
                h.text = prefix
                try h.focusOpenAI()
                h.type("dkssud")
                try require(h.text == prefix + "안녕", "OpenAI Command-Delete fixture did not start in Korean")
                h.modifier(code: command, down: true, time: 1_000_000_000)
                let target: pid_t = targeted ? h.pid : 0
                // The host deletes the line without forwarding this shortcut to IMK.
                try deleteKey(h, down: true, flags: .maskCommand, target: target)
                editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: "안녕".utf16.count))
                editor.deleteBackward(nil)
                try require(editor.string == prefix, "Host failed to clear the current line")
                h.editorClient.cachedSelection = NSRange(location: prefix.utf16.count, length: 0)
                if !commandReleasedFirst { try deleteKey(h, down: false, flags: .maskCommand, target: target) }
                h.modifier(code: command, down: false, time: 1_100_000_000)
                if commandReleasedFirst { try deleteKey(h, down: false, flags: [], target: target) }
                h.type("rksk")
                try require(h.text == prefix + "가나" && h.input.enabled && h.errors.isEmpty,
                            "OpenAI Command-Delete (command=\(command), command released first=\(commandReleasedFirst)) produced \(h.text.debugDescription), errors=\(h.errors)")
                h.input.reset()
                try await h.resolve("d")
            }
        }
        print("PASS OpenAI host Command-Delete leaves the next word in Korean for either Command key and release order")
        try await openAIRapidDeleteChecks()
    }

    @MainActor private static func openAIRapidDeleteChecks() async throws {
        let cases: [(name: String, prefix: String, deleteFlags: CGEventFlags, count: Int, selectAll: Bool)] = [
            ("select all, then Backspace", "", [], 1, true),
            ("seven Backspaces", "", [], 7, false),
            ("Option-Backspace", "가나 ", .maskAlternate, 1, false),
            ("Command-Backspace", "📌 앞줄\n", .maskCommand, 1, false)
        ]
        for editable in [true, false] {
            let editor = CachedSelectionTextView(frame: .zero)
            let h = Harness(nativeMode: true, editor: editor)
            h.focusChecks.textEligible = editable
            h.hostEditable = editable
            try h.focusOpenAI(confirmed: false)
            h.type("rksk")
            if editable {
                try require(h.text == "가나" && h.errors.isEmpty, "The first word in the OpenAI editor was \(h.text)")
            } else {
                try require(h.text.isEmpty && h.deliveredPhysical.joined() == "rksk" && h.outputEventCount == 0,
                            "Cold input outside an OpenAI editor generated text or consumed a key")
            }
        }
        try openAIVirtualKeyboardChecks()
        var failures: [String] = []
        for test in cases {
            for targeted in [true, false] {
                let label = "\(test.name), \(targeted ? "targeted HID event" : "untargeted HID event")"
                let editor = CachedSelectionTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 160))
                editor.clampsReplacementAtEnd = true
                editor.commitsOnlyMarkedText = true
                let h = Harness(nativeMode: true, editor: editor)
                h.text = test.prefix
                try h.focusOpenAI()
                h.observerTargetPID = targeted ? h.pid : 0
                h.virtualKeyboardSource = CGEventSource(stateID: .privateState)!
                h.type("dkssud")
                try require(h.text == test.prefix + "안녕", "\(label) failed to compose its initial word")
                if test.selectAll {
                    h.key("a", flags: .maskCommand)
                    try require(editor.selectedRange() == NSRange(location: 0, length: 2), "\(label) did not select 안녕")
                }
                let beforeDelete = editor.selectedRange()
                for _ in 0..<test.count {
                    h.key("", code: 51, flags: test.deleteFlags)
                }
                try require(h.text == test.prefix, "\(label) left \(h.text.debugDescription) before retyping")

                // IMK may still report the old caret after the host's delete or after the first new letter.
                h.editorClient.cachedSelection = test.deleteFlags.isEmpty ? editor.selectedRange() : beforeDelete
                h.key("r")
                if !test.deleteFlags.isEmpty { h.editorClient.cachedSelection = nil }
                h.key("k")
                h.editorClient.cachedSelection = nil
                h.type("sk dkssud")
                let expected = test.prefix + "가나 안녕"
                let caret = editor.selectedRange()
                if h.text != expected || caret != NSRange(location: expected.utf16.count, length: 0) || !h.input.enabled || !h.errors.isEmpty || h.nativeReplacements != 0 {
                    failures.append("\(label): expected \(expected.debugDescription), got \(h.text.debugDescription), selection=\(caret), enabled=\(h.input.enabled), errors=\(h.errors.map(\.localizedDescription))")
                }
                if h.text == expected {
                    h.key("", code: 51)
                    await withCheckedContinuation { ready in DispatchQueue.main.async { ready.resume() } }
                    let afterBackspace = h.text
                    h.key("d")
                    if afterBackspace != test.prefix + "가나 안녀" || h.text != expected {
                        failures.append("\(label): Backspace then d gave \(afterBackspace.debugDescription) then \(h.text.debugDescription)")
                    }
                }
                h.input.reset()
                try await h.resolve("d")
            }
        }
        try require(failures.isEmpty, failures.joined(separator: "\n"))
        print("PASS OpenAI rapid delete and retype leaves 가나 안녕 at the caret after selection, repeated Backspace, word and line deletion")
    }

    @MainActor private static func openAIVirtualKeyboardChecks() throws {
        let source = CGEventSource(stateID: .privateState)!
        for (code, payload): (CGKeyCode, String?) in [(15, nil), (40, nil), (1, nil), (49, nil), (15, "r"), (15, "한"), (0, "회의록 📌")] {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
                event.flags = []
                if let payload {
                    let units = Array(payload.utf16)
                    units.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                }
                let original = KeyboardOutput.text(event)
                try require(event.getIntegerValueField(.eventSourceUnixProcessID) > 0 && !original.isEmpty,
                            "Quartz did not construct a producer event with Unicode")
                try require(KeyboardInput.isSoftwareText(event, distinguishVirtualKeys: true) == (payload != nil),
                            "Wrong Unicode origin for key \(code), down=\(down), payload=\(String(describing: payload))")
                try require(KeyboardInput.isSoftwareText(event), "The default keyboard policy admitted a producer key")
                try require(event.getIntegerValueField(.keyboardEventKeycode) == Int64(code) && KeyboardOutput.text(event) == original,
                            "Classifying the virtual key mutated the original event")
            }
        }
        for (code, flags): (CGKeyCode, CGEventFlags) in [(51, []), (0, .maskCommand), (51, .maskAlternate), (51, .maskCommand)] {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
                event.flags = flags
                try require(!KeyboardInput.isSoftwareText(event, distinguishVirtualKeys: true) && event.flags == flags,
                            "The OpenAI editing key \(code) lost its modifiers or became software text")
            }
        }
        let editor = CachedSelectionTextView(frame: .zero)
        let h = Harness(nativeMode: true, editor: editor)
        try h.focusOpenAI(confirmed: false)
        h.virtualKeyboardSource = source
        h.type("rksk ")
        try require(h.text == "가나 ", "Virtual keys with a producer PID left \(h.text.debugDescription) in the OpenAI editor")
        let edits = h.outputEventCount
        for (code, payload): (CGKeyCode, String) in [(15, "r"), (15, "한"), (0, "회의록 📌")] {
            try h.softwareText(payload, code: code)
        }
        try require(h.text == "가나 r한회의록 📌" && h.outputEventCount == edits,
                    "The OpenAI keyboard route converted or duplicated explicit Unicode: \(h.text.debugDescription)")
        h.key("r", targetPID: h.pid + 1)
        try require(h.deliveredPhysical.last == "r" && h.outputEventCount == edits,
                    "The OpenAI editor converted a virtual key addressed to a different process")
        let other = Harness(nativeMode: true)
        other.virtualKeyboardSource = source
        other.input.enableForQA()
        other.type("rksk")
        try require(other.text == "rksk" && other.deliveredPhysical.joined() == "rksk" && other.outputEventCount == 0,
                    "The OpenAI virtual-key rule ran in another app")
        print("PASS OpenAI key-down/up provenance: virtual keys compose, explicit Unicode passes once, and other targets retain their keyboard policy")
    }

    @MainActor static func clientOwnedDeliveryChecks() async throws {
        let bundleID = TypingEngine.ClientOwner.kakaoTalk.rawValue
        let h = Harness(nativeMode: true)
        h.focusChecks.hostBundleID = bundleID
        h.focusChecks.failsAX = true
        h.input.enableForQA()
        if let owner = TypingEngine.clientOwner(for: bundleID) {
            h.input.clientOwnedPID = h.pid
            h.input.setNativeClientOwner(owner)
        }
        h.input.updateRoute(nil, known: false)
        h.input.beginRouteCheck()
        h.key("d")
        try require(h.text == "ㅇ" && h.nativeReplacements == 1 && h.outputEventCount == 0,
                    "\(bundleID) did not compose its first IMK key before AX focus was available: \(h.text)")
        try await h.waitForRequest()
        h.input.updateRoute(nil, known: true)
        h.type("kssud")
        try require(h.text == "안녕" && h.focusChecks.captureCount == 0,
                    "\(bundleID) lost compose state or waited for AX focus: \(h.text)")
        h.key("", code: 36)
        try require(h.submitted == ["안녕"], "\(bundleID) delayed or duplicated Return")
        h.input.clientOwnedPID = nil
        try await h.resolve("d")
        try require(h.text.isEmpty && h.errors.isEmpty,
                    "\(bundleID) applied a decision to the old IMK client after deactivation")
        print("PASS IMK-owned clients: first key composes without AX, Return passes once, and late results expire on deactivation")
    }

    @MainActor static func notionNativeDeliveryChecks() async throws {
        let h = Harness(nativeMode: true)
        h.focusChecks.hostBundleID = "notion.id"
        h.input.enableForQA()
        h.input.updateRoute(try h.focusChecks.capture(h.pid), known: true)
        h.input.configure(live: true, fixedEnglish: false)
        h.key("x")
        try require(h.text == "ㅌ" && h.nativeReplacements == 1 && h.outputEventCount == 0,
                    "The first Notion key did not use its actual IMK callback")
        try await h.resolve("x"); h.flushWake()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(5))
        try require(h.text == "x", "An asynchronous Notion decision did not leave the tap before committing")
        h.key("k")
        try await h.resolve("타"); h.flushWake()
        try await Task.sleep(for: .milliseconds(5))
        try require(h.text == "타" && h.outputEventCount == 0, "Notion retained an intermediate letter")
        h.key(" ")
        h.key(".")
        h.key("", code: 36)
        try require(h.submitted.last == "타 ." && h.deliveredPhysical.suffix(3) == [" ", ".", ""],
                    "Notion Space, punctuation or Return was intercepted")
        try require(h.errors.isEmpty && h.input.enabled, "Notion typing stopped unexpectedly")
        h.input.reset()
        try await h.resolve("타")

        let failed = Harness(nativeMode: true)
        failed.focusChecks.hostBundleID = "notion.id"
        failed.input.enableForQA()
        failed.input.updateRoute(try failed.focusChecks.capture(failed.pid), known: true)
        failed.failNativeReplacement = true
        failed.key("x"); failed.key(" "); failed.key("", code: 36)
        try require(failed.errors.count == 1 && !failed.input.enabled && failed.outputEventCount == 0 &&
                    failed.submitted.last == "x ", "A failed Notion edit blocked Space/Return or tried another transport")
        print("PASS Notion IMK ownership: no client IPC inside event tap, native first key and delayed decisions, no synthetic selection/text, Space/punctuation/Return pass once, error releases input")
    }

    /// Slack's emoji picker takes Left and Right for its grid until the first search results arrive.
    @MainActor static func slackEmojiSearchChecks() async throws {
        let slack = "com.tinyspeck.slackmacgap"
        func typed(_ raw: String, _ readings: [String: String], resultsArrive: Bool) async throws -> String {
            let h = Harness(nativeMode: true)
            h.focusChecks.hostBundleID = slack
            h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            let field = AXUIElementCreateApplication(h.pid)
            var route = DirectFocus(pid: h.pid, field: field, window: field,
                                    commands: DirectFocus.commands(role: kAXTextFieldRole, writable: true, host: slack))
            route.hostBundleID = slack
            h.input.updateRoute(route, known: true)
            h.emojiPickerQuery = ""
            for key in raw {
                h.type(String(key))
                try await h.answer(readings)
                if resultsArrive { h.emojiPickerQuery = h.text }
            }
            try require(h.errors.isEmpty, "Slack emoji search stopped typing: \(h.errors)")
            return h.text
        }
        for resultsArrive in [false, true] {
            let cat = try await typed("cat", [:], resultsArrive: resultsArrive)
            try require(cat == "cat", "Slack emoji search typed \(cat) instead of cat")
            let korean = try await typed("rhdiddl", ["r": "ㄱ", "rh": "고", "rhd": "공", "rhdi": "고야", "rhdid": "고양",
                                                     "rhdidd": "고양ㅇ", "rhdiddl": "고양이"], resultsArrive: resultsArrive)
            try require(korean == "고양이", "Slack emoji search typed \(korean) instead of 고양이")
        }
        for (role, host) in [(kAXTextAreaRole, slack), (kAXComboBoxRole, slack), (kAXTextFieldRole, "com.google.Chrome"),
                             (kAXTextFieldRole, "com.stablyai.orca"), (kAXTextAreaRole, "com.openai.codex"), (kAXTextAreaRole, "notion.id")] {
            try require(DirectFocus.commands(role: role, writable: true, host: host) == .keyBindings,
                        "\(host) \(role) no longer selects the word before replacing it")
        }
        try require(DirectFocus.commands(role: kAXTextAreaRole, writable: false, host: "com.apple.Terminal") == .controlCharacters,
                    "A terminal lost its control characters")
        print("PASS Slack emoji search replaces a word while the picker owns the arrow keys; other fields keep their edit commands")
    }

    /// Codex's and Orca's terminals are xterm.js: a writable web textarea whose keys go to a shell.
    @MainActor static func webTerminalChecks() async throws {
        let textarea = AXUIElementCreateApplication(pid_t(23001))
        func classes(_ list: [String]?) -> (AXUIElement, String) throws -> CFTypeRef? {
            { _, name in name == "AXDOMClassList" ? list as CFArray? : nil }
        }
        try require(try DirectFocus.isWebTerminal(textarea, read: classes(["xterm-helper-textarea"])),
                    "An xterm.js input was not recognised as a terminal")
        for list: [String]? in [nil, [], ["ProseMirror", "ProseMirror-focused"], ["xterm"]] {
            try require(try !DirectFocus.isWebTerminal(textarea, read: classes(list)),
                        "A field with classes \(list ?? []) was taken for a terminal")
        }
        func typed(_ raw: String, _ readings: [String: String], host: String) async throws -> String {
            let h = Harness(nativeMode: true)
            h.focusChecks.hostBundleID = host
            h.input.enableForQA()
            h.input.configure(live: true, fixedEnglish: false)
            let field = AXUIElementCreateApplication(h.pid)
            let terminal = try DirectFocus.isWebTerminal(field, read: classes(["xterm-helper-textarea"]))
            var route = DirectFocus(pid: h.pid, field: field, window: field,
                                    commands: DirectFocus.commands(role: kAXTextAreaRole, writable: true, host: host,
                                                                   webTerminal: terminal))
            route.hostBundleID = host
            h.input.updateRoute(route, known: true)
            h.shellTypesSelectionKeys = true
            for key in raw {
                h.type(String(key))
                try await h.answer(readings)
            }
            try require(h.errors.isEmpty, "\(host) terminal stopped typing: \(h.errors)")
            return h.text
        }
        let korean = ["r": "ㄱ", "rh": "고", "rhd": "공", "rhdi": "고야", "rhdid": "고양", "rhdidd": "고양ㅇ", "rhdiddl": "고양이"]
        for host in ["com.openai.codex", "com.stablyai.orca", "com.microsoft.VSCode"] {
            let claude = try await typed("claude", [:], host: host)
            try require(claude == "claude", "\(host) terminal typed \(claude) instead of claude")
            let cat = try await typed("rhdiddl", korean, host: host)
            try require(cat == "고양이", "\(host) terminal typed \(cat) instead of 고양이")
            let mixed = try await typed("rhdiddl claude rhdiddl", korean, host: host)
            try require(mixed == "고양이 claude 고양이", "\(host) terminal typed \(mixed) instead of 고양이 claude 고양이")
        }
        try require(DirectFocus.commands(role: kAXTextAreaRole, writable: false, host: "com.apple.Terminal") == .controlCharacters &&
                    DirectFocus.commands(role: kAXTextAreaRole, writable: false, host: "com.googlecode.iterm2") == .controlCharacters,
                    "A native terminal lost its control characters")
        try require(DirectFocus.commands(role: kAXTextAreaRole, writable: true, host: "com.openai.codex") == .keyBindings &&
                    DirectFocus.commands(role: kAXTextAreaRole, writable: true, host: "com.stablyai.orca") == .keyBindings,
                    "A chat editor next to a terminal no longer selects the word before replacing it")
        print("PASS Web terminal replaces a word with Backspace; chat editors and native terminals keep their edit commands")
    }

    static func menuFocusChecks() throws {
        let nodes = (0..<5).map { AXUIElementCreateApplication(pid_t(21000 + $0)) }
        let (field, item, menu, window, app) = (nodes[0], nodes[1], nodes[2], nodes[3], nodes[4])
        var attributes: [CFHashCode: [String: CFTypeRef]] = [
            CFHash(field): [kAXRoleAttribute: kAXTextFieldRole as CFString, kAXParentAttribute: item],
            CFHash(item): [kAXRoleAttribute: kAXMenuItemRole as CFString, kAXParentAttribute: menu],
            CFHash(menu): [kAXRoleAttribute: kAXMenuRole as CFString, kAXParentAttribute: app],
            CFHash(window): [kAXRoleAttribute: kAXWindowRole as CFString, kAXParentAttribute: app],
            CFHash(app): [kAXRoleAttribute: kAXApplicationRole as CFString]
        ]
        func read(_ node: AXUIElement, _ name: String) throws -> CFTypeRef? { attributes[CFHash(node)]?[name] }
        try require(try DirectFocus.inputIsInMenu(field, read: read), "Help search was not classified as a menu editor")
        attributes[CFHash(field)]?[kAXParentAttribute] = window
        try require(try !DirectFocus.inputIsInMenu(field, read: read), "A window editor was classified as a menu editor")
        try require(try DirectFocus.inputField(for: item, read: read) == nil, "An ordinary menu item became an editor")
        do {
            _ = try DirectFocus.inputIsInMenu(field, read: { _, _ in throw DirectFocus.RouteError(detail: "QA AX failure") })
            throw DirectFailure(detail: "Menu inspection swallowed an AX error")
        } catch is DirectFocus.RouteError {}
        print("PASS help-menu editor ancestry, underlying window exclusion, ordinary menu items, and AX error propagation")
    }

    static func autocompleteFocusChecks() throws {
        let nodes = (0..<7).map { AXUIElementCreateApplication(pid_t(20000 + $0)) }
        let (option, list, popup, editor, unrelated, web, window) =
            (nodes[0], nodes[1], nodes[2], nodes[3], nodes[4], nodes[5], nodes[6])
        var selection = CFRange(location: 0, length: 0)
        let range = AXValueCreate(.cfRange, &selection)!
        var attributes: [CFHashCode: [String: CFTypeRef]] = [:]
        func set(_ node: AXUIElement, _ values: [String: CFTypeRef]) { attributes[CFHash(node)] = values }
        set(option, [kAXRoleAttribute: "AXStaticText" as CFString, kAXParentAttribute: list])
        set(list, [kAXRoleAttribute: "AXList" as CFString, kAXParentAttribute: popup, kAXChildrenAttribute: [option] as CFArray])
        set(popup, [kAXRoleAttribute: "AXGroup" as CFString, kAXParentAttribute: web,
                    kAXChildrenAttribute: [unrelated, editor, list] as CFArray])
        set(editor, [kAXRoleAttribute: kAXComboBoxRole as CFString,
                     kAXLinkedUIElementsAttribute: [list] as CFArray, kAXSelectedTextRangeAttribute: range])
        set(unrelated, [kAXRoleAttribute: kAXTextFieldRole as CFString, kAXSelectedTextRangeAttribute: range])
        set(web, [kAXRoleAttribute: "AXWebArea" as CFString, kAXParentAttribute: window, kAXChildrenAttribute: [popup] as CFArray])
        set(window, [kAXRoleAttribute: kAXWindowRole as CFString])
        func read(_ node: AXUIElement, _ key: String) throws -> CFTypeRef? { attributes[CFHash(node)]?[key] }
        let resolved = try DirectFocus.inputField(for: option, read: read)
        try require(resolved.map { CFEqual($0, editor) } == true,
                    "An active autocomplete suggestion did not resolve to its controlling editor")
        try require(try DirectFocus.inputField(for: unrelated, read: read).map { CFEqual($0, unrelated) } == true,
                    "An ordinary text field changed identity")
        attributes[CFHash(editor)]?.removeValue(forKey: kAXLinkedUIElementsAttribute)
        try require(try DirectFocus.inputField(for: option, read: read) == nil,
                    "An unrelated text field was treated as the autocomplete editor")
        attributes[CFHash(editor)]?[kAXLinkedUIElementsAttribute] = [list] as CFArray
        attributes[CFHash(editor)]?.removeValue(forKey: kAXSelectedTextRangeAttribute)
        try require(try DirectFocus.inputField(for: option, read: read) == nil,
                    "A non-editable combobox was treated as a text editor")
        do {
            _ = try DirectFocus.inputField(for: option, read: { _, _ in throw DirectFocus.RouteError(detail: "QA AX communication failure") })
            throw DirectFailure(detail: "Autocomplete AX errors were silently ignored")
        } catch is DirectFocus.RouteError {}
        print("PASS autocomplete suggestion focus resolves only to its explicitly linked editable input; AX failures propagate")
    }

    static func apply(_ edit: DirectSession.Edit, to host: inout String) {
        precondition(edit.deleteCount <= host.count)
        host.removeLast(edit.deleteCount)
        host += edit.text
    }

    static func staleDecisionCheck() throws {
        var session = DirectSession()
        _ = try session.append("word")
        session.beginBoundary(" ")
        let old = session.snapshot
        session.reset()
        _ = try session.append("chrome")
        try require(try session.finish(.init(text: "ㅈㅐㄱㅇ"), for: old) == nil, "A canceled decision changed the new cursor's word")
        print("PASS stale decision: a word decided after the cursor moved changes nothing")
    }

    static func languageChecks() throws {
        var session = DirectSession()
        session.setInitialLanguage(.korean)
        _ = try session.append("dk")
        try require(session.displayed == "아", "The previous Korean source did not compose immediately")
        session.beginBoundary(" ")
        _ = try session.finish(.init(text: "아"), for: session.snapshot)
        _ = try session.append("s")
        try require(session.displayed == "ㄴ", "A word boundary reset the preferred language to English")
        session.reset()
        _ = try session.append("r")
        try require(session.displayed == "ㄱ", "Navigation reset the remembered input language")
        session.reset()
        func confirm(_ raw: String, text: String, language: DirectLanguage?) throws {
            _ = try session.append(raw)
            session.beginBoundary(" ")
            _ = try session.finish(.init(text: text, confirmedLanguage: language), for: session.snapshot)
        }
        for _ in 0..<3 { try confirm("gksrmf", text: "한글", language: .korean) }
        try confirm("home", text: "home", language: .english)
        try require(session.preferredLanguage == .korean, "One English word displaced the recent Korean majority")
        try confirm("chrome", text: "chrome", language: .english)
        try require(session.preferredLanguage == .korean, "A tied language window changed the existing preference")
        try confirm("claude", text: "claude", language: .english)
        try require(session.preferredLanguage == .english, "The recent English majority did not become the default")
        _ = try session.append("c")
        try require(session.displayed == "c", "English-dominant typing still started in Korean")
        session.reset()
        func language(_ raw: String, _ text: String, _ confidence: Double) throws -> DirectLanguage? {
            try DirectReading(text: text, probabilities: [text: confidence]).confirmedLanguage(raw: raw)
        }
        try require(try language("home", "home", 0.95) == .english && language("gksrmf", "한글", 0.95) == .korean,
                    "A sure word did not count toward the preferred input language")
        try require(try language("to", "새", 0.99) == nil && language("AIfh", "AI로", 0.99) == nil && language("home", "home", 0.94) == nil,
                    "A short, mixed or unsure word changed the preferred input language")
        let suite = "HannyeongDirectLanguageQA." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("english", forKey: "direct.preferredLanguage")
        try require(try DirectInputSource.initialLanguage(for: DirectInputSource.direct, defaults: defaults) == .english,
                    "The Direct source did not resume its stored language")
        try require(try DirectInputSource.initialLanguage(for: "com.apple.keylayout.ABC", defaults: defaults) == .english,
                    "ABC was not recognized as an English starting source")
        try require(try DirectInputSource.nativeLanguage(nil) == .korean, "The native unset preference did not use its defined Korean default")
        try require(try DirectInputSource.nativeLanguage(kCFBooleanTrue) == .english, "The native English preference was lost")
        try require(try DirectInputSource.nativeLanguage(kCFBooleanFalse) == .korean, "The native Korean preference was lost")
        var invalidPreferenceRejected = false
        do { _ = try DirectInputSource.nativeLanguage("invalid" as CFString) }
        catch is DirectFailure { invalidPreferenceRejected = true }
        try require(invalidPreferenceRejected, "An invalid native language preference was silently replaced")
        _ = try DirectInputSource.initialLanguage(for: "com.yeop.inputmethod.Hannyeong")
        print("PASS native startup language: existing domain read without suite initialization, true/false/unset and invalid preference")
        print("PASS sticky input language: initial Korean, word/navigation/Enter retention, four-word majority, short/mixed/unsure-word exclusion, stored language and ABC source")
    }

}
