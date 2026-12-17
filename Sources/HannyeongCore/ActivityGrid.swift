import Foundation

/// Days of the statistics grid: one column per week, Monday first.
public enum ActivityGrid {
    /// Starts in the week of `firstDay` and runs on past today, until the used weeks fill the grid;
    /// then today's week stays in the last column. Days before the first use, and the rest of this
    /// week once it is the last column, are nil.
    public static func columns(weeks: Int, firstDay: Date?, today: Date, calendar: Calendar) -> [[Date?]] {
        let today = calendar.startOfDay(for: today)
        let first = firstDay ?? today
        let thisWeek = monday(of: today, calendar: calendar)
        let latestStart = calendar.date(byAdding: .day, value: -7 * (weeks - 1), to: thisWeek)!
        let start = max(monday(of: first, calendar: calendar), latestStart)
        return (0..<weeks).map { week in
            (0..<7).map { day in
                let date = calendar.date(byAdding: .day, value: week * 7 + day, to: start)!
                return date < first || (start == latestStart && date > today) ? nil : date
            }
        }
    }

    /// Month number to print above each column, nil where the month continues.
    /// The first column has none when the next column starts a month, because the two labels would touch.
    public static func monthLabels(_ columns: [[Date?]], calendar: Calendar) -> [Int?] {
        let months = columns.map { calendar.component(.month, from: $0.compactMap { $0 }.first!) }
        return months.indices.map { index in
            if index == 0 { return months.count > 1 && months[1] != months[0] ? nil : months[0] }
            return months[index] == months[index - 1] ? nil : months[index]
        }
    }

    private static func monday(of date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: -((calendar.component(.weekday, from: start) + 5) % 7), to: start)!
    }
}
