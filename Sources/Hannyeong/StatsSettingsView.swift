import AppKit
import HannyeongCore
import SwiftUI

@MainActor
final class StatsModel: ObservableObject {
    struct AppRow: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?
        let counts: UsageCounts
    }

    @Published private(set) var record = UsageRecord()
    private var appInfo: [String: (name: String, icon: NSImage?)] = [:]
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: UsageStats.didChange, object: nil, queue: .main) {
            [weak self] _ in Task { @MainActor in self?.reload() }
        }
        reload()
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func reload() { record = UsageStats.shared.snapshot() }

    func reset() {
        UsageStats.shared.reset()
        record = UsageRecord()
    }

    var total: UsageCounts { record.total }

    func counts(lastDays count: Int, from today: Date = Date()) -> UsageCounts {
        let calendar = Calendar.current
        return (0..<count).reduce(UsageCounts()) { sum, offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            return sum + (record.days[UsageStats.shared.dayKey(for: day)] ?? UsageCounts())
        }
    }

    func helps(on date: Date) -> Int { record.days[UsageStats.shared.dayKey(for: date)]?.helps ?? 0 }

    func topApps(limit: Int = 6) -> [AppRow] {
        record.apps.filter { $0.value.helps > 0 }
            .sorted { $0.value.helps == $1.value.helps ? $0.key < $1.key : $0.value.helps > $1.value.helps }
            .prefix(limit)
            .map { id, counts in
                let info = info(for: id)
                return AppRow(id: id, name: info.name, icon: info.icon, counts: counts)
            }
    }

    private func info(for bundleID: String) -> (name: String, icon: NSImage?) {
        if let cached = appInfo[bundleID] { return cached }
        let resolved: (name: String, icon: NSImage?)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolved = (FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                        NSWorkspace.shared.icon(forFile: url.path))
        } else {
            resolved = (bundleID, nil)
        }
        appInfo[bundleID] = resolved
        return resolved
    }
}

enum StatsFormat {
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total)초" }
        if total < 3600 {
            let minutes = total / 60, rest = total % 60
            return rest == 0 ? "\(minutes)분" : "\(minutes)분 \(rest)초"
        }
        let hours = total / 3600, minutes = (total % 3600) / 60
        return minutes == 0 ? "\(hours)시간" : "\(hours)시간 \(minutes)분"
    }

    static func seconds(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))초" : String(format: "%.1f초", value)
    }
}

@MainActor
struct StatsSettingsView: View {
    @StateObject private var model = StatsModel()
    @AppStorage(UsageStats.enabledKey) private var recordingEnabled = true
    @State private var confirmReset = false

    private static let assumption = "추정 기준: 자동 전환 1초, 앞 단어 교정 3초, 오른쪽 ⌘ 전환·후보 선택 2초, 선택 영역 변환 3초"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                summary
                SettingsCard {
                    ActivityHeatmap(model: model).padding(.vertical, 8)
                }
                topApps
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { model.reload() }
        .confirmationDialog("통계 기록을 모두 지울까요?", isPresented: $confirmReset) {
            Button("기록 지우기", role: .destructive) { model.reset() }
            Button("취소", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("통계").font(.system(size: 22, weight: .bold))
                Text("이 Mac에만 저장됩니다.").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Toggle("기록 남기기", isOn: $recordingEnabled)
                Divider()
                Button("기록 지우기…") { confirmReset = true }
                    .disabled(model.record.days.isEmpty && model.record.apps.isEmpty)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("통계 옵션")
            .accessibilityIdentifier("usage-stats-menu")
        }
    }

    private var summary: some View {
        let total = model.total
        return HStack(spacing: 14) {
            StatTile(title: "아낀 시간", value: StatsFormat.duration(total.savedSeconds))
                .help(Self.assumption)
            StatTile(title: "자동 한영 전환", value: "\(total.autoSwitches.formatted())회")
            StatTile(title: "자동 판별 단어", value: "\(total.words.formatted())개")
        }
        .opacity(recordingEnabled ? 1 : 0.45)
    }

    private var topApps: some View {
        let apps = model.topApps()
        let maximum = max(apps.first?.counts.helps ?? 1, 1)
        return SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("앱").font(.system(size: 16, weight: .semibold))
                if apps.isEmpty {
                    Text("기록 없음").font(.system(size: 13)).foregroundStyle(.secondary)
                } else {
                    ForEach(apps) { app in
                        HStack(spacing: 12) {
                            Group {
                                if let icon = app.icon {
                                    Image(nsImage: icon).resizable()
                                } else {
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                                }
                            }
                            .frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(app.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                    Spacer()
                                    Text("\(app.counts.helps.formatted())").font(.system(size: 13)).monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                GeometryReader { proxy in
                                    Capsule().fill(SettingsAppearance.accent.opacity(0.75))
                                        .frame(width: max(6, proxy.size.width * CGFloat(app.counts.helps) / CGFloat(maximum)))
                                }
                                .frame(height: 4)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 22, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }
}

/// Daily activity since the first use: a calendar for the first weeks, then a GitHub-style grid of up to a year.
@MainActor
private struct ActivityHeatmap: View {
    @ObservedObject var model: StatsModel
    private static let gap = ActivityLayout.gap
    private static let weekdays = ["월", "화", "수", "목", "금", "토", "일"]
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }()

    var body: some View {
        let today = Date()
        let usedWeeks = ActivityLayout.usedWeeks(since: model.record.firstDay(calendar: Self.calendar),
                                                 today: today, calendar: Self.calendar)
        VStack(alignment: .leading, spacing: 8) {
            GridHeight(usedWeeks: usedWeeks) {
                GeometryReader { proxy in
                    let layout = ActivityLayout(usedWeeks: usedWeeks, width: proxy.size.width)
                    let dates = ActivityLayout.dates(weeks: layout.weeks, today: today, calendar: Self.calendar)
                    let maximum = dates.joined().map(model.helps(on:)).max() ?? 0
                    switch layout.style {
                    case .calendar: calendarGrid(layout, dates, today: today, maximum: maximum)
                    case .columns: columnGrid(layout, dates, today: today, maximum: maximum)
                    }
                }
            }
            if model.record.days.isEmpty {
                Text("기록 없음").font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                legend
            }
        }
    }

    private func calendarGrid(_ layout: ActivityLayout, _ dates: [[Date]], today: Date, maximum: Int) -> some View {
        VStack(spacing: Self.gap) {
            HStack(spacing: Self.gap) {
                ForEach(Self.weekdays, id: \.self) { name in
                    Text(name).font(.system(size: 10)).foregroundStyle(.secondary)
                        .frame(width: layout.cell.width, height: ActivityLayout.labelHeight)
                }
            }
            ForEach(dates, id: \.self) { week in
                HStack(spacing: Self.gap) {
                    ForEach(week, id: \.self) { date in
                        let future = date > today
                        let value = model.helps(on: date)
                        let level = Self.level(value, maximum: maximum)
                        RoundedRectangle(cornerRadius: 7)
                            .fill(future ? Color.clear : Self.color(level: level))
                            .overlay {
                                if future {
                                    RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.07))
                                }
                            }
                            .overlay(alignment: .topLeading) {
                                Text(Self.dayText(date, showsMonth: date == dates[0][0]))
                                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                                    .foregroundStyle(Self.dayColor(level: level, future: future))
                                    .padding(.horizontal, 7).padding(.vertical, 5)
                            }
                            .frame(width: layout.cell.width, height: layout.cell.height)
                            .help(future ? "" : Self.dateText(date) + " · \(value)회")
                    }
                }
            }
        }
    }

    private func columnGrid(_ layout: ActivityLayout, _ dates: [[Date]], today: Date, maximum: Int) -> some View {
        let labels = layout.monthLabels(dates, calendar: Self.calendar)
        return HStack(alignment: .top, spacing: Self.gap) {
            VStack(alignment: .leading, spacing: Self.gap) {
                Color.clear.frame(height: ActivityLayout.labelHeight)
                ForEach(0..<7, id: \.self) { row in
                    Text(row == 0 || row == 2 || row == 4 ? Self.weekdays[row] : "")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .frame(width: ActivityLayout.weekdayLabelWidth, height: layout.cell.height, alignment: .leading)
                }
            }
            ForEach(dates.indices, id: \.self) { column in
                VStack(spacing: Self.gap) {
                    Text(labels[column].map { "\($0)월" } ?? "")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize()
                        .frame(width: layout.cell.width, height: ActivityLayout.labelHeight, alignment: .leading)
                    ForEach(dates[column], id: \.self) { date in
                        if date > today {
                            Color.clear.frame(width: layout.cell.width, height: layout.cell.height)
                        } else {
                            let value = model.helps(on: date)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Self.color(level: Self.level(value, maximum: maximum)))
                                .frame(width: layout.cell.width, height: layout.cell.height)
                                .help(Self.dateText(date) + " · \(value)회")
                        }
                    }
                }
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Spacer()
            Text("적음").font(.system(size: 11)).foregroundStyle(.secondary)
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 3).fill(Self.color(level: level)).frame(width: 12, height: 12)
            }
            Text("많음").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private static func dayColor(level: Int, future: Bool) -> Color {
        if future { return .secondary.opacity(0.5) }
        return level == 0 ? .secondary : level < 3 ? .primary : .white
    }

    private static func dayText(_ date: Date, showsMonth: Bool) -> String {
        let parts = calendar.dateComponents([.month, .day], from: date)
        return showsMonth || parts.day == 1 ? "\(parts.month!)월 \(parts.day!)일" : "\(parts.day!)"
    }

    private static func dateText(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year!)년 \(parts.month!)월 \(parts.day!)일"
    }

    private static func level(_ value: Int, maximum: Int) -> Int {
        guard value > 0, maximum > 0 else { return 0 }
        return min(4, 1 + Int(Double(value - 1) / Double(maximum) * 4))
    }

    private static func color(level: Int) -> Color {
        level == 0 ? Color.primary.opacity(0.07) : SettingsAppearance.accent.opacity([0, 0.3, 0.5, 0.75, 1][level])
    }
}

/// Gives the grid the height its day size needs at the card's width.
private struct GridHeight: Layout {
    let usedWeeks: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: ActivityLayout(usedWeeks: usedWeeks, width: width).gridHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
