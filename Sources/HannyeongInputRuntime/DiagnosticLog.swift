import AppKit
import os

/// An error that names its own fault without quoting anything the user typed.
public protocol DiagnosticError: Error {
    var diagnosticCode: String { get }
}

/// What a log line may hold. There is no case for free text: typed keys, words and context
/// have no way in, and a new case must not add one.
public enum DiagnosticValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral {
    case code(StaticString)
    case flag(Bool)
    case number(Int)
    case bundle(String?)
    case app(pid_t?)
    /// Names the system assigns: input source IDs, accessibility roles, the app version.
    case system(String?)
    case error(Error)

    public init(stringLiteral value: StaticString) { self = .code(value) }
    public init(booleanLiteral value: Bool) { self = .flag(value) }
    public init(integerLiteral value: Int) { self = .number(value) }

    fileprivate var text: String {
        switch self {
        case .code(let value): return "\(value)"
        case .flag(let value): return String(value)
        case .number(let value): return String(value)
        case .bundle(let value), .system(let value): return Self.name(value)
        case .app(let pid): return Self.process(pid)
        case .error(let error):
            if let known = error as? DiagnosticError { return "\"\(known.diagnosticCode)\"" }
            // Descriptions of other errors can quote the request that failed.
            let failure = error as NSError
            return "\(Self.name(failure.domain))#\(failure.code)"
        }
    }

    private static func name(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "none" }
        return String(value.unicodeScalars.prefix(100).map { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-:".unicodeScalars.contains(scalar))
                ? Character(scalar) : "?"
        })
    }

    private static func process(_ pid: pid_t?) -> String {
        guard let pid, pid > 0 else { return "none" }
        if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier { return "\(name(bundle))(\(pid))" }
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return "\(length > 0 ? name(String(cString: buffer)) : "unknown")(\(pid))"
    }
}

/// The record of why typing came out in English: `~/Library/Logs/Hannyeong/diagnostic.log`.
/// Only the input server opens it, so tests and tools write nothing.
public final class DiagnosticLog: @unchecked Sendable {
    public static let shared = DiagnosticLog()

    /// One kind of event. A line equal to the last one is counted instead of written again.
    private struct Channel {
        var body = ""
        var suppressed = 0
        var windowStart: TimeInterval = 0
        var written = 0
        var flushing = false
    }

    private let queue = DispatchQueue(label: "com.yeop.Hannyeong.DiagnosticLog", qos: .utility)
    private let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "Diagnostic")
    private let state = NSLock()
    private var opened = false
    private let sizeLimit: Int
    private let fileCount: Int
    private let window: TimeInterval
    private let linesPerWindow: Int
    private var file: URL?
    private var handle: FileHandle?
    private var channels: [String: Channel] = [:]
    private var run: (korean: Bool, words: Int)?
    private let clock: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        return formatter
    }()

    public init(sizeLimit: Int = 5_000_000, fileCount: Int = 3, window: TimeInterval = 60, linesPerWindow: Int = 60) {
        self.sizeLimit = sizeLimit
        self.fileCount = fileCount
        self.window = window
        self.linesPerWindow = linesPerWindow
    }

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Hannyeong")
    }

    public func open(directory: URL = DiagnosticLog.defaultDirectory) {
        state.lock(); opened = true; state.unlock()
        queue.async { [self] in
            file = directory.appendingPathComponent("diagnostic.log")
        }
    }

    /// Safe in a key callback: names are looked up and the file is written on the log's own queue.
    public func record(_ event: StaticString, _ fields: KeyValuePairs<StaticString, DiagnosticValue>) {
        guard isOpen else { return }
        let now = Date()
        queue.async { [self] in submit("\(event)", body(fields), at: now) }
    }

    /// The language of each finished word, written when it changes and every 20 words it does not.
    public func recordWord(korean: Bool, source: StaticString) {
        guard isOpen else { return }
        let now = Date()
        queue.async { [self] in
            let previous = run
            let same = previous?.korean == korean
            let words = same ? previous!.words + 1 : 1
            run = (korean, words)
            guard !same || words % 20 == 0 else { return }
            submit("word", body(["language": korean ? "korean" : "english", "source": .code(source), "inARow": .number(words),
                                 "previousRun": .number(same ? 0 : previous?.words ?? 0)]), at: now)
        }
    }

    /// Writes everything recorded so far, including the counts of repeated lines.
    public func flush() {
        queue.sync {
            for event in channels.keys.sorted() { writeSuppressed(event, at: Date()) }
        }
    }

    private var isOpen: Bool { state.lock(); defer { state.unlock() }; return opened }

    private func body(_ fields: KeyValuePairs<StaticString, DiagnosticValue>) -> String {
        fields.map { "\($0.key)=\($0.value.text)" }.joined(separator: " ")
    }

    private func submit(_ event: String, _ body: String, at date: Date) {
        var channel = channels[event] ?? Channel()
        let now = date.timeIntervalSinceReferenceDate
        let expired = now - channel.windowStart >= window || now < channel.windowStart
        if !expired, body == channel.body || channel.written >= linesPerWindow {
            channel.body = body
            channel.suppressed += 1
            let schedule = !channel.flushing
            channel.flushing = true
            channels[event] = channel
            if schedule {
                queue.asyncAfter(deadline: .now() + window) { [weak self] in
                    guard let self else { return }
                    self.channels[event]?.flushing = false
                    self.writeSuppressed(event, at: Date())
                }
            }
            return
        }
        channels[event] = channel
        writeSuppressed(event, at: date)
        channel.suppressed = 0
        channel.body = body
        if expired { channel.windowStart = now; channel.written = 0 }
        channel.written += 1
        channels[event] = channel
        write("\(event) \(body)", at: date)
    }

    private func writeSuppressed(_ event: String, at date: Date) {
        guard let channel = channels[event], channel.suppressed > 0 else { return }
        channels[event]!.suppressed = 0
        write("\(event) \(channel.body) omittedLines=\(channel.suppressed)", at: date)
    }

    private func write(_ text: String, at date: Date) {
        logger.notice("\(text, privacy: .public)")
        guard let file else { return }
        do {
            let handle = try writableHandle(file)
            try handle.write(contentsOf: Data("\(clock.string(from: date)) [\(getpid())] \(text)\n".utf8))
        } catch {
            // Typing goes on without the file; the system log above still has every line.
            let failure = error as NSError
            logger.error("Diagnostic file stopped; domain=\(failure.domain, privacy: .public) code=\(failure.code)")
            self.file = nil
            handle = nil
        }
    }

    private func writableHandle(_ file: URL) throws -> FileHandle {
        let manager = FileManager.default
        if let handle, manager.fileExists(atPath: file.path) {
            guard try handle.offset() >= UInt64(sizeLimit) else { return handle }
            try handle.close()
            self.handle = nil
            try rotate(file)
        }
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        if !manager.fileExists(atPath: file.path),
           !manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) {
            throw CocoaError(.fileWriteUnknown)
        }
        let opened = try FileHandle(forWritingTo: file)
        try opened.seekToEnd()
        handle = opened
        return opened
    }

    /// diagnostic.log → diagnostic.1.log → diagnostic.2.log; the oldest is dropped.
    private func rotate(_ file: URL) throws {
        let manager = FileManager.default
        func older(_ index: Int) -> URL {
            index == 0 ? file : file.deletingLastPathComponent().appendingPathComponent("diagnostic.\(index).log")
        }
        for index in stride(from: fileCount - 1, through: 1, by: -1) where manager.fileExists(atPath: older(index - 1).path) {
            if manager.fileExists(atPath: older(index).path) { try manager.removeItem(at: older(index)) }
            try manager.moveItem(at: older(index - 1), to: older(index))
        }
    }
}
