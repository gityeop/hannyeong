import Foundation

/// A word whose language was switched by hand. It tilts the model's scores for exactly these keys,
/// and the text before the word still decides. The text before a switch is never kept.
public struct LearnedWord: Codable, Equatable, Sendable {
    /// Two switches the same way lean fully, one leans half as much.
    public static let limit = 2
    /// After text, a fully tilted word is English only where its Korean lead is this far below the lead without
    /// context, whichever way it was switched. Where nothing comes before it, the learned side wins by `lead`.
    /// Both were set on invented sentences in December 2026.
    static let slack = 2.5
    static let lead = 1.0

    public let raw: String
    /// Above zero toward English as typed, below zero toward Korean.
    public internal(set) var count: Int
    /// The model's Korean score minus its English score with nothing before the word.
    public internal(set) var gap: Double
    /// The model `gap` was measured with.
    public internal(set) var modelID: String
    /// The day it was last switched or read, in days since 1970.
    public internal(set) var lastUsed: Int

    public init(raw: String, count: Int, gap: Double, modelID: String, lastUsed: Int = LearnedWords.today()) {
        self.raw = raw
        self.count = count
        self.gap = gap
        self.modelID = modelID
        self.lastUsed = lastUsed
    }

    /// Files written before days were kept count as used today.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        raw = try values.decode(String.self, forKey: .raw)
        count = try values.decode(Int.self, forKey: .count)
        gap = try values.decode(Double.self, forKey: .gap)
        modelID = try values.decode(String.self, forKey: .modelID)
        lastUsed = try values.decodeIfPresent(Int.self, forKey: .lastUsed) ?? LearnedWords.today()
    }

    /// The Korean score minus the English score, from the model's probabilities of the two whole readings.
    /// Nil when a rule answered instead of the model.
    public static func gap(raw: String, korean: String, probabilities: [String: Double]) -> Double? {
        guard raw != korean, let english = probabilities[raw], let korean = probabilities[korean] else { return nil }
        // The worker's probabilities are Float; one that vanished still has a score.
        let least = Double(Float.leastNonzeroMagnitude)
        return log(max(korean, least)) - log(max(english, least))
    }

    /// The reading once the tilt is added, or nil where it does not apply: a mixed reading stays the
    /// model's, and so does a word whose own score without context is already on the learned side.
    public func reading(korean: String, before: String, predicted: String, probabilities: [String: Double]) -> String? {
        guard count != 0, predicted == raw || predicted == korean,
              let current = Self.gap(raw: raw, korean: korean, probabilities: probabilities) else { return nil }
        let direction: Double = count > 0 ? 1 : -1
        let full = Self.hasContext(before) ? max(0, direction * (gap - Self.slack)) : max(0, direction * gap) + Self.lead
        let push = full * min(1, Double(abs(count)) / Double(Self.limit))
        guard push > 0 else { return nil }
        return (push - direction * current > 0) == (count > 0) ? raw : korean
    }

    /// Whether the line before the word has a letter, or ends in a digit (`3` before 층).
    static func hasContext(_ before: String) -> Bool {
        let line = before.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        guard let last = line.last(where: { !$0.isWhitespace }) else { return false }
        return last.isNumber || line.contains(where: \.isLetter)
    }
}

/// The switched words, at most one entry per key sequence.
public struct LearnedWords: Codable, Sendable {
    public static let limit = 500
    /// A word neither switched nor typed for this long is forgotten.
    public static let keepDays = 180
    public static func today() -> Int { Int(Date().timeIntervalSince1970 / 86_400) }

    public private(set) var entries: [LearnedWord] = []

    public init() {}

    public subscript(raw: String) -> LearnedWord? { entries.first { $0.raw == raw } }

    /// One switch moves the count one step, so a switch back undoes one. At zero the word is forgotten.
    @discardableResult
    public mutating func record(raw: String, towardEnglish: Bool, gap: Double, modelID: String, today: Int = LearnedWords.today()) -> LearnedWord? {
        let count = (self[raw]?.count ?? 0) + (towardEnglish ? 1 : -1)
        entries.removeAll { $0.raw == raw }
        guard count != 0 else { return nil }
        let word = LearnedWord(raw: raw, count: max(-LearnedWord.limit, min(LearnedWord.limit, count)), gap: gap,
                               modelID: modelID, lastUsed: today)
        entries.append(word)
        tidy(today: today)
        return word
    }

    /// Whether this is the word's first use today.
    public mutating func use(_ raw: String, today: Int = LearnedWords.today()) -> Bool {
        guard let index = entries.firstIndex(where: { $0.raw == raw }), entries[index].lastUsed < today else { return false }
        entries[index].lastUsed = today
        return true
    }

    /// Forgets words unused for `keepDays`, then the ones unused longest beyond `limit`.
    public mutating func tidy(today: Int = LearnedWords.today()) {
        entries.removeAll { today - $0.lastUsed > Self.keepDays }
        while entries.count > Self.limit, let oldest = entries.map(\.lastUsed).min() {
            entries.remove(at: entries.firstIndex { $0.lastUsed == oldest }!)
        }
    }

    /// Another model scores the word differently, so its gap is measured again.
    public mutating func remeasure(raw: String, gap: Double, modelID: String) -> LearnedWord? {
        guard let index = entries.firstIndex(where: { $0.raw == raw }) else { return nil }
        entries[index].gap = gap
        entries[index].modelID = modelID
        return entries[index]
    }

    public mutating func remove(_ raws: Set<String>) { entries.removeAll { raws.contains($0.raw) } }
}
