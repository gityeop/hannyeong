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
        XCTAssertEqual(words.remeasure(raw: "gid", gap: 3, modelID: "n"), LearnedWord(raw: "gid", count: -1, gap: 3, modelID: "n", lastUsed: words.entries[0].lastUsed))
        XCTAssertNil(words["GID"])
        words.remove(["gid"])
        XCTAssertNil(words["gid"])
    }

    func testTheFileHoldsOnlyTheKeysCountScoreModelAndDay() throws {
        var words = LearnedWords()
        words.record(raw: "gid", towardEnglish: true, gap: 5, modelID: "m")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(words)) as? [String: [[String: Any]]])
        XCTAssertEqual(Set(try XCTUnwrap(json["entries"]?.first).keys), ["raw", "count", "gap", "modelID", "lastUsed"])
    }

    func testTheWordUnusedLongestLeavesWhenTheListIsFull() {
        var words = LearnedWords()
        for index in 0..<LearnedWords.limit { words.record(raw: "w\(index)", towardEnglish: true, gap: 5, modelID: "m", today: 100) }
        XCTAssertTrue(words.use("w0", today: 101))
        XCTAssertFalse(words.use("w0", today: 101), "A second use on the same day needs no write")
        XCTAssertFalse(words.use("gid", today: 101))
        words.record(raw: "gid", towardEnglish: true, gap: 5, modelID: "m", today: 101)
        XCTAssertEqual(words.entries.count, LearnedWords.limit)
        XCTAssertNotNil(words["w0"])
        XCTAssertNil(words["w1"])
        XCTAssertNotNil(words["gid"])
    }

    func testAWordUnusedForHalfAYearIsForgotten() {
        var words = LearnedWords()
        for (raw, day) in [("old", 100), ("used", 100), ("new", 200)] {
            words.record(raw: raw, towardEnglish: true, gap: 5, modelID: "m", today: day)
        }
        _ = words.use("used", today: 150)
        words.tidy(today: 100 + LearnedWords.keepDays)
        XCTAssertEqual(words.entries.count, 3)
        words.tidy(today: 101 + LearnedWords.keepDays)
        XCTAssertEqual(words.entries.map(\.raw), ["used", "new"])
    }

    func testAFileWithoutDaysCountsAsUsedToday() throws {
        let file = Data(#"{"entries":[{"raw":"gid","count":2,"gap":5,"modelID":"m"}]}"#.utf8)
        let words = try JSONDecoder().decode(LearnedWords.self, from: file)
        XCTAssertEqual(words["gid"]?.count, 2)
        XCTAssertLessThanOrEqual(LearnedWords.today() - (try XCTUnwrap(words["gid"]).lastUsed), 1)
    }
}
