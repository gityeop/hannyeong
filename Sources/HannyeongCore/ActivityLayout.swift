import CoreGraphics
import Foundation

/// How many weeks of daily history the statistics grid shows, and how large each day is.
/// Days fill the card but stay small, so a short history shows about half a year and grows to a full year.
public struct ActivityLayout: Sendable {
    public static let gap: CGFloat = 3
    public static let monthLabelWidth: CGFloat = 26
    public static let weekdayLabelWidth: CGFloat = 25
    public static let labelHeight: CGFloat = 14
    public static let maximumWeeks = 53
    private static let minimumCell: CGFloat = 12
    private static let maximumCell: CGFloat = 20

    public let weeks: Int
    public let cell: CGFloat

    /// `usedWeeks` counts calendar weeks from the first recorded day through today.
    public init(usedWeeks: Int, width: CGFloat) {
        let available = max(0, width - Self.weekdayLabelWidth)
        // SwiftUI also asks for the size at infinite width, so limit the count before converting it to Int.
        func count(cell: CGFloat) -> CGFloat { min(available / (cell + Self.gap), CGFloat(Self.maximumWeeks)) }
        let fewest = Int(count(cell: Self.maximumCell).rounded(.up))
        let most = Int(count(cell: Self.minimumCell))
        weeks = max(1, min(max(usedWeeks, fewest), most))
        cell = max(0, min(available / CGFloat(weeks) - Self.gap, Self.maximumCell))
    }

    public var gridHeight: CGFloat { Self.labelHeight + 7 * (cell + Self.gap) }

    /// Weeks of Monday...Sunday ending in the week of `today`.
    public static func dates(weeks: Int, today: Date, calendar: Calendar) -> [[Date]] {
        let last = monday(of: today, calendar: calendar)
        return (0..<weeks).map { week in
            (0..<7).map { calendar.date(byAdding: .day, value: (week - weeks + 1) * 7 + $0, to: last)! }
        }
    }

    /// 1 when nothing is recorded yet.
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
        let covered = Int((Self.monthLabelWidth / (cell + Self.gap)).rounded(.up))
        if labels.dropFirst().prefix(covered - 1).contains(where: { $0 != nil }) { labels[0] = nil }
        return labels
    }

    private static func monday(of date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: -((calendar.component(.weekday, from: start) + 5) % 7), to: start)!
    }
}
