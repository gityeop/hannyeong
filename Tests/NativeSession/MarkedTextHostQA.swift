import AppKit
import Carbon

// A game-style chat box: it takes IMK composition through NSTextInputClient but is not an
// accessibility text field, like League of Legends' in-game chat. Runs against the installed,
// running Hannyeong with real HID key events, so this window must stay frontmost.
let hannyeong = "com.yeop.inputmethod.Hannyeong"

final class GameChatView: NSView, NSTextInputClient {
    var committed = ""
    var marked = ""
    override var acceptsFirstResponder: Bool { true }
    override func isAccessibilityElement() -> Bool { false }
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func doCommand(by selector: Selector) {}

    private func plain(_ string: Any) -> String {
        (string as? NSAttributedString)?.string ?? string as? String ?? ""
    }
    private func replace(_ range: NSRange, in text: String, with string: String) -> String {
        let utf16 = Array(text.utf16)
        guard range.location != NSNotFound, NSMaxRange(range) <= utf16.count else { return text + string }
        return String(utf16CodeUnits: Array(utf16[..<range.location]), count: range.location) + string +
            String(utf16CodeUnits: Array(utf16[NSMaxRange(range)...]), count: utf16.count - NSMaxRange(range))
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        committed = replace(replacementRange, in: committed, with: plain(string))
        marked = ""
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if replacementRange.location != NSNotFound { committed = replace(replacementRange, in: committed, with: "") }
        marked = plain(string)
    }
    func unmarkText() { committed += marked; marked = "" }
    func selectedRange() -> NSRange { NSRange(location: committed.utf16.count + marked.utf16.count, length: 0) }
    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: committed.utf16.count, length: marked.utf16.count)
    }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    // Like a game, expose no document text back to the input method.
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        window.map { $0.convertToScreen(convert(bounds, to: nil)) } ?? .zero
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}

func select(_ id: String) {
    let sources = TISCreateInputSourceList([kTISPropertyInputSourceID: id] as CFDictionary, false)?
        .takeRetainedValue() as? [TISInputSource] ?? []
    precondition(!sources.isEmpty, "Missing input source: \(id)")
    precondition(TISSelectInputSource(sources[0]) == noErr)
}

func currentSource() -> String {
    let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    return Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(source, kTISPropertyInputSourceID)!)
        .takeUnretainedValue() as String
}

let expected = CommandLine.arguments.dropFirst().first ?? "안녕 hello "
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 600, height: 120),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.title = "한녕 게임 채팅 검사 — 끝날 때까지 이 창을 앞에 두세요"
let view = GameChatView(frame: window.contentView!.bounds)
window.contentView!.addSubview(view)
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
window.makeFirstResponder(view)
let previous = currentSource()

DispatchQueue.global().async {
    Thread.sleep(forTimeInterval: 1.5)
    DispatchQueue.main.sync { select(hannyeong) }
    Thread.sleep(forTimeInterval: 1.0)
    let source = CGEventSource(stateID: .hidSystemState)
    // dkssud␠hello␠ on a US key layout
    let codes: [CGKeyCode] = [2, 40, 1, 1, 32, 2, 49, 4, 14, 37, 37, 31, 49]
    for code in codes {
        for down in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.06)
        }
        if code == 49 { Thread.sleep(forTimeInterval: 1.2) }
    }
    Thread.sleep(forTimeInterval: 1.0)
    DispatchQueue.main.sync {
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        let actual = view.committed + view.marked
        select(previous)
        print("frontmost=\(frontmost) expected=\(expected.debugDescription) actual=\(actual.debugDescription)")
        exit(frontmost && actual == expected ? 0 : 1)
    }
}
app.run()
