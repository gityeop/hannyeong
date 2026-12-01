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

    /// Latin letters become Hangul when the text has any, so "스크린tit을" becomes "스크린샷을".
    /// Otherwise Hangul becomes its two-set keys, so "ㅅㄷㄴㅅ" becomes "test". Other characters stay.
    /// Returns nil when nothing would change.
    public static func convert(_ text: String) throws -> String? {
        let normalized = text.precomposedStringWithCanonicalMapping
        let converted: String
        if normalized.unicodeScalars.contains(where: isLatinLetter) {
            converted = try composeLatinRuns(normalized)
        } else {
            converted = keys(for: normalized)
        }
        return converted == normalized ? nil : converted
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

    private static func composeLatinRuns(_ text: String) throws -> String {
        var result = "", run = ""
        for scalar in text.unicodeScalars {
            if isLatinLetter(scalar) {
                run.unicodeScalars.append(scalar)
                continue
            }
            if !run.isEmpty { result += try HangulComposer.compose(run); run = "" }
            result.unicodeScalars.append(scalar)
        }
        if !run.isEmpty { result += try HangulComposer.compose(run) }
        return result
    }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
    }
}
