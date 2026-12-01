import XCTest
@testable import HannyeongCore

final class LayoutConversionTests: XCTestCase {
    private func convert(_ text: String, english: Set<String> = []) throws -> LayoutConversion.Result? {
        try LayoutConversion.convert(text, isEnglishWord: english.contains)
    }

    func testOnlyMistypedLatinRunsBecomeHangul() throws {
        XCTAssertEqual(try convert("tit"), .init(text: "샷", endsInKorean: true))
        XCTAssertEqual(try convert("스크린tit을")?.text, "스크린샷을")
        XCTAssertEqual(try convert("dkssud gktpdy!")?.text, "안녕 하세요!")
        XCTAssertEqual(try convert("Rk")?.text, "까")
        // English words compose into bare jamo and stay as typed.
        XCTAssertNil(try convert("report"))
        XCTAssertNil(try convert("https://github.com/gityeop"))
        XCTAssertEqual(try convert("iPhone dkssud")?.text, "iPhone 안녕")
    }

    func testOnlyMistypedHangulRunsBecomeKeys() throws {
        XCTAssertEqual(try convert("ㅅㄷㄴㅅ"), .init(text: "test", endsInKorean: false))
        XCTAssertEqual(try convert("I love ㅛㅐㅕ")?.text, "I love you")
        XCTAssertEqual(try convert("ㅘ ㅢ")?.text, "hk ml")
        XCTAssertEqual(try convert("샷", english: ["tit"])?.text, "tit")
        // Complete Korean words stay unless their keys are an English word.
        XCTAssertNil(try convert("샷"))
        XCTAssertNil(try convert("보고서"))
        XCTAssertNil(try convert("iPhone 사줘"))
    }

    func testRoundTripKeysAndUnchangedText() throws {
        for word in ["안녕하세요", "스크린샷", "뷁", "닭", "값"] {
            XCTAssertEqual(try HangulComposer.compose(LayoutConversion.keys(for: word)), word)
        }
        XCTAssertEqual(LayoutConversion.keys(for: "값 왜 읽"), "rkqt dho dlfr")
        XCTAssertNil(try convert("123 !?"))
        XCTAssertNil(try convert(""))
    }

    func testDirectionFollowsTheLastConvertedRun() throws {
        XCTAssertEqual(try convert("ㅅㄷㄴㅅ dkssud")?.endsInKorean, true)
        XCTAssertEqual(try convert("dkssud ㅅㄷㄴㅅ")?.endsInKorean, false)
    }
}
