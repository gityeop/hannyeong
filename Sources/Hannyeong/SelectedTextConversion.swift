import AppKit
import InputMethodKit
import HannyeongCore
import os

/// Right ⌘ on a selection re-reads only the selected text as the other layout, e.g. "tit" → "샷".
@MainActor
enum SelectedTextConversion {
    private static let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "Shortcuts")
    private static let maximumUTF16 = 2_000
    /// Terminal selections are output, not editable text; a replacement would type at the prompt.
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "io.alacritty", "org.alacritty", "com.github.wez.wezterm", "dev.warp.Warp-Stable", "co.zeit.hyper",
    ]

    /// Returns true when the client had a selection, so the tap must not also reverse the last word.
    static func convert(in client: any IMKTextInput) -> Bool {
        if let bundleID = client.bundleIdentifier(), terminals.contains(bundleID) { return false }
        let selected = client.selectedRange()
        guard selected.location != NSNotFound, selected.length > 0 else { return false }
        let marked = client.markedRange()
        guard marked.location == NSNotFound || marked.length == 0 else { return false }
        guard selected.length <= maximumUTF16 else {
            logger.notice("Selection conversion skipped; selectedUTF16=\(selected.length)")
            return true
        }
        guard let original = client.attributedSubstring(from: selected)?.string, original.utf16.count == selected.length else {
            logger.notice("Selection conversion skipped; the selected text is unreadable")
            return true
        }
        do {
            guard let converted = try LayoutConversion.convert(original) else {
                logger.notice("Selection conversion skipped; nothing to convert")
                return true
            }
            client.insertText(converted, replacementRange: selected)
            logger.notice("Selection converted; removedUTF16=\(selected.length) insertedUTF16=\(converted.utf16.count)")
        } catch {
            logger.error("Selection conversion failed: \(String(describing: error), privacy: .private)")
        }
        return true
    }
}
