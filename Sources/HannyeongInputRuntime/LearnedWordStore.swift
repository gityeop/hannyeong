import Foundation
import HannyeongCore

/// The file of words switched by hand: keys, direction and count, score and model ID, never the text around them.
/// Only a diagnostic build has a store. Without one nothing is learned, saved, applied or shown.
public final class LearnedWordStore: @unchecked Sendable {
    public static let enabledKey = "learnedWords.enabled"

    public let modelID: String
    private let url: URL
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var words: LearnedWords

    /// Nil in a release, even where a diagnostic build left its file behind.
    public static func installed(modelID: String, info: [String: Any]? = Bundle.main.infoDictionary,
                                 directory: URL = FileManager.default.homeDirectoryForCurrentUser
                                     .appendingPathComponent("Library/Application Support/Hannyeong"),
                                 defaults: UserDefaults = .standard) throws -> LearnedWordStore? {
        guard TrainingDataRecorder.showsSetting(in: info) else { return nil }
        return try LearnedWordStore(url: directory.appendingPathComponent("learned-words.json"), modelID: modelID, defaults: defaults)
    }

    init(url: URL, modelID: String, defaults: UserDefaults) throws {
        self.url = url
        self.modelID = modelID
        self.defaults = defaults
        words = FileManager.default.fileExists(atPath: url.path)
            ? try JSONDecoder().decode(LearnedWords.self, from: Data(contentsOf: url)) : LearnedWords()
    }

    public var isEnabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Newest first.
    public var entries: [LearnedWord] { lock.lock(); defer { lock.unlock() }; return words.entries.reversed() }

    func word(_ raw: String) -> LearnedWord? {
        guard isEnabled else { return nil }
        lock.lock(); defer { lock.unlock() }
        return words[raw]
    }

    @discardableResult
    func record(raw: String, towardEnglish: Bool, gap: Double) throws -> LearnedWord? {
        try update { $0.record(raw: raw, towardEnglish: towardEnglish, gap: gap, modelID: modelID) }
    }

    func remeasure(raw: String, gap: Double) throws -> LearnedWord? {
        try update { $0.remeasure(raw: raw, gap: gap, modelID: modelID) }
    }

    public func remove(_ removed: [LearnedWord]) throws {
        try update { $0.remove(Set(removed.map(\.raw))) }
    }

    private func update<T>(_ change: (inout LearnedWords) -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        var updated = words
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
