import AppKit
import Carbon
import HannyeongCore
import os

/// One line of `events-YYYY-MM-DD.jsonl`, inside the envelope of `TrainingDataRecorder.Line`.
/// Version 1 (October 2026) held only right Command and correction events; their names are unchanged.
public struct TrainingEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A finished word as it stands in the host.
        case word
        /// Words already finished were rewritten once the next word made the language clear.
        case priorWordRewrite = "prior_word_rewrite"
        case languageToggle = "language_toggle"
        /// Escape put the typed keys back.
        case forceOriginal = "force_original"
        case correctionRequested = "correction_requested"
        case correctionCancelled = "correction_cancelled"
        case correctionSelected = "correction_selected"
        case selectionConverted = "selection_converted"
        /// A run of Backspace presses.
        case delete
    }
    public enum Mode: String, Codable, Sendable { case korean, english, mixed }

    public var id = UUID().uuidString
    public var timestamp = ""
    public let kind: Kind
    /// Words between two resets of the context share a session, so their order is the context.
    public var sessionID: String?
    /// The word. Every later change of the same word repeats it.
    public var conversionID: String?
    public var appBundleID: String?
    public var raw: String?
    public var before: String?
    public var previous: String?
    public var previousSource: String?
    public var selected: String?
    public var separator: String?
    public var mode: Mode?
    /// Who chose the reading: model, lexicon, name, saved-correction, live, preview-setting or manual.
    public var source: String?
    /// The model's probability for `selected`, and for the all-English and all-Korean readings.
    public var score: Double?
    public var englishScore: Double?
    public var koreanScore: Double?
    /// Present when a word switched earlier tilted the scores: whether that changed the model's reading.
    /// `source` and the scores stay the model's.
    public var learned: Bool?
    /// The mode of the word before, and whether this word changed it without the user's help.
    public var previousMode: Mode?
    public var autoSwitch: Bool?
    /// This change undoes a reading that Hannyeong chose, and one that had switched the language.
    public var correctsAutomatic: Bool?
    public var correctsAutoSwitch: Bool?
    public var candidates: [String]?
    /// What ended the word when it was not Space or punctuation.
    public var end: String?
    /// Backspace presses, and what each press removes.
    public var count: Int?
    public var unit: String?

    public init(_ kind: Kind) { self.kind = kind }
}

/// Keeps what is typed through Hannyeong on this Mac, for studying when the language switches.
/// Off unless the user turns it on. Nothing here opens a network connection.
///
/// Never recorded: anything while secure input or a sudo prompt is active, words in a field whose
/// accessibility subrole is a password field, words begun while a terminal waits for a password,
/// and keys Hannyeong passed through without composing them.
public final class TrainingDataRecorder: @unchecked Sendable {
    public static let enabledKey = "trainingData.enabled"
    public static let shared = TrainingDataRecorder(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Hannyeong/training-data"))
    static let schemaVersion = 2

    /// Info.plist key that only local diagnostic builds add. Without it the setting has no switch to turn it
    /// on, but a setting that is already on keeps recording, so a diagnostic Mac goes on after an update.
    static let diagnosticBuildKey = "HannyeongDiagnosticBuild"
    public static func showsSetting(in info: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
        info?[diagnosticBuildKey] as? Bool == true
    }

    struct Line: Codable {
        var schemaVersion = TrainingDataRecorder.schemaVersion
        let appBuild: String
        let modelID: String
        let event: TrainingEvent
    }

    public let directory: URL
    private let defaults: UserDefaults
    private let flushDelay: TimeInterval
    private let bufferLimit: Int
    private let totalLimit: Int
    private let isSecure: () -> Bool
    private let passwordPrompt: (pid_t) -> Bool
    private let queue = DispatchQueue(label: "com.yeop.Hannyeong.TrainingData", qos: .utility)
    private let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "TrainingData")
    private let lock = NSLock()
    // Guarded by `lock`.
    private var appBuild = ""
    private var modelID = ""
    private var started = false
    private var sudoPrompt = false
    private var deletes: (event: TrainingEvent, at: Date)?
    // Used only on `queue`.
    private var buffer: [(event: TrainingEvent, at: Date)] = []
    private var flushScheduled = false
    private var maintainedDay: String?
    private var lastWord: (app: String?, mode: TrainingEvent.Mode)?
    private var recentWords: [(id: String, autoSwitch: Bool)] = []
    private var excluded: [String] = []

    /// Events younger than this stay in memory, so a password prompt found late can still drop them.
    private static let holdBack: TimeInterval = 2

    public init(directory: URL, defaults: UserDefaults = .standard, flushDelay: TimeInterval = 30,
                bufferLimit: Int = 400, totalLimit: Int = 500_000_000,
                isSecure: @escaping () -> Bool = { IsSecureEventInputEnabled() },
                passwordPrompt: @escaping (pid_t) -> Bool = TerminalPasswordPrompt.shared.isWaiting) {
        self.directory = directory
        self.defaults = defaults
        self.flushDelay = flushDelay
        self.bufferLimit = bufferLimit
        self.totalLimit = totalLimit
        self.isSecure = isSecure
        self.passwordPrompt = passwordPrompt
    }

    /// Only the input server starts recording; tests and tools write nothing.
    public func start(appBuild: String, modelID: String) {
        lock.lock(); self.appBuild = appBuild; self.modelID = modelID; started = true; lock.unlock()
    }

    public var isEnabled: Bool {
        lock.lock(); let started = started; lock.unlock()
        return started && defaults.bool(forKey: Self.enabledKey)
    }

    /// Called with a word's first key. A terminal has no password field, so its line mode is read
    /// while the word is being typed; after Return the prompt is already gone.
    public func wordBegan(_ id: UUID, host: pid_t?) {
        guard isEnabled, let host, host > 0 else { return }
        queue.async { [self] in
            guard passwordPrompt(host) else { return }
            excluded = excluded.suffix(63) + [id.uuidString]
        }
    }

    /// `verifyField` looks at the focused field first. Use it where the caller has not.
    public func record(_ event: TrainingEvent, verifyField: Bool = false) {
        guard isEnabled, allowed(event.appBundleID) else { return }
        let now = Date()
        let pending = takeDeletes()
        queue.async { [self] in
            if let pending { append(pending.event, at: pending.at) }
            if verifyField, !Self.focusedFieldIsText() { return }
            append(event, at: now)
        }
    }

    /// Backspaces are counted in memory and written as one event, linked to the word the run began in.
    public func recordDelete(unit: String, conversionID: UUID?, sessionID: UUID, app: String?) {
        guard isEnabled, allowed(app) else { return }
        lock.lock()
        if let event = deletes?.event, event.unit == unit, event.appBundleID == app {
            deletes!.event.count! += 1
            lock.unlock()
            return
        }
        lock.unlock()
        let pending = takeDeletes()
        var event = TrainingEvent(.delete)
        event.unit = unit
        event.count = 1
        event.conversionID = conversionID?.uuidString
        event.sessionID = sessionID.uuidString
        event.appBundleID = app
        lock.lock(); deletes = (event, Date()); lock.unlock()
        queue.async { [self] in
            if let pending { append(pending.event, at: pending.at) }
            scheduleFlush()
        }
    }

    /// A sudo prompt was found. What was typed just before it was found may be the password.
    public func setSudoPrompt(_ active: Bool) {
        lock.lock(); sudoPrompt = active; lock.unlock()
        if active { dropRecent() }
    }

    /// Secure input began; keys typed in the moment before it was seen are dropped.
    public func dropRecent() {
        lock.lock(); deletes = nil; lock.unlock()
        let cutoff = Date().addingTimeInterval(-Self.holdBack)
        queue.async { [self] in buffer.removeAll { $0.at >= cutoff } }
    }

    /// Writes the buffer soon, off the calling thread.
    public func flushSoon() { queue.async { [self] in write(all: false) } }

    /// Writes everything before the process exits.
    public func flush() {
        let pending = takeDeletes()
        queue.sync {
            if let pending { append(pending.event, at: pending.at) }
            write(all: true)
        }
    }

    /// Off the main thread: a terminal's line mode is read.
    func isPasswordPrompt(host: pid_t?) -> Bool { host.map { $0 > 0 && passwordPrompt($0) } ?? false }

    /// Whether nothing asks for a password and the text is not typed into Hannyeong itself.
    func allowed(_ app: String?) -> Bool {
        lock.lock(); let sudo = sudoPrompt; lock.unlock()
        // Practice inside Hannyeong's own settings is not the user's typing.
        return !sudo && !isSecure() && (app == nil || app != Bundle.main.bundleIdentifier)
    }

    private func takeDeletes() -> (event: TrainingEvent, at: Date)? {
        lock.lock(); defer { lock.unlock() }
        defer { deletes = nil }
        return deletes
    }

    private static func focusedFieldIsText() -> Bool {
        (try? DirectFocus.probe())?.target != nil
    }

    private func append(_ event: TrainingEvent, at date: Date) {
        guard event.conversionID.map(excluded.contains) != true else { return }
        var event = event
        event.timestamp = Self.timestamp(date)
        switch event.kind {
        case .word:
            let automatic = event.source != "manual"
            if let lastWord, lastWord.app == event.appBundleID {
                event.previousMode = lastWord.mode
                event.autoSwitch = automatic && event.mode != nil && event.mode != lastWord.mode
            }
            if let mode = event.mode { lastWord = (event.appBundleID, mode) }
            if let id = event.conversionID {
                recentWords = recentWords.suffix(31) + [(id, event.autoSwitch == true)]
            }
        case .languageToggle, .forceOriginal, .correctionSelected:
            event.correctsAutomatic = !["manual", "language_shortcut", "correction"].contains(event.previousSource)
            if let known = recentWords.last(where: { $0.id == event.conversionID }) {
                event.correctsAutoSwitch = known.autoSwitch && event.correctsAutomatic == true
            } else if let lastWord, lastWord.app == event.appBundleID, let previous = event.previous, let raw = event.raw {
                // The word is still being typed: its shown reading had left the language of the word before.
                event.correctsAutoSwitch = event.correctsAutomatic == true && Self.mode(of: previous, raw: raw) != lastWord.mode
            }
        default: break
        }
        buffer.append((event, date))
        if buffer.count >= bufferLimit { write(all: false) } else { scheduleFlush() }
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + flushDelay) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            if let pending = self.takeDeletes() { self.append(pending.event, at: pending.at) }
            self.write(all: false)
        }
    }

    public static func mode(of text: String, raw: String) -> TrainingEvent.Mode {
        if text == raw { return .english }
        return text.contains { $0.isASCII && $0.isLetter } ? .mixed : .korean
    }

    // MARK: Files

    private static let clock: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    /// UTC, like the file name.
    private static func timestamp(_ date: Date) -> String { clock.string(from: date) }

    private func write(all: Bool) {
        let cutoff = Date().addingTimeInterval(-Self.holdBack)
        let ready = all ? buffer : Array(buffer.prefix { $0.at < cutoff })
        buffer.removeFirst(ready.count)
        if !buffer.isEmpty { scheduleFlush() }
        guard !ready.isEmpty else { return }
        lock.lock(); let build = appBuild, model = modelID; lock.unlock()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            var files: [String: Data] = [:]
            for item in ready {
                let day = String(item.event.timestamp.prefix(10))
                files[day, default: Data()] += try encoder.encode(Line(appBuild: build, modelID: model, event: item.event)) + Data([10])
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for (day, data) in files { try append(data, to: directory.appendingPathComponent("events-\(day).jsonl")) }
            let today = String(Self.timestamp(Date()).prefix(10))
            if maintainedDay != today {
                maintainedDay = today
                try compressFinishedDays(today: today)
                try removeOldest()
            }
        } catch {
            // Typing must go on; the lines of this batch are lost. Only the fault is logged.
            let failure = error as NSError
            logger.error("Training data was not saved; domain=\(failure.domain, privacy: .public) code=\(failure.code) events=\(ready.count)")
            DiagnosticLog.shared.record("training-data", ["state": "not-saved", "error": .error(error)])
        }
    }

    private func append(_ data: Data, to url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno)!) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    /// Files this version wrote. Version 1 files are never compressed or removed.
    private func ownFiles() throws -> [(url: URL, day: String, size: Int)] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]).compactMap { url in
            let name = url.lastPathComponent
            guard name.hasPrefix("events-"), name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.gz") else { return nil }
            if name.hasSuffix(".jsonl"), try !startsWithCurrentVersion(url) { return nil }
            return (url, String(name.dropFirst(7).prefix(10)), try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }.sorted { $0.day < $1.day }
    }

    private func startsWithCurrentVersion(_ url: URL) throws -> Bool {
        struct Version: Decodable { let schemaVersion: Int }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let head = try handle.read(upToCount: 65_536), let line = head.split(separator: 10).first else { return false }
        return (try? JSONDecoder().decode(Version.self, from: line))?.schemaVersion == Self.schemaVersion
    }

    private func compressFinishedDays(today: String) throws {
        for file in try ownFiles() where file.day < today && file.url.pathExtension == "jsonl" {
            let gzip = Process()
            gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
            // Keeps the owner-only permissions and removes the original only after the copy is complete.
            gzip.arguments = [file.url.path]
            gzip.standardInput = FileHandle.nullDevice
            gzip.standardError = FileHandle.nullDevice
            try gzip.run()
            gzip.waitUntilExit()
            guard gzip.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private func removeOldest() throws {
        var files = try ownFiles()
        var total = files.reduce(0) { $0 + $1.size }
        while total > totalLimit, files.count > 1 {
            let oldest = files.removeFirst()
            try FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }
}

/// Whether a terminal is waiting for a password: its line discipline hides what is typed but still
/// reads whole lines, as ssh, git and `read -s` do. Full-screen programs turn both off.
public final class TerminalPasswordPrompt: @unchecked Sendable {
    public static let shared = TerminalPasswordPrompt()
    /// Terminals whose shells belong to a background service, not to the app itself.
    private static let knownTerminals: Set<String> = ["com.stablyai.orca", "com.apple.Terminal", "com.googlecode.iterm2"]
    private var hosts: [pid_t: (isTerminal: Bool, checked: TimeInterval)] = [:]
    private let lock = NSLock()

    public func isWaiting(in host: pid_t) -> Bool {
        isTerminal(host) && Self.anyPrompt()
    }

    private func isTerminal(_ host: pid_t) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); let known = hosts[host]; lock.unlock()
        if let known, known.isTerminal || now - known.checked < 60 { return known.isTerminal }
        let bundle = NSRunningApplication(processIdentifier: host)?.bundleIdentifier ?? ""
        var result = Self.knownTerminals.contains(bundle)
        if !result, let entries = try? SudoPasswordProbe.snapshot() {
            let parents = Dictionary(entries.map { ($0.pid, $0.parent) }, uniquingKeysWith: { first, _ in first })
            result = entries.contains { entry in
                guard entry.tty != -1 else { return false }
                var parent = entry.parent
                while parent > 1, parent != host { parent = parents[parent] ?? 0 }
                return parent == host
            }
        }
        lock.lock(); hosts[host] = (result, now); lock.unlock()
        return result
    }

    static func anyPrompt() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return names.contains { $0.hasPrefix("ttys") && isPrompt("/dev/" + $0) }
    }

    static func isPrompt(_ path: String) -> Bool {
        let descriptor = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var info = stat(), attributes = termios()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), tcgetattr(descriptor, &attributes) == 0 else { return false }
        return attributes.c_lflag & tcflag_t(ECHO) == 0 && attributes.c_lflag & tcflag_t(ICANON) != 0
    }
}
