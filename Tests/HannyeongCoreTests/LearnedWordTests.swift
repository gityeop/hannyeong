import XCTest
@testable import HannyeongCore

/// `gid` is 향. The scores are invented: 5.0 is the Korean lead with nothing before the word.
final class LearnedWordTests: XCTestCase {
    private func probabilities(gap: Double, raw: String = "gid", korean: String = "향") -> [String: Double] {
        [raw: 1 / (1 + exp(gap)), korean: exp(gap) / (1 + exp(gap)), "g야": 0]
    }

    private func reading(count: Int, before: String, gap: Double, stored: Double = 5) -> String? {
        LearnedWord(raw: "gid", count: count, gap: stored, modelID: "m")
            .reading(korean: "향", before: before, predicted: gap > 0 ? "향" : "gid", probabilities: probabilities(gap: gap))
    }

    func testTwoSwitchesFlipTheWordWhereNothingComesBeforeIt() {
        XCTAssertEqual(reading(count: 1, before: "", gap: 5), "향")
        for before in ["", "  ", "앞줄 글\n", "- ", "(("] { XCTAssertEqual(reading(count: 2, before: before, gap: 5), "gid", before) }
    }

    func testContextStillDecides() {
        XCTAssertEqual(reading(count: 2, before: "커피 ", gap: 4.5), "향")
        XCTAssertEqual(reading(count: 2, before: "표의 3", gap: 3), "향")
        XCTAssertEqual(reading(count: 2, before: "set the uid and ", gap: 2), "gid")
        XCTAssertEqual(reading(count: 1, before: "set the uid and ", gap: 2), "향")
    }

    func testAWordSwitchedToKoreanUsesTheSameCut() {
        XCTAssertEqual(reading(count: -2, before: "", gap: -4, stored: -4), "향")
        XCTAssertEqual(reading(count: -2, before: "꽃 ", gap: -4, stored: -4), "향")
        XCTAssertEqual(reading(count: -2, before: "the ", gap: -7, stored: -4), "gid")
        XCTAssertEqual(reading(count: -1, before: "꽃 ", gap: -4, stored: -4), "gid")
    }

    func testAMixedReadingARuleAndAWordAlreadyOnItsSideStayTheModels() {
        let word = LearnedWord(raw: "gid", count: 2, gap: 5, modelID: "m")
        XCTAssertNil(word.reading(korean: "향", before: "", predicted: "g야", probabilities: probabilities(gap: 5)))
        XCTAssertNil(word.reading(korean: "향", before: "", predicted: "gid", probabilities: ["gid": 1]))
        XCTAssertNil(reading(count: 2, before: "the ", gap: 5, stored: -3))
        XCTAssertNil(LearnedWord(raw: "gid", count: 0, gap: 5, modelID: "m")
            .reading(korean: "향", before: "", predicted: "향", probabilities: probabilities(gap: 5)))
    }

    func testTheScoreGapComesBackFromTheProbabilities() throws {
        XCTAssertEqual(try XCTUnwrap(LearnedWord.gap(raw: "gid", korean: "향", probabilities: probabilities(gap: 6.9))), 6.9, accuracy: 1e-9)
        XCTAssertTrue(try XCTUnwrap(LearnedWord.gap(raw: "gid", korean: "향", probabilities: ["gid": 0, "향": 1])).isFinite)
        XCTAssertNil(LearnedWord.gap(raw: "gid", korean: "향", probabilities: ["향": 1]))
    }

    func testCountsStopAtTwoAndASwitchBackUndoesOne() throws {
        var words = LearnedWords()
        for expected in [1, 2, 2] { XCTAssertEqual(words.record(raw: "gid", towardEnglish: true, gap: 5, modelID: "m")?.count, expected) }
        XCTAssertEqual(words.record(raw: "gid", towardEnglish: false, gap: 5, modelID: "m")?.count, 1)
        XCTAssertNil(words.record(raw: "gid", towardEnglish: false, gap: 5, modelID: "m"))
        XCTAssertTrue(words.entries.isEmpty)
        XCTAssertEqual(words.record(raw: "gid", towardEnglish: false, gap: 5, modelID: "m")?.count, -1)
        XCTAssertEqual(words.remeasure(raw: "gid", gap: 3, modelID: "n"), LearnedWord(raw: "gid", count: -1, gap: 3, modelID: "n"))
        XCTAssertNil(words["GID"])
        words.remove(["gid"])
        XCTAssertNil(words["gid"])
    }

    func testTheFileHoldsOnlyTheKeysCountScoreAndModel() throws {
        var words = LearnedWords()
        words.record(raw: "gid", towardEnglish: true, gap: 5, modelID: "m")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(words)) as? [String: [[String: Any]]])
        XCTAssertEqual(Set(try XCTUnwrap(json["entries"]?.first).keys), ["raw", "count", "gap", "modelID"])
    }
}
