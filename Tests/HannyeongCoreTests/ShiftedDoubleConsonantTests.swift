import Foundation
import XCTest
@testable import HannyeongCore

final class ShiftedDoubleConsonantTests: XCTestCase {
    func testALateShiftBecomesTheKeysOfAnOnTimeShift() {
        for (raw, keys) in [("TL", "Tl"), ("RHak", "Rhak"), ("THeek", "Theek"), ("ENlek", "Enlek"),
                            ("dkQK", "dkQk"), ("RKaWKr", "RkaWkr")] {
            XCTAssertEqual(ShiftedDoubleConsonant.keys(for: raw, before: ""), keys, raw)
            XCTAssertEqual(ShiftedDoubleConsonant.keys(for: raw, before: "안녕 "), keys, raw)
            XCTAssertEqual(try HangulComposer.compose(raw), try HangulComposer.compose(keys), raw)
        }
    }

    func testOtherCapitalsKeepTheirKeys() {
        // Shift changes O and E, longer runs of capitals are not one late key, and D is not a double consonant.
        for raw in ["ROek", "dlTEk", "THE", "RNA", "HTML", "QHQH", "DK", "Tl", "the"] {
            XCTAssertEqual(ShiftedDoubleConsonant.keys(for: raw, before: ""), raw, raw)
        }
        for before in ["I talked to the ", "the", "안녕 hello, "] {
            XCTAssertEqual(ShiftedDoubleConsonant.keys(for: "TL", before: before), "TL", before)
        }
    }

    func testTheLexiconReadsAKnownKoreanWordUnlessEnglishIsClearlyMoreFrequent() throws {
        let frequencies = try JSONDecoder().decode(WordFrequencies.self, from: Data("""
            {"english":{"el":4.56,"the":7.73,"ty":3.73,"rna":3.68},"korean":{"띠":4.55,"쏟":4.51,"쑈":3.16,"꿈":5.3}}
            """.utf8))
        func korean(_ keys: String, before: String = "") throws -> Bool {
            ShiftedDoubleConsonant.isKoreanWord(keys: keys, before: before, korean: try HangulComposer.compose(keys),
                                                frequencies: frequencies)
        }
        XCTAssertTrue(try korean("El"))
        XCTAssertTrue(try korean("El", before: "허리 "))
        XCTAssertTrue(try korean("Theek"))
        XCTAssertTrue(try korean("Rna"))
        XCTAssertFalse(try korean("El", before: "I love "))
        XCTAssertFalse(try korean("The"))
        XCTAssertFalse(try korean("Ty"))
        // Not a known word, not a double consonant, a capital second key, and an unfinished syllable.
        XCTAssertFalse(try korean("Thek"))
        XCTAssertFalse(try korean("el"))
        XCTAssertFalse(try korean("RNA"))
        XCTAssertFalse(try korean("Thes"))
    }
}
