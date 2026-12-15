import XCTest
@testable import HannyeongCore

final class PairAutoCloseTests: XCTestCase {
    func testPairsExcludeSingleQuote() {
        XCTAssertEqual(PairAutoClose.closer(for: "("), ")")
        XCTAssertEqual(PairAutoClose.closer(for: "["), "]")
        XCTAssertEqual(PairAutoClose.closer(for: "{"), "}")
        XCTAssertEqual(PairAutoClose.closer(for: "\""), "\"")
        XCTAssertNil(PairAutoClose.closer(for: "'"))
        XCTAssertNil(PairAutoClose.closer(for: "<"))
        XCTAssertFalse(PairAutoClose.shouldClose("'", before: " ", after: nil))
        XCTAssertEqual(PairAutoClose.opener(for: ")"), "(")
        XCTAssertEqual(PairAutoClose.opener(for: "\""), "\"")
    }

    func testFollowingCharacterRule() {
        for after: Character? in [nil, " ", "\n", "\t", ")", "]", "}", ",", ";"] {
            XCTAssertTrue(PairAutoClose.shouldClose("(", before: "a", after: after), "after=\(String(describing: after))")
            XCTAssertTrue(PairAutoClose.shouldClose("\"", before: " ", after: after), "after=\(String(describing: after))")
        }
        for after: Character in ["a", "가", "1", "(", "\"", ".", "-"] {
            XCTAssertFalse(PairAutoClose.shouldClose("(", before: " ", after: after), "after=\(after)")
            XCTAssertFalse(PairAutoClose.shouldClose("\"", before: " ", after: after), "after=\(after)")
        }
    }

    func testQuotePrecedingCharacterRule() {
        for before: Character in ["a", "Z", "가", "녕", "ㄱ", "7"] {
            XCTAssertFalse(PairAutoClose.shouldClose("\"", before: before, after: nil), "before=\(before)")
            // Brackets follow names: f(, 배열[.
            XCTAssertTrue(PairAutoClose.shouldClose("(", before: before, after: nil), "before=\(before)")
        }
        for before: Character? in [nil, " ", "\n", "(", "=", ":"] {
            XCTAssertTrue(PairAutoClose.shouldClose("\"", before: before, after: nil), "before=\(String(describing: before))")
        }
    }

    func testDefaultIsOff() throws {
        let suite = "PairAutoCloseTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(PairAutoClose.enabled(in: defaults))
        defaults.set(true, forKey: PairAutoClose.enabledKey)
        XCTAssertTrue(PairAutoClose.enabled(in: defaults))
    }
}
