import AppKit
import InputMethodKit

/// Writes the word being typed straight into a WebKit page and replaces its changed end, as Apple's
/// Korean input does, so the page sees no composition events.
///
/// WebKit sends `compositionend` before the keydown that ended the composition. ProseMirror
/// therefore ignores every Enter for 200 ms after `compositionend` in Safari, then reads the new
/// paragraph as an Enter without Shift: Shift-Return sends the message. Without a composition,
/// Return and Shift-Return reach the page as they were typed.
@MainActor
final class WebKitComposition {
    private let client: any IMKTextInput
    private var start: Int?
    private var shown = ""

    init(client: any IMKTextInput) { self.client = client }

    /// True while the current word is written in place; false leaves it to marked text.
    var isActive: Bool { start != nil }

    /// WKWebView lists insertion undo but no replacement range attribute. AppKit text views,
    /// the older WebView and Chromium all list the replacement range.
    static func serves(_ client: any IMKTextInput) -> Bool {
        let attributes = Set((client.validAttributesForMarkedText() ?? []).compactMap { $0 as? String })
        return attributes.contains("NSTextInsertionUndoable") &&
            !attributes.contains("NSTextInputReplacementRangeAttributeName")
    }

    /// Chooses the way a new word is written, before its first letter.
    func begin() {
        shown = ""
        let caret = client.selectedRange().location
        start = caret != NSNotFound && Self.serves(client) ? caret : nil
    }

    /// The page or the user moved the caret away from the word. A host that cannot answer has not.
    var caretLeft: Bool {
        guard let start, !shown.isEmpty else { return false }
        let caret = client.selectedRange()
        return caret.location != NSNotFound && caret != NSRange(location: start + shown.utf16.count, length: 0)
    }

    func show(_ text: String) {
        guard let start, text != shown, !caretLeft else { return }
        var kept = zip(shown, text).prefix { $0 == $1 }.map(\.0)
        // Inserting nothing over a range does not delete it, so a shorter word rewrites its last letter.
        if kept.count == text.count, !kept.isEmpty { kept.removeLast() }
        let prefix = String(kept).utf16.count
        let old = NSRange(location: start + prefix, length: shown.utf16.count - prefix)
        if text.isEmpty {
            client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: old)
        } else {
            client.insertText(String(text.dropFirst(kept.count)),
                              replacementRange: old.length == 0 ? NSRange(location: NSNotFound, length: 0) : old)
        }
        shown = text
    }

    /// Leaves the finished text in the page. Words still waiting are written after it.
    func commit(_ text: String) {
        show(text)
        start = start.map { $0 + shown.utf16.count }
        shown = ""
    }

    /// The host deletes the only letter with the user's own Backspace.
    func leaveDeletionToHost() { shown = "" }
}
