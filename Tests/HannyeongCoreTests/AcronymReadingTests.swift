import XCTest
@testable import HannyeongCore

final class AcronymReadingTests: XCTestCase {
    private static let chatShorthand: Set<String> = [
        "ㅇㅇ", "ㄱㄱ", "ㅋㅋ", "ㅎㅎ", "ㅠㅠ", "ㅜㅜ", "ㅡㅡ", "ㄴㄴ", "ㄷㄷ", "ㄹㄹ", "ㅂㅂ", "ㅅㅅ", "ㅈㅈ", "ㅊㅊ",
        "ㄹㅇ", "ㅇㅋ", "ㅈㅅ", "ㄳ", "ㅅㄱ", "ㅊㅋ", "ㅎㅇ", "ㅇㅈ", "ㄱㅊ", "ㄱㄷ", "ㅇㄷ", "ㅈㄴ", "ㅄ", "ㅅㅍ", "ㄹㅈ", "ㅅㅇ",
    ]

    /// The reading after the model answers with the whole Korean reading, or with `predicted`.
    private func reading(_ raw: String, predicted: String? = nil, isComplete: Bool = true) throws -> String {
        let korean = try HangulComposer.compose(raw), predicted = predicted ?? korean
        return AcronymReading.candidate(raw: raw, predicted: predicted,
                                        candidates: try CandidateBuilder.candidates(for: raw, includeSplits: true),
                                        separator: isComplete ? " " : nil)?.text ?? predicted
    }

    /// Whole syllables, the start of a Korean word and chat shorthand must stay out of the list.
    func testEveryAcronymComposesToStrayJamoThatMeansNothingInKorean() throws {
        for acronym in AcronymReading.acronyms {
            let korean = try HangulComposer.compose(acronym)
            let jamo = korean.unicodeScalars.map { (0x3131...0x3163).contains($0.value) }
            XCTAssertTrue(jamo.contains(true), "\(acronym) is \(korean)")
            XCTAssertFalse(jamo.count > 1 && jamo.last! && !jamo.dropLast().contains(true) &&
                           (0x3131...0x314E).contains(korean.unicodeScalars.last!.value), "\(acronym) starts a word: \(korean)")
            XCTAssertFalse(Self.chatShorthand.contains(korean), "\(acronym) is chat shorthand: \(korean)")
            XCTAssertFalse(["ㅇㅅㅇ", "ㄴㅇㄱ", "ㅠㅇㅇ", "ㅈㅅㄹ", "ㅈㅈㅈ", "ㅈㄴㄱ", "ㄹㅈㄷ", "ㄱㅇㄷ", "ㅇㅈㄹ", "ㅅㅂㄴ"].contains(korean), acronym)
        }
    }

    func testAcronymsAloneAndBeforeAnEndingAreEnglish() throws {
        for (raw, expected) in [("vpn", "vpn"), ("VPN", "VPN"), ("sdk", "sdk"), ("hdmi", "hdmi"), ("ssd", "ssd"), ("qr", "qr"),
                                ("vpndmf", "vpn을"), ("ssdfh", "ssd로"), ("SSDfmf", "SSD를"), ("sdkdlqslek", "sdk입니다")] {
            XCTAssertEqual(try reading(raw), expected)
        }
        // The model also splits an acronym in the middle.
        XCTAssertEqual(try reading("sdk", predicted: "s아"), "sdk")
        XCTAssertEqual(try reading("udpfmf", predicted: "u에를"), "udp를")
    }

    func testOtherReadingsKeepTheModelsAnswer() throws {
        for raw in ["db", "sms", "cmd", "dkssud", "rt", "dd", "rr", "bb", "tv", "ssdd", "sdr", "ssdlrj", "vpndkssud"] {
            XCTAssertEqual(try reading(raw), try HangulComposer.compose(raw), raw)
        }
        XCTAssertEqual(try reading("vpndmf", predicted: "vpndmf"), "vpndmf")
        XCTAssertEqual(try reading("apidml", predicted: "api의"), "api의")
    }

    func testAWordBeingTypedIsEnglishExactlyWhileItIsAnAcronym() throws {
        for (raw, expected) in [("vpn", "vpn"), ("vpnd", "vpnㅇ"), ("vpndm", "vpn으"), ("vpndmf", "vpn을"), ("ssdfh", "ssd로"),
                                ("ssd", "ssd"), ("bbq", "bbq"), ("mms", "mms"), ("rtx", "rtx"), ("SSD", "SSD"),
                                ("ss", "ㄴㄴ"), ("ssdl", "ㄴㄴ이"), ("ssdlrj", "ㄴㄴ이거"), ("ssdd", "ㄴㄴㅇㅇ"), ("dd", "ㅇㅇ"), ("ddr", "ddr"), ("ddrm", "ㅇㅇ그")] {
            XCTAssertEqual(try reading(raw, isComplete: false), expected)
        }
        XCTAssertEqual(try reading("vpnd"), "페ㅜㅇ")
    }

    private func typed(_ raw: String, _ before: String = "", separator: String? = " ", predicted: String? = nil) throws -> String {
        let predicted = try predicted ?? HangulComposer.compose(raw)
        return AcronymReading.candidate(raw: raw, predicted: predicted, candidates: try CandidateBuilder.candidates(for: raw, includeSplits: true),
                                        before: before, separator: separator)?.text ?? predicted
    }

    func testPersonalityTypesAreEnglishWithAnyKoreanAfterThem() throws {
        for (raw, expected) in [("infp", "infp"), ("istj", "istj"), ("Estj", "Estj"), ("mbtidbgud", "mbti유형"), ("esfpemfRlfl", "esfp들끼리")] {
            XCTAssertEqual(try typed(raw), expected)
        }
        XCTAssertEqual(try typed("infpdi", predicted: "infpdi"), "infp야")
        XCTAssertEqual(try typed("infpdbgud", predicted: "infpdb형"), "infp유형")
        // English that goes on after a type stays: INFPs, infpgirl.
        XCTAssertEqual(try typed("INFPs", predicted: "INFPs"), "INFPs")
        XCTAssertEqual(try typed("infpgirl", predicted: "infpgirl"), "infpgirl")
        for start in ["mbt", "int", "inf", "ist", "isf", "est", "esf"] {
            XCTAssertEqual(try typed(start, separator: nil), start)
            XCTAssertEqual(try typed(start), try HangulComposer.compose(start), "Not a word by itself")
        }
        XCTAssertEqual(try typed("ent", separator: nil), "둣")
    }

    func testTypesThatAreKoreanWordsNeedASign() throws {
        XCTAssertEqual(AcronymReading.types.count + AcronymReading.koreanTypes.count, 17)
        XCTAssertTrue(AcronymReading.acronyms.isDisjoint(with: AcronymReading.koreanTypes.keys))
        for (raw, before, separator, expected) in [
            ("entp", "", " ", "두세"), ("entp", "", nil, "두세"), ("entp", "", "?", "entp"), ("entp", "infp랑 ", " ", "entp"), ("entp", "infp 친구랑 ", " ", "두세"),
            ("entp", "infp ", " ", "두세"), ("entp", "infp, ", nil, "entp"), ("entp", "mbti가 ", " ", "두세"), ("entp", "mbti는 ", " ", "entp"), ("entp", "infp랑\n", " ", "두세"),
            ("entpdi", "", nil, "entp야"), ("entprk", "", nil, "두세가"), ("entprk", "", " ", "entp가"), ("entpdy", "", " ", "두세요"), ("entpeh", "", " ", "두세도"),
            ("entj", "나는 ", " ", "두서"), ("entjrk", "", " ", "두서가"), ("entjfkd", "", " ", "entj랑"), ("enfj", "짐을 ", "?", "두러"), ("enfj", "나는 ", " ", "enfj"),
            ("enfp", "마을 ", " ", "두레"), ("enfp", "mbti 뭐야? 우리 형은 ", " ", "enfp"), ("enfprk", "istj랑 ", nil, "enfp가"), ("Enfp", "", nil, "Enfp"), ("enfpqkr", "나는 ", " ", "두레박"),
        ] as [(String, String, String?, String)] {
            XCTAssertEqual(try typed(raw, before, separator: separator), expected, "\(before)\(raw)\(separator ?? "")")
        }
    }
}
