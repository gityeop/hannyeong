import Foundation
import HannyeongCore

/// `detail` can quote the keys or the worker's reply, so only the code is logged.
extension LocalDecisionError: DiagnosticError { public var diagnosticCode: String { code } }

/// Uses Hannyeong's existing candidate builder, correction memory and local worker unchanged.
actor DirectRuntime {
    static let feedbackScope: CorrectionScope = .always
    nonisolated let client: LocalDecisionClient
    private var memory: CorrectionMemory
    private let correctionsURL: URL
    private let frequencies: WordFrequencies
    private let reloadCorrections: Bool
    private let entities: RegisteredEntitySettings

    init(resources: URL, personalDirectory: URL, memory: CorrectionMemory,
         entities: RegisteredEntitySettings = .init()) throws {
        self.entities = entities
        let saved = try JSONDecoder().decode(LocalRuntimeConfiguration.self,
            from: Data(contentsOf: resources.appendingPathComponent("local-runtime.json")))
        let runtime = LocalRuntimeConfiguration(
            python: saved.python.hasPrefix("/") ? saved.python : resources.appendingPathComponent(saved.python).path,
            worker: resources.appendingPathComponent(saved.worker).path,
            model: resources.appendingPathComponent(saved.model).path)
        let modelID = try PersonalState.modelID(ofModel: URL(fileURLWithPath: runtime.model))
        self.client = LocalDecisionClient(runtime: runtime,
            personalURL: personalDirectory.appendingPathComponent(PersonalState.fileName(for: modelID)))
        self.memory = memory
        self.correctionsURL = personalDirectory.appendingPathComponent("corrections.json")
        self.reloadCorrections = false
        self.frequencies = try WordFrequencies.load(resources.appendingPathComponent("rule-lexicon.json"))
    }

    init(client: LocalDecisionClient, frequencies: WordFrequencies, correctionsURL: URL, memory: CorrectionMemory,
         entities: RegisteredEntitySettings = .init()) {
        self.entities = entities
        self.client = client
        self.frequencies = frequencies
        self.correctionsURL = correctionsURL
        self.memory = memory
        self.reloadCorrections = true
    }

    func decide(_ request: DirectSession.Snapshot) async throws -> DirectSession.Decision {
        if let text = request.manualText {
            DiagnosticLog.shared.recordWord(korean: UsageStats.isKorean(text), source: "manual")
            return .boundary(.init(text: text, replacement: nil, next: nil, basis: .init(source: "manual")))
        }
        if reloadCorrections { try reloadMemory() }
        if let part = request.fixed.last {
            let reading = try await readingAfter(part, of: request)
            guard request.separator != nil else { return .live(reading) }
            DiagnosticLog.shared.recordWord(korean: UsageStats.isKorean(reading.text), source: "manual")
            return .boundary(.init(text: reading.text, replacement: nil, next: nil, basis: .init(source: "manual")))
        }
        let candidates = try CandidateBuilder.candidates(for: request.raw, includeSplits: true)
        let current = try await reading(raw: request.raw, before: request.before, candidates: candidates,
                                        separator: request.separator, allowsEntity: true)
        guard let separator = request.separator else { return .live(try .init(text: current.reading.text, raw: request.raw)) }
        DiagnosticLog.shared.recordWord(korean: UsageStats.isKorean(current.reading.text), source: current.source)
        let scores = current.reading.probabilities
        // One certain reading from the model's path is the lexicon's, not the model's.
        let basis = DirectBackfill.Basis(source: "\(current.source)" == "model" && scores.count == 1 ? "lexicon" : "\(current.source)",
            score: scores[current.reading.text], englishScore: scores[request.raw],
            koreanScore: scores[candidates.first { $0.splitIndex == nil && $0.text != request.raw }?.text ?? ""])
        guard request.backfillEnabled, !current.locksSpelling else {
            return .boundary(.init(text: current.reading.text, replacement: nil, next: nil, basis: basis))
        }
        let alternate: DirectBackfill.Reading?
        if let recent = request.recent {
            alternate = try await reading(raw: request.raw, before: recent.alternateContext, candidates: candidates,
                                          separator: separator, allowsEntity: false).reading
        } else { alternate = nil }
        var resolution = try DirectBackfill.resolve(word: .init(raw: request.raw, separator: separator),
            before: request.before, previous: request.recent, decided: current.reading, alternate: alternate, frequencies: frequencies)
        resolution.basis = basis
        return .boundary(resolution)
    }

    /// Reads the letters typed after the part of a word that right Command switched, with that part as context.
    private func readingAfter(_ part: DirectSession.FixedPart, of request: DirectSession.Snapshot) async throws -> DirectSession.Projection {
        let raw = request.raw, rest = String(raw.dropFirst(part.count))
        func projection(_ start: Int?) throws -> DirectSession.Projection {
            try .init(raw: raw, fixed: request.fixed, koreanStart: start)
        }
        let korean = try DirectSession.koreanStart(raw, fixed: request.fixed)
        if korean < part.count { return try projection(korean) }
        let whole = try CandidateBuilder.candidates(for: raw, includeSplits: true)
        if part.text == raw.prefix(part.count),
           frequencies.english[raw.lowercased()] != nil || AcronymReading.length(in: raw, candidates: whole) > part.count {
            // `what` after `wha`, `ssh로` after `ss`: the whole word says more than its last letters.
            let scores = try await client.reading(raw: raw, before: request.before, candidates: whole, frequencies: frequencies,
                                                  isComplete: request.separator != nil).probabilities
            let best = whole.filter { ($0.splitIndex ?? 0) >= part.count }
                .max { scores[$0.text, default: 0] < scores[$1.text, default: 0] }
            guard let best, scores[best.text, default: 0] > scores[raw, default: 0] else { return try projection(nil) }
            return try projection(best.splitIndex)
        }
        let candidates = try CandidateBuilder.candidates(for: rest, includeSplits: true)
        let text = try await reading(raw: rest, before: String((request.before + part.text).suffix(120)), candidates: candidates,
                                     separator: request.separator, allowsEntity: false).reading.text
        return try projection(text == rest ? nil : part.count + (candidates.first { $0.text == text }?.splitIndex ?? 0))
    }

    private func reading(raw: String, before: String, candidates: [Candidate], separator: String?,
                         allowsEntity: Bool) async throws -> (reading: DirectBackfill.Reading, locksSpelling: Bool, source: StaticString) {
        if let preferred = memory.preferred(raw: raw, before: before) {
            guard candidates.contains(where: { $0.text == preferred }) else {
                throw DirectFailure(detail: "The saved correction is not a valid direct-input candidate.")
            }
            return (.init(text: preferred, probabilities: [preferred: 1]), false, "saved-correction")
        }
        if allowsEntity, let entity = try RegisteredEntityReading.match(raw: raw, before: before, separator: separator,
                                                                        candidates: candidates, userNames: entities.names,
                                                                        frequencies: frequencies) {
            return (.init(text: entity.text, probabilities: [entity.text: 1]), true, "name")
        }
        let decision = try await client.reading(raw: raw, before: before, candidates: candidates, frequencies: frequencies,
                                                isComplete: separator != nil)
        return (.init(text: decision.text, probabilities: decision.probabilities), false, "model")
    }

    func correct(_ target: DirectSession.FeedbackTarget, preferred: String) async throws {
        if reloadCorrections { try reloadMemory() }
        var updated = memory
        try updated.record(raw: target.raw, before: target.before, rejected: target.text, preferred: preferred, scope: Self.feedbackScope)
        try JSONEncoder().encode(updated).write(to: correctionsURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: correctionsURL.path)
        memory = updated
        let candidates = try CandidateBuilder.candidates(for: target.raw, includeSplits: true)
        _ = try await client.correct(raw: target.raw, before: target.before, candidates: candidates, preferred: preferred, scope: Self.feedbackScope)
    }

    private func reloadMemory() throws {
        if FileManager.default.fileExists(atPath: correctionsURL.path) {
            memory = try JSONDecoder().decode(CorrectionMemory.self, from: Data(contentsOf: correctionsURL))
        }
    }

    static func installed(resources: URL) throws -> DirectRuntime {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let original = support.appendingPathComponent("Hannyeong")
        let directory = support.appendingPathComponent("HannyeongDirectPrototype")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let saved = try JSONDecoder().decode(LocalRuntimeConfiguration.self,
            from: Data(contentsOf: resources.appendingPathComponent("local-runtime.json")))
        let modelID = try PersonalState.modelID(ofModel: resources.appendingPathComponent(saved.model))
        // Snapshot existing personal data once; the prototype never writes to the original files.
        for name in [PersonalState.fileName(for: modelID), "corrections.json"] {
            let source = original.appendingPathComponent(name), destination = directory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: destination.path), FileManager.default.fileExists(atPath: source.path) {
                try FileManager.default.copyItem(at: source, to: destination)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            }
        }
        let corrections = directory.appendingPathComponent("corrections.json")
        let memory = FileManager.default.fileExists(atPath: corrections.path)
            ? try JSONDecoder().decode(CorrectionMemory.self, from: Data(contentsOf: corrections)) : CorrectionMemory()
        return try DirectRuntime(resources: resources, personalDirectory: directory, memory: memory)
    }
}
