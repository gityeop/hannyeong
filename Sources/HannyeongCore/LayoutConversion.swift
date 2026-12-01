import Foundation

/// Re-reads text typed with the wrong input source as the other two-set layout.
public enum LayoutConversion {
    private static let leads = ["r","R","s","e","E","f","a","q","Q","t","T","d","w","W","c","z","x","v","g"]
    private static let vowels = ["k","o","i","O","j","p","u","P","h","hk","ho","hl","y","n","nj","np","nl","b","m","ml","l"]
    private static let tails = ["","r","R","rt","s","sw","sg","e","f","fr","fa","fq","ft","fx","fv","fg","a","q","qt","t","T","d","w","c","z","x","v","g"]
    private static let jamo: [Character: String] = Dictionary(uniqueKeysWithValues:
        Array(zip("ㄱㄲㄳㄴㄵㄶㄷㄸㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅃㅄㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ",
            ["r","R","rt","s","sw","sg","e","E","f","fr","fa","fq","ft","fx","fv","fg","a","q","Q","qt","t","T","d","w","W","c","z","x","v","g"]))
        + Array(zip("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ", vowels)))

    public struct Result: Equatable, Sendable {
        public let text: String
        /// The language of the last converted run, which the next typed word should follow.
        public let endsInKorean: Bool
    }

    /// Converts each run that reads as text typed with the wrong input source and keeps the rest.
    /// - A Latin run becomes Hangul only when it composes into complete syllables,
    ///   so "스크린tit을" becomes "스크린샷을" but an English word such as "report" stays.
    /// - A Hangul run becomes its two-set keys only when it holds a bare jamo or its keys form
    ///   a known English word, so "ㅛㅐㅕ" becomes "you" but "보고서" stays.
    /// Returns nil when no run would change.
    public static func convert(_ text: String, isEnglishWord: (String) -> Bool = { _ in false }) throws -> Result? {
        var output = "", endsInKorean: Bool?
        for run in runs(text.precomposedStringWithCanonicalMapping) {
            switch run.script {
            case .latin:
                let composed = try HangulComposer.compose(run.text)
                if composed.unicodeScalars.allSatisfy(isSyllable) {
                    output += composed
                    endsInKorean = true
                    continue
                }
            case .hangul:
                let typed = keys(for: run.text)
                if run.text.unicodeScalars.contains(where: isJamo) || isEnglishWord(typed.lowercased()) {
                    output += typed
                    endsInKorean = false
                    continue
                }
            case .other: break
            }
            output += run.text
        }
        guard let endsInKorean else { return nil }
        return Result(text: output, endsInKorean: endsInKorean)
    }

    /// The two-set keys that type the given Hangul. Non-Hangul characters are kept.
    public static func keys(for text: String) -> String {
        var keys = ""
        for character in text.precomposedStringWithCanonicalMapping {
            guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
                keys.append(character)
                continue
            }
            if (0xAC00...0xD7A3).contains(scalar.value) {
                let index = Int(scalar.value - 0xAC00)
                keys += leads[index / 588] + vowels[(index / 28) % 21] + tails[index % 28]
            } else {
                keys += jamo[character] ?? String(character)
            }
        }
        return keys
    }

    private enum Script { case latin, hangul, other }

    private static func runs(_ text: String) -> [(script: Script, text: String)] {
        var runs: [(script: Script, text: String)] = []
        for scalar in text.unicodeScalars {
            let script: Script = isLatinLetter(scalar) ? .latin : isSyllable(scalar) || isJamo(scalar) ? .hangul : .other
            if runs.last?.script == script { runs[runs.count - 1].text.unicodeScalars.append(scalar) }
            else { runs.append((script, String(scalar))) }
        }
        return runs
    }

    private static func isSyllable(_ scalar: Unicode.Scalar) -> Bool { (0xAC00...0xD7A3).contains(scalar.value) }
    private static func isJamo(_ scalar: Unicode.Scalar) -> Bool { (0x3131...0x3163).contains(scalar.value) }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
    }
}
