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
    // Like League of Legends' chat: Backspace only, no deleteWordBackward: or deleteToBeginningOfLine:.
    override func doCommand(by selector: Selector) {
        guard selector == #selector(deleteBackward(_:)), marked.isEmpty, !committed.isEmpty else { return }
        committed.removeLast()
    }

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

let plainBaseline = CommandLine.arguments.dropFirst().first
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
let source = CGEventSource(stateID: .hidSystemState)

func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
        event.flags = flags
        event.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.06)
    }
    if code == 49 { Thread.sleep(forTimeInterval: 1.2) }
}

func type(_ codes: [CGKeyCode]) { codes.forEach { press($0) } }

func tapRightCommand() {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: 54, keyDown: down)!
        event.type = .flagsChanged
        event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10) : []
        event.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.08)
    }
    // Wait out the double-tap window so each tap is a single toggle.
    Thread.sleep(forTimeInterval: 0.6)
}

func text() -> String { DispatchQueue.main.sync { view.committed + view.marked } }

var failures = 0
func check(_ name: String, _ expected: String) {
    Thread.sleep(forTimeInterval: 0.5)
    let actual = text()
    if actual != expected { failures += 1 }
    print("\(actual == expected ? "PASS" : "FAIL") \(name): expected=\(expected.debugDescription) actual=\(actual.debugDescription)")
}

let dkssud: [CGKeyCode] = [2, 40, 1, 1, 32, 2]
let hello: [CGKeyCode] = [4, 14, 37, 37, 31]

DispatchQueue.global().async {
    Thread.sleep(forTimeInterval: 1.5)
    DispatchQueue.main.sync { select(hannyeong) }
    Thread.sleep(forTimeInterval: 1.0)
    type(dkssud + [49] + hello + [49])
    check("automatic language at Space", plainBaseline ?? "안녕 hello ")
    if plainBaseline == nil {
        press(51, .maskAlternate)
        check("option-Backspace deletes the last word", "안녕 ")
        type(dkssud)
        tapRightCommand()
        check("right Command switches the word being composed", "안녕 dkssud")
        tapRightCommand()
        check("right Command leaves committed text unchanged", "안녕 dkssud")
        press(51, .maskCommand)
        check("command-Backspace deletes to the line start", "")
    }
    DispatchQueue.main.sync {
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        select(previous)
        print("frontmost=\(frontmost) failures=\(failures)")
        exit(frontmost && failures == 0 ? 0 : 1)
    }
}
app.run()
