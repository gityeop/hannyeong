import Foundation

/// Rules for inserting a closing bracket or double quote with its opener.
/// `before` and `after` are the characters next to the caret before the opener is inserted; nil is a text edge.
public enum PairAutoClose {
    public static let enabledKey = "composition.autoClosePairsEnabled"

    public static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? false
    }

    /// The single quote is excluded: it cannot be told apart from an apostrophe.
    public static func closer(for opener: Character) -> Character? {
        switch opener {
        case "(": ")"
        case "[": "]"
        case "{": "}"
        case "\"": "\""
        default: nil
        }
    }

    public static func opener(for closer: Character) -> Character? {
        switch closer {
        case ")": "("
        case "]": "["
        case "}": "{"
        case "\"": "\""
        default: nil
        }
    }

    public static func shouldClose(_ opener: Character, before: Character?, after: Character?) -> Bool {
        guard closer(for: opener) != nil else { return false }
        if let after, !after.isWhitespace, !")]},;".contains(after) { return false }
        if opener == "\"", let before, before.isLetter || before.isNumber { return false }
        return true
    }
}
