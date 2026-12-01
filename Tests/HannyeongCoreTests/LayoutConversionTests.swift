import XCTest
@testable import HannyeongCore

final class LayoutConversionTests: XCTestCase {
    func testLatinLettersBecomeHangulBesideExistingHangul() throws {
        XCTAssertEqual(try LayoutConversion.convert("tit"), "샷")
        XCTAssertEqual(try LayoutConversion.convert("스크린tit을"), "스크린샷을")
        XCTAssertEqual(try LayoutConversion.convert("dkssud gktpdy!"), "안녕 하세요!")
        XCTAssertEqual(try LayoutConversion.convert("Rk"), "까")
    }

    func testHangulBecomesTwoSetKeys() throws {
        XCTAssertEqual(try LayoutConversion.convert("샷"), "tit")
        XCTAssertEqual(try LayoutConversion.convert("ㅅㄷㄴㅅ"), "test")
        XCTAssertEqual(try LayoutConversion.convert("ㅘ ㅢ"), "hk ml")
        XCTAssertEqual(try LayoutConversion.convert("값 왜 읽"), "rkqt dho dlfr")
    }

    func testRoundTripAndUnchangedText() throws {
        for word in ["안녕하세요", "스크린샷", "뷁", "닭"] {
            let keys = try XCTUnwrap(LayoutConversion.convert(word))
            XCTAssertEqual(try LayoutConversion.convert(keys), word)
        }
        XCTAssertNil(try LayoutConversion.convert("123 !?"))
        XCTAssertNil(try LayoutConversion.convert(""))
    }
}
