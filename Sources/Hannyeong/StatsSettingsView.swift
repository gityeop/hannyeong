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
                breakdown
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

    private var breakdown: some View {
        let total = model.total
        var rows: [(String, Int, Double)] = [
            ("앞 단어 자동 교정", total.priorWordCorrections, UsageCounts.Assumption.priorWordCorrection),
            ("오른쪽 ⌘ 전환", total.commandToggles, UsageCounts.Assumption.commandToggle),
            ("교정 후보 선택", total.candidateCorrections, UsageCounts.Assumption.candidateCorrection),
        ]
        if total.selectionConversions > 0 {
            rows.append(("선택 영역 변환", total.selectionConversions, UsageCounts.Assumption.selectionConversion))
        }
        return SettingsCard {
            VStack(spacing: 12) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider() }
                    HStack {
                        Text(row.0).font(.system(size: 14, weight: .medium))
                        Spacer()
                        Text("\(row.1.formatted())회").font(.system(size: 14)).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .help("1회당 " + StatsFormat.seconds(row.2) + " 아낀 것으로 계산")
                }
            }
            .padding(.vertical, 6)
        }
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

/// GitHub-style grid: one column per week, Monday on top, today in the last column.
@MainActor
private struct ActivityHeatmap: View {
    @ObservedObject var model: StatsModel
    private let cell: CGFloat = 12
    private let gap: CGFloat = 3
    private let labelWidth: CGFloat = 28

    var body: some View {
        GeometryReader { proxy in
            let weeks = max(8, min(53, Int((proxy.size.width - labelWidth + gap) / (cell + gap))))
            let columns = Self.columns(weeks: weeks)
            let counts = columns.map { $0.map { $0.map(model.helps(on:)) ?? 0 } }
            let maximum = counts.flatMap { $0 }.max() ?? 0
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: gap) {
                    VStack(alignment: .leading, spacing: gap) {
                        Color.clear.frame(height: 14)
                        ForEach(0..<7, id: \.self) { row in
                            Text(row == 0 ? "월" : row == 2 ? "수" : row == 4 ? "금" : "")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                                .frame(width: labelWidth - gap, height: cell, alignment: .leading)
                        }
                    }
                    ForEach(columns.indices, id: \.self) { column in
                        VStack(spacing: gap) {
                            Text(Self.monthLabel(columns, column))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                                .fixedSize()
                                .frame(width: cell, height: 14, alignment: .leading)
                            ForEach(0..<7, id: \.self) { row in
                                if let date = columns[column][row] {
                                    let value = counts[column][row]
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Self.color(value, maximum: maximum))
                                        .frame(width: cell, height: cell)
                                        .help(Self.dateText(date) + " · \(value)회")
                                } else {
                                    Color.clear.frame(width: cell, height: cell)
                                }
                            }
                        }
                    }
                }
                HStack(spacing: 4) {
                    Spacer()
                    Text("적음").font(.system(size: 11)).foregroundStyle(.secondary)
                    ForEach(0..<5, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 3).fill(Self.color(level: level)).frame(width: cell, height: cell)
                    }
                    Text("많음").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(height: 14 + 7 * (cell + gap) + 8 + 16)
    }

    /// Each column holds Monday...Sunday; days after today are nil.
    static func columns(weeks: Int, today: Date = Date()) -> [[Date?]] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let start = calendar.startOfDay(for: today)
        let weekday = (calendar.component(.weekday, from: start) + 5) % 7 // Monday = 0
        let firstMonday = calendar.date(byAdding: .day, value: -weekday - 7 * (weeks - 1), to: start)!
        return (0..<weeks).map { week in
            (0..<7).map { day in
                let date = calendar.date(byAdding: .day, value: week * 7 + day, to: firstMonday)!
                return date > start ? nil : date
            }
        }
    }

    static func monthLabel(_ columns: [[Date?]], _ index: Int) -> String {
        guard let first = columns[index].compactMap({ $0 }).first else { return "" }
        let month = Calendar.current.component(.month, from: first)
        if index == 0 {
            return ""
        }
        guard let previous = columns[index - 1].compactMap({ $0 }).first,
              Calendar.current.component(.month, from: previous) != month else { return "" }
        return "\(month)월"
    }

    static func dateText(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year!)년 \(parts.month!)월 \(parts.day!)일"
    }

    static func color(_ value: Int, maximum: Int) -> Color {
        guard value > 0, maximum > 0 else { return color(level: 0) }
        return color(level: min(4, 1 + Int(Double(value - 1) / Double(maximum) * 4)))
    }

    static func color(level: Int) -> Color {
        level == 0 ? Color.primary.opacity(0.07) : SettingsAppearance.accent.opacity([0, 0.3, 0.5, 0.75, 1][level])
    }
}
