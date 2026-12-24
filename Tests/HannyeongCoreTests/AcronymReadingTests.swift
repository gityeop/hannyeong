import XCTest
@testable import HannyeongCore

final class AcronymReadingTests: XCTestCase {
    /// The reading after the model answers with the whole Korean reading, or with `predicted`.
    private func reading(_ raw: String, predicted: String? = nil, isComplete: Bool = true) throws -> String {
        let korean = try HangulComposer.compose(raw), predicted = predicted ?? korean
        return AcronymReading.candidate(raw: raw, predicted: predicted,
                                        candidates: try CandidateBuilder.candidates(for: raw, includeSplits: true),
                                        isComplete: isComplete)?.text ?? predicted
    }

    /// Whole syllables, the start of a Korean word and chat shorthand must stay out of the list.
    func testEveryAcronymComposesToStrayJamoThatMeansNothingInKorean() throws {
        for acronym in AcronymReading.acronyms {
            let korean = try HangulComposer.compose(acronym)
            let jamo = korean.unicodeScalars.map { (0x3131...0x3163).contains($0.value) }
            XCTAssertTrue(jamo.contains(true), "\(acronym) is \(korean)")
            XCTAssertFalse(jamo.count > 1 && jamo.last! && !jamo.dropLast().contains(true) &&
                           (0x3131...0x314E).contains(korean.unicodeScalars.last!.value), "\(acronym) starts a word: \(korean)")
            XCTAssertFalse(AcronymReading.chatShorthand.contains(korean), "\(acronym) is chat shorthand: \(korean)")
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

    func testAWordBeingTypedTurnsEnglishOnlyWhenItsJamoAreNotChatShorthand() throws {
        for (raw, expected) in [("vpn", "vpn"), ("vpnd", "vpnㅇ"), ("vpndm", "vpn으"), ("vpndmf", "vpn을"), ("ssdfh", "ssd로"),
                                ("ssd", "ㄴㄴㅇ"), ("bbq", "ㅠㅠㅂ"), ("mms", "ㅡㅡㄴ"), ("rtx", "ㄳㅌ")] {
            XCTAssertEqual(try reading(raw, isComplete: false), expected)
        }
        XCTAssertEqual(try reading("vpnd"), "페ㅜㅇ")
    }
}
