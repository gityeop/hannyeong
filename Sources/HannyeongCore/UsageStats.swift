import Foundation

/// Counts of what Hannyeong did for the user. Only numbers, dates and app bundle IDs; never typed text.
public struct UsageCounts: Codable, Equatable, Sendable {
    /// Words whose language Hannyeong chose without the user's help.
    public var words = 0
    /// A word's language differed from the word before it: one 한/영 key press the user did not make.
    public var autoSwitches = 0
    /// Already committed words rewritten once the next word made the language clear.
    public var priorWordCorrections = 0
    /// Right Command single tap turned a typed word into the other language instead of retyping it.
    public var commandToggles = 0
    /// A correction candidate chosen after a right Command double tap.
    public var candidateCorrections = 0
    /// Selected text converted to the other keyboard layout.
    public var selectionConversions = 0

    /// Assumed seconds each action saves. Shown verbatim in Settings so the estimate is never hidden.
    public enum Assumption {
        public static let autoSwitch = 1.0
        public static let priorWordCorrection = 3.0
        public static let commandToggle = 2.0
        public static let candidateCorrection = 2.0
        public static let selectionConversion = 3.0
    }

    public init() {}

    public var helps: Int {
        autoSwitches + priorWordCorrections + commandToggles + candidateCorrections + selectionConversions
    }

    public var savedSeconds: Double {
        Double(autoSwitches) * Assumption.autoSwitch
            + Double(priorWordCorrections) * Assumption.priorWordCorrection
            + Double(commandToggles) * Assumption.commandToggle
            + Double(candidateCorrections) * Assumption.candidateCorrection
            + Double(selectionConversions) * Assumption.selectionConversion
    }

    public static func + (lhs: UsageCounts, rhs: UsageCounts) -> UsageCounts {
        var sum = lhs
        sum.words += rhs.words
        sum.autoSwitches += rhs.autoSwitches
        sum.priorWordCorrections += rhs.priorWordCorrections
        sum.commandToggles += rhs.commandToggles
        sum.candidateCorrections += rhs.candidateCorrections
        sum.selectionConversions += rhs.selectionConversions
        return sum
    }

    private enum CodingKeys: String, CodingKey {
        case words, autoSwitches, priorWordCorrections, commandToggles, candidateCorrections, selectionConversions
    }

    // Missing keys read as zero so later versions can add counters without discarding history.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        words = try values.decodeIfPresent(Int.self, forKey: .words) ?? 0
        autoSwitches = try values.decodeIfPresent(Int.self, forKey: .autoSwitches) ?? 0
        priorWordCorrections = try values.decodeIfPresent(Int.self, forKey: .priorWordCorrections) ?? 0
        commandToggles = try values.decodeIfPresent(Int.self, forKey: .commandToggles) ?? 0
        candidateCorrections = try values.decodeIfPresent(Int.self, forKey: .candidateCorrections) ?? 0
        selectionConversions = try values.decodeIfPresent(Int.self, forKey: .selectionConversions) ?? 0
    }
}

public struct UsageRecord: Codable, Equatable, Sendable {
    /// Local calendar day ("yyyy-MM-dd") to counts.
    public var days: [String: UsageCounts] = [:]
    /// App bundle ID to counts.
    public var apps: [String: UsageCounts] = [:]

    public init() {}

    public var total: UsageCounts { days.values.reduce(UsageCounts(), +) }

    /// Start of the earliest recorded day.
    public func firstDay(calendar: Calendar) -> Date? {
        guard let parts = days.keys.min()?.split(separator: "-").compactMap({ Int($0) }), parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static let retainedDays = 400

    mutating func prune(before cutoff: String) {
        days = days.filter { $0.key >= cutoff }
    }
}

/// Process-wide recorder. Writes to a local file only; nothing here touches the network.
public final class UsageStats: @unchecked Sendable {
    public enum Event: Sendable {
        case priorWordCorrection, commandToggle, candidateCorrection, selectionConversion
    }

    public static let enabledKey = "stats.enabled"
    public static let didChange = Notification.Name("HannyeongUsageStatsDidChange")
    public static let shared = UsageStats(url: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Hannyeong/usage-stats.json"))

    public let url: URL
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.yeop.inputmethod.Hannyeong.UsageStats", qos: .utility)
    private let defaults: UserDefaults
    private let saveDelay: DispatchTimeInterval
    private var record: UsageRecord?
    private var lastKorean: Bool?
    private var saveScheduled = false
    private let calendar = Calendar(identifier: .gregorian)

    public init(url: URL, defaults: UserDefaults = .standard, saveDelay: DispatchTimeInterval = .seconds(5)) {
        self.url = url
        self.defaults = defaults
        self.saveDelay = saveDelay
    }

    public var isEnabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// One committed word. `automatic` is false when the user chose its language by hand.
    public func recordWord(korean: Bool, automatic: Bool, app: String?, at date: Date = Date()) {
        guard isEnabled else { return }
        lock.lock()
        let previous = lastKorean
        lastKorean = korean
        lock.unlock()
        guard automatic else { return }
        var delta = UsageCounts()
        delta.words = 1
        if let previous, previous != korean { delta.autoSwitches = 1 }
        add(delta, app: app, at: date)
    }

    public func record(_ event: Event, app: String?, at date: Date = Date()) {
        guard isEnabled else { return }
        var delta = UsageCounts()
        switch event {
        case .priorWordCorrection: delta.priorWordCorrections = 1
        case .commandToggle: delta.commandToggles = 1
        case .candidateCorrection: delta.candidateCorrections = 1
        case .selectionConversion: delta.selectionConversions = 1
        }
        add(delta, app: app, at: date)
    }

    public func snapshot() -> UsageRecord {
        lock.lock()
        defer { lock.unlock() }
        return loadedRecord()
    }

    public func reset() {
        lock.lock()
        record = UsageRecord()
        lastKorean = nil
        lock.unlock()
        queue.async { [self] in
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) }
        }
    }

    /// Writes pending counts now, e.g. before the process exits.
    public func flush() {
        queue.sync { writeNow() }
    }

    public static func isKorean(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) || (0x3131...0x318E).contains($0.value) }
    }

    public func dayKey(for date: Date) -> String {
        let parts = calendar.dateComponents(in: .current, from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private func add(_ delta: UsageCounts, app: String?, at date: Date) {
        // Typing practice inside Hannyeong's own settings is not help in another app.
        if let app, app == Bundle.main.bundleIdentifier { return }
        let day = dayKey(for: date)
        lock.lock()
        var current = loadedRecord()
        current.days[day] = (current.days[day] ?? UsageCounts()) + delta
        if let app, !app.isEmpty { current.apps[app] = (current.apps[app] ?? UsageCounts()) + delta }
        record = current
        let schedule = !saveScheduled
        saveScheduled = true
        lock.unlock()
        if schedule {
            queue.asyncAfter(deadline: .now() + saveDelay) { [self] in writeNow() }
        }
    }

    /// Caller holds `lock`.
    private func loadedRecord() -> UsageRecord {
        if let record { return record }
        let loaded = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(UsageRecord.self, from: $0) }
            ?? UsageRecord()
        record = loaded
        return loaded
    }

    /// Runs on `queue`.
    private func writeNow() {
        lock.lock()
        saveScheduled = false
        guard var current = record else { lock.unlock(); return }
        let cutoff = dayKey(for: calendar.date(byAdding: .day, value: -UsageRecord.retainedDays, to: Date())!)
        current.prune(before: cutoff)
        record = current
        lock.unlock()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(current).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Statistics are optional; a failed write must never interrupt typing.
            return
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }
}
