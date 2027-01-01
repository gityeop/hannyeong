import AppKit
import InputMethodKit
import HannyeongCore
import HannyeongInputRuntime
import os

/// Raw keys stay available until a word is decided and committed in its boundary event.
@MainActor
final class CompositionSession {
    /// How the committed text for a word was chosen.
    enum SelectionSource {
        case automaticOrMemory
        case inlinePreview
        case languageShortcut
        case correction
    }

    private struct Word {
        let id = UUID()
        var raw: String
        var separator: String
    }

    private struct Conversion {
        var id = UUID()
        let raw: String
        let selected: String
        var separator: String
        let before: String
        var range: NSRange
        var languageAlternative: String? = nil
        var source: SelectionSource = .automaticOrMemory
        var text: String { selected + separator }
    }

    private struct Feedback {
        let conversionID: UUID
        let raw: String
        let before: String
        let rejected: String
        let separator: String
        let range: NSRange
        let expectedText: String
        let source: SelectionSource
    }

    private let client: any IMKTextInput
    private let inlineComposition: InlineComposition
    private let webKitComposition: WebKitComposition
    private let corrections: CorrectionStore
    private let localClient: LocalDecisionClient?
    private let wordFrequencies: WordFrequencies?
    private let previewDefaults: UserDefaults
    private let entities: RegisteredEntitySettings
    private let liveDetectionOverride: Bool?
    private var liveDetectionEnabled: Bool {
        liveDetectionOverride ?? CompositionPreviewSettings.liveEnabled(in: previewDefaults)
    }
    private let hostBundleID: String?
    private var statsApp: String? { hostBundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    /// False for hosts without an accessibility text field: committed text can't be selected
    /// or replaced there, so only the word still being composed can change.
    private let committedTextEdits: Bool
    private let emulatesWordDeletion: Bool
    private let onPreviewStart: (() -> Void)?
    private let onPreview: ((String?) -> Void)?
    private let onError: ((Error) -> Void)?
    private let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "Composition")
    private let diagnosticLogger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "CommandDiagnostics")
    let diagnosticID = UUID().uuidString
    private var words: [Word] = []
    private var raw = "" {
        didSet {
            if raw != oldValue {
                cancelLivePreview()
                if raw.isEmpty { livePreviewKoreanStart = nil }
            }
        }
    }
    private var livePreviewTask: Task<Void, Never>?
    private var livePreviewText: String?
    /// nil keeps English; 0 composes Korean; a mixed reading retains its English prefix.
    private var livePreviewKoreanStart: Int?
    private let selectCommittedText: (String) async throws -> NSRange
    private let confirmCommittedText: (String) async throws -> Int
    private let forwardHostEvent: (NSEvent) async throws -> Void
    private let usesTerminalKeyReplacement: () async throws -> Bool
    private let nativeTerminalClient: Bool
    private let postHostBackspaces: (Int) -> Void
    private let prepareNativeTerminalEdit: (String) async throws -> NativeTerminalOwnership.Edit
    private var inputGeneration = 0
    private var recoveryTask: Task<Void, Never>?
    private var inlineTask: Task<Void, Never>?
    private var bufferedEvents: [NSEvent] = []
    private var drainingEvents = false
    var hasPendingRewrite: Bool { recoveryTask != nil || inlineTask != nil || drainingEvents }
    private var context = ""
    private var contextSelection: NSRange?
    private var active = true
    private var lastCommit: Conversion?
    private var feedback: Feedback?

    init(client: any IMKTextInput, corrections: CorrectionStore? = nil,
         localClient: LocalDecisionClient? = nil, wordFrequencies: WordFrequencies? = nil,
         previewDefaults: UserDefaults = .standard,
         hostBundleID: String? = nil,
         liveDetectionOverride: Bool? = nil,
         committedTextEdits: Bool = true,
         emulatesWordDeletion: Bool = false,
         selectCommittedText: ((String) async throws -> NSRange)? = nil,
         confirmCommittedText: ((String) async throws -> Int)? = nil,
         forwardHostEvent: ((NSEvent) async throws -> Void)? = nil,
         usesTerminalKeyReplacement: (() async throws -> Bool)? = nil,
         nativeTerminalClient: Bool? = nil,
         postHostBackspaces: ((Int) -> Void)? = nil,
         prepareNativeTerminalEdit: ((String) async throws -> NativeTerminalOwnership.Edit)? = nil,
         onPreviewStart: (() -> Void)? = nil,
         onPreview: ((String?) -> Void)? = nil,
         onError: ((Error) -> Void)? = nil) {
        self.client = client
        self.inlineComposition = InlineComposition(client: client)
        self.webKitComposition = WebKitComposition(client: client)
        self.corrections = corrections ?? CorrectionStore.shared
        self.localClient = localClient
        self.wordFrequencies = wordFrequencies
        self.previewDefaults = previewDefaults
        self.entities = RegisteredEntitySettings(defaults: previewDefaults)
        self.liveDetectionOverride = liveDetectionOverride
        self.hostBundleID = hostBundleID
        self.committedTextEdits = committedTextEdits
        self.emulatesWordDeletion = emulatesWordDeletion
        self.selectCommittedText = selectCommittedText ?? { expected in
            try await CommittedTextSelection.select(expected, hostBundleID: hostBundleID)
        }
        self.confirmCommittedText = confirmCommittedText ?? { expected in
            try await CommittedTextSelection.confirmedCaret(expectedSuffix: expected, hostBundleID: hostBundleID)
        }
        self.forwardHostEvent = forwardHostEvent ?? { event in
            try await ReplayedInputEvent.forward(event, hostBundleID: hostBundleID)
        }
        self.usesTerminalKeyReplacement = usesTerminalKeyReplacement ?? {
            try await TerminalInputReplacement.applies(hostBundleID: hostBundleID)
        }
        self.nativeTerminalClient = nativeTerminalClient ?? (hostBundleID == "com.apple.Terminal")
        self.postHostBackspaces = postHostBackspaces ?? { count in
            // Post after IMK returns so the host has finished the current key.
            DispatchQueue.main.async { ReplayedInputEvent.postBackspaces(count) }
        }
        self.prepareNativeTerminalEdit = prepareNativeTerminalEdit ?? NativeTerminalOwnership.prepare
        self.onPreviewStart = onPreviewStart
        self.onPreview = onPreview
        self.onError = onError
        logDiagnostic("session_created")
    }

    func handle(_ event: NSEvent) -> Bool {
        guard active else { return false }
        if hasPendingRewrite {
            bufferedEvents.append(event)
            return true
        }
        return handleNow(event)
    }

    func finishInputEvent() {
        if !hasPendingRewrite { CommittedInputEvents.shared.release(owner: diagnosticID) }
    }

    private func handleNow(_ event: NSEvent) -> Bool {
        if let count = hostDeletionCount(for: event) {
            postHostBackspaces(count)
            return true
        }
        finishLeftWord()
        if event.modifierFlags.intersection([.command, .control]).isEmpty == false,
           !(123...126).contains(event.keyCode) {
            commitHangul()
            return false
        }
        switch event.keyCode {
        case 53: // Escape explicitly chooses the original keys.
            if !raw.isEmpty || !words.isEmpty { commitRaw(); return true }
            return false
        case 51:
            if event.modifierFlags.contains(.option) { return deleteWord() }
            return backspace()
        case 36, 76:
            do {
                try commitForReturn()
                if recoveryTask != nil || inlineTask != nil {
                    bufferedEvents.append(event)
                    return true
                }
                lastCommit = nil
                feedback = nil
                trackHostInsertion("\n")
                // The host receives the original Return, including its Shift modifier.
                return false
            } catch {
                report(error)
                return true
            }
        case 48: // Tab ends the composition immediately before host focus navigation.
            commitHangul()
            return false
        case 123...126: // Navigation belongs to the host after ending the current composition.
            commitPending()
            return false
        default: break
        }
        guard let characters = event.characters, !characters.isEmpty else { return false }
        if characters.unicodeScalars.allSatisfy({ (65...90).contains($0.value) || (97...122).contains($0.value) }) {
            if raw.isEmpty && words.isEmpty {
                // Own commits already contain the context, even when the host cannot return it.
                if contextSelection != client.selectedRange() {
                    context = precedingText()
                }
                lastCommit = nil
                if committedTextEdits, !liveDetectionEnabled { webKitComposition.begin() }
            }
            feedback = nil
            if raw.isEmpty, CompositionPreviewSettings.alternateEnabled(in: previewDefaults) {
                onPreviewStart?()
            }
            raw += characters
            render()
            return true
        }
        // Numbers and punctuation delimit the alphabetic word, and retain their original text.
        if !raw.isEmpty || !words.isEmpty { return boundary(characters) }
        if appendToLastConversion(characters) { return true }
        trackHostInsertion(characters)
        return false
    }

    /// Immediate host commits preserve the Hangul composition shown to the user.
    var isComposing: Bool { !rawText.isEmpty }

    /// Nothing tells the input method when a page moves the caret out of a word that is not marked.
    private func finishLeftWord() {
        if isComposing, webKitComposition.caretLeft { commitHangul() }
    }

    func commitPending() {
        if hasPendingRewrite { cancelInlineEdit(); return }
        if !rawText.isEmpty { commitHangul() }
    }

    /// A selection conversion may only replace text while nothing is composing.
    func convertSelection() -> Bool {
        guard committedTextEdits, rawText.isEmpty, !hasPendingRewrite,
              SelectedTextConversion.convert(in: client) != nil else { return false }
        // The replaced selection is not this session's commit; never reverse or correct it later.
        lastCommit = nil
        feedback = nil
        contextSelection = nil
        logDiagnostic("selection_converted")
        return true
    }

    func belongsTo(_ client: any IMKTextInput) -> Bool {
        (self.client as AnyObject) === (client as AnyObject)
    }

    func resume() {
        if !active { inputGeneration += 1 }
        active = true
        logDiagnostic("session_resumed")
    }

    func suspend() {
        inputGeneration += 1
        cancelLivePreviewTask()
        CommittedInputEvents.shared.cancel(owner: diagnosticID)
        commitPending()
        onPreview?(nil)
        active = false
        feedback = nil
        logDiagnostic("session_suspended")
    }

    func deactivate() {
        inputGeneration += 1
        cancelLivePreviewTask()
        CommittedInputEvents.shared.cancel(owner: diagnosticID)
        commitPending()
        onPreview?(nil)
        active = false
        lastCommit = nil
        feedback = nil
        logDiagnostic("session_deactivated")
    }

    /// Canvas editors and games expose no text field, so only the canvas editors, which have no
    /// password field either, skip the field check.
    private func recordTraining(_ kind: TrainingEvent.Kind, id: UUID, raw: String, selected: String?, configure: (inout TrainingEvent) -> Void) {
        guard !raw.isEmpty, TrainingDataRecorder.shared.isEnabled else { return }
        var event = TrainingEvent(kind)
        event.conversionID = id.uuidString
        event.sessionID = diagnosticID
        event.appBundleID = statsApp
        event.raw = raw
        event.selected = selected
        event.mode = selected.map { TrainingDataRecorder.mode(of: $0, raw: raw) }
        configure(&event)
        TrainingDataRecorder.shared.record(event, verifyField: !MarkedTextHost.isCanvasEditor(hostBundleID))
    }

    private func recordPending(source: String, end: String, text: (String) throws -> String) rethrows {
        for word in words + [Word(raw: raw, separator: "")] {
            let selected = word.raw.isEmpty ? "" : try text(word.raw)
            recordTraining(.word, id: word.id, raw: word.raw, selected: selected) {
                $0.separator = word.separator; $0.source = source; $0.end = end
            }
        }
    }

    private func recordChange(_ kind: TrainingEvent.Kind, of target: Feedback, selected: String?, candidates: [String]? = nil) {
        recordTraining(kind, id: target.conversionID, raw: target.raw, selected: selected) {
            $0.before = target.before
            $0.previous = target.rejected
            switch target.source {
            case .automaticOrMemory: $0.previousSource = "automatic_or_memory"
            case .inlinePreview: $0.previousSource = "inline_preview"
            case .languageShortcut: $0.previousSource = "language_shortcut"
            case .correction: $0.previousSource = "correction"
            }
            $0.candidates = candidates
        }
    }

    func commitRaw() {
        logDiagnostic("commit_raw_before_clear")
        recordPending(source: "manual", end: "escape") { $0 }
        let text = rawText
        words.removeAll()
        raw = ""
        onPreview?(nil)
        if !text.isEmpty {
            do { try insertPending(text) }
            catch { report(error); return }
        }
        lastCommit = nil
        feedback = nil
    }

    func commitHangul() {
        if lastCommit != nil || !rawText.isEmpty { logDiagnostic("commit_hangul_before_clear") }
        do {
            let text = try previewText()
            try recordPending(source: "preview-setting", end: "context-left", text: preview)
            words.removeAll()
            raw = ""
            onPreview?(nil)
            if !text.isEmpty {
                try insertPending(text)
            }
            lastCommit = nil
            feedback = nil
        } catch { report(error) }
    }

    /// Keep the exact model/correction result when reversing a completed word twice.
    func toggleLanguage() {
        logDiagnostic("toggle_begin")
        finishLeftWord()
        do {
            if !raw.isEmpty {
                try decideQueuedWords()
                let pending = Conversion(raw: raw, selected: try currentPreview(), separator: "", before: context,
                                         range: client.markedRange(), source: .inlinePreview)
                let alternate = try pending.selected == pending.raw ? HangulComposer.compose(pending.raw) : pending.raw
                words.append(Word(raw: pending.raw, separator: ""))
                raw = ""
                // Replace the owned marked text before sending anything to the terminal's PTY.
                try commitWord(alternate, source: .languageShortcut)
                lastCommit?.languageAlternative = pending.selected
                if let word = lastCommit {
                    recordChange(.languageToggle, of: Feedback(conversionID: word.id, raw: word.raw, before: word.before,
                        rejected: pending.selected, separator: "", range: word.range, expectedText: pending.text, source: .inlinePreview),
                        selected: word.selected)
                }
                UsageStats.shared.record(.commandToggle, app: statsApp)
                logDiagnostic("toggle_complete")
                return
            }
            try finishPendingForShortcut(preservePreview: true)
            guard let previous = lastCommit else {
                logDiagnostic("toggle_no_recent_conversion")
                return
            }
            // Marked-text hosts: game chat boxes ignore replacementRange and would append the alternate
            // after the word; iWork's handling of replacementRange is unverified.
            guard committedTextEdits else {
                logDiagnostic("toggle_committed_unsupported")
                return
            }
            logDiagnostic("toggle_target_ready")
            let target = Feedback(conversionID: previous.id, raw: previous.raw, before: previous.before,
                                  rejected: previous.selected, separator: previous.separator,
                                  range: previous.range, expectedText: previous.text, source: previous.source)
            try validateFeedback(target)
            let alternate = try previous.languageAlternative ??
                (previous.selected == previous.raw ? HangulComposer.compose(previous.raw) : previous.raw)
            let conversion = Conversion(id: previous.id, raw: previous.raw, selected: alternate, separator: previous.separator,
                                        before: previous.before,
                                        range: NSRange(location: previous.range.location,
                                                       length: (alternate + previous.separator).utf16.count),
                                        languageAlternative: previous.selected, source: .languageShortcut)
            client.insertText(conversion.text, replacementRange: previous.range)
            context = String((conversion.before + conversion.text).suffix(120))
            contextSelection = client.selectedRange()
            lastCommit = conversion
            feedback = nil
            recordChange(.languageToggle, of: target, selected: alternate)
            UsageStats.shared.record(.commandToggle, app: statsApp)
            logDiagnostic("toggle_complete")
        } catch {
            logFailure(error, stage: "toggle_failed")
            let failure = error as NSError
            logger.error("Language toggle failed: \(failure.domain, privacy: .public) code \(failure.code)")
            onError?(error)
        }
    }

    func completeForCorrection() throws {
        logDiagnostic("correction_prepare_begin")
        finishLeftWord()
        try finishPendingForShortcut(preservePreview: false)
    }

    private func finishPendingForShortcut(preservePreview: Bool) throws {
        guard !rawText.isEmpty else { return }
        // Earlier queued words retain their model decisions even during rapid typing.
        try decideQueuedWords()
        if !raw.isEmpty {
            let keys = raw
            let displayed = try currentPreview()
            words.append(Word(raw: keys, separator: ""))
            raw = ""
            if !inlineComposition.isActive { render() }
            let selected = try preservePreview ? displayed :
                ReturnDecision.resolve(decision(for: keys, before: context, separator: ""))
            try commitWord(selected, source: preservePreview ? .inlinePreview : .automaticOrMemory)
        }
    }

    /// Decides and commits every queued word in order.
    private func decideQueuedWords() throws {
        while recoveryTask == nil, inlineTask == nil, let word = words.first {
            try commitWord(ReturnDecision.resolve(decision(for: word.raw, before: context, separator: word.separator)))
        }
    }

    /// Explicit language keys can also change the word immediately before the caret.
    /// Host navigation and session shutdown continue to commit only pending composition.
    private var rawText: String {
        words.map { $0.raw + $0.separator }.joined() + raw
    }

    private func preview(_ keys: String) throws -> String {
        if liveDetectionEnabled { return keys }
        return CompositionPreviewSettings.english(for: hostBundleID, in: previewDefaults)
            ? keys : try HangulComposer.compose(keys)
    }

    private func previewText() throws -> String {
        return try words.map { word in
            (word.raw.isEmpty ? "" : try preview(word.raw)) + word.separator
        }.joined() + (raw.isEmpty ? "" : try currentPreview())
    }

    private func currentPreview() throws -> String {
        if liveDetectionEnabled {
            if let livePreviewText { return livePreviewText }
            if let start = livePreviewKoreanStart {
                return String(raw.prefix(start)) + (try HangulComposer.compose(String(raw.dropFirst(start))))
            }
            return raw
        }
        return try preview(raw)
    }

    private func cancelLivePreviewTask() {
        livePreviewTask?.cancel()
        livePreviewTask = nil
    }

    private func cancelLivePreview() {
        cancelLivePreviewTask()
        livePreviewText = nil
    }

    private func requestLivePreview() {
        guard active, liveDetectionEnabled,
              inlineTask == nil, !raw.isEmpty, livePreviewTask == nil, livePreviewText == nil else { return }
        let keys = raw, before = context
        livePreviewTask = Task { @MainActor [weak self] in
            do {
                // Coalesce rapid keystrokes; typing itself never waits for the model.
                try await Task.sleep(for: .milliseconds(80))
                guard let self else { return }
                let result = try await self.decision(for: keys, before: before)()
                guard !Task.isCancelled, self.active, self.raw == keys,
                      self.liveDetectionEnabled else { return }
                guard let reading = try CandidateBuilder.candidates(for: keys, includeSplits: true)
                    .first(where: { $0.text == result }) else {
                    throw SessionError("The live decision is not a valid candidate.")
                }
                self.livePreviewKoreanStart = result == keys ? nil : (reading.splitIndex ?? 0)
                self.livePreviewText = result
                self.render()
            } catch is CancellationError {
                // A newer key or a completed composition owns the display now.
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.report(error)
            }
        }
    }

    private func render(replacementRange: NSRange = NSRange(location: NSNotFound, length: 0)) {
        guard inlineTask == nil else { return }
        do {
            // A paragraph break is committed separately; marking it can replace a host paragraph.
            let text = try previewText().replacingOccurrences(of: "\n", with: "")
            if liveDetectionEnabled || inlineComposition.isActive {
                try updateInline(text, committing: false)
            } else if webKitComposition.isActive {
                webKitComposition.show(text)
            } else {
                client.setMarkedText(text,
                                     selectionRange: NSRange(location: text.utf16.count, length: 0),
                                     replacementRange: replacementRange)
            }
            if let onPreview {
                // Only the word still being typed belongs in the alternate preview.
                let alternate = raw.isEmpty || !CompositionPreviewSettings.alternateEnabled(in: previewDefaults) ? nil :
                    (try currentPreview() == raw ? HangulComposer.compose(raw) : raw)
                onPreview(alternate)
            }
            requestLivePreview()
        } catch is CancellationError {
        } catch { report(error) }
    }

    private func boundary(_ separator: String) -> Bool {
        guard !raw.isEmpty || !words.isEmpty else { return false }
        do { try pauseInput() }
        catch { report(error); return true }
        feedback = nil
        if raw.isEmpty {
            words[words.count - 1].separator += separator
        } else {
            words.append(Word(raw: raw, separator: separator))
            raw = ""
        }
        beginRequest()
        return true
    }

    private func commitForReturn() throws {
        if !raw.isEmpty {
            words.append(Word(raw: raw, separator: ""))
            raw = ""
            if !inlineComposition.isActive { render() }
        }
        try decideQueuedWords()
    }

    private func appendToLastConversion(_ suffix: String) -> Bool {
        guard var commit = lastCommit else { return false }
        guard commit.range.location != NSNotFound,
              client.selectedRange() == NSRange(location: commit.range.location + commit.range.length, length: 0) else {
            lastCommit = nil
            return false
        }
        client.insertText(suffix, replacementRange: NSRange(location: NSNotFound, length: 0))
        commit.separator += suffix
        commit.range.length += suffix.utf16.count
        lastCommit = commit
        context = String((commit.before + commit.text).suffix(120))
        contextSelection = client.selectedRange()
        feedback = nil
        return true
    }

    private func trackHostInsertion(_ text: String) {
        let caret = client.selectedRange()
        if contextSelection == caret, caret.length == 0, caret.location != NSNotFound {
            context = String((context + text).suffix(120))
            contextSelection = NSRange(location: caret.location + text.utf16.count, length: 0)
        }
    }

    private func backspace() -> Bool {
        if !raw.isEmpty {
            feedback = nil
            raw.removeLast()
            let text: String
            do { text = try previewText() }
            catch { report(error); return true }
            if nativeTerminalClient {
                render()
                return true
            }
            if text.isEmpty, webKitComposition.isActive {
                webKitComposition.leaveDeletionToHost()
                onPreview?(nil)
                return false
            }
            if inlineComposition.isActive, inlineComposition.requiresReplacement(text) {
                // Chromium also applies the original Backspace when no composition
                // is active. Let that host edit complete, then compose the remaining keys.
                do { try pauseInput() }
                catch { report(error); return true }
                let remaining = String(inlineComposition.finishMarked().dropLast())
                inlineComposition.adoptCommitted(remaining)
                let generation = inputGeneration
                inlineTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try self.checkInput(generation)
                        let terminal = try await self.usesTerminalKeyReplacement()
                        try self.checkInput(generation)
                        guard !terminal else { throw SessionError("Terminal deletion has no host completion acknowledgement.") }
                        _ = try await self.confirmCommittedText(remaining)
                        try self.checkInput(generation)
                        self.inlineTask = nil
                        self.render()
                        await self.drainBufferedEvents()
                    } catch {
                        self.failAutomaticEdit(error, generation: generation)
                    }
                }
                return false
            }
            render()
            return true
        }
        if let word = words.last {
            if !word.separator.isEmpty {
                words[words.count - 1].separator.removeLast()
                render()
                return true
            }
            words.removeLast()
            raw = word.raw
            raw.removeLast()
            render()
            beginRequest()
            return true
        }
        if nativeTerminalClient {
            lastCommit = nil
            contextSelection = nil
            return false
        }
        lastCommit = nil
        if contextSelection == client.selectedRange(), let last = context.last {
            context.removeLast()
            let caret = client.selectedRange()
            contextSelection = NSRange(location: max(0, caret.location - String(last).utf16.count), length: 0)
        }
        feedback = nil
        return false
    }

    /// Game chat boxes implement only deleteBackward:, so ⌥⌫ and ⌘⌫ do nothing there.
    /// Emulate them with plain Backspaces once nothing is being composed.
    private func hostDeletionCount(for event: NSEvent) -> Int? {
        guard emulatesWordDeletion, event.keyCode == 51 else { return nil }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == .command || flags == .option else { return nil }
        if flags == .option, !raw.isEmpty || !words.isEmpty { return nil }
        commitHangul()
        let caret = client.selectedRange()
        guard caret.location != NSNotFound, caret.location > 0, caret.length == 0 else { return nil }
        // Extra Backspaces at the start of the line are harmless; UTF-16 counts only overshoot.
        if flags == .command { return caret.location }
        var text = precedingText()
        // A game may expose its caret but not its text; fall back to what this session committed.
        if text.isEmpty, contextSelection == caret { text = context }
        guard !text.isEmpty else { return nil }
        let trailingSpaces = text.reversed().prefix { $0.isWhitespace }.count
        let word = text.dropLast(trailingSpaces).reversed().prefix { !$0.isWhitespace }.count
        return trailingSpaces + word
    }

    private func deleteWord() -> Bool {
        lastCommit = nil
        feedback = nil
        if !raw.isEmpty {
            raw = ""
            if inlineComposition.isActive {
                _ = inlineComposition.finishMarked()
                inlineComposition.adoptCommitted("")
                return false
            }
            render()
            return true
        }
        guard !words.isEmpty else { return false }
        while let word = words.popLast() {
            if !word.raw.isEmpty { break }
        }
        render()
        beginRequest()
        return true
    }

    var feedbackAvailable: Bool {
        active && !hasPendingRewrite && words.isEmpty && raw.isEmpty && lastCommit != nil
    }

    func prepareFeedback() throws -> [Candidate] {
        guard feedbackAvailable else {
            logDiagnostic("correction_not_available")
            throw SessionError("No completed word is available for correction.")
        }
        let target: Feedback
        if let commit = lastCommit {
            target = Feedback(conversionID: commit.id, raw: commit.raw, before: commit.before, rejected: commit.selected,
                              separator: commit.separator, range: commit.range, expectedText: commit.text, source: commit.source)
        } else {
            throw SessionError("The last conversion is no longer available.")
        }
        try validateFeedback(target)
        let candidates = try CandidateBuilder.candidates(for: target.raw, includeSplits: true)
        feedback = target
        recordChange(.correctionRequested, of: target, selected: nil, candidates: candidates.map(\.text))
        return candidates
    }

    func cancelFeedback() {
        if let feedback { recordChange(.correctionCancelled, of: feedback, selected: nil) }
        feedback = nil
    }

    func feedbackDisplayText(for candidate: Candidate) throws -> String {
        guard let feedback else {
            throw SessionError("No correction is being selected.")
        }
        return candidate.text + feedback.separator
    }

    func applyFeedback(preferred: String, scope: CorrectionScope) async throws {
        guard let target = feedback else {
            throw SessionError("No correction is being selected.")
        }
        try validateFeedback(target)
        try corrections.record(raw: target.raw, before: target.before, rejected: target.rejected,
                               preferred: preferred, scope: scope)
        let text = preferred + target.separator
        words.removeAll()
        raw = ""
        onPreview?(nil)
        client.insertText(text, replacementRange: target.range)
        UsageStats.shared.record(.candidateCorrection, app: statsApp)
        recordChange(.correctionSelected, of: target, selected: preferred)
        context = String((target.before + text).suffix(120))
        lastCommit = Conversion(id: target.conversionID, raw: target.raw, selected: preferred, separator: target.separator,
                                before: target.before,
                                range: NSRange(location: target.range.location, length: text.utf16.count), source: .correction)
        contextSelection = client.selectedRange()
        feedback = nil
        logger.notice("User correction saved")
        let candidates = try CandidateBuilder.candidates(for: target.raw, includeSplits: true)
        let local = try localClient ?? LocalModelService.client()
        _ = try await local.correct(raw: target.raw, before: target.before,
                                    candidates: candidates, preferred: preferred, scope: scope)
    }

    private func validateFeedback(_ target: Feedback) throws {
        let selection = client.selectedRange()
        guard active, words.isEmpty, target.range.location != NSNotFound,
              selection == NSRange(location: target.range.location + target.range.length, length: 0) else {
            let reason = !active ? "session_inactive" : !words.isEmpty ? "pending_words" :
                target.range.location == NSNotFound ? "target_range_missing" : "caret_mismatch"
            diagnosticLogger.error("Validation rejected; session=\(self.diagnosticID, privacy: .public) reason=\(reason, privacy: .public) target=\(NSStringFromRange(target.range), privacy: .public) selection=\(NSStringFromRange(selection), privacy: .public)")
            throw SessionError("The cursor moved away from the conversion.")
        }
        var actualRange = NSRange(location: NSNotFound, length: 0)
        let hostText = client.string(from: target.range, actualRange: &actualRange)
        guard let text = hostText,
              actualRange == target.range, text == target.expectedText else {
            let reason = hostText == nil ? "host_text_unavailable" :
                actualRange != target.range ? "host_range_mismatch" : "host_text_mismatch"
            diagnosticLogger.error("Validation rejected; session=\(self.diagnosticID, privacy: .public) reason=\(reason, privacy: .public) target=\(NSStringFromRange(target.range), privacy: .public) returnedRange=\(NSStringFromRange(actualRange), privacy: .public) returnedUTF16=\(hostText?.utf16.count ?? -1) expectedUTF16=\(target.expectedText.utf16.count) textMatches=\(hostText == target.expectedText)")
            throw SessionError("The converted text changed before correction.")
        }
    }

    private func beginRequest() {
        guard active else { return }
        // Finish IMK updates before the host delivers the next key, as on Return.
        do { try decideQueuedWords() }
        catch { report(error) }
    }

    private typealias DecisionRequest = @Sendable () async throws -> String

    private func decision(for raw: String, before: String, separator: String? = nil) throws -> DecisionRequest {
        guard !raw.isEmpty else { return { "" } }
        let candidates = try CandidateBuilder.candidates(for: raw, includeSplits: true)
        let memory = try corrections.load()
        if let preferred = memory.preferred(raw: raw, before: before) {
            guard candidates.contains(where: { $0.text == preferred }) else {
                throw SessionError("The saved correction is not a valid candidate.")
            }
            return { preferred }
        }
        let frequencies = try wordFrequencies ?? LocalModelService.wordFrequencies()
        if let entity = try RegisteredEntityReading.match(raw: raw, before: before, separator: separator,
                candidates: candidates, userNames: entities.names, frequencies: frequencies) {
            return { entity.text }
        }
        let local = try localClient ?? LocalModelService.client()
        return {
            try await local.reading(raw: raw, before: before, candidates: candidates, frequencies: frequencies,
                                    separator: separator).text
        }
    }

    /// Commits the first queued word; right Command targets it afterwards.
    private func commitWord(_ selected: String, source: SelectionSource = .automaticOrMemory) throws {
        let preceding = context
        // Popup and IMK calls can synchronously suspend this session. Consume the
        // queued word first so suspension cannot commit or remove it a second time.
        let word = words.removeFirst()
        let text = selected + word.separator
        onPreview?(nil)
        let terminalMarkedRange = hostBundleID == "com.apple.Terminal" ? client.markedRange() : nil
        try insertPending(text)
        context = String((preceding + text).suffix(120))
        let selection = client.selectedRange()
        contextSelection = selection
        feedback = nil
        var committedRange = NSRange(location: NSNotFound, length: 0)
        if let marked = terminalMarkedRange {
            // Terminal reports the former marked start after insertText, before its PTY has echoed the commit.
            if marked.location != NSNotFound {
                committedRange = NSRange(location: marked.location, length: text.utf16.count)
            }
        } else if selection.location != NSNotFound, selection.length == 0,
           selection.location >= text.utf16.count {
            // The host may rebase its text storage while ending marked composition.
            committedRange = NSRange(location: selection.location - text.utf16.count, length: text.utf16.count)
        }
        lastCommit = Conversion(id: word.id, raw: word.raw, selected: selected, separator: word.separator,
                                before: String(preceding.suffix(120)), range: committedRange, source: source)
        recordTraining(.word, id: word.id, raw: word.raw, selected: selected) {
            $0.separator = word.separator
            $0.source = source == .automaticOrMemory ? "model" : source == .inlinePreview ? "preview-setting" : "manual"
        }
        let chosenBy: StaticString = source == .automaticOrMemory ? "model-or-correction" : source == .inlinePreview ? "preview-setting" : "manual"
        DiagnosticLog.shared.recordWord(korean: UsageStats.isKorean(selected), source: chosenBy)
        UsageStats.shared.recordWord(korean: UsageStats.isKorean(selected), automatic: source == .automaticOrMemory, app: statsApp)
        if committedRange.location == NSNotFound {
            logDiagnostic("commit_complete_without_edit_target")
        }
        if !rawText.isEmpty { render() }
    }

    private func insertPending(_ text: String) throws {
        if inlineComposition.isActive {
            try updateInline(text, committing: true)
        } else if webKitComposition.isActive {
            webKitComposition.commit(text)
        } else {
            client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    private func updateInline(_ text: String, committing: Bool) throws {
        if !nativeTerminalClient, !inlineComposition.requiresReplacement(text, committing: committing) {
            if committing { inlineComposition.commit(text) } else { inlineComposition.render(text) }
            return
        }
        try pauseInput()
        let generation = inputGeneration
        inlineTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try self.checkInput(generation)
                if self.nativeTerminalClient {
                    let expected = self.inlineComposition.committedText
                    let edit = try await self.prepareNativeTerminalEdit(expected)
                    try self.checkInput(generation)
                    let shared = self.inlineComposition.sharedCommittedPrefix(with: text, committing: true)
                    let payload = String(repeating: "\u{7f}", count: expected.count - shared.count)
                        + String(text.dropFirst(shared.count))
                    // This is the first and only host mutation. A failed confirmation never resends it.
                    if !payload.isEmpty {
                        self.client.insertText(payload, replacementRange: NSRange(location: NSNotFound, length: 0))
                    }
                    try self.checkInput(generation)
                    try await edit.confirm(text)
                    try self.checkInput(generation)
                    self.inlineComposition.adoptCommitted(committing ? "" : text)
                } else {
                    let terminal = try await self.usesTerminalKeyReplacement()
                    try self.checkInput(generation)
                    guard !terminal else {
                        throw SessionError("Terminal edits have no host completion acknowledgement.")
                    }
                    // Capability must be established before even committing the last marked character.
                    let expected = self.inlineComposition.finishMarked()
                    try self.checkInput(generation)
                    _ = try await self.selectCommittedText(expected)
                    try self.checkInput(generation)
                    self.inlineComposition.replaceSelected(text, previous: expected, committing: committing)
                    try self.checkInput(generation)
                }
            } catch {
                self.failAutomaticEdit(error, generation: generation)
                return
            }
            guard self.active, self.inputGeneration == generation else { return }
            self.inlineTask = nil
            if self.recoveryTask == nil {
                // Do not schedule another identical native append merely to refresh the model request.
                self.beginRequest()
                self.requestLivePreview()
                await self.drainBufferedEvents()
            }
        }
    }

    private func checkInput(_ generation: Int) throws {
        try Task.checkCancellation()
        guard active, inputGeneration == generation else { throw CancellationError() }
    }

    private func failAutomaticEdit(_ error: Error, generation: Int) {
        guard inputGeneration == generation else { return }
        if error is CancellationError {
            cancelInlineEdit()
            onPreview?(nil)
            return
        }

        // Discard the failed edit while keeping both input queues in their original order.
        resetInlineEdit()
        let recoveryGeneration = inputGeneration
        recoveryTask = Task { @MainActor [weak self] in
            guard let self, self.active, self.inputGeneration == recoveryGeneration else { return }
            self.recoveryTask = nil
            await self.drainBufferedEvents()
        }
        report(error, committedEdit: true)
    }

    private func cancelInlineEdit() {
        resetInlineEdit()
        bufferedEvents.removeAll()
        CommittedInputEvents.shared.cancel(owner: diagnosticID)
    }

    private func resetInlineEdit() {
        inputGeneration += 1
        cancelLivePreview()
        inlineTask?.cancel()
        recoveryTask?.cancel()
        inlineTask = nil
        recoveryTask = nil
        drainingEvents = false
        raw = ""
        words.removeAll()
        lastCommit = nil
        context = ""
        contextSelection = nil
        feedback = nil
        inlineComposition.adoptCommitted("")
    }

    private func drainBufferedEvents() async {
        let generation = inputGeneration
        drainingEvents = true
        defer {
            if inputGeneration == generation {
                drainingEvents = false
                if recoveryTask == nil, inlineTask == nil, bufferedEvents.isEmpty {
                    CommittedInputEvents.shared.release(owner: diagnosticID)
                }
            }
        }
        guard active else { bufferedEvents.removeAll(); return }
        while active, inputGeneration == generation, recoveryTask == nil, inlineTask == nil, !bufferedEvents.isEmpty {
            let event = bufferedEvents.removeFirst()
            if !handleNow(event) {
                do {
                    try await forwardHostEvent(event)
                    try checkInput(generation)
                }
                catch {
                    guard inputGeneration == generation else { return }
                    cancelInlineEdit()
                    if !(error is CancellationError) { report(error, committedEdit: true) }
                    return
                }
            }
        }
    }

    private func pauseInput() throws {
        guard committedTextEdits, liveDetectionEnabled,
              let hostBundleID, CommittedTextSelection.isTrusted else { return }
        try CommittedInputEvents.shared.pause(owner: diagnosticID, hostBundleID: hostBundleID)
    }

    private func precedingText() -> String {
        let selected = client.selectedRange()
        let marked = client.markedRange()
        let end = marked.location == NSNotFound ? selected.location : marked.location
        guard end != NSNotFound, end > 0 else { return "" }
        let range = NSRange(location: max(0, end - 120), length: min(120, end))
        var actualRange = NSRange(location: NSNotFound, length: 0)
        let text = client.string(from: range, actualRange: &actualRange)
        return text?.precomposedStringWithCanonicalMapping ?? ""
    }


    private func report(_ error: Error, committedEdit: Bool = false) {
        onPreview?(nil)
        let isCommittedEdit = committedEdit || error is CommittedTextSelection.Failure
        DiagnosticLog.shared.record("composition", ["state": "failed", "app": .bundle(hostBundleID), "error": .error(error)])
        logFailure(error, stage: isCommittedEdit ? "committed_edit_failed" : "composition_failed")
        // Log status/type without sending private typed text or response bodies to diagnostics.
        let failure = error as NSError
        logger.error("Composition failed: \(failure.domain, privacy: .public) code \(failure.code)")
        if let failure = error as? CommittedTextSelection.Failure {
            diagnosticLogger.error("Committed selection failed: \(failure.localizedDescription, privacy: .public)")
        }
        onError?(error)
    }

    // Metadata only: never include raw input, converted text, context, or correction candidates.
    func logDiagnostic(_ stage: String) {
        let selection = client.selectedRange()
        let marked = client.markedRange()
        diagnosticLogger.notice("Session state; session=\(self.diagnosticID, privacy: .public) stage=\(stage, privacy: .public) active=\(self.active) queued=\(self.words.count) rawUTF16=\(self.raw.utf16.count) recent=\(self.lastCommit != nil) selection=\(NSStringFromRange(selection), privacy: .public) marked=\(NSStringFromRange(marked), privacy: .public) recentRange=\(String(describing: self.lastCommit?.range), privacy: .public)")
    }

    func logFailure(_ error: Error, stage: String) {
        // SessionError details are fixed strings in this file; other error payloads stay private.
        if let failure = error as? SessionError {
            diagnosticLogger.error("Session failure; session=\(self.diagnosticID, privacy: .public) stage=\(stage, privacy: .public) detail=\(failure.detail, privacy: .public)")
        } else {
            let failure = error as NSError
            diagnosticLogger.error("Session failure; session=\(self.diagnosticID, privacy: .public) stage=\(stage, privacy: .public) domain=\(failure.domain, privacy: .public) code=\(failure.code) detail=\(error.localizedDescription, privacy: .private)")
        }
        logDiagnostic(stage)
    }
}

private final class ReturnDecision<Value: Sendable>: @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private var result: Result<Value, Error>?

    static func resolve(_ select: @escaping @Sendable () async throws -> Value) throws -> Value {
        let completion = ReturnDecision()
        // IMK's synchronous event handler must finish commitment before returning false.
        Task.detached(priority: .userInitiated) {
            do { completion.result = .success(try await select()) }
            catch { completion.result = .failure(error) }
            completion.ready.signal()
        }
        let started = DispatchTime.now()
        completion.ready.wait()
        let milliseconds = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        if milliseconds > 300 {
            Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "Shortcuts")
                .notice("Return decision blocked main thread; ms=\(milliseconds)")
        }
        return try completion.result!.get()
    }
}

private struct SessionError: LocalizedError, DiagnosticError {
    /// Fixed strings only; this reaches the logs.
    let detail: String
    var diagnosticCode: String { detail }
    init(_ detail: String) { self.detail = detail }
    var errorDescription: String? { detail }
}
