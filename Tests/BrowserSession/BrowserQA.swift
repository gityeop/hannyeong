import AppKit
import ApplicationServices
import Carbon

private enum Action { case text(String), key(CGKeyCode) }
private struct Case {
    let name: String
    let actions: [Action]
    let expected: String
    var initial = ""
    var caret = 0
}
private struct Result: Codable { let name: String; let delay: Double; let expected: String; let actual: String; let passed: Bool }

@main
private struct BrowserQA {
    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
        return status == .success ? value : nil
    }
    static func main() throws {
        guard CGPreflightPostEventAccess(), AXIsProcessTrusted() else { fatalError("Browser QA requires keyboard and Accessibility permission") }
        let requestedPID = CommandLine.arguments.first(where: { $0.hasPrefix("--pid=") })
            .map { pid_t($0.dropFirst(6))! }
        let app = requestedPID.map { NSRunningApplication(processIdentifier: $0)! }
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first!
        precondition(app.bundleIdentifier == "com.google.Chrome")
        app.activate()
        Thread.sleep(forTimeInterval: 0.5)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let window = attribute(root, kAXFocusedWindowAttribute) as! AXUIElement
        precondition((attribute(window, kAXTitleAttribute) as? String)?.contains("Hannyeong IMK QA") == true,
                     "Open the owned Hannyeong IMK QA page before running")
        let field = attribute(root, kAXFocusedUIElementAttribute) as! AXUIElement
        precondition(attribute(field, kAXRoleAttribute) as? String == kAXTextAreaRole, "QA textarea is not focused")
        let sources = TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource]
        let source = sources.first { source in
            guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return false }
            return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String == "com.yeop.inputmethod.Hannyeong"
        }!
        precondition(TISSelectInputSource(source) == noErr)
        Thread.sleep(forTimeInterval: 0.3)
        func post(_ code: CGKeyCode, flags: CGEventFlags = []) {
            precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier, "Chrome lost focus")
            precondition(CFEqual(attribute(root, kAXFocusedUIElementAttribute) as! AXUIElement, field), "QA field lost focus")
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
                event.flags = flags
                event.post(tap: .cghidEventTap)
            }
        }
        func trace(_ label: String) {
            guard CommandLine.arguments.contains("--trace") else { return }
            var range = CFRange()
            let value = attribute(field, kAXSelectedTextRangeAttribute) as! AXValue
            precondition(AXValueGetValue(value, .cfRange, &range))
            print("TRACE \(label) caret=\(range) text=\((attribute(field, kAXValueAttribute) as! String).debugDescription)")
            fflush(stdout)
        }
        post(53); Thread.sleep(forTimeInterval: 0.05)
        post(0, flags: .maskCommand); Thread.sleep(forTimeInterval: 0.08)
        post(51); Thread.sleep(forTimeInterval: 0.12)
        for stroke in try Keyboard.strokes(for: "dkssud ") {
            post(stroke.code)
            Thread.sleep(forTimeInterval: 0.04)
        }
        Thread.sleep(forTimeInterval: 0.5)
        precondition(attribute(field, kAXValueAttribute) as? String == "안녕 ",
                     "The selected Hannyeong source is not converting in this host; reconnect the input source before testing")
        print("PASS active input source: dkssud -> 안녕"); fflush(stdout)
        let cases: [Case] = [
            Case(name: "koreanThenTwoEnglishWords", actions: [.text("so todo list qhk ")], expected: "내 todo list 봐 "),
            Case(name: "sentenceMiddle", actions: [.text("지금 처럼 이렇게 치다가 to go home 하면 ")], expected: "지금 처럼 이렇게 치다가 새 해 home 하면 "),
            Case(name: "mixedSuffix", actions: [.text("지금 to go homedmf ")], expected: "지금 새 해 home을 "),
            Case(name: "englishSentence", actions: [.text("we are so happy ")], expected: "we are so happy "),
            Case(name: "deleteAndRetypeSpace", actions: [.text("to go "), .key(51), .text(" home ")], expected: "새 해 home "),
            Case(name: "caretAwayAndBack", actions: [.text("to go "), .key(123), .key(124), .text("home ")], expected: "새 해 home "),
            Case(name: "extraSpace", actions: [.text("to  go home ")], expected: "새  해 home "),
            Case(name: "punctuation", actions: [.text("to go home.")], expected: "새 해 home."),
            Case(name: "korean", actions: [.text("togo qhr aksgdl qkedk ")], expected: "새해 복 많이 받아 "),
            Case(name: "returnAndContinue", actions: [.text("to go home\nhello ")], expected: "새 해 home\nhello "),
            Case(name: "backspaceAndContinue", actions: [.text("to go home "), .key(51), .text(" hello ")], expected: "새 해 home hello "),
            Case(name: "utf16PrefixAndSuffix", actions: [.text("to go home ")], expected: "🙂 새 해 home  [tail]", initial: "🙂  [tail]", caret: 3),
            Case(name: "ambiguousSoInKorean", actions: [.text("오늘 기분은 so so 그래도 괜찮아 ")], expected: "오늘 기분은 내 내 그래도 괜찮아 "),
        ]
        var results: [Result] = []
        let repetitions = CommandLine.arguments.first(where: { $0.hasPrefix("--repeats=") })
            .map { Int($0.dropFirst(10))! } ?? 1
        precondition(repetitions > 0)
        for delay in [0.015, 0.12] {
          for _ in 0..<repetitions {
            for fixture in cases {
                let filters = CommandLine.arguments.filter { $0.hasPrefix("--case=") }.map { String($0.dropFirst(7)) }
                if !filters.isEmpty && !filters.contains(fixture.name) { continue }
                post(53); Thread.sleep(forTimeInterval: 0.05)
                post(0, flags: .maskCommand); Thread.sleep(forTimeInterval: 0.08)
                post(51); Thread.sleep(forTimeInterval: 0.12)
                if !fixture.initial.isEmpty {
                    precondition(AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, fixture.initial as CFString) == .success)
                    let valueDeadline = Date().addingTimeInterval(2)
                    while attribute(field, kAXValueAttribute) as? String != fixture.initial && Date() < valueDeadline {
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    precondition(attribute(field, kAXValueAttribute) as? String == fixture.initial, "QA initial text was not applied")
                    // Native cursor keys also synchronize the host's input-method caret cache.
                    post(123, flags: .maskCommand)
                    Thread.sleep(forTimeInterval: 0.05)
                    let prefix = (fixture.initial as NSString).substring(to: fixture.caret)
                    for _ in prefix {
                        post(124)
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    func caretReady() -> Bool {
                        guard let value = attribute(field, kAXSelectedTextRangeAttribute) else { return false }
                        var actual = CFRange()
                        return AXValueGetValue(value as! AXValue, .cfRange, &actual)
                            && actual.location == fixture.caret && actual.length == 0
                    }
                    let caretDeadline = Date().addingTimeInterval(2)
                    while !caretReady() && Date() < caretDeadline { Thread.sleep(forTimeInterval: 0.005) }
                    precondition(caretReady(), "QA initial caret was not applied")
                }
                for action in fixture.actions {
                    switch action {
                    case .text(let text):
                        for stroke in try Keyboard.strokes(for: text) {
                            post(stroke.code, flags: stroke.shift ? .maskShift : [])
                            Thread.sleep(forTimeInterval: delay)
                            trace("key \(stroke.code)")
                        }
                    case .key(let key): post(key); Thread.sleep(forTimeInterval: delay); trace("command \(key)")
                    }
                }
                Thread.sleep(forTimeInterval: 0.5)
                let actual = attribute(field, kAXValueAttribute) as! String
                let result = Result(name: fixture.name, delay: delay, expected: fixture.expected, actual: actual, passed: actual == fixture.expected)
                results.append(result)
                print("\(result.passed ? "PASS" : "FAIL") \(fixture.name) \(delay): \(actual.debugDescription)")
                fflush(stdout)
            }
          }
        }
        try JSONEncoder().encode(results).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        precondition(results.allSatisfy(\.passed), "Real browser input regression failed")
    }
}
