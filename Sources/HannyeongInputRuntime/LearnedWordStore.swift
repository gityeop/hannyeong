import Foundation
import HannyeongCore

/// The file of words switched by hand: keys, direction and count, score, model ID and the day of last use,
/// never the text around them. It is owner-only and nothing sends it anywhere.
public final class LearnedWordStore: @unchecked Sendable {
    public static let enabledKey = "learnedWords.enabled"
    enum Failure: Error { case unreadable }

    public let modelID: String
    private let url: URL
    private let defaults: UserDefaults
    private let today: () -> Int
    private let lock = NSLock()
    /// Nil while the file cannot be read. It is left as it is, and nothing is learned or applied until `removeAll`.
    private var words: LearnedWords?

    public static func installed(modelID: String, directory: URL = FileManager.default.homeDirectoryForCurrentUser
                                     .appendingPathComponent("Library/Application Support/Hannyeong"),
                                 defaults: UserDefaults = .standard, today: @escaping () -> Int = LearnedWords.today) -> LearnedWordStore {
        LearnedWordStore(url: directory.appendingPathComponent("learned-words.json"), modelID: modelID, defaults: defaults, today: today)
    }

    init(url: URL, modelID: String, defaults: UserDefaults, today: @escaping () -> Int = LearnedWords.today) {
        self.url = url
        self.modelID = modelID
        self.defaults = defaults
        self.today = today
        guard FileManager.default.fileExists(atPath: url.path) else { words = LearnedWords(); return }
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let saved = try JSONDecoder().decode(LearnedWords.self, from: Data(contentsOf: url))
            var kept = saved
            kept.tidy(today: today())
            if kept.entries.count != saved.entries.count { try save(kept) }
            words = kept
        } catch { DiagnosticLog.shared.record("learned-words", ["state": "unreadable", "error": .error(error)]) }
    }

    public var isReadable: Bool { lock.lock(); defer { lock.unlock() }; return words != nil }
    public var isEnabled: Bool { isReadable && defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Newest first.
    public var entries: [LearnedWord] { lock.lock(); defer { lock.unlock() }; return words?.entries.reversed() ?? [] }

    func word(_ raw: String) -> LearnedWord? {
        guard isEnabled else { return nil }
        lock.lock(); defer { lock.unlock() }
        return words?[raw]
    }

    @discardableResult
    func record(raw: String, towardEnglish: Bool, gap: Double) throws -> LearnedWord? {
        try update { $0.record(raw: raw, towardEnglish: towardEnglish, gap: gap, modelID: modelID, today: today()) }
    }

    func remeasure(raw: String, gap: Double) throws -> LearnedWord? {
        try update { $0.remeasure(raw: raw, gap: gap, modelID: modelID) }
    }

    /// Keeps the word for another `LearnedWords.keepDays`. Writes at most once a day for each word.
    func use(_ raw: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard var updated = words, updated.use(raw, today: today()) else { return }
        try save(updated)
        words = updated
    }

    public func remove(_ removed: [LearnedWord]) throws {
        try update { $0.remove(Set(removed.map(\.raw))) }
    }

    /// Deletes the file, readable or not, and starts again.
    public func removeAll() throws {
        lock.lock(); defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        words = LearnedWords()
    }

    private func update<T>(_ change: (inout LearnedWords) -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        guard var updated = words else { throw Failure.unreadable }
        let result = change(&updated)
        try save(updated)
        words = updated
        return result
    }

    /// The new file is owner-only before it replaces the old one.
    private func save(_ words: LearnedWords) throws {
        let manager = FileManager.default, folder = url.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let replacement = folder.appendingPathComponent(url.lastPathComponent + ".new")
        try? manager.removeItem(at: replacement)
        guard manager.createFile(atPath: replacement.path, contents: try JSONEncoder().encode(words), attributes: [.posixPermissions: 0o600]),
              rename(replacement.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
