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
    private let learned: LearnedWordStore?
    nonisolated var learnsSwitches: Bool { learned != nil }

    init(resources: URL, personalDirectory: URL, memory: CorrectionMemory,
         entities: RegisteredEntitySettings = .init(), learned: LearnedWordStore? = nil) throws {
        self.entities = entities
        self.learned = learned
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
         entities: RegisteredEntitySettings = .init(), learned: LearnedWordStore? = nil) {
        self.entities = entities
        self.learned = learned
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
        guard let separator = request.separator else {
            var projection = try DirectSession.Projection(text: current.reading.text, raw: request.raw)
            projection.learned = current.learned?.changed
            return .live(projection)
        }
        DiagnosticLog.shared.recordWord(korean: UsageStats.isKorean(current.reading.text), source: current.source)
        if current.learned != nil {
            do { try learned?.use(request.raw) }
            catch { DiagnosticLog.shared.record("learned-words", ["state": "not-saved", "error": .error(error)]) }
        }
        if current.learned?.changed == true { DiagnosticLog.shared.record("learned-words", ["state": "changed-reading"]) }
        let scores = current.learned?.scores ?? current.reading.probabilities
        // One certain reading from the model's path is the lexicon's, not the model's.
        let basis = DirectBackfill.Basis(source: "\(current.source)" == "model" && scores.count == 1 ? "lexicon" : "\(current.source)",
            score: scores[current.reading.text], englishScore: scores[request.raw],
            koreanScore: scores[candidates.first { $0.splitIndex == nil && $0.text != request.raw }?.text ?? ""],
            learned: current.learned?.changed)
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
                                     separator: request.separator, allowsEntity: false, appliesLearned: false).reading.text
        return try projection(text == rest ? nil : part.count + (candidates.first { $0.text == text }?.splitIndex ?? 0))
    }

    private func reading(raw: String, before: String, candidates: [Candidate], separator: String?,
                         allowsEntity: Bool, appliesLearned: Bool = true) async throws -> (reading: DirectBackfill.Reading, locksSpelling: Bool, source: StaticString, learned: LearnedEffect?) {
        if let preferred = memory.preferred(raw: raw, before: before) {
            guard candidates.contains(where: { $0.text == preferred }) else {
                throw DirectFailure(detail: "The saved correction is not a valid direct-input candidate.")
            }
            return (.init(text: preferred, probabilities: [preferred: 1]), false, "saved-correction", nil)
        }
        if allowsEntity, let entity = try RegisteredEntityReading.match(raw: raw, before: before, separator: separator,
                                                                        candidates: candidates, userNames: entities.names,
                                                                        frequencies: frequencies) {
            return (.init(text: entity.text, probabilities: [entity.text: 1]), true, "name", nil)
        }
        let decision = try await client.reading(raw: raw, before: before, candidates: candidates, frequencies: frequencies,
                                                isComplete: separator != nil)
        // Letters after a switched part are a piece of a word, not the word that was learned.
        if appliesLearned, let result = try await learnedReading(raw: raw, before: before, candidates: candidates, decision: decision) {
            return (result.reading, false, "model", result.effect)
        }
        return (.init(text: decision.text, probabilities: decision.probabilities), false, "model", nil)
    }

    // MARK: Words switched by hand

    private struct LearnedEffect {
        let changed: Bool
        /// The model's own probabilities, for the typing record.
        let scores: [String: Double]
    }

    private func learnedReading(raw: String, before: String, candidates: [Candidate],
                                decision: (text: String, probabilities: [String: Double]))
        async throws -> (reading: DirectBackfill.Reading, effect: LearnedEffect)? {
        guard let learned, var word = learned.word(raw), let korean = Self.koreanReading(raw, candidates) else { return nil }
        if word.modelID != learned.modelID {
            guard let gap = try await gapWithoutContext(raw: raw, candidates: candidates),
                  let measured = try learned.remeasure(raw: raw, gap: gap) else { return nil }
            word = measured
        }
        guard let text = word.reading(korean: korean, before: before, predicted: decision.text,
                                      probabilities: decision.probabilities) else { return nil }
        let effect = LearnedEffect(changed: text != decision.text, scores: decision.probabilities)
        let leansHere = (text == raw) == (word.count > 0)
        guard effect.changed || (leansHere && decision.probabilities[text]! < DirectBackfill.hold) else {
            return (.init(text: text, probabilities: decision.probabilities), effect)
        }
        // A word the user already corrected is not reopened by the next word, and says nothing about its neighbours.
        return (.init(text: text, probabilities: [text: DirectBackfill.hold]), effect)
    }

    private func gapWithoutContext(raw: String, candidates: [Candidate]) async throws -> Double? {
        guard let korean = Self.koreanReading(raw, candidates) else { return nil }
        let reading = try await client.reading(raw: raw, before: "", candidates: candidates, frequencies: frequencies, isComplete: true)
        return LearnedWord.gap(raw: raw, korean: korean, probabilities: reading.probabilities)
    }

    private static func koreanReading(_ raw: String, _ candidates: [Candidate]) -> String? {
        candidates.first { $0.splitIndex == nil && $0.text != raw }?.text
    }

    /// The word stayed as the user switched it. It counts only when Hannyeong would still read it the other
    /// way here, so pressing right Command twice, or switching a half-typed word it gets right, counts nothing.
    func learn(raw: String, before: String, text: String) async {
        guard let learned, learned.isEnabled else { return }
        do {
            if reloadCorrections { try reloadMemory() }
            let candidates = try CandidateBuilder.candidates(for: raw, includeSplits: true)
            guard text == raw || text == Self.koreanReading(raw, candidates) else { return }
            let current = try await reading(raw: raw, before: before, candidates: candidates, separator: " ", allowsEntity: true)
            guard "\(current.source)" == "model", current.reading.text != text,
                  let gap = try await gapWithoutContext(raw: raw, candidates: candidates) else { return }
            let word = try learned.record(raw: raw, towardEnglish: text == raw, gap: gap)
            DiagnosticLog.shared.record("learned-words", ["state": word == nil ? "forgotten" : "saved",
                                                          "count": .number(abs(word?.count ?? 0)), "words": .number(learned.entries.count)])
        } catch { DiagnosticLog.shared.record("learned-words", ["state": "not-saved", "error": .error(error)]) }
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
