import AppKit
import InputMethodKit
import HannyeongCore

/// The app reads rule-lexicon.json from its bundle; harnesses run from the repository root.
private let ruleLexicon = try! WordFrequencies.load(URL(fileURLWithPath: ".build/dependencies/rule-lexicon.json"))

/// Commits each word on its own; words already committed are never rewritten.
@MainActor
private final class Fixture {
    let view = NativeTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
    let client = NativeInputClient()
    var errors: [Error] = []
    var session: CompositionSession!
    var selectionAttempts = 0
    var selectionError: Error?

    init(prefix: String, store: CorrectionStore, local: LocalDecisionClient, live: Bool = false,
         defaults: UserDefaults = .standard,
         onPreview: ((String?) -> Void)? = nil) {
        view.isRichText = false
        view.string = prefix
        view.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        client.view = view
        session = CompositionSession(client: client, corrections: store, localClient: local, wordFrequencies: ruleLexicon,
                                     previewDefaults: defaults,
                                     liveDetectionOverride: live,
                                     selectCommittedText: { [view, weak self] expected in
                                         self?.selectionAttempts += 1
                                         if let error = self?.selectionError { throw error }
                                         let end = view.selectedRange().location
                                         guard end >= expected.utf16.count else {
                                             throw LocalDecisionError(detail: "Native committed caret is before target")
                                         }
                                         let range = NSRange(location: end - expected.utf16.count, length: expected.utf16.count)
                                         guard view.selectCommittedText(in: range, expected: expected) else {
                                             throw LocalDecisionError(detail: "Native committed selection text changed")
                                         }
                                         return range
                                     }, confirmCommittedText: { [view] expected in
                                         let end = view.selectedRange().location
                                         guard end >= expected.utf16.count,
                                               (view.string as NSString).substring(with: NSRange(location: end - expected.utf16.count, length: expected.utf16.count)) == expected else {
                                             throw LocalDecisionError(detail: "Native commit suffix differs")
                                         }
                                         return end
                                     }, forwardHostEvent: { [view] event in view.applyHostEvent(event) },
                                     onPreview: onPreview) { [weak self] error in
            self?.errors.append(error)
        }
    }

    func key(_ text: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, characters: text,
            charactersIgnoringModifiers: code == 24 && flags.contains(.shift) ? "=" : text,
            isARepeat: false, keyCode: code)!
        if !session.handle(event) {
            if code == 51 { view.deleteBackward(nil) }
            else if code == 36 { view.keyDown(with: event) }
            else { view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
    }

    func type(_ raw: String) { for char in raw { key(String(char)) } }

    func settle() async throws {
        for _ in 0..<300 {
            if let error = errors.first { throw error }
            if !view.hasMarkedText() && !session.hasPendingRewrite { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LocalDecisionError(detail: "Native session did not settle within 30 seconds")
    }

    func expectError() async throws {
        for _ in 0..<300 {
            if !errors.isEmpty { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LocalDecisionError(detail: "Unsafe replacement was not rejected")
    }
}

/// A canvas text box (iWork, Freeform): marked text works, the text around the caret cannot be read,
/// and nothing may replace text that is already committed.
@MainActor
private final class CanvasFixture {
    private final class Client: NativeInputClient {
        var committedReplacements = 0
        override func insertText(_ text: Any!, replacementRange: NSRange) {
            check(replacementRange)
            super.insertText(text, replacementRange: replacementRange)
        }
        override func setMarkedText(_ text: Any!, selectionRange: NSRange, replacementRange: NSRange) {
            check(replacementRange)
            view.setMarkedText(text, selectionRange: selectionRange, replacementRange: replacementRange)
        }
        private func check(_ range: NSRange) { if range.location != NSNotFound { committedReplacements += 1 } }
    }

    let view = NativeTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
    private let client = Client()
    private var session: CompositionSession?
    var errors: [Error] = []
    var committedEdits = 0
    /// Keys the app got to handle itself, by key code.
    var hostKeys: [UInt16] = []
    var committedReplacements: Int { client.committedReplacements }

    /// Chooses what `InputController` chooses for the app. Without marked text, direct input finds no
    /// text field on a canvas and hands every key to the app.
    init(app: String, store: CorrectionStore, local: LocalDecisionClient, defaults: UserDefaults) {
        view.isRichText = false
        view.hidesSurroundingText = true
        client.view = view
        guard MarkedTextHost.contains(app) else { return }
        session = CompositionSession(client: client, corrections: store, localClient: local, wordFrequencies: ruleLexicon,
                                     previewDefaults: defaults, hostBundleID: app, liveDetectionOverride: false,
                                     committedTextEdits: false,
                                     emulatesWordDeletion: !MarkedTextHost.deletesWords(app),
                                     selectCommittedText: { [weak self] _ in
                                         self?.committedEdits += 1
                                         throw LocalDecisionError(detail: "A canvas has no selectable committed text")
                                     }, confirmCommittedText: { [weak self] _ in
                                         self?.committedEdits += 1
                                         throw LocalDecisionError(detail: "A canvas has no readable committed text")
                                     }, forwardHostEvent: { [weak self] in self?.host($0) },
                                     usesTerminalKeyReplacement: { false },
                                     postHostBackspaces: { [weak self] _ in self?.committedEdits += 1 },
                                     onError: { [weak self] in self?.errors.append($0) })
    }

    private func host(_ event: NSEvent) {
        hostKeys.append(event.keyCode)
        if event.keyCode == 51, event.modifierFlags.contains(.option) { view.deleteWordBackward(nil) }
        else { view.applyHostEvent(event) }
    }

    func key(_ text: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        if session?.handle(event) != true { host(event) }
    }

    func type(_ keys: String) { for char in keys { key(String(char)) } }

    /// What a click in iPhone Mirroring does: the word is committed, then the app moves the caret.
    func click(at location: Int) {
        if session?.isComposing == true { session?.commitPending() }
        view.setSelectedRange(NSRange(location: location, length: 0))
    }

    func settle() async throws {
        for _ in 0..<300 {
            if let error = errors.first { throw error }
            if session?.hasPendingRewrite != true { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LocalDecisionError(detail: "The canvas session did not settle within 30 seconds")
    }
}

@main
private struct BackfillQA {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                for line in try await run() { print(line) }
                let scope = if CommandLine.arguments.contains("--recovery-only") { "recovery after failed edit" }
                            else if CommandLine.arguments.contains("--registered-entities-only") { "registered entities" }
                            else if CommandLine.arguments.contains("--acronyms-only") { "acronyms" }
                            else if CommandLine.arguments.contains("--canvas-only") { "canvas editors" }
                            else { "committed words" }
                print("PASS \(scope) native session")
                exit(0)
            } catch {
                fputs("Backfill QA failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }

    @MainActor
    static func run() async throws -> [String] {
        let runtime = try JSONDecoder().decode(LocalRuntimeConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CorrectionStore(url: folder.appendingPathComponent("corrections.json"))
        let local = LocalDecisionClient(runtime: runtime, personalURL: folder.appendingPathComponent("personal.json"))
        var log: [String] = []
        func expect(_ fixture: Fixture, _ expected: String, _ name: String) throws {
            guard fixture.view.string == expected, !fixture.view.hasMarkedText() else {
                throw LocalDecisionError(detail: "\(name): got \(fixture.view.string.debugDescription), expected \(expected.debugDescription), marked=\(fixture.view.hasMarkedText())")
            }
            log.append("\(name): \(fixture.view.string.debugDescription)")
        }
        let suite = "HannyeongIssue4QA." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func require(_ condition: Bool, _ name: String) throws {
            guard condition else { throw LocalDecisionError(detail: name) }
            log.append(name)
        }
        if CommandLine.arguments.contains("--recovery-only") {
            // Live detection shows the keys as typed until the word is decided, then replaces them.
            let failed = Fixture(prefix: "", store: store, local: local, live: true, defaults: defaults)
            failed.selectionError = CommittedTextSelection.Failure.accessibility("committed text", .parameterizedAttributeUnsupported)
            failed.type("dkssud ")
            failed.type("hello ")
            failed.key("\r", code: 36, flags: .shift)
            failed.type("again ")
            try await failed.expectError()
            try require(failed.errors.count == 1 && failed.errors.first?.localizedDescription == failed.selectionError?.localizedDescription,
                        "replacementFailureReportsTheOriginalErrorOnce")
            failed.errors.removeAll()
            try await failed.settle()
            try expect(failed, "dkssudhello \nagain ", "failedReplacementDrainsQueuedTextInOrder")
            try require(failed.view.returnEvents == 1 && failed.view.lastReturnModifiers == NSEvent.ModifierFlags.shift.rawValue,
                        "failedReplacementForwardsShiftReturnOnce")
            try require(failed.selectionAttempts == 1, "failedReplacementIsNotRetried")

            let cancelled = Fixture(prefix: "", store: store, local: local, live: true, defaults: defaults)
            cancelled.selectionError = CancellationError()
            cancelled.type("dkssud ")
            cancelled.type("hello ")
            try await cancelled.settle()
            try expect(cancelled, "dkssud", "cancelledReplacementDoesNotForwardQueuedKeys")
            return log
        }
        for app in ["com.apple.iWork.Keynote", "com.apple.freeform"] {
            let canvas = CanvasFixture(app: app, store: store, local: local, defaults: defaults)
            canvas.type("dkssud")
            try require(canvas.view.string == "안녕" && canvas.view.hasMarkedText(),
                        "\(app) composes while a word is typed: \(canvas.view.string)")
            canvas.type(" hello ")
            try await canvas.settle()
            try require(canvas.view.string == "안녕 hello " && !canvas.view.hasMarkedText(),
                        "\(app) decides each word's language at its end: \(canvas.view.string)")
            // Neither Backspace nor Option-Backspace after a word is Hannyeong's to handle.
            canvas.hostKeys = []
            canvas.key("\u{7f}", code: 51, flags: .option)
            canvas.key("\u{7f}", code: 51)
            try require(canvas.view.string == "안녕" && canvas.hostKeys == [51, 51],
                        "\(app) deletes committed text itself: \(canvas.view.string)")
            canvas.key("\r", code: 36)
            canvas.type("rk")
            canvas.key("\u{7f}", code: 51)
            try require(canvas.view.string == "안녕\nㄱ" && canvas.view.hasMarkedText(),
                        "\(app) deletes one letter of the word being composed: \(canvas.view.string)")
            canvas.type("k.")
            try await canvas.settle()
            try require(canvas.view.string == "안녕\n가." && !canvas.view.hasMarkedText(), "\(app) commits before punctuation")
            canvas.view.string = ""
            canvas.type("to go home ")
            try await canvas.settle()
            try require(canvas.view.string == "새 해 home ", "\(app) leaves earlier words: \(canvas.view.string)")
            try require(canvas.committedEdits == 0 && canvas.committedReplacements == 0, "\(app) never edits committed text")
        }
        let mirrored = CanvasFixture(app: "com.apple.ScreenContinuity", store: store, local: local, defaults: defaults)
        mirrored.type("dkssud")
        mirrored.click(at: 0)
        try require(mirrored.view.string == "안녕" && !mirrored.view.hasMarkedText(), "A click in iPhone Mirroring ends the word")
        mirrored.type(" ")
        try await mirrored.settle()
        try require(mirrored.view.string == " 안녕" && mirrored.view.selectedRange() == NSRange(location: 1, length: 0),
                    "The caret stays where iPhone Mirroring was clicked: \(mirrored.view.string)")
        if CommandLine.arguments.contains("--canvas-only") { return log }
        for (keys, expected) in [("vpn ", "vpn "), ("SSD ", "SSD "), ("sdkfmf ", "sdk를 "), ("mp3fh ", "mp3로 "), ("dhsmf vpn.", "오늘 vpn."),
                                 ("dd ", "ㅇㅇ "), ("rt ", "ㄳ "), ("ssdd ", "ㄴㄴㅇㅇ "), ("db ", "유 "),
                                 ("sksms infpdi ", "나는 infp야 "), ("istjrk ", "istj가 "), ("mbtidbgud ", "mbti유형 "), ("sksms enfp ", "나는 enfp "),
                                 ("infpfkd entp ", "infp랑 entp "), ("sksms entp qjs ", "나는 두세 번 "), ("entjdjqtdl ", "두서없이 ")] {
            let fixture = Fixture(prefix: "", store: store, local: local, defaults: defaults)
            fixture.type(keys)
            try await fixture.settle()
            try expect(fixture, expected, "IMK acronym \(keys.debugDescription)")
        }
        if CommandLine.arguments.contains("--acronyms-only") { return log }
        let registeredEntityCases = [
            ("gptdms ", "gpt은 "), ("gptgkrh ", "gpt하고 "), ("gptrk ", "gpt가 "),
            ("tlcdhk ", "tlc와 "), ("chatgptrhk ", "chatgpt과 "), ("gptrlsmd ", "gpt기능 "),
            ("gptdpeh ", "gpt에도 "), ("tlcdlrh ", "tlc이고 "), ("tla+dptjsms ", "tla+에서는 "),
            ("gpt ", "gpt "), ("tlc ", "tlc "), ("chatgpt ", "chatgpt "),
            ("tla+", "tla+"), ("tla+fh ", "tla+로 "), ("tla+dptjeh ", "tla+에서도 "),
            ("1+2 ", "1+2 "), ("chrome.", "chrome."), ("gptrk.", "gpt가."),
        ]
        for (keys, expected) in registeredEntityCases {
            let fixture = Fixture(prefix: "", store: store, local: local, defaults: defaults)
            for char in keys {
                if char == "+" { fixture.key("+", code: 24, flags: .shift) }
                else { fixture.key(String(char)) }
            }
            try await fixture.settle()
            try expect(fixture, expected, "IMK registered entity \(keys.debugDescription)")
        }
        let entityReturn = Fixture(prefix: "", store: store, local: local, defaults: defaults)
        entityReturn.type("tla")
        entityReturn.key("+", code: 24, flags: .shift)
        entityReturn.type("dptjeh")
        entityReturn.key("\r", code: 36)
        try await entityReturn.settle()
        try expect(entityReturn, "tla+에서도\n", "IMK registered entity Return")

        for (prefix, raw) in [("", "gptqzx"), ("", "gksrmfgptgkrh"), ("", "tla"),
                              ("tla +", "fh"), ("한글tla+", "fh"), ("tla+ ", "fh")] {
            let candidates = try CandidateBuilder.candidates(for: raw, includeSplits: true)
            let regular = try await local.decide(raw: raw, before: prefix, candidates: candidates)
            let fixture = Fixture(prefix: prefix, store: store, local: local, defaults: defaults)
            fixture.type(raw + " ")
            try await fixture.settle()
            try expect(fixture, prefix + regular.predicted + " ", "IMK regular reading \(prefix.debugDescription) \(raw)")
        }
        let correctedStore = CorrectionStore(url: folder.appendingPathComponent("entity-corrections.json"))
        let preferred = try HangulComposer.compose("gptrk")
        try correctedStore.record(raw: "gptrk", before: "", rejected: "gpt가", preferred: preferred, scope: .always)
        let corrected = Fixture(prefix: "", store: correctedStore, local: local, defaults: defaults)
        corrected.type("gptrk ")
        try await corrected.settle()
        try expect(corrected, preferred + " ", "IMK saved entity correction wins")
        let settings = RegisteredEntitySettings(defaults: defaults)
        let userStore = CorrectionStore(url: folder.appendingPathComponent("user-entity-corrections.json"))
        let userFixture = Fixture(prefix: "", store: userStore, local: local, defaults: defaults)
        func appendUserInput(_ raw: String, expecting selected: String? = nil) async throws {
            userFixture.view.string = ""
            userFixture.view.setSelectedRange(NSRange(location: 0, length: 0))
            let expected: String
            if let selected { expected = selected }
            else {
                let candidates = try CandidateBuilder.candidates(for: raw, includeSplits: true)
                expected = try await local.decide(raw: raw, before: "", candidates: candidates).predicted
            }
            userFixture.type(raw + " ")
            try await userFixture.settle()
            try expect(userFixture, expected + " ", "IMK user entity \(raw)")
        }

        try await appendUserInput("codexrk")
        try settings.save("codex")
        try await appendUserInput("codexrk", expecting: "codex가")
        try await appendUserInput("codexdptj", expecting: "codex에서")
        try settings.save("codexrk")
        try await appendUserInput("codexrk", expecting: "codexrk")
        try await appendUserInput("codexrkrk", expecting: "codexrk가")
        try settings.remove("codexrk")
        let exact = try HangulComposer.compose("codex")
        let attached = try HangulComposer.compose("codexrk")
        try userStore.record(raw: "codex", before: "", rejected: "codex", preferred: exact, scope: .always)
        try userStore.record(raw: "codexrk", before: "", rejected: "codex가", preferred: attached, scope: .always)
        try await appendUserInput("codex", expecting: exact)
        try await appendUserInput("codexrk", expecting: attached)
        let corrections = try userStore.load().entries

        try settings.save("zpv", replacing: "codex")
        try await appendUserInput("codexdptj")
        try await appendUserInput("zpvrk", expecting: "zpv가")
        try settings.remove("zpv")
        try await appendUserInput("zpvrk")
        try await appendUserInput("codexrk", expecting: attached)
        try require(try userStore.load().entries == corrections, "Entity edits changed saved corrections")
        if CommandLine.arguments.contains("--registered-entities-only") { return log }

        // A not-yet-reflected Chromium range must keep the existing bounded wait alive.
        try require(try !CommittedTextSelection.committedTextMatches(status: .noValue, text: nil, expected: "새 해 home "),
                    "transientMissingAXRangeWaits")
        try require(try CommittedTextSelection.committedTextMatches(status: .success, text: "새 해 home " as CFString, expected: "새 해 home "),
                    "reflectedAXRangeMatches")
        try require(try !CommittedTextSelection.committedTextMatches(status: .success, text: "다른 글자" as CFString, expected: "새 해 home "),
                    "changedAXTextDoesNotMatch")
        do {
            _ = try CommittedTextSelection.committedTextMatches(status: .parameterizedAttributeUnsupported, text: nil, expected: "새 해 home ")
            throw LocalDecisionError(detail: "Unsupported AX operation was silently accepted")
        } catch CommittedTextSelection.Failure.accessibility(_, .parameterizedAttributeUnsupported) {
            log.append("unsupportedAXRangeStillFails")
        }

        // Versions up to 0.4.36 kept a switch for rewriting earlier words. Its saved value changes nothing now.
        for saved in [nil, true, false] as [Bool?] {
            defaults.set(saved, forKey: "composition.priorWordCorrectionEnabled")
            for (keys, expected) in [("so todo list qhk ", "내 todo list 봐 "), ("to go home ", "새 해 home "), ("to go homedmf ", "새 해 home을 ")] {
                let fixture = Fixture(prefix: "", store: store, local: local, defaults: defaults)
                fixture.type(keys)
                try require(!fixture.session.hasPendingRewrite, "A finished word holds the keys after it")
                try await fixture.settle()
                try expect(fixture, expected, "earlierWordsStay saved=\(saved.map(String.init) ?? "none")")
                try require(fixture.selectionAttempts == 0, "committedTextIsNeverSelected")
            }
        }
        defaults.removeObject(forKey: "composition.priorWordCorrectionEnabled")

        let edited = Fixture(prefix: "", store: store, local: local, defaults: defaults)
        edited.type("to go home ")
        edited.key("", code: 51)
        edited.key(" ")
        edited.type("dkssud")
        edited.key("\r", code: 36)
        try await edited.settle()
        try expect(edited, "새 해 home 안녕\n", "backspaceSpaceReturnAndCurrentConversion")
        edited.type("dkssud")
        edited.session.toggleLanguage()
        try expect(edited, "새 해 home 안녕\ndkssud", "manualToggle")
        edited.session.toggleLanguage()
        try expect(edited, "새 해 home 안녕\n안녕", "manualToggleRestores")

        // Hiding the real popup can reenter IMK and suspend the session during commit.
        var suspendOnHide = false
        var suspended: Fixture!
        suspended = Fixture(prefix: "", store: store, local: local, onPreview: { text in
            if text == nil, suspendOnHide {
                suspendOnHide = false
                suspended.session.suspend()
            }
        })
        suspended.type("dkssud")
        suspendOnHide = true
        suspended.key(" ")
        try expect(suspended, "안녕 ", "suspendWhileHidingPreview")
        suspended = nil

        let paragraphPrefix = "문단 하나.\n문단 둘.\n"
        let paragraphs = Fixture(prefix: paragraphPrefix, store: store, local: local)
        paragraphs.type("to go home ")
        try await paragraphs.settle()
        try expect(paragraphs, paragraphPrefix + "새 해 home ", "wordsAfterParagraphs")
        paragraphs.session.toggleLanguage()
        try expect(paragraphs, paragraphPrefix + "새 해 ㅙㅡㄷ ", "toggleAfterParagraphs")
        paragraphs.session.toggleLanguage()
        try expect(paragraphs, paragraphPrefix + "새 해 home ", "toggleBackAfterParagraphs")

        // Space-separated words, including fast typing while inference is pending.
        let cases: [(String, String, String)] = [
            ("koreanThenEnglish", "wlrma cjfja dlfjgrp clekrk todo list gkaus ", "지금 처럼 이렇게 치다가 todo list 하면 "),
            ("koreanPair", "wlrma to go rPghlrdmf ", "지금 새 해 계획을 "),
            ("koreanEnglishKorean", "dhsmf to review ghkrdlsgoTdj ", "오늘 새 review 확인했어 "),
            ("englishBetweenKorean", "rmfja so npm aksemfdjTdj ", "그럼 내 npm 만들었어 "),
            ("koreanSentence", "togo qhr aksgdl qkedk ", "새해 복 많이 받아 "),
            // Both readings of the first word are common, and the English words after it leave it alone.
            ("koreanThenTwoEnglishWords", "so todo list qhk ", "내 todo list 봐 "),
            ("koreanBeforeKorean", "so rjdi rmrj ", "내 거야 그거 "),
            ("koreanVerb", "go qhfrp ", "해 볼게 "),
            ("koreanThenOneEnglishWord", "to branch aksemfdjTdj ", "새 branch 만들었어 "),
            ("koreanThenMixed", "to branchfmf aksemfdjTdj ", "새 branch를 만들었어 "),
            ("koreanContextSingleMixed", "wlrma to branchfmf aksemfdjTdj ", "지금 새 branch를 만들었어 "),
            ("koreanMacbook", "so macbook djel dlTwl ", "내 macbook 어디 있지 "),
        ]
        for mode in 0..<3 {
            for (name, keys, expected) in cases {
                let fixture = Fixture(prefix: "", store: store, local: local)
                fixture.view.commitsOnlyMarkedText = mode == 1
                fixture.client.hidesMarkedLocation = mode == 2
                fixture.type(keys)
                let label = name + ["", "MarkedOnly", "HiddenMarkedLocation"][mode]
                do {
                    try await fixture.settle()
                    try expect(fixture, expected, label)
                } catch { throw LocalDecisionError(detail: "\(label): \(error)") }
            }
        }
        let continuous = Fixture(prefix: "", store: store, local: local)
        continuous.client.hidesMarkedLocation = true
        for character in "to go homedmf " {
            continuous.key(String(character))
            try await Task.sleep(for: .milliseconds(15))
        }
        try await continuous.settle()
        try expect(continuous, "새 해 home을 ", "continuous15msHiddenMarkedLocation")
        // Return decides the last word before the host sees it.
        let enter = Fixture(prefix: "", store: store, local: local)
        enter.type("to go home")
        enter.key("\r", code: 36)
        try await enter.settle()
        try expect(enter, "새 해 home\n", "returnCommitsLastWord")
        // Earlier words are ordinary committed text while only the current word is marked.
        let held = Fixture(prefix: "", store: store, local: local)
        held.view.commitsOnlyMarkedText = true
        held.type("to ")
        try await held.settle()
        try expect(held, "새 ", "firstWordCommitted")
        held.type("go ")
        try await held.settle()
        try expect(held, "새 해 ", "secondWordCommitted")
        held.type("homx")
        held.key("", code: 51)
        held.type("e")
        guard held.view.markedRange() == NSRange(location: "새 해 ".utf16.count, length: "ㅙㅡㄷ".utf16.count) else {
            throw LocalDecisionError(detail: "Current composition includes previously committed words")
        }
        held.key(" ")
        try await held.settle()
        try expect(held, "새 해 home ", "currentWordEdit")
        // Right Command toggles only the last word, then restores it.
        held.session.toggleLanguage()
        try expect(held, "새 해 ㅙㅡㄷ ", "toggleLastWord")
        held.session.toggleLanguage()
        try expect(held, "새 해 home ", "toggleLastWordBack")

        let hostCommits = Fixture(prefix: "", store: store, local: local)
        hostCommits.view.commitsOnlyMarkedText = true
        for word in ["to ", "go ", "go ", "home "] {
            hostCommits.type(word)
            try await hostCommits.settle()
            hostCommits.session.commitPending()
            hostCommits.session.suspend()
            hostCommits.session.resume()
        }
        try expect(hostCommits, "새 해 해 home ", "hostCommitBetweenWords")

        // Typing at a different location must leave the earlier phrase alone.
        let moved = Fixture(prefix: "", store: store, local: local)
        moved.type("to ")
        try await moved.settle()
        moved.session.commitPending()
        moved.view.setSelectedRange(NSRange(location: 0, length: 0))
        moved.type("home ")
        try await moved.settle()
        try expect(moved, "home 새 ", "typingElsewhereKeepsOldPhrase")

        let deleted = Fixture(prefix: "", store: store, local: local)
        deleted.type("to ")
        try await deleted.settle()
        deleted.key("", code: 51)
        deleted.key("", code: 51)
        deleted.type("home ")
        try await deleted.settle()
        try expect(deleted, "home ", "deleteCommittedWord")

        let rememberedStore = CorrectionStore(url: folder.appendingPathComponent("remembered.json"))
        try rememberedStore.record(raw: "so", before: "", rejected: "so", preferred: "내", scope: .always)
        let remembered = Fixture(prefix: "", store: rememberedStore, local: local)
        remembered.type("so do it now ")
        try await remembered.settle()
        guard remembered.view.string.hasPrefix("내 ") else {
            throw LocalDecisionError(detail: "Automatic correction overrode the user's saved language choice")
        }
        log.append("savedLanguagePreserved")

        return log
    }
}
