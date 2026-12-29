import HannyeongCore

enum DirectLanguage: String, Equatable { case english, korean }

/// A word's reading with the probability of every candidate reading.
struct DirectReading: Equatable {
    let text: String
    let probabilities: [String: Double]
    var confidence: Double { probabilities[text]! }

    // Model probabilities are not measured accuracy.
    /// For a reading that stands but says nothing about the language of the next word.
    static let hold = 0.9
    /// From here on, a reading says which language is being typed.
    static let confirming = 0.95

    /// The language this word shows is being typed. Nil when it is short, mixed or unsure.
    func confirmedLanguage(raw: String) throws -> DirectLanguage? {
        guard raw.count >= 3, confidence >= Self.confirming else { return nil }
        return text == raw ? .english : text == (try HangulComposer.compose(raw)) ? .korean : nil
    }
}

/// The decision on a finished word.
struct DirectResolution: Equatable {
    let text: String
    var confirmedLanguage: DirectLanguage? = nil
    var basis: Basis? = nil

    /// How the word was read, for the typing record.
    struct Basis: Equatable {
        let source: String
        var score: Double?
        var englishScore: Double?
        var koreanScore: Double?
        /// Nil when no switched word applied, otherwise whether it changed the reading.
        var learned: Bool?
    }
}
