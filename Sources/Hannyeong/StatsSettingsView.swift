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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("통계").font(.system(size: 22, weight: .bold))
                    Text("한녕이 한영 전환을 얼마나 도왔는지 보여줍니다. 기록은 이 Mac에만 저장됩니다.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                summary
                SettingsCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("활동").font(.system(size: 16, weight: .semibold))
                        ActivityHeatmap(model: model)
                    }
                    .padding(.vertical, 6)
                }
                breakdown
                topApps
                privacy
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { model.reload() }
        .confirmationDialog("통계 기록을 모두 지울까요?", isPresented: $confirmReset) {
            Button("기록 지우기", role: .destructive) { model.reset() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("지운 기록은 되돌릴 수 없습니다.")
        }
    }

    private var summary: some View {
        let total = model.total
        let week = model.counts(lastDays: 7)
        return HStack(spacing: 14) {
            StatTile(title: "아낀 시간 (추정)", value: StatsFormat.duration(total.savedSeconds),
                     detail: "최근 7일 " + StatsFormat.duration(week.savedSeconds))
            StatTile(title: "대신 누른 한영키", value: "\(total.autoSwitches.formatted())회",
                     detail: "최근 7일 \(week.autoSwitches.formatted())회")
            StatTile(title: "자동 판별한 단어", value: "\(total.words.formatted())개",
                     detail: "최근 7일 \(week.words.formatted())개")
        }
    }

    private var breakdown: some View {
        let total = model.total
        var rows: [(String, String, Int, Double)] = [
            ("자동 한영 전환", "단어의 언어가 바뀔 때 한영키를 누르지 않아도 됐어요",
             total.autoSwitches, UsageCounts.Assumption.autoSwitch),
            ("앞 단어 자동 교정", "뒤 단어를 보고 이미 친 단어의 언어를 고쳤어요",
             total.priorWordCorrections, UsageCounts.Assumption.priorWordCorrection),
            ("오른쪽 ⌘로 바꾸기", "다시 치지 않고 단어를 반대 언어로 바꿨어요",
             total.commandToggles, UsageCounts.Assumption.commandToggle),
            ("교정 후보 선택", "오른쪽 ⌘ 두 번으로 후보를 골라 고쳤어요",
             total.candidateCorrections, UsageCounts.Assumption.candidateCorrection),
        ]
        if total.selectionConversions > 0 {
            rows.append(("선택 영역 변환", "선택한 글자를 반대 자판으로 바꿨어요",
                         total.selectionConversions, UsageCounts.Assumption.selectionConversion))
        }
        return SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("한녕이 도운 일").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Text("전체 \(total.helps.formatted())회").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider() }
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.0).font(.system(size: 14, weight: .medium))
                            Text(row.1).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("\(row.2.formatted())회").font(.system(size: 14, weight: .medium)).monospacedDigit()
                            Text("1회당 " + StatsFormat.seconds(row.3)).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("아낀 시간은 추정치입니다. 한영키를 누르고 바뀐 언어를 확인하는 데 1초, 잘못 친 단어를 지우고 다시 치는 데 3초, 오른쪽 ⌘로 직접 고칠 때는 다시 치는 것보다 2초를 아낀다고 보고 계산합니다.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .padding(.vertical, 6)
        }
    }

    private var topApps: some View {
        let apps = model.topApps()
        let maximum = max(apps.first?.counts.helps ?? 1, 1)
        return SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("앱별 도움").font(.system(size: 16, weight: .semibold))
                if apps.isEmpty {
                    Text("아직 기록이 없습니다. 다른 앱에서 한녕으로 입력하면 여기에 표시됩니다.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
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
                                    Text("\(app.counts.helps.formatted())회").font(.system(size: 13)).monospacedDigit()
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

    private var privacy: some View {
        SettingsCard {
            VStack(spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("사용 기록 남기기").font(.system(size: 14, weight: .medium))
                        Text("입력한 글자는 저장하지 않습니다. 날짜별 횟수와 앱 이름만 이 Mac에 저장하고 어디에도 보내지 않습니다.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("사용 기록 남기기", isOn: $recordingEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .focusable(false)
                        .accessibilityIdentifier("usage-stats-enabled")
                }
                Divider()
                HStack {
                    Text("통계 기록 지우기").font(.system(size: 14, weight: .medium))
                    Spacer()
                    Button("기록 지우기…") { confirmReset = true }
                        .buttonStyle(SettingsSmallButtonStyle())
                        .focusable(false)
                        .disabled(model.record.days.isEmpty && model.record.apps.isEmpty)
                }
            }
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let detail: String

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 22, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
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
