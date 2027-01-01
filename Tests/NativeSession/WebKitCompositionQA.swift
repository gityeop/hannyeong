import AppKit
import HannyeongCore
import HannyeongInputRuntime
import InputMethodKit
import WebKit

/// `CommittedTextSelection` reports here when a settings link cannot be opened, which no test does.
@MainActor
final class AppSupport {
    static let shared = AppSupport()
    func reportConfigurationError(_ error: Error) { fatalError("\(error)") }
}

/// Types with automatic detection off into a real WebKit page and checks what the page receives.
/// The page follows ProseMirror's rule for Safari: an Enter within 200 ms of `compositionend` is
/// ignored, and the paragraph WebKit then inserts counts as an Enter without Shift.
@main
private struct WebKitCompositionQA {
    static let html = """
    <!doctype html><style>#editor { white-space: pre-wrap }</style>
    <div id="editor" contenteditable></div><textarea id="area"></textarea>
    <script>
    let log = [], ended = 0
    for (const type of ["compositionstart", "compositionend"])
        addEventListener(type, () => { if (type == "compositionend") ended = Date.now(); log.push(type) }, true)
    editor.addEventListener("keydown", event => {
        if (event.key != "Enter" || ended > Date.now() - 200) return
        event.preventDefault()
        log.push(event.shiftKey ? "break" : "send")
    })
    editor.addEventListener("beforeinput", event => {
        if (event.inputType == "insertParagraph") { event.preventDefault(); log.push("send") }
    })
    function open(target, text) {
        document.activeElement.blur()
        ended = 0
        if (target == "area") { area.value = text; area.focus(); area.setSelectionRange(text.length, text.length) }
        else { editor.textContent = text; editor.focus(); getSelection().selectAllChildren(editor); getSelection().collapseToEnd() }
        log = []
    }
    function result(target) {
        return JSON.stringify({ text: target == "area" ? area.value : editor.textContent, log: log.join(" ") })
    }
    </script>
    """

    struct Failure: Error, CustomStringConvertible { let description: String }
    struct Result: Decodable, Equatable { let text: String; let log: String }
    enum Key { case letters(String), space, enter, shiftEnter, backspace, optionBackspace, escape, rightCommand, moveCaret }

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); print("PASS WebKit composition"); exit(0) }
            catch { fputs("WebKit composition QA failed: \(error)\n", stderr); exit(1) }
        }
        application.run()
    }

    @MainActor
    static func run() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Saved corrections decide every word, so no model runs.
        let store = CorrectionStore(url: folder.appendingPathComponent("corrections.json"))
        for (raw, text) in [("gksrmf", "한글"), ("dkssud", "안녕"), ("hello", "hello"), ("gks", "한")] {
            try store.record(raw: raw, before: "", rejected: "", preferred: text, scope: .always)
        }
        let local = LocalDecisionClient(runtime: .init(python: "/usr/bin/false", worker: "", model: ""),
                                        personalURL: folder.appendingPathComponent("personal.json"))
        let suite = "HannyeongWebKitQA." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let page = WebKitPage(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let window = NSWindow(contentRect: page.frame, styleMask: .titled, backing: .buffered, defer: true)
        window.contentView = page
        window.makeFirstResponder(page)
        page.loadHTMLString(html, baseURL: nil)
        for _ in 0..<200 where (try? await page.evaluateJavaScript("typeof result")) as? String != "function" {
            try await Task.sleep(for: .milliseconds(50))
        }
        let client = WebKitPageClient()
        client.page = page

        func type(_ keys: [Key], in target: String = "editor", after text: String = "", attributes: [String]? = nil) async throws -> Result {
            client.attributes = attributes
            _ = try await page.callAsyncJavaScript("open(target, text)", arguments: ["target": target, "text": text], contentWorld: .page)
            var errors: [Error] = []
            let session = CompositionSession(client: client, corrections: store, localClient: local,
                                             wordFrequencies: try JSONDecoder().decode(WordFrequencies.self, from: Data(#"{"english":{},"korean":{}}"#.utf8)),
                                             previewDefaults: defaults, hostBundleID: client.bundleIdentifier(),
                                             liveDetectionOverride: false, onError: { errors.append($0) })
            func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
                page.keyHandled = session.handle(event)
                page.keyDown(with: event)
            }
            for key in keys {
                switch key {
                case .letters(let letters): for letter in letters { press(String(letter), 0) }
                case .space: press(" ", 49)
                case .enter: press("\r", 36)
                case .shiftEnter: press("\r", 36, .shift)
                case .backspace: press("\u{7f}", 51)
                case .optionBackspace: press("\u{7f}", 51, .option)
                case .escape: press("\u{1b}", 53)
                case .rightCommand: session.toggleLanguage()
                case .moveCaret: _ = try await page.evaluateJavaScript("getSelection().collapse(editor.firstChild, 0)")
                }
            }
            // The page answers in order, so this reads what every key above left.
            _ = client.selectedRange()
            try await Task.sleep(for: .milliseconds(50))
            session.deactivate()
            if let error = errors.first { throw error }
            let json = try await page.callAsyncJavaScript("return result(target)", arguments: ["target": target], contentWorld: .page) as? String
            return try JSONDecoder().decode(Result.self, from: Data((json ?? "").utf8))
        }
        func expect(_ name: String, _ actual: Result, _ text: String, _ log: String = "") throws {
            guard actual == Result(text: text, log: log) else {
                throw Failure(description: "\(name): got \(actual), expected \(text.debugDescription) and \(log.debugDescription)")
            }
            print("\(name): \(text.debugDescription) \(log)")
        }

        // The page must still catch the fault: marked text sends the message on Shift-Return.
        let marked = NSTextView().validAttributesForMarkedText().map(\.rawValue)
        try expect("marked text, Shift-Return", await type([.letters("gksrmf"), .shiftEnter], attributes: marked),
                   "한글", "compositionstart compositionend send")

        for _ in 0..<10 {
            try expect("Shift-Return while composing", await type([.letters("gksrmf"), .shiftEnter]), "한글", "break")
            try expect("Return while composing", await type([.letters("gksrmf"), .enter]), "한글", "send")
            try expect("Return right after a space", await type([.letters("gksrmf"), .space, .enter]), "한글 ", "send")
            try expect("Shift-Return right after a space", await type([.letters("gksrmf"), .space, .shiftEnter]), "한글 ", "break")
        }
        try expect("Shift-Return that turns the word English", await type([.letters("hello"), .shiftEnter], after: "앞 "), "앞 hello", "break")
        try expect("words in a row", await type([.letters("dkssud"), .space, .letters("hello"), .space, .letters("gksrmf"), .shiftEnter]),
                   "안녕 hello 한글", "break")
        try expect("Backspace takes one jamo", await type([.letters("gksrm"), .backspace, .backspace, .shiftEnter], after: "앞 "), "앞 한", "break")
        try expect("Backspace on the only jamo", await type([.letters("g"), .backspace, .letters("gks"), .shiftEnter], after: "앞"), "앞한", "break")
        try expect("Option-Backspace takes only the word", await type([.letters("gksrmf"), .optionBackspace], after: "앞"), "앞", "compositionend")
        try expect("Escape keeps the keys", await type([.letters("gksrmf"), .escape, .shiftEnter], after: "앞 "), "앞 gksrmf", "break")
        try expect("right Command while composing", await type([.letters("gksrmf"), .rightCommand, .shiftEnter], after: "앞 "), "앞 gksrmf", "break")
        try expect("right Command after the word", await type([.letters("gksrmf"), .space, .rightCommand, .rightCommand], after: "앞 "), "앞 한글 ")
        try expect("caret moved by the page", await type([.letters("gks"), .moveCaret, .letters("dkssud"), .shiftEnter], after: "앞 "), "안녕앞 한", "break")
        try expect("text area", await type([.letters("dkssud"), .space, .letters("gksrm"), .backspace, .letters("mf"), .space], in: "area", after: "앞\n\n"),
                   "앞\n\n안녕 한글 ")
    }
}
