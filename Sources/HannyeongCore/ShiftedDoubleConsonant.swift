import Foundation

/// Korean words that begin with a Shift double consonant. Their keys start with a capital,
/// so the model can take them for an English abbreviation or name.
public enum ShiftedDoubleConsonant {
    private static let consonants: Set<Character> = ["Q", "W", "E", "R", "T"]
    /// Vowel keys that type the same vowel with and without Shift. `O` and `P` are absent.
    private static let unshiftedVowels: Set<Character> = ["k", "i", "j", "u", "h", "y", "n", "b", "m", "l"]
    private static let vowels = unshiftedVowels.union(["o", "p"])
    /// English outweighs a Korean word of this key shape only when it is more frequent by more than this.
    static let englishLead = 0.1

    /// The keys with Shift released on time: `TL` and `RHak` become `Tl` and `Rhak`.
    /// Only a capital double consonant and one such vowel standing alone are a late Shift.
    /// After English text the keys are kept, so `the TL` stays an abbreviation.
    public static func keys(for raw: String, before: String) -> String {
        guard !followsEnglish(before) else { return raw }
        var keys = Array(raw)
        for index in keys.indices.dropLast() where consonants.contains(keys[index]) {
            let vowel = Character(keys[index + 1].lowercased())
            guard keys[index + 1].isUppercase, unshiftedVowels.contains(vowel),
                  index == 0 || !keys[index - 1].isUppercase,
                  index + 2 == keys.count || !keys[index + 2].isUppercase else { continue }
            keys[index + 1] = vowel
        }
        return String(keys)
    }

    /// Whether the lexicon reads these keys as Korean: the whole Korean reading is a known word,
    /// or a known stem with 다, and English is not clearly more frequent.
    public static func isKoreanWord(keys: String, before: String, korean: String, frequencies: WordFrequencies) -> Bool {
        let letters = Array(keys)
        guard letters.count >= 2, consonants.contains(letters[0]), vowels.contains(letters[1]),
              !followsEnglish(before),
              korean.unicodeScalars.allSatisfy({ (0xAC00...0xD7A3).contains($0.value) }) else { return false }
        let stem = korean.count >= 2 && korean.hasSuffix("다") ? String(korean.dropLast()) : korean
        guard let frequency = frequencies.korean[korean] ?? frequencies.korean[stem] else { return false }
        return frequency >= (frequencies.english[keys.lowercased()] ?? 0) - englishLead
    }

    private static func followsEnglish(_ before: String) -> Bool {
        before.last(where: \.isLetter)?.isASCII == true
    }
}

extension LocalDecisionClient {
    /// Korean sentences are full of acronyms, so one says nothing about the words around it: too low to
    /// show which language is being typed (`DirectReading.confirming`).
    static let acronymConfidence = 0.9

    /// The reading of `raw` by candidate text. The lexicon and the model read the keys of
    /// `ShiftedDoubleConsonant`, and the result names the candidates of the keys as typed.
    /// `separator` is what ended the word, or nil. Without `readsAcronyms` the answer is the model's own.
    public func reading(raw: String, before: String, candidates: [Candidate], frequencies: WordFrequencies,
                        separator: String?, startsInEnglish: Bool = false, readsAcronyms: Bool = true) async throws -> (text: String, probabilities: [String: Double]) {
        let keys = ShiftedDoubleConsonant.keys(for: raw, before: before)
        let read = keys == raw ? candidates : try CandidateBuilder.candidates(for: keys, includeSplits: true)
        guard read.count == candidates.count else {
            throw LocalDecisionError(detail: "The late-Shift keys have different candidates: \(raw)", code: "late-shift-candidates")
        }
        if let index = read.firstIndex(where: { $0.splitIndex == nil && $0.text != keys }),
           ShiftedDoubleConsonant.isKoreanWord(keys: keys, before: before, korean: read[index].text,
                                               frequencies: frequencies) {
            return (candidates[index].text, [candidates[index].text: 1])
        }
        let decision = try await decide(raw: keys, before: before, candidates: read)
        let predicted = read.firstIndex { $0.text == decision.predicted }!
        if readsAcronyms, let acronym = AcronymReading.candidate(raw: raw, predicted: candidates[predicted].text, candidates: candidates,
                                                                 before: before, separator: separator,
                                                                 startsInEnglish: startsInEnglish) {
            return (acronym.text, [acronym.text: Self.acronymConfidence])
        }
        return (candidates[predicted].text, Dictionary(uniqueKeysWithValues:
            zip(candidates, read).map { ($0.text, decision.probabilities[$1.id]!) }))
    }
}
