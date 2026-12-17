import Foundation
import XCTest
@testable import HannyeongCore

final class ActivityGridTests: XCTestCase {
    private let weeks = 43 // Columns at the default 950 pt window.
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }()

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func columns(since first: Date?) -> [[Date?]] {
        let noon = calendar.date(byAdding: .hour, value: 12, to: day(2026, 12, 17))!
        return ActivityGrid.columns(weeks: weeks, firstDay: first, today: noon, calendar: calendar)
    }

    func testFirstUseIsInTheLeftColumnAndLaterDaysStayVisible() {
        let columns = columns(since: day(2026, 12, 1))
        XCTAssertEqual(columns.count, weeks)
        XCTAssertEqual(columns[0][0], nil)
        XCTAssertEqual(columns[0][1], day(2026, 12, 1))
        XCTAssertEqual(columns[2][3], day(2026, 12, 17))
        XCTAssertEqual(columns[2][4], day(2026, 12, 18))
        XCTAssertFalse(columns.dropFirst().joined().contains(nil))
        XCTAssertEqual(ActivityGrid.monthLabels(columns, calendar: calendar).prefix(6), [12, nil, nil, nil, nil, 1])
    }

    func testTodayMovesToTheLastColumnOnceTheGridIsFull() {
        // 42 used weeks leave one column ahead; from 43 on, today's week is the last one.
        let almost = columns(since: day(2026, 3, 2))
        XCTAssertEqual(almost[0][0], day(2026, 3, 2))
        XCTAssertEqual(almost[41][3], day(2026, 12, 17))
        XCTAssertEqual(almost[42][6], day(2026, 12, 27))
        for first in [day(2026, 2, 23), day(2025, 11, 20)] {
            let full = columns(since: first)
            XCTAssertEqual(full[0][0], day(2026, 2, 23))
            XCTAssertEqual(full[42][3], day(2026, 12, 17))
            XCTAssertEqual(full[42][4], nil)
        }
    }

    func testWithoutRecordsTheGridStartsToday() {
        let columns = columns(since: nil)
        XCTAssertEqual(columns[0][2], nil)
        XCTAssertEqual(columns[0][3], day(2026, 12, 17))
    }

    func testMonthLabelsAreNeverInNeighbouringColumns() {
        for offset in 0..<400 {
            let first = calendar.date(byAdding: .day, value: -offset, to: day(2026, 12, 17))!
            let labels = ActivityGrid.monthLabels(columns(since: first), calendar: calendar)
            for (left, right) in zip(labels, labels.dropFirst()) { XCTAssertTrue(left == nil || right == nil) }
        }
    }

    func testFirstRecordedDayComesFromTheEarliestKey() {
        var record = UsageRecord()
        XCTAssertNil(record.firstDay(calendar: calendar))
        record.days = ["2026-12-03": UsageCounts(), "2026-11-30": UsageCounts()]
        XCTAssertEqual(record.firstDay(calendar: calendar), day(2026, 11, 30))
    }
}
