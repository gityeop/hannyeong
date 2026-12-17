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

    func testRangeStartsInTheWeekOfTheFirstUse() {
        let cases: [(Date?, Int, ActivityLayout.Style)] = [
            (nil, 1, .calendar),
            (day(2026, 12, 17), 1, .calendar),
            (day(2026, 12, 14), 1, .calendar),
            (day(2026, 12, 13), 2, .calendar),
            (day(2026, 11, 18), 5, .calendar),
            (day(2026, 10, 26), 8, .calendar),
            (day(2026, 10, 25), 9, .columns),
            (day(2026, 6, 17), 27, .columns),
        ]
        for (first, weeks, style) in cases {
            let layout = layout(since: first)
            XCTAssertEqual(layout.weeks, weeks, "\(String(describing: first))")
            XCTAssertEqual(layout.style, style, "\(String(describing: first))")
            let dates = ActivityLayout.dates(weeks: layout.weeks, today: day(2026, 12, 17), calendar: calendar)
            XCTAssertEqual(dates.last![3], calendar.startOfDay(for: day(2026, 12, 17)))
            if let first { XCTAssertTrue(dates[0].contains(calendar.startOfDay(for: first))) }
        }
    }

    func testRangeGrowsToOneYearWhenTheWindowHasRoom() {
        let first = day(2025, 11, 20)
        XCTAssertEqual(layout(since: first).weeks, 43)
        XCTAssertEqual(layout(since: first, width: 900).weeks, 53)
    }

    func testDaysFillTheCardWidth() {
        for width: CGFloat in [581, 681, 1000] {
            for used in 1...60 {
                let layout = ActivityLayout(usedWeeks: used, width: width)
                let columns = layout.style == .calendar ? 7 : layout.weeks
                let labels = layout.style == .calendar ? 0 : ActivityLayout.weekdayLabelWidth + ActivityLayout.gap
                let total = labels + CGFloat(columns) * (layout.cell.width + ActivityLayout.gap) - ActivityLayout.gap
                XCTAssertEqual(total, width, accuracy: 0.01, "\(used) weeks at \(width)")
                XCTAssertGreaterThanOrEqual(layout.cell.width, 12)
                XCTAssertLessThanOrEqual(layout.cell.height, 44)
            }
        }
    }

    func testMonthLabelsNeverTouch() {
        for used in 9...53 {
            let layout = ActivityLayout(usedWeeks: used, width: width)
            for offset in 0..<60 {
                let today = calendar.date(byAdding: .day, value: -offset, to: day(2026, 12, 17))!
                let dates = ActivityLayout.dates(weeks: layout.weeks, today: today, calendar: calendar)
                let labelled = layout.monthLabels(dates, calendar: calendar).enumerated().filter { $0.element != nil }.map(\.offset)
                for (left, right) in zip(labelled, labelled.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(CGFloat(right - left) * (layout.cell.width + ActivityLayout.gap),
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
