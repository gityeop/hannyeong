import Foundation

/// The word whose language right Command switched last, kept until nothing can switch it again.
/// Escape drops the word.
struct SwitchedWord {
    let first: DirectSession.FeedbackTarget
    var target: DirectSession.FeedbackTarget
    /// Whether a decision confirmed the field while the word stood in it.
    var fieldConfirmed: Bool
    /// Read when the key was pressed: after Return a terminal's password prompt is already gone.
    let passwordPrompt: Task<Bool, Never>
    /// Pressing twice puts the first text back, whatever had chosen it.
    var isFix: Bool { target.raw != first.raw || target.text != first.text }
}
