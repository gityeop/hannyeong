import Foundation
import XCTest
@testable import HannyeongCore

final class ActivityLayoutTests: XCTestCase {
    private let width: CGFloat = 681 // Card content at the default 950 pt window.
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }()

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 15))!
    }

    private func layout(since first: Date?, width: CGFloat? = nil) -> ActivityLayout {
        let weeks = ActivityLayout.usedWeeks(since: first, today: day(2026, 12, 17), calendar: calendar)
        return ActivityLayout(usedWeeks: weeks, width: width ?? self.width)
    }

    func testShortHistoryShowsHalfAYearThenGrowsToOneYear() {
        let cases: [(Date?, used: Int, shown: Int)] = [
            (nil, 1, 29),
            (day(2026, 12, 17), 1, 29),
            (day(2026, 12, 14), 1, 29),
            (day(2026, 12, 13), 2, 29),
            (day(2026, 12, 1), 3, 29),
            (day(2026, 6, 1), 29, 29),
            (day(2026, 5, 31), 30, 30),
            (day(2026, 3, 2), 42, 42),
            (day(2025, 11, 20), 57, 43),
        ]
        let today = day(2026, 12, 17)
        for (first, used, shown) in cases {
            XCTAssertEqual(ActivityLayout.usedWeeks(since: first, today: today, calendar: calendar), used)
            XCTAssertEqual(layout(since: first).weeks, shown, "\(String(describing: first))")
        }
        XCTAssertEqual(layout(since: day(2025, 11, 20), width: 900).weeks, 53)
        let dates = ActivityLayout.dates(weeks: 29, today: today, calendar: calendar)
        XCTAssertEqual(dates[0][0], calendar.startOfDay(for: day(2026, 6, 1)))
        XCTAssertEqual(dates[28][3], calendar.startOfDay(for: today))
    }

    func testSmallDaysFillTheCardWidth() {
        for width: CGFloat in [566, 581, 681, 1000] {
            for used in 1...60 {
                let layout = ActivityLayout(usedWeeks: used, width: width)
                let total = ActivityLayout.weekdayLabelWidth + CGFloat(layout.weeks) * (layout.cell + ActivityLayout.gap)
                XCTAssertEqual(total, width, accuracy: 0.01, "\(used) weeks at \(width)")
                XCTAssertTrue((12...20).contains(layout.cell), "\(layout.cell) at \(width)")
            }
        }
        XCTAssertEqual(ActivityLayout(usedWeeks: 60, width: 1600).cell, 20)
    }

    func testSwiftUIProbesAtZeroAndInfiniteWidth() {
        for used in [1, 30, 60] {
            let widest = ActivityLayout(usedWeeks: used, width: .infinity)
            XCTAssertEqual(widest.weeks, 53)
            XCTAssertEqual(widest.cell, 20)
            XCTAssertEqual(ActivityLayout(usedWeeks: used, width: 0).weeks, 1)
            XCTAssertEqual(ActivityLayout(usedWeeks: used, width: 0).cell, 0)
        }
    }

    func testMonthLabelsNeverTouch() {
        for used in 1...53 {
            let layout = ActivityLayout(usedWeeks: used, width: width)
            for offset in 0..<60 {
                let today = calendar.date(byAdding: .day, value: -offset, to: day(2026, 12, 17))!
                let dates = ActivityLayout.dates(weeks: layout.weeks, today: today, calendar: calendar)
                let labelled = layout.monthLabels(dates, calendar: calendar).enumerated().filter { $0.element != nil }.map(\.offset)
                for (left, right) in zip(labelled, labelled.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(CGFloat(right - left) * (layout.cell + ActivityLayout.gap),
                                                ActivityLayout.monthLabelWidth)
                }
            }
        }
    }

    func testFirstRecordedDayComesFromTheEarliestKey() {
        var record = UsageRecord()
        XCTAssertNil(record.firstDay(calendar: calendar))
        record.days = ["2026-12-03": UsageCounts(), "2026-11-30": UsageCounts()]
        XCTAssertEqual(record.firstDay(calendar: calendar), calendar.startOfDay(for: day(2026, 11, 30)))
    }
}
