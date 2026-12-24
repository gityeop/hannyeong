import Foundation
import HannyeongCore

/// The word whose language right Command switched last, kept until nothing can switch it again.
/// Escape drops the word.
struct SwitchedWord {
    let first: DirectSession.FeedbackTarget
    var target: DirectSession.FeedbackTarget
    /// The parts of `target` switched before more letters followed.
    var fixed: [DirectSession.FixedPart]
    /// Whether a decision confirmed the field while the word stood in it.
    var fieldConfirmed: Bool
    /// Read when the key was pressed: after Return a terminal's password prompt is already gone.
    let passwordPrompt: Task<Bool, Never>
    /// What to learn. In a word of one language, such as `what` after a switched `wha`, that is the word;
    /// in a mixed one, such as `cmd를`, the part that was switched. Pressing twice puts the first text back,
    /// whatever had chosen it, so there is nothing to learn, also when letters follow.
    var fix: DirectSession.FeedbackTarget? {
        guard target.raw != first.raw || target.text != first.text else { return nil }
        guard let part = fixed.first else { return target }
        let raw = String(target.raw.prefix(part.count))
        guard raw != first.raw || part.text != first.text else { return nil }
        if target.text == target.raw || target.text == (try? HangulComposer.compose(target.raw)) { return target }
        return .init(revision: 0, raw: raw, before: target.before, text: part.text, separator: "", wordID: target.wordID)
    }
}
