import AppKit

/// The letters of a word that reached the host before its text field was known. The word is composed
/// only once the field shows exactly these letters at its caret.
struct PassedWord {
    private(set) var letters: String
    /// The process the letters were sent to.
    let pid: Int64
    /// The last letter's key event, which routes the word's replacement.
    private(set) var event: CGEvent
    /// Why the word has not been taken over, for the diagnostic log.
    var status: Check.Failure = .fieldNotConfirmed
    private var failedChecks = 0

    init(_ letters: String, pid: Int64, event: CGEvent) {
        self.letters = letters
        self.pid = pid
        self.event = event
    }

    mutating func append(_ text: String, event: CGEvent) {
        letters += text
        self.event = event
        failedChecks = 0
    }

    /// Whether a field that did not show the letters yet is worth another check: three for each letter.
    mutating func canCheckAgain() -> Bool {
        failedChecks += 1
        return failedChecks < 3 && (status == .textDiffers || status == .unreadable)
    }

    enum Check: Equatable {
        case found
        case failed(Failure)

        enum Failure {
            case fieldNotConfirmed, unsupportedField, unreadable, textSelected, textDiffers

            var code: StaticString {
                switch self {
                case .fieldNotConfirmed: return "field-not-confirmed"
                case .unsupportedField: return "unsupported-field"
                case .unreadable: return "unreadable"
                case .textSelected: return "text-selected"
                case .textDiffers: return "text-differs"
                }
            }
        }
    }

    /// Whether `letters` are a whole word that ends at the caret of `field`. Runs on a worker: the
    /// host may still be inserting the last letter, so the field is read until it shows it.
    static func check(_ letters: String, in field: SettingsPane.Field, timeout: TimeInterval = 0.1,
                      wait: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Check {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        while true {
            let result = read(letters, in: field)
            guard case .failed = result, DispatchTime.now().uptimeNanoseconds < deadline else { return result }
            wait(0.01)
        }
    }

    private static func read(_ letters: String, in field: SettingsPane.Field) -> Check {
        guard let caret = field.selection() else { return .failed(.unreadable) }
        guard caret.length == 0 else { return .failed(.textSelected) }
        let length = letters.utf16.count
        guard caret.location >= length else { return .failed(.textDiffers) }
        // One more character shows whether the word began before the first remembered letter.
        let start = max(0, caret.location - length - 1)
        guard let text = field.string(NSRange(location: start, length: caret.location - start)) else { return .failed(.unreadable) }
        guard text.utf16.count == caret.location - start, text.hasSuffix(letters), text.dropLast(letters.count).last?.isLetter != true,
              field.selection() == caret else { return .failed(.textDiffers) }
        return .found
    }
}
