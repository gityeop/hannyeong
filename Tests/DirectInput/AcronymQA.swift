import AppKit
import HannyeongCore
@testable import HannyeongInputRuntime

/// Types well-known acronyms, chat shorthand and Korean words letter by letter, with the installed model.
/// Every word and context here is invented or common knowledge. Nothing is posted and no input source changes.
@main
struct AcronymQA {
    /// Their Korean reading has stray jamo: `vpn` is 페ㅜ.
    static let acronyms = """
        vpn ssd ssh sdk hdmi jwt css eta hr hz lsp mb md mhz ml mms nlp npu qr rlhf rpm ssr stg stt tdd toml tsx tts \
        txt utf vr vsc yml zsh api html http cpu gpu usb url pdf npm json sql aws ios udp otp sftp hdd bbq btc nba lg rtx rss \
        dslr jdk ntp idp hhkb ttl smb rnn rfc qa
        """.split(separator: " ").map(String.init)
    static let particles = ["을", "를", "이", "가", "은", "는", "에", "에서", "로", "으로", "도", "만", "의", "와", "입니다"]
    /// Chat shorthand stays Korean, also where its keys are an acronym (`rt`, `tv`, `td`).
    static let chat = """
        ㅇㅇ ㄱㄱ ㅋㅋ ㅎㅎ ㅠㅠ ㅜㅜ ㅡㅡ ㄴㄴ ㄷㄷ ㄹㅇ ㅇㅋ ㅈㅅ ㄱㅅ ㅅㄱ ㅊㅋ ㅎㅇ ㅇㅈ ㄱㅊ ㄱㄷ ㅇㄷ ㅊㅊ ㅂㅂ ㅄ ㅈㄴ ㄷㅋ ㅅㅅ ㅋㅋㅋ ㅎㅎㅎ \
        ㅠㅠㅠ ㅇㅇㅇ ㄴㄴㄴ ㄳㄳ ㄴㄴㅇㅇ ㅇㅅㅇ ㄴㅇㄱ ㅈㄴㄱ ㄹㅈㄷ ㅈㅈ ㅅㅍ ㅅㅇ ㅇㄱㄹㅇ ㅠㅇㅇ ㅊㅋㅊㅋ
        """.split(separator: " ").map(String.init)
    static let korean = """
        안녕 오늘 내일 서버 접속 회의 시간 사람 우리 그냥 진짜 정말 생각 사용 문제 확인 파일 저장 화면 입력 한글 영어 이거 그거 \
        저거 여기 거기 지금 나중 먼저 다시 같이 하고 해서 했다 합니다 있어요 없어요 좋아요 감사합니다 안녕하세요 노트북 페이지 네트워크 \
        스네이크 게임 기록 새로 노래 네이버 우유 유리 층수 이름 아이 으뜸 모습 비밀번호 프로그램 스크린 컴퓨터 메뉴 체크 테스트 세상 시작 \
        위치 의미 뉴스 휴일 요즘 여름 겨울 얘기 왜요 괜찮아 싫어 읽다 앉다 값 닭 삶 흙 뭐해 어디야 집 밥 물 책 눈 는 층 유 이 으 두
        """.split(separator: " ").map(String.init)
    /// Acronyms that begin with chat shorthand: `ssd` is ㄴㄴ, then ㅇ.
    static let waiting = ["bbc", "bbq", "cctv", "ddr", "fda", "mmorpg", "mms", "rce", "rtc", "rtsp", "rtt", "rtx", "sse", "ssd", "ssr", "ssrf",
                          "tdd", "ttf", "tts", "wwdc"]
    static let joined = ["ㄴㄴ이거", "ㄴㄴ아니", "ㄴㄴㅇㅇ", "ㄴㄴ그거", "ㄴㄴ다시", "ㅇㅇ그래", "ㅇㅇ가자", "ㅠㅠ배고파", "ㅠㅠ추워", "ㅡㅡ나참", "ㅅㅅ나이스"]
    /// The personality types whose keys mean nothing in Korean, and the four that are Korean words too.
    static let types = "mbti intj intp infj infp istj isfj estj esfj istp isfp estp esfp".split(separator: " ").map(String.init)
    static let koreanTypes = ["entp", "entj", "enfj", "enfp"]
    static let typeTails = ["야", "인데", "랑", "가", "는", "이", "도", "의", "라서", "들", "끼리", "입니다", "예요", "유형", "여자", "네", "임", "들은", "검사", "여자친구"]
    /// Endings none of 두세, 두서, 두러 and 두레 takes.
    static let koreanTypeTails = ["야", "인데", "랑", "라서", "들", "끼리", "한테", "입니다", "이야", "예요"]
    /// What says that a type comes next, and Korean that uses the same keys.
    static let typeContexts = ["infp랑 ", "INTJ, ", "istj 말고 ", "내 mbti는 ", "intp / ", "ESTJ이랑 ", "isfp 아니면 "]
    static let sameKeys: [(before: String, word: String)] = [
        ("", "두세"), ("나는 ", "두세"), ("사과를 ", "두세"), ("mbti가 ", "두세"), ("infp 친구를 ", "두세"), ("infp ", "두세"), ("하루에 ", "두세번"),
        ("", "두세명"), ("", "두세가지"), ("", "두세네"), ("그냥 ", "두세요"), ("", "두세달"), ("", "두세해"), ("", "두세배"), ("", "두세만"), ("", "두세시간"),
        ("", "두세유형"), ("", "두세여자"), ("", "두서"), ("글이 ", "두서"), ("나는 ", "두서"), ("mbti 글인데 ", "두서"), ("", "두서없이"), ("글에 ", "두서가"),
        ("짐을 ", "두러"), ("infp 친구랑 짐 ", "두러"), ("가방 ", "두러가"), ("우산을 ", "두러왔어"), ("", "두런두런"), ("", "두레"), ("마을 ", "두레"),
        ("농촌의 ", "두레는"), ("옛날에는 ", "두레가"), ("우물의 ", "두레박"), ("", "두레박"), ("", "두레밥"),
    ]
    typealias Case = (before: String, keys: String, expected: String)
    static func cases(_ befores: [String], _ words: [String], _ tails: [String] = [""]) -> [Case] {
        var cases: [Case] = []
        for before in befores { for word in words { for tail in tails {
            let isMark = tail.allSatisfy(\.isASCII)
            cases.append((before, word + (isMark ? tail : LayoutConversion.keys(for: tail)), word + tail))
        } } }
        return cases
    }
    static let typeCases = cases(["", "나는 ", "너 ", "그 사람은 "], types + types.map { $0.uppercased() } + types.map(\.capitalized))
    static let typeTailCases = cases(["나는 "], types, typeTails)
    static let typeMarkCases = cases(["나는 "], types + ["entp", "entj"], ["?", ",", "."]) + cases(["나는 "], types + koreanTypes, ["-t", "-a"])
    static let sharedTypeCases = cases(typeContexts, koreanTypes) + cases(["나는 "], koreanTypes, koreanTypeTails)
        + cases([""], koreanTypes.map { $0.uppercased() } + koreanTypes.map(\.capitalized)) + cases(["나는 ", "너 "], ["enfj", "enfp"])
    /// Whole syllables stay whatever the model says, which is Korean today.
    static let syllables = ["db", "sms", "cmd", "dns", "vm", "tls", "fps", "gb", "dm", "xml", "rl", "en"]

    /// What right Command made of the first letters, the keys that followed, and the word.
    static let afterSwitch: [(part: String, shown: String, rest: String, text: String)] = {
        let after = ["vpn", "ssd", "sdk", "css", "txt"].flatMap { word in
            [("한글", word, word), ("한글", word + LayoutConversion.keys(for: "을"), word + "을")].map { shown, rest, text in
                (LayoutConversion.keys(for: shown), shown, rest, shown + text)
            }
        }
        // Switched halfway through the acronym.
        let inside = [("vp", "n"), ("ss", "h"), ("sd", "k"), ("ht", "ml"), ("cs", "s"), ("in", "fp"), ("mb", "ti"), ("en", "tp")].flatMap { part, rest in
            ["", "을", "로", "입니다"].map { (part, part, rest + LayoutConversion.keys(for: $0), part + rest + $0) }
        }
        let shorthand = ["ㅋㅋ", "ㅎㅎ", "ㅇㅇ"].map { ("dkssud", "안녕", LayoutConversion.keys(for: $0), "안녕" + $0) }
        // Keys that go on with the switched syllable are Korean, though `ddl` alone is an acronym.
        let joined = [("rhdi", "고야", "ddl", "고양이"), ("gk", "하", "srmf", "한글")]
        return after + inside + shorthand + joined + [("cmd", "cmd", LayoutConversion.keys(for: "를"), "cmd를")]
    }()

    @MainActor static func main() async {
        do {
            let personal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: personal) }
            let runtime = try DirectRuntime(resources: URL(fileURLWithPath: CommandLine.arguments[1]),
                                            personalDirectory: personal, memory: CorrectionMemory())
            _ = try await runtime.client.prepare()
            var groups: [(name: String, total: Int, failures: [String])] = []
            /// Every word is shown in English from its last key on, so Return, Tab or a click leaves it so.
            func shown(_ name: String, _ cases: [(before: String, keys: String, expected: String)]) async throws {
                var failures: [String] = []
                for item in cases {
                    let live = try await type(item.keys, before: item.before, runtime: runtime, sameAsModel: false).live
                    if live != item.expected { failures.append("\(item.before)\(item.keys) shows \(live)") }
                }
                groups.append((name, cases.count, failures))
            }
            func group(_ name: String, _ cases: [(before: String, keys: String, expected: String?)], sameAsModel: Bool = false) async throws {
                var failures: [String] = []
                for item in cases {
                    let result = try await type(item.keys, before: item.before, runtime: runtime, sameAsModel: sameAsModel)
                    if let expected = item.expected, result.text != expected { failures.append("\(item.before)\(item.keys)→\(result.text)") }
                    failures += result.changes.map { "\(item.before)\(item.keys) while typing: \($0)" }
                }
                groups.append((name, cases.count, failures))
            }
            /// The word as shown after its last key and as it stays after Space, in one pass.
            func both(_ name: String, _ cases: [Case]) async throws {
                var failures: [String] = []
                for item in cases {
                    let result = try await type(item.keys, before: item.before, runtime: runtime, sameAsModel: false)
                    if result.live != item.expected { failures.append("\(item.before)\(item.keys) shows \(result.live)") }
                    if result.text != item.expected { failures.append("\(item.before)\(item.keys)→\(result.text)") }
                }
                groups.append((name, cases.count * 2, failures))
            }
            let contexts = ["", "오늘은 ", "서버에 접속하려면 "]
            try await group("acronyms", acronyms.flatMap { word in contexts.map { ($0, word, word) } })
            try await shown("acronyms before Space", (acronyms + waiting).flatMap { word in contexts.map { ($0, word, word) } })
            // The acronym that passes by on the way changes nothing that stays.
            try await shown("chat shorthand with a word after it", try joined.flatMap { word in
                let keys = LayoutConversion.keys(for: word)
                return try contexts.prefix(1).map { ($0, keys, try HangulComposer.compose(keys)) }
            })
            try await group("chat shorthand with a word after it, at Space", try joined.map { word in
                let keys = LayoutConversion.keys(for: word)
                return ("", keys, try HangulComposer.compose(keys))
            }, sameAsModel: true)
            try await group("capitals", acronyms.flatMap { word in contexts.prefix(2).map { ($0, word.uppercased(), word.uppercased()) } })
            try await group("with a particle", acronyms.prefix(24).flatMap { word in
                particles.flatMap { tail in contexts.prefix(2).map { ($0, word + LayoutConversion.keys(for: tail), word + tail) } }
            })
            try await group("with a digit", ["mp3", "mp4", "md5", "utf8", "css3", "html5"].flatMap { word in
                contexts.prefix(2).flatMap { [($0, word, word), ($0, word + LayoutConversion.keys(for: "로"), word + "로")] }
            })
            try await both("personality types", typeCases)
            try await shown("personality types from their third key", types.flatMap { type in ["", "나는 "].map { ($0, String(type.prefix(3)), String(type.prefix(3))) } })
            try await both("personality types with Korean after them", typeTailCases)
            try await group("personality types and a mark", typeMarkCases)
            try await both("types that are Korean words too", sharedTypeCases)
            try await group("Korean with the keys of a type", sameKeys.map { ($0.before, LayoutConversion.keys(for: $0.word), $0.word) }, sameAsModel: true)
            try await group("chat shorthand", try chat.map { word in
                let keys = LayoutConversion.keys(for: word)
                return ("", keys, try HangulComposer.compose(keys))
            }, sameAsModel: true)
            // After Korean the model itself reads a few of them as English, so only a difference from it fails.
            try await group("chat shorthand after Korean", chat.map { ("오늘은 ", LayoutConversion.keys(for: $0), nil) }, sameAsModel: true)
            try await group("Korean words", korean.flatMap { word in contexts.prefix(2).map { ($0, LayoutConversion.keys(for: word), word) } },
                            sameAsModel: true)
            try await group("whole-syllable acronyms", try syllables.map { ("", $0, try HangulComposer.compose($0)) }, sameAsModel: true)
            var switched: [String] = [], switchedCount = 0
            for (part, shown, rest, text) in afterSwitch {
                for before in contexts.prefix(2) {
                    switchedCount += 1
                    let result = try await self.switched(part, to: shown, then: rest, before: before, runtime: runtime)
                    if result != text { switched.append("\(before)\(shown)+\(rest)→\(result)") }
                }
            }
            groups.append(("after a switched part", switchedCount, switched))
            for group in groups {
                print("\(group.failures.isEmpty ? "PASS" : "FAIL") \(group.name): \(group.total - group.failures.count)/\(group.total)"
                    + (group.failures.isEmpty ? "" : "  " + group.failures.prefix(60).joined(separator: ", ")))
            }
            exit(groups.allSatisfy(\.failures.isEmpty) ? 0 : 1)
        } catch { fputs("Acronym QA failed: \(error)\n", stderr); exit(1) }
    }

    /// The host text after `keys` and a space. `changes` lists live readings that differ from the model's own.
    @MainActor static func type(_ keys: String, before: String, runtime: DirectRuntime,
                                sameAsModel: Bool) async throws -> (text: String, live: String, changes: [String]) {
        var session = DirectSession(), host = before, changes: [String] = [], live = ""
        session.recordSeparator(before)
        func boundary(_ separator: String) async throws {
            host += separator
            session.beginBoundary(separator)
            let request = session.snapshot
            guard case .boundary(let reading) = try await runtime.decide(request),
                  let edit = try session.finish(reading, for: request) else { throw DirectFailure(detail: "No boundary decision") }
            apply(edit, to: &host)
        }
        for key in keys {
            guard key.isLetter else { try await boundary(String(key)); continue }
            apply(try session.append(String(key)), to: &host)
            let request = session.snapshot
            guard case .live(let shown) = try await runtime.decide(request),
                  let edit = session.accept(shown, for: request) else { throw DirectFailure(detail: "No live decision") }
            apply(edit, to: &host)
            live = String(host.dropFirst(before.count))
            // The keys are an acronym right now, on the way to something else.
            if sameAsModel, !(shown.text == request.raw && (acronyms + waiting).contains(request.raw)) {
                let candidates = try CandidateBuilder.candidates(for: request.raw, includeSplits: true)
                let model = try await runtime.client.decide(raw: request.raw, before: request.before, candidates: candidates).predicted
                if ShiftedDoubleConsonant.keys(for: request.raw, before: request.before) == request.raw,
                   !"QWERT".contains(request.raw.first!), shown.text != model { changes.append("\(model) became \(shown.text)") }
            }
        }
        if session.raw.isEmpty { return (String(host.dropFirst(before.count)), live, changes) }
        try await boundary(" ")
        return (String(host.dropFirst(before.count).dropLast()), live, changes)
    }

    /// The word after `part` was typed in the other language, switched to `shown`, and `rest` and a space followed.
    @MainActor static func switched(_ part: String, to shown: String, then rest: String, before: String,
                                    runtime: DirectRuntime) async throws -> String {
        var session = DirectSession(), host = before
        session.recordSeparator(before)
        session.setInitialLanguage(part == shown ? .korean : .english)
        for key in part { apply(try session.append(String(key)), to: &host) }
        apply(try session.toggleLanguage()!, to: &host)
        guard host == before + shown else { throw DirectFailure(detail: "\(part) was switched to \(host), not \(shown)") }
        for key in rest {
            apply(try session.append(String(key)), to: &host)
            let request = session.snapshot
            guard case .live(let reading) = try await runtime.decide(request),
                  let edit = session.accept(reading, for: request) else { throw DirectFailure(detail: "No live decision") }
            apply(edit, to: &host)
        }
        host += " "
        session.beginBoundary(" ")
        let request = session.snapshot
        guard case .boundary(let reading) = try await runtime.decide(request),
              let edit = try session.finish(reading, for: request) else { throw DirectFailure(detail: "No boundary decision") }
        apply(edit, to: &host)
        return String(host.dropFirst(before.count).dropLast())
    }

    static func apply(_ edit: DirectSession.Edit, to host: inout String) {
        host.removeLast(edit.deleteCount)
        host += edit.text
    }
}
