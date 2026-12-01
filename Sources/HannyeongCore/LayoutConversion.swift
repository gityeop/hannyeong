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
        /// Whether the selection became Korean, which the next typed word should follow.
        public let endsInKorean: Bool
    }

    /// Converts the selection to the other layout, keeping digits, spaces and symbols.
    /// - With any Latin letters, the Latin runs become Hangul and existing Hangul stays,
    ///   so "스크린tit을" becomes "스크린샷을".
    /// - With Hangul only, the Hangul becomes its two-set keys, so "ㅅㄷㄴㅅ" becomes "test".
    /// Returns nil when nothing would change, such as digits only.
    public static func convert(_ text: String) throws -> Result? {
        let normalized = text.precomposedStringWithCanonicalMapping
        let toKorean = normalized.unicodeScalars.contains(where: isLatinLetter)
        var output = ""
        for run in runs(normalized) {
            switch run.script {
            case .latin: output += try HangulComposer.compose(run.text)
            case .hangul: output += toKorean ? run.text : keys(for: run.text)
            case .other: output += run.text
            }
        }
        return output == normalized ? nil : Result(text: output, endsInKorean: toKorean)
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
