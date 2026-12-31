import AppKit
import Carbon
@testable import HannyeongInputRuntime

private final class SavePanelView: CoordinatorView {
    override func bundleIdentifier() -> String { "com.apple.appkit.xpc.openAndSavePanelService" }
}

@main struct CoordinatorQA {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard !IsSecureEventInputEnabled() else {
            fputs("ERROR secure input is active during coordinator QA\n", stderr)
            exit(2)
        }
        UserDefaults.standard.register(defaults: [CompositionPreviewSettings.liveEnabledKey: true])
        let first = CoordinatorView(frame: .zero)
        let second = CoordinatorView(frame: .zero)
        let firstOutput = NativeNotionOutput(client: first, clientOwner: .kakaoTalk)
        let secondOutput = NativeNotionOutput(client: second, clientOwner: .kakaoTalk)
        let engine = NativeInputEngine()
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: 0, context: nil, characters: "d",
                                   charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!
        engine.prepare()
        engine.refreshConfiguration(savePanel: NativeSheetReplacement(client: first))
        guard engine.handleNative(event, output: firstOutput), first.string == "ㅇ" else {
            fail("initial client A key was not consumed")
        }
        let panel = SavePanelView(frame: .zero)
        guard NativeSheetReplacement(client: first) == nil,
              let savePanel = NativeSheetReplacement(client: panel) else {
            fail("only the save panel may register a filename replacement target")
        }
        let resets = TypingEngine.latest.resetCount
        engine.refreshConfiguration(savePanel: savePanel)
        engine.refreshConfiguration(savePanel: NativeSheetReplacement(client: second))
        guard engine.handleNative(event, output: firstOutput), first.string == "ㅇㅇ", second.string.isEmpty else {
            fail("client B metadata activation made client A's next key pass through")
        }
        guard TypingEngine.latest.resetCount == resets else {
            fail("client B metadata activation reset client A's live composition")
        }
        guard engine.handleNative(event, output: secondOutput), second.string == "ㅇ" else {
            fail("actual client B key did not acquire output ownership")
        }
        let secondResets = TypingEngine.latest.resetCount
        engine.deactivateNativeOutput(firstOutput)
        guard engine.handleNative(event, output: secondOutput), second.string == "ㅇㅇ",
              first.string == "ㅇㅇ", TypingEngine.latest.resetCount == secondResets else {
            fail("late client A deactivation disturbed client B")
        }
        engine.close()
        print("PASS real NativeInputEngine preserves A through B metadata activation, transfers on B key, and ignores late A deactivation")
        briefSecureInputChecks(event)
    }

    /// Issue #92: KakaoTalk or iTerm2 turns secure input on for about 0.1 seconds. The real secure-input
    /// state machine and the real NativeInputEngine run on the reported order of events; the input
    /// source, the clock and secure input are the test's. No input source or key of this Mac is touched.
    @MainActor static func briefSecureInputChecks(_ key: NSEvent) {
        let owner = "com.yeop.inputmethod.Hannyeong", canadian = "com.apple.keylayout.Canadian"
        // Secure input turns on at each start and off at each end, in seconds.
        let episodes: [(name: String, secure: [ClosedRange<Double>])] = [
            ("the reported 0.1-second secure input", [0.05...0.15]),
            ("five in a row while the exit settles", (0..<5).map { 0.05 + Double($0) * 0.25...0.15 + Double($0) * 0.25 }),
            ("one that starts just after the source is restored", [0.05...0.15, 0.42...0.52]),
            ("five separate ones", (0..<5).map { 0.05 + Double($0)...0.15 + Double($0) }),
        ]
        // macOS announces a source change late, or never announces the return to 한녕.
        for episode in episodes { for noticeDelay in [0.0, 0.03, 0.15, 0.35, nil] as [Double?] {
            let label = "\(episode.name), notice \(noticeDelay.map { "after \($0) s" } ?? "of the return lost")"
            TypingEngine.source = owner
            let engine = NativeInputEngine()
            engine.prepare()
            let client = CoordinatorView(frame: .zero)
            let output = NativeNotionOutput(client: client, clientOwner: .kakaoTalk)
            guard engine.handleNative(key, output: output), client.string == "ㅇ" else { fail("\(label): first key") }
            var time = 0.0, notices: [Double] = [], switches = 0
            let monitor = DirectSecureInputSource(sourceID: owner, entering: { engine.reset() },
                restored: { engine.resumeAfterSecureInput() },
                isSecure: { episode.secure.contains { $0.contains(time) } },
                currentSource: { TypingEngine.source },
                selectSource: {
                    TypingEngine.source = $0
                    switches += 1
                    if noticeDelay != nil || $0 == canadian { notices.append(time + (noticeDelay ?? 0)) }
                }, asciiLayout: { canadian }, now: { time })
            let end = episode.secure.last!.upperBound + 1
            for tick in 1...Int(end * 100) {
                time = Double(tick) / 100
                if notices.contains(where: { $0 <= time }) {
                    notices.removeAll { $0 <= time }
                    engine.perform(NSSelectorFromString("sourceChanged"))
                    // The engine reads the source on the next turn of the main queue.
                    var handled = false
                    DispatchQueue.main.async { handled = true }
                    while !handled { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
                    monitor.sourceChanged()
                }
                if tick % 10 == 0 { monitor.check() }
                if TypingEngine.source == canadian, noticeDelay == 0, notices.isEmpty {
                    let before = client.string
                    guard !engine.handleNative(key, output: output), client.string == before else {
                        fail("\(label): a key was composed while the English layout was selected")
                    }
                }
            }
            let before = client.string
            guard switches >= 2, TypingEngine.source == owner, TypingEngine.latest.enabled,
                  engine.handleNative(key, output: output), client.string == before + "ㅇ" else {
                fail("\(label): typing stayed in English after the source was restored; switches=\(switches)")
            }
            engine.close()
        } }
        print("PASS brief secure input: typing resumes after one, repeated and overlapping episodes, with a late notice or without one for the return")
    }

    static func fail(_ message: String) -> Never {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}
