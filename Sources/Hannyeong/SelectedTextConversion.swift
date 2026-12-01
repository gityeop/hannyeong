import AppKit
import InputMethodKit
import HannyeongCore
import os

/// Right ⌘ on a selection re-reads only the mistyped parts as the other layout, e.g. "tit" → "샷".
@MainActor
enum SelectedTextConversion {
    private static let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "Shortcuts")
    private static let maximumUTF16 = 2_000
    /// Terminal selections are output, not editable text; a replacement would type at the prompt.
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "io.alacritty", "org.alacritty", "com.github.wez.wezterm", "dev.warp.Warp-Stable", "co.zeit.hyper",
    ]

    /// Returns nil when nothing was converted, so right ⌘ keeps its usual language toggle.
    /// Otherwise returns whether the caret now follows Korean text.
    static func convert(in client: any IMKTextInput) -> Bool? {
        if let bundleID = client.bundleIdentifier(), terminals.contains(bundleID) { return nil }
        let selected = client.selectedRange()
        guard selected.location != NSNotFound, selected.length > 0, selected.length <= maximumUTF16 else { return nil }
        let marked = client.markedRange()
        guard marked.location == NSNotFound || marked.length == 0 else { return nil }
        guard let original = client.attributedSubstring(from: selected)?.string, original.utf16.count == selected.length else {
            logger.notice("Selection conversion skipped; the selected text is unreadable")
            return nil
        }
        do {
            // Auto-selected fields (address bars, Finder rename) hold real words, which stay as they are.
            let english = try LocalModelService.wordFrequencies().english
            guard let result = try LayoutConversion.convert(original, isEnglishWord: { english[$0] != nil }) else {
                logger.notice("Selection conversion skipped; nothing reads as mistyped")
                return nil
            }
            client.insertText(result.text, replacementRange: selected)
            UsageStats.shared.record(.selectionConversion, app: client.bundleIdentifier())
            logger.notice("Selection converted; removedUTF16=\(selected.length) insertedUTF16=\(result.text.utf16.count) korean=\(result.endsInKorean)")
            return result.endsInKorean
        } catch {
            logger.error("Selection conversion failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }
}
