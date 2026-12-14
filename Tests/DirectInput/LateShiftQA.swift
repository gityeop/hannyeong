import AppKit
import HannyeongCore
@testable import HannyeongInputRuntime

/// Types double-consonant words with Shift released on time and one key late, alone and after Korean,
/// and English that the same key shapes must leave alone. Uses the installed model.
/// Events are built in memory and handed to DirectInputTap. Nothing is posted and no input source changes.
@main
struct LateShiftQA {
    static let words = """
        진짜 빨리 아빠 오빠 쓰다 싸다 비싸다 떡볶이 짜장면 꼭 깜짝 씨 쌀 똥 뽀뽀 찌개 꿈 꽃 끝 까지 또 따뜻 딸 땅 떡 뜻 빵 뼈 뿐 \
        쪽 쭉 찜 짜증 쌍 쓰레기 씻다 썰다 있어 했어 됐어 갔어 왔어 봤어 먹었어 재밌어 예뻐 기뻐 바빠 나빠 아까 이따 조금씩 뺨 꺼 \
        꼬리 꿀 끼다 띠 떠나 뚜껑 뛰다 뽑다 뿌리 쏘다 쑥 씹다 짝 쪼끔 찍다 쯤 짧다 깔끔 똑똑 꽤 꼬마 까먹다 싸우다 쓸쓸 씩씩 뻔하다 \
        빨래 짜다 쏟다 떨다 땀 뒤꿈치 토끼 가끔 오뚜기 자꾸 부끄럽다 이쁘다 예쁘다 가짜 버찌 일찍 날씨 솜씨 아저씨 아가씨 글씨 말씀 쌈 \
        깨끗 있다 했다 맛있다 빼다 깨다 어깨
        """.split(separator: " ").map(String.init)
    /// Shift changes the letter of these keys, so a late release types another word (`RO` is 꺠).
    static let shiftedKeys: Set<Character> = ["q", "w", "e", "r", "t", "o", "p"]
    static let english = [
        "I talked to the TL today ", "The RN and the TN are here ", "We met the EU team ",
        "THe quick fix ", "WHen is it ", "The end ", "This is right ", "Then Ruth went to Queens ",
        "Who is the QB ", "Thanks Tim ", "THE END ", "The RNA and TNT ", "WHEN THEN THEY ",
        "dkssud The ", "dkssud Ruth ", "dkssud HTML ", "dkssud USB ", "dkssud THE ",
    ]

    @MainActor static func main() async {
        do {
            let personal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: personal) }
            let runtime = try DirectRuntime(resources: URL(fileURLWithPath: CommandLine.arguments[1]),
                                            personalDirectory: personal, memory: CorrectionMemory())
            _ = try await runtime.client.prepare()
            var failures: [String] = [], lateCount = 0
            for word in words {
                let keys = LayoutConversion.keys(for: word)
                var late = Array(keys), comparable = true
                for index in late.indices.dropLast() where "QWERT".contains(late[index]) {
                    if shiftedKeys.contains(late[index + 1]) { comparable = false }
                    late[index + 1] = Character(late[index + 1].uppercased())
                }
                lateCount += comparable ? 1 : 0
                for (prefix, shown) in [("", ""), ("dkssud ", "안녕 ")] {
                    for typed in comparable ? [keys, String(late)] : [keys] {
                        let result = try await type(prefix + typed + " ", runtime: runtime)
                        if result != shown + word + " " {
                            failures.append("\(word): \((prefix + typed).debugDescription) became \(result.debugDescription)")
                        }
                    }
                }
            }
            for sentence in english {
                let result = try await type(sentence, runtime: runtime)
                let expected = sentence.replacingOccurrences(of: "dkssud", with: "안녕")
                if result != expected { failures.append("English \(sentence.debugDescription) became \(result.debugDescription)") }
            }
            guard failures.isEmpty else {
                fputs("Late Shift QA failed:\n" + failures.joined(separator: "\n") + "\n", stderr)
                exit(1)
            }
            print("PASS late Shift QA: \(words.count) words on time and \(lateCount) with a late Shift, alone and after Korean; "
                + "\(english.count) English inputs unchanged")
            exit(0)
        } catch { fputs("Late Shift QA failed: \(error)\n", stderr); exit(1) }
    }

    @MainActor static func shift(_ h: Harness, down: Bool) {
        let event = CGEvent(source: nil)!
        event.type = .flagsChanged
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(h.pid))
        event.setIntegerValueField(.keyboardEventKeycode, value: 56)
        event.flags = down ? .maskShift : []
        _ = h.input.receive(h.proxy, .flagsChanged, event)
    }

    /// The field after typing `keys`, with Shift held for each run of capitals.
    @MainActor static func type(_ keys: String, runtime: DirectRuntime) async throws -> String {
        let h = Harness(runtime: runtime)
        h.input.enableForQA()
        var shifted = false
        for character in keys {
            if character.isUppercase != shifted {
                shifted = character.isUppercase
                shift(h, down: shifted)
            }
            h.key(String(character), flags: shifted ? .maskShift : [])
        }
        let boundaries = keys.filter { $0 == " " }.count
        var stable = 0, last = ""
        for _ in 0..<1000 {
            h.flushWake()
            if let error = h.errors.first { throw error }
            stable = h.runtimeBoundaryCount >= boundaries && h.text == last ? stable + 1 : 0
            last = h.text
            if stable >= 15 {
                h.input.reset()
                return last
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DirectFailure(detail: "The engine did not settle: \(h.text.debugDescription)")
    }
}
