import XCTest
@testable import HannyeongCore

final class LayoutConversionTests: XCTestCase {
    func testLatinLettersBecomeHangulAndExistingHangulStays() throws {
        XCTAssertEqual(try LayoutConversion.convert("tit"), .init(text: "샷", endsInKorean: true))
        XCTAssertEqual(try LayoutConversion.convert("스크린tit을")?.text, "스크린샷을")
        XCTAssertEqual(try LayoutConversion.convert("dkssud gktpdy!")?.text, "안녕 하세요!")
        XCTAssertEqual(try LayoutConversion.convert("Rk")?.text, "까")
        // Every selected Latin letter converts, even a real English word.
        XCTAssertEqual(try LayoutConversion.convert("report")?.endsInKorean, true)
    }

    func testHangulOnlySelectionBecomesKeys() throws {
        XCTAssertEqual(try LayoutConversion.convert("ㅅㄷㄴㅅ"), .init(text: "test", endsInKorean: false))
        XCTAssertEqual(try LayoutConversion.convert("샷")?.text, "tit")
        XCTAssertEqual(try LayoutConversion.convert("보고서")?.text, "qhrhtj")
        XCTAssertEqual(try LayoutConversion.convert("ㅘ ㅢ")?.text, "hk ml")
    }

    func testRoundTripAndUnchangedText() throws {
        for word in ["안녕하세요", "스크린샷", "뷁", "닭", "값"] {
            let keys = try XCTUnwrap(LayoutConversion.convert(word)).text
            XCTAssertEqual(try LayoutConversion.convert(keys)?.text, word)
        }
        XCTAssertEqual(LayoutConversion.keys(for: "값 왜 읽"), "rkqt dho dlfr")
        XCTAssertNil(try LayoutConversion.convert("123 !?"))
        XCTAssertNil(try LayoutConversion.convert(""))
    }
}
