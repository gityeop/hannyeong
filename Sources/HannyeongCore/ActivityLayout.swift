import CoreGraphics
import Foundation

/// How much of the daily history the statistics screen shows, and how large each day is.
/// The range starts in the week of the first recorded day, so unused months never appear.
public struct ActivityLayout: Sendable {
    public enum Style: Equatable, Sendable {
        /// One row per week, Monday to Sunday across the card. For the first weeks of use.
        case calendar
        /// One column per week, Monday on top.
        case columns
    }

    public static let gap: CGFloat = 3
    public static let monthLabelWidth: CGFloat = 26
    public static let weekdayLabelWidth: CGFloat = 25
    public static let labelHeight: CGFloat = 14
    private static let calendarWeeks = 8
    private static let maximumWeeks = 53
    private static let minimumCell: CGFloat = 12
    private static let maximumColumnCellHeight: CGFloat = 24

    public let style: Style
    public let weeks: Int
    public let cell: CGSize

    /// `usedWeeks` counts calendar weeks from the first recorded day through today.
    public init(usedWeeks: Int, width: CGFloat) {
        if usedWeeks <= Self.calendarWeeks {
            style = .calendar
            weeks = max(1, usedWeeks)
            cell = CGSize(width: max(0, (width - 6 * Self.gap) / 7), height: weeks <= 4 ? 44 : 32)
        } else {
            style = .columns
            let available = width - Self.weekdayLabelWidth
            let fitting = max(1, Int(available / (Self.minimumCell + Self.gap)))
            weeks = min(usedWeeks, Self.maximumWeeks, fitting)
            let side = max(0, available / CGFloat(weeks) - Self.gap)
            cell = CGSize(width: side, height: min(side, Self.maximumColumnCellHeight))
        }
    }

    public var gridHeight: CGFloat {
        let rows = style == .calendar ? weeks : 7
        return Self.labelHeight + CGFloat(rows) * (cell.height + Self.gap)
    }

    /// Weeks of Monday...Sunday ending in the week of `today`.
    public static func dates(weeks: Int, today: Date, calendar: Calendar) -> [[Date]] {
        let last = monday(of: today, calendar: calendar)
        return (0..<weeks).map { week in
            (0..<7).map { calendar.date(byAdding: .day, value: (week - weeks + 1) * 7 + $0, to: last)! }
        }
    }

    /// 1 when nothing is recorded yet, so the current week still shows.
    public static func usedWeeks(since firstDay: Date?, today: Date, calendar: Calendar) -> Int {
        guard let firstDay else { return 1 }
        let days = calendar.dateComponents([.day], from: monday(of: firstDay, calendar: calendar),
                                           to: monday(of: today, calendar: calendar)).day!
        return max(1, days / 7 + 1)
    }

    /// Month number to print above each column, nil where the month continues or the label would touch the next one.
    public func monthLabels(_ dates: [[Date]], calendar: Calendar) -> [Int?] {
        let months = dates.map { calendar.component(.month, from: $0[0]) }
        var labels = months.indices.map { $0 == 0 || months[$0] != months[$0 - 1] ? months[$0] : nil }
        let covered = Int((Self.monthLabelWidth / (cell.width + Self.gap)).rounded(.up))
        if labels.dropFirst().prefix(covered - 1).contains(where: { $0 != nil }) { labels[0] = nil }
        return labels
    }

    private static func monday(of date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: -((calendar.component(.weekday, from: start) + 5) % 7), to: start)!
    }
}
