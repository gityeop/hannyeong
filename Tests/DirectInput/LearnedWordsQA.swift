import AppKit
import HannyeongCore
@testable import HannyeongInputRuntime

/// Switches words with right Command and types them again, with the installed model and a temporary store.
/// Every sentence is invented. Nothing is posted and no input source changes.
@main
struct LearnedWordsQA {
    @MainActor static func main() async {
        do { try await run(); exit(0) }
        catch { fputs("Learned words QA failed: \(error)\n", stderr); exit(1) }
    }

    static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw DirectFailure(detail: message) }
    }

    @MainActor static func run() async throws {
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let personal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let suite = "HannyeongLearnedWordsQA." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: personal); defaults.removePersistentDomain(forName: suite) }
        let saved = try JSONDecoder().decode(LocalRuntimeConfiguration.self, from: Data(contentsOf: resources.appendingPathComponent("local-runtime.json")))
        let modelID = try PersonalState.modelID(ofModel: resources.appendingPathComponent(saved.model))
        // The model alone, without learned words.
        let plain = try DirectRuntime(resources: resources, personalDirectory: personal, memory: CorrectionMemory())
        _ = try await plain.client.prepare()
        let store = LearnedWordStore.installed(modelID: modelID, directory: personal, defaults: defaults)
        DiagnosticLog.shared.open(directory: personal.appendingPathComponent("log"))
        let frequencies = try WordFrequencies.load(resources.appendingPathComponent("rule-lexicon.json"))
        let corrections = personal.appendingPathComponent("corrections.json")
        let runtime = DirectRuntime(client: plain.client, frequencies: frequencies, correctionsURL: corrections, memory: CorrectionMemory(), learned: store)

        func read(_ raw: String, _ before: String, _ runtime: DirectRuntime) async throws -> DirectResolution {
            guard case .boundary(let result) = try await runtime.decide(.init(revision: 1, raw: raw, before: before, separator: " ")) else {
                throw DirectFailure(detail: "No boundary decision")
            }
            return result
        }
        func expect(_ raw: String, _ before: String, _ text: String, learned: Bool?, _ name: String) async throws {
            let result = try await read(raw, before, runtime)
            try require(result.text == text && result.basis?.source == "model" && result.basis?.learned == learned,
                        "\(name): \(before)\(raw) became \(result.text), learned=\(String(describing: result.basis?.learned))")
        }
        /// Types the word, a space, right Command and Return through the key tap.
        func fix(_ raw: String, presses: Int = 1) async throws {
            let h = Harness(runtime: runtime)
            h.input.enableForQA()
            let directory = personal.appendingPathComponent("record")
            h.input.recorder = TrainingDataRecorder(directory: directory, defaults: defaults, isSecure: { false }, passwordPrompt: { _ in false })
            var received: Task<Void, Never>?
            h.input.learnSwitch = { word in received = Task { await runtime.learn(raw: word.raw, before: word.before, text: word.text) } }
            for key in raw + " " { h.key(String(key)) }
            for _ in 0..<300 where h.runtimeBoundaryCount == 0 || h.wakeCount > 0 {
                h.flushWake()
                try await Task.sleep(for: .milliseconds(5))
            }
            h.flushWake()
            for press in 0..<presses { h.rightTap(time: CGEventTimestamp(press * 2 + 1) * 1_000_000_000) }
            h.key("\r", code: 36)
            for _ in 0..<20 where received == nil { try await Task.sleep(for: .milliseconds(5)) }
            await received?.value
        }

        /// One field and one store with everything on: a first word typed before its field is known, a switch,
        /// a particle after it, acronyms, and the switched part learned after two times.
        func combined() async throws {
            let words = LearnedWordStore(url: personal.appendingPathComponent("combined.json"), modelID: modelID, defaults: defaults)
            let runtime = DirectRuntime(client: plain.client, frequencies: frequencies,
                                        correctionsURL: personal.appendingPathComponent("none.json"), memory: CorrectionMemory(), learned: words)
            for (time, first) in [(1, "눈"), (2, "눈"), (3, "sns")] {
                let h = Harness(runtime: runtime)
                h.input.enableForQA()
                h.input.recorder = TrainingDataRecorder(directory: personal.appendingPathComponent("record"), defaults: defaults,
                                                        isSecure: { false }, passwordPrompt: { _ in false })
                var received: Task<Void, Never>?
                h.input.learnSwitch = { word in received = Task { await runtime.learn(raw: word.raw, before: word.before, text: word.text) } }
                func shows(_ text: String, _ step: String) async throws {
                    for _ in 0..<400 where h.text != text || h.wakeCount > 0 { h.flushWake(); try await Task.sleep(for: .milliseconds(5)) }
                    // Long enough for a wrong later decision to arrive.
                    for _ in 0..<10 { h.flushWake(); try await Task.sleep(for: .milliseconds(5)) }
                    try require(h.text == text && h.errors.isEmpty, "Combined, time \(time), \(step): \(h.text) instead of \(text) \(h.errors)")
                }
                func field(_ pid: pid_t) -> DirectFocus {
                    let element = AXUIElementCreateApplication(pid)
                    return DirectFocus(pid: pid, field: element, window: element, commands: .keyBindings)
                }
                h.input.updateRoute(field(getpid() + 4321), known: true)
                h.type("sns")
                try require(h.text == "sns" && h.outputEventCount == 0, "A letter was held before its field was known")
                h.input.updateRoute(field(h.pid), known: true)
                try await h.settlePassedWord()
                try await shows(first, "the first word")
                if first != "sns" { h.rightTap(); try await shows("sns", "the switch") }
                else { h.key(" "); h.type("sns"); try await shows("sns sns", "the word learned"); h.rightTap(); try await shows("sns 눈", "switched back")
                       h.rightTap(time: 9_000_000_000); try await shows("sns sns", "pressed twice"); h.key("\r", code: 36); break }
                for key in "fmf" { h.type(String(key)); try await Task.sleep(for: .milliseconds(40)); h.flushWake() }
                try await shows("sns를", "the particle")
                h.key(" "); h.type("vpn"); h.type("dmf"); h.key(" ")
                try await shows("sns를 vpn을 ", "an acronym after it")
                await received?.value
                try require(words.entries.map(\.raw) == ["sns"] && words.entries.map(\.count) == [time], "Time \(time) was counted as \(words.entries.map(\.count))")
                h.key("\r", code: 36)
            }
            // What follows a switched part is read by the model, not by a learned word, even one that wins in any context.
            let always = LearnedWordStore(url: personal.appendingPathComponent("always.json"), modelID: modelID, defaults: defaults)
            for _ in 0..<2 { try always.record(raw: "sns", towardEnglish: true, gap: 50) }
            let leaning = DirectRuntime(client: plain.client, frequencies: frequencies,
                                        correctionsURL: personal.appendingPathComponent("none.json"), memory: CorrectionMemory(), learned: always)
            try require(try await read("sns", "산에 하얗게 쌓인 ", leaning).text == "sns", "The word meant to win in any context does not")
            for before in ["", "이번에 "] {
                let request = DirectSession.Snapshot(revision: 1, raw: "gksrmfsns", before: before, separator: " ",
                                                     fixed: [.init(count: 6, text: "한글", koreanStart: 0)])
                guard case .boundary(let learned) = try await leaning.decide(request), case .boundary(let model) = try await plain.decide(request) else {
                    throw DirectFailure(detail: "No boundary decision")
                }
                try require(learned.text == model.text && model.text == "한글눈" && learned.basis?.learned == nil, "A learned word was applied after a switched part: \(learned.text)")
            }
            try require(words.entries.map(\.count) == [2], "Typing a learned word, or pressing twice, changed the count")
            print("PASS four features together: first word before its field, switch, particle, acronym, and the switched part learned")
        }

        // `sns` 눈 and `sus` 년 are Korean today with nothing before them.
        try await expect("sns", "", "눈", learned: nil, "Before any switch")
        try await fix("sns", presses: 2)
        try require(store.entries.isEmpty, "A double press was learned")
        try await fix("sns")
        try require(store.entries.map(\.count) == [1], "One switch was not learned: \(store.entries.map(\.count))")
        try await fix("sns")
        try require(store.entries.map(\.count) == [2], "The second switch was not learned")
        try await expect("sns", "", "sns", learned: true, "After two switches")
        try await expect("sns", "산에 하얗게 쌓인 ", "눈", learned: false, "Korean context wins")
        try await expect("sns", "어제 온 3", "눈", learned: false, "Korean context wins")
        try await expect("sns", "share the photo on ", "sns", learned: true, "English context")
        try await expect("snsthd", "", try await read("snsthd", "", plain).text, learned: nil, "Other keys")
        try require(try await read("sns", "", plain).text == "눈", "A runtime without a store applied a learned word")
        await plain.learn(raw: "sus", before: "", text: "sus")
        try require(store.entries.count == 1, "A runtime without a store learned a word")

        // A learned reading does not set the language the next word starts in, and the scores in the record stay the model's.
        let first = try await read("sns", "", runtime)
        try require(first.confirmedLanguage == nil && (first.basis?.koreanScore ?? 0) > 0.5,
                    "A learned reading set the typing language, or its scores were replaced")

        // The off switch, another model, a saved correction, and a switch back.
        defaults.set(false, forKey: LearnedWordStore.enabledKey)
        try await expect("sns", "", "눈", learned: nil, "Switched off")
        await runtime.learn(raw: "sus", before: "", text: "sus")
        try require(store.entries.count == 1, "A word was learned while switched off")
        defaults.set(true, forKey: LearnedWordStore.enabledKey)
        let gap = store.entries[0].gap
        let other = LearnedWordStore(url: personal.appendingPathComponent("other.json"), modelID: modelID, defaults: defaults)
        var words = LearnedWords()
        for _ in 0..<2 { words.record(raw: "sns", towardEnglish: true, gap: -50, modelID: "another-model") }
        try JSONEncoder().encode(words).write(to: personal.appendingPathComponent("moved.json"))
        let moved = LearnedWordStore(url: personal.appendingPathComponent("moved.json"), modelID: modelID, defaults: defaults)
        let movedRuntime = DirectRuntime(client: plain.client, frequencies: frequencies, correctionsURL: corrections, memory: CorrectionMemory(), learned: moved)
        try require(try await read("sns", "", movedRuntime).text == "sns" && abs(moved.entries[0].gap - gap) < 1e-6 && moved.entries[0].modelID == modelID,
                    "The score of another model was not measured again")
        let otherRuntime = DirectRuntime(client: plain.client, frequencies: frequencies, correctionsURL: corrections, memory: CorrectionMemory(), learned: other)
        await otherRuntime.learn(raw: "dir", before: "", text: "d야")
        try require(other.entries.isEmpty, "A mixed reading was learned")
        // What the user switches by hand beats the acronym rule, also for a personality type.
        for (raw, korean) in [("ssd", "ㄴㄴㅇ"), ("mbti", "ㅡㅠ샤"), ("infp", "ㅑㅜ레"), ("istj", "ㅑㄴ서")] {
            try require(try await read(raw, "", otherRuntime).text == raw, "\(raw) is not English before it is switched")
            for _ in 0..<2 { await otherRuntime.learn(raw: raw, before: "", text: korean) }
            let learned = try await read(raw, "", otherRuntime)
            try require(learned.text == korean && learned.basis?.learned == true, "\(raw) switched twice is \(learned.text)")
        }
        for _ in 0..<2 { await otherRuntime.learn(raw: "entp", before: "", text: "entp") }
        try require(try await read("entp", "", otherRuntime).text == "entp", "entp switched twice stays Korean")
        var typeMemory = CorrectionMemory()
        try typeMemory.record(raw: "infp", before: "", rejected: "infp", preferred: "ㅑㅜ레", scope: .always)
        let typeCorrections = personal.appendingPathComponent("type-corrections.json")
        try JSONEncoder().encode(typeMemory).write(to: typeCorrections)
        let saidSo = DirectRuntime(client: plain.client, frequencies: frequencies, correctionsURL: typeCorrections, memory: CorrectionMemory())
        try require(try await read("infp", "나는 ", saidSo).text == "ㅑㅜ레", "The acronym rule beat a saved correction")
        var memory = CorrectionMemory()
        try memory.record(raw: "sns", before: "", rejected: "sns", preferred: "눈", scope: .always)
        try JSONEncoder().encode(memory).write(to: corrections)
        try require(try await read("sns", "", runtime).basis?.source == "saved-correction", "A learned word beat a saved correction")
        await runtime.learn(raw: "sns", before: "", text: "sns")
        try require(store.entries.map(\.count) == [2], "A word with a saved correction was learned")
        try FileManager.default.removeItem(at: corrections)
        try JSONEncoder().encode(CorrectionMemory()).write(to: corrections)
        await runtime.learn(raw: "sns", before: "", text: "눈")
        try require(store.entries.map(\.count) == [1], "A switch back did not undo one: \(store.entries.map(\.count))")
        try await expect("sns", "", "눈", learned: false, "Half a tilt")
        try await combined()
        // What the feature logs has counts and states only.
        DiagnosticLog.shared.flush()
        let log = try String(contentsOf: personal.appendingPathComponent("log/diagnostic.log"), encoding: .utf8)
        try require(log.contains("learned-words state=saved") && log.contains("learned-words state=changed-reading"), "Learning is not logged")
        for text in ["sns", "sus", "눈", "년", "vpn", "photo", "하얗게"] { try require(!log.contains(text), "The diagnostic log has a typed word") }
        print("PASS learned words QA: two switches flip the word, context wins, a double press and a saved correction are left alone, a switched acronym stays switched, "
            + "off switch, another model, nothing typed in the diagnostic log")
    }
}
