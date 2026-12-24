import Foundation
import HannyeongCore

public struct DirectFailure: LocalizedError, DiagnosticError {
    /// A fixed sentence, with status codes at most. It reaches the logs, so never put typed text in it.
    public let detail: String
    public var errorDescription: String? { detail }
    public var diagnosticCode: String { detail }
}

/// Owns the current word and the bounded, already emitted words eligible for reconsideration.
struct DirectSession {
    struct Snapshot: Equatable {
        let revision: Int
        let raw: String
        let before: String
        var separator: String? = nil
        var recent: DirectBackfill.State? = nil
        var manualText: String? = nil
        var backfillEnabled = true
        var fixed: [FixedPart] = []
    }
    /// The start of a word that right Command switched before more letters followed. Its text stays,
    /// and the letters after it are read on their own. A later part includes the earlier ones.
    struct FixedPart: Equatable {
        /// How many of the word's keys it holds.
        let count: Int
        let text: String
        let koreanStart: Int?
    }
    struct Projection: Equatable {
        let text: String
        let koreanStart: Int?
        /// `DirectBackfill.Basis.learned`, for a word no boundary decision finishes.
        var learned: Bool?
        init(text: String, raw: String) throws {
            guard let candidate = try CandidateBuilder.candidates(for: raw, includeSplits: true).first(where: { $0.text == text }) else {
                throw DirectFailure(detail: "The existing model returned an invalid direct-input candidate.")
            }
            self.text = text
            koreanStart = text == raw ? nil : (candidate.splitIndex ?? 0)
        }
        /// A reading that keeps the switched parts of the word.
        init(raw: String, fixed: [FixedPart], koreanStart: Int?) throws {
            text = try DirectSession.text(raw, fixed: fixed, koreanStart: koreanStart)
            self.koreanStart = koreanStart
        }
    }
    enum Decision: Equatable {
        case live(Projection)
        case boundary(DirectBackfill.Resolution)
    }
    struct Edit: Equatable {
        let deleteCount: Int
        let text: String
        let deleteUTF16Count: Int
        /// The text the edit removes.
        var deleted = ""
        var isEmpty: Bool { deleteCount == 0 && text.isEmpty }
    }
    struct FeedbackTarget: Equatable {
        let revision: Int
        let raw: String
        let before: String
        let text: String
        let separator: String
        var wordID = UUID()
    }

    private(set) var raw = ""
    private(set) var displayed = ""
    private(set) var context = ""
    private(set) var revision = 0
    private var koreanStart: Int?
    private var manualCurrent = false
    private var learnedCurrent: Bool?
    /// How many keys the word had when its language was last chosen by hand.
    private var manualCount = 0
    private var fixed: [FixedPart] = []
    private(set) var currentWordID = UUID()
    /// Changes with every reset: words that share it are each other's context.
    private(set) var contextID = UUID()
    private var reverseCurrent: (text: String, koreanStart: Int?, fixed: [FixedPart])?
    private(set) var preferredLanguage: DirectBackfill.Language = .english
    private var languageHistory: [DirectBackfill.Language] = []

    mutating func setInitialLanguage(_ language: DirectBackfill.Language) {
        preferredLanguage = language
        languageHistory.removeAll()
    }

    private mutating func observe(_ language: DirectBackfill.Language?) {
        guard let language else { return }
        languageHistory.append(language)
        languageHistory = Array(languageHistory.suffix(4))
        let korean = languageHistory.filter { $0 == .korean }.count
        let english = languageHistory.count - korean
        if korean > english { preferredLanguage = .korean }
        if english > korean { preferredLanguage = .english }
    }
    private struct CompletedWord {
        let id: UUID
        var revision: Int
        let raw: String
        var text: String
        var separator: String
        var manualText: String?
        var alternate: String?
        let learned: Bool?
        let fixed: [FixedPart]
        var displayed: String { text + separator }
    }
    private struct LastWord {
        let id: UUID
        let raw: String
        var text: String
        var separator: String
        let before: String
        var alternate: String?
        let fixed: [FixedPart]
    }
    private var completed: [CompletedWord] = []
    private var lastWord: LastWord?
    private(set) var recent: DirectBackfill.State?
    var backfillEnabled = true {
        didSet { if !backfillEnabled { recent = nil } }
    }
    var snapshot: Snapshot {
        if let word = completed.first {
            return Snapshot(revision: word.revision, raw: word.raw, before: context, separator: word.separator, recent: recent, manualText: word.manualText, backfillEnabled: backfillEnabled, fixed: word.fixed)
        }
        return Snapshot(revision: revision, raw: raw, before: context, recent: recent, backfillEnabled: backfillEnabled, fixed: fixed)
    }
    var hasDecision: Bool { !completed.isEmpty || (!raw.isEmpty && !manualCurrent) }

    /// The parts of `feedbackTarget` that right Command switched before more letters followed, and whether
    /// its text still waits for a decision on those letters.
    var feedbackParts: (fixed: [FixedPart], isPending: Bool) {
        if !raw.isEmpty { return (fixed, !manualCurrent) }
        if let word = completed.last { return (word.fixed, word.manualText == nil) }
        return (lastWord?.fixed ?? [], false)
    }
    var feedbackTarget: FeedbackTarget? {
        if !raw.isEmpty {
            return .init(revision: revision, raw: raw,
                         before: String((context + completed.map(\.displayed).joined()).suffix(120)), text: displayed, separator: "", wordID: currentWordID)
        }
        if let word = completed.last {
            return .init(revision: revision, raw: word.raw,
                         before: String((context + completed.dropLast().map(\.displayed).joined()).suffix(120)),
                         text: word.text, separator: word.separator, wordID: word.id)
        }
        if let word = lastWord {
            return .init(revision: revision, raw: word.raw, before: word.before, text: word.text, separator: word.separator, wordID: word.id)
        }
        return nil
    }

    mutating func applyFeedback(_ projection: Projection, for target: FeedbackTarget) -> Edit? {
        guard feedbackTarget == target else { return nil }
        revision += 1
        recent = nil
        if !raw.isEmpty {
            reverseCurrent = (displayed, koreanStart, fixed)
            koreanStart = projection.koreanStart
            fixed = []
            learnedCurrent = nil
            manualCurrent = true
            manualCount = raw.count
            return replace(with: projection.text)
        }
        if !completed.isEmpty {
            let index = completed.count - 1
            completed[index].alternate = completed[index].text
            completed[index].text = projection.text
            completed[index].manualText = projection.text
            completed[index].revision = revision
        } else if var word = lastWord {
            word.alternate = word.text
            word.text = projection.text
            lastWord = word
            context = String((word.before + word.text + word.separator).suffix(120))
        }
        return Self.difference(from: target.text + target.separator, to: projection.text + target.separator)
    }

    /// The word the next boundary decision finishes.
    var finishingWordID: UUID? { completed.first?.id }

    /// Who chose the text a right Command or correction would change.
    var feedbackSource: String {
        let manual = !raw.isEmpty ? manualCurrent : completed.last.map { $0.manualText != nil } ?? (lastWord?.alternate != nil)
        return manual ? "language_shortcut" : raw.isEmpty && completed.isEmpty ? "automatic_or_memory" : "live"
    }

    /// Words the host shows that no boundary decision will finish once the context is left.
    var unfinishedWords: [(id: UUID, raw: String, text: String, separator: String, manual: Bool, learned: Bool?)] {
        completed.map { ($0.id, $0.raw, $0.text, $0.separator, $0.manualText != nil || !$0.fixed.isEmpty, $0.learned) } +
            (raw.isEmpty ? [] : [(currentWordID, raw, displayed, "", manualCurrent || !fixed.isEmpty, learnedCurrent)])
    }

    /// The separator has already reached the host. Only analysis records wait, never keys.
    mutating func beginBoundary(_ separator: String) {
        precondition(!raw.isEmpty)
        revision += 1
        completed.append(CompletedWord(id: currentWordID, revision: revision, raw: raw, text: displayed, separator: separator,
                                      manualText: manualCurrent ? displayed : nil, alternate: reverseCurrent?.text, learned: learnedCurrent, fixed: fixed))
        learnedCurrent = nil
        raw = ""
        displayed = ""
        koreanStart = nil
        manualCurrent = false
        fixed = []
        reverseCurrent = nil
    }

    /// The letters after a switched word start a part of their own.
    private mutating func fixSwitchedPart() {
        guard manualCurrent, raw.count >= manualCount else { return }
        fixed.append(.init(count: raw.count, text: displayed, koreanStart: koreanStart))
        manualCurrent = false
    }

    mutating func append(_ letters: String) throws -> Edit {
        guard !letters.isEmpty, letters.unicodeScalars.allSatisfy({ (65...90).contains($0.value) || (97...122).contains($0.value) }) else {
            throw DirectFailure(detail: "Direct input received a non-alphabetic word key.")
        }
        if raw.isEmpty {
            currentWordID = UUID()
            koreanStart = preferredLanguage == .korean ? 0 : nil
            manualCurrent = false
        }
        reverseCurrent = nil
        learnedCurrent = nil
        let switched = manualCurrent && raw.count >= manualCount
        fixSwitchedPart()
        raw += letters
        revision += 1
        if switched {
            koreanStart = koreanStart != nil || preferredLanguage == .korean ? try Self.koreanStart(raw, fixed: fixed) : nil
        }
        return try project()
    }

    mutating func backspace() throws -> Edit {
        guard !raw.isEmpty else { throw DirectFailure(detail: "Direct input has no owned word to delete.") }
        raw.removeLast()
        learnedCurrent = nil
        reverseCurrent = nil
        revision += 1
        if let part = fixed.last, raw.count <= part.count {
            // Nothing follows the switched part any more, so it is the word again.
            fixed.removeLast()
            koreanStart = part.koreanStart
            manualCurrent = true
            manualCount = part.count
        }
        if raw.isEmpty { koreanStart = nil }
        return try project()
    }

    /// These keys already reached the host while its field identity is being rechecked.
    mutating func recordPassedLetters(_ letters: String) {
        if raw.isEmpty {
            currentWordID = UUID()
            koreanStart = nil
            manualCurrent = false
        }
        reverseCurrent = nil
        learnedCurrent = nil
        if manualCurrent, raw.count >= manualCount {
            fixSwitchedPart()
            koreanStart = nil
        }
        raw += letters
        displayed += letters
        revision += 1
    }

    mutating func accept(_ projection: Projection, for request: Snapshot) -> Edit? {
        guard request.separator == nil, snapshot == request else { return nil }
        koreanStart = projection.koreanStart
        learnedCurrent = projection.learned
        return replace(with: projection.text)
    }

    mutating func restoreRaw() -> Edit { koreanStart = nil; fixed = []; learnedCurrent = nil; revision += 1; return replace(with: raw) }

    mutating func toggleLanguage() throws -> Edit? {
        revision += 1
        if !raw.isEmpty {
            let previous = (text: displayed, koreanStart: koreanStart, fixed: fixed)
            if let reverseCurrent { (_, koreanStart, fixed) = reverseCurrent }
            else { koreanStart = try Self.otherKoreanStart(displayed, raw: raw, fixed: fixed) }
            let text = try reverseCurrent?.text ?? Self.text(raw, fixed: fixed, koreanStart: koreanStart)
            reverseCurrent = previous
            learnedCurrent = nil
            manualCurrent = true
            manualCount = raw.count
            return replace(with: text)
        }
        if !completed.isEmpty {
            let index = completed.count - 1
            let previous = completed[index].text
            let text = try completed[index].alternate ?? Self.otherText(previous, raw: completed[index].raw, fixed: completed[index].fixed)
            completed[index].text = text
            completed[index].manualText = text
            completed[index].alternate = previous
            completed[index].revision = revision
            return Self.difference(from: previous + completed[index].separator, to: text + completed[index].separator)
        }
        guard var word = lastWord else { return nil }
        let previous = word.text
        word.text = try word.alternate ?? Self.otherText(word.text, raw: word.raw, fixed: word.fixed)
        word.alternate = previous
        lastWord = word
        context = String((word.before + word.text + word.separator).suffix(120))
        recent = nil
        return Self.difference(from: previous + word.separator, to: word.text + word.separator)
    }

    mutating func finish(_ result: DirectBackfill.Resolution, for request: Snapshot) throws -> Edit? {
        guard snapshot == request else { return nil }
        guard let word = completed.first else { throw DirectFailure(detail: "The boundary decision has no completed word.") }
        let before = (recent?.text ?? "") + completed.map(\.displayed).joined() + displayed
        let suffix = completed.dropFirst().map(\.displayed).joined() + displayed
        let prefix: String
        if let replacement = result.replacement {
            guard let recent else { throw DirectFailure(detail: "The backfill has no owned preceding words.") }
            prefix = replacement
            context = String((recent.before + replacement + word.separator).suffix(120))
        } else {
            prefix = (recent?.text ?? "") + result.text
            context = String((context + result.text + word.separator).suffix(120))
        }
        let edit = Self.difference(from: before, to: prefix + word.separator + suffix)
        completed.removeFirst()
        lastWord = LastWord(id: word.id, raw: word.raw, text: result.text, separator: word.separator,
                            before: String(context.dropLast(result.text.count + word.separator.count)), alternate: word.alternate,
                            fixed: word.fixed)
        recent = result.next
        observe(result.confirmedLanguage)
        return edit
    }

    /// Extra spaces must stay in the owned suffix; punctuation ends the reconsideration window.
    mutating func recordSeparator(_ text: String) {
        if !completed.isEmpty {
            completed[completed.count - 1].separator += text
            revision += 1
            return
        }
        context = String((context + text).suffix(120))
        if lastWord != nil { lastWord!.separator += text }
        if text.allSatisfy({ $0 == " " }), var recent {
            recent.words[recent.words.count - 1].separator += text
            self.recent = recent
        } else { recent = nil }
        revision += 1
    }

    mutating func reset() {
        contextID = UUID()
        raw = ""
        displayed = ""
        learnedCurrent = nil
        context = ""
        koreanStart = nil
        manualCurrent = false
        fixed = []
        reverseCurrent = nil
        completed.removeAll()
        lastWord = nil
        recent = nil
        revision += 1
    }

    private mutating func project() throws -> Edit {
        replace(with: try Self.text(raw, fixed: fixed, koreanStart: koreanStart))
    }

    /// The word with its keys composed from `koreanStart`, after the switched part. A start inside
    /// that part lets the letters after it continue its last syllable.
    static func text(_ raw: String, fixed: [FixedPart], koreanStart: Int?) throws -> String {
        if let part = fixed.last {
            if let koreanStart, koreanStart < part.count {
                return try text(raw, fixed: fixed.dropLast(), koreanStart: koreanStart)
            }
            return part.text + (try text(String(raw.dropFirst(part.count)), fixed: [], koreanStart: koreanStart.map { $0 - part.count }))
        }
        guard let koreanStart else { return raw }
        return String(raw.prefix(koreanStart)) + (try HangulComposer.compose(String(raw.dropFirst(koreanStart))))
    }

    /// Where the word's last part begins as Korean. After a switched part in Korean, letters that cannot
    /// stand alone go on with its last syllable: 하 and `srmf` make 한글, not 하ㄴ글.
    static func koreanStart(_ raw: String, fixed: [FixedPart]) throws -> Int {
        guard let part = fixed.last else { return 0 }
        guard let start = part.koreanStart else { return part.count }
        let joined = try text(raw, fixed: fixed, koreanStart: start)
        let jamo = joined.dropLast().contains { $0.unicodeScalars.contains { (0x3131...0x3163).contains($0.value) } }
        return try jamo || joined == text(raw, fixed: fixed, koreanStart: part.count) ? part.count : start
    }

    private static func otherKoreanStart(_ shown: String, raw: String, fixed: [FixedPart]) throws -> Int? {
        try shown == text(raw, fixed: fixed, koreanStart: nil) ? koreanStart(raw, fixed: fixed) : nil
    }

    /// The word with its last part in the other language.
    private static func otherText(_ shown: String, raw: String, fixed: [FixedPart]) throws -> String {
        try text(raw, fixed: fixed, koreanStart: otherKoreanStart(shown, raw: raw, fixed: fixed))
    }

    private mutating func replace(with text: String) -> Edit {
        let edit = Self.difference(from: displayed, to: text)
        displayed = text
        return edit
    }

    static func difference(from old: String, to new: String) -> Edit {
        let shared = zip(old, new).prefix(while: { $0.0 == $0.1 }).count
        let deleted = String(old.dropFirst(shared))
        return Edit(deleteCount: old.count - shared, text: String(new.dropFirst(shared)),
                    deleteUTF16Count: deleted.utf16.count, deleted: deleted)
    }
}
