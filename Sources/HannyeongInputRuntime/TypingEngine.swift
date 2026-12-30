import AppKit
import ApplicationServices
import HannyeongCore

/// Shared word/model state with one physical-key owner per host.
@MainActor
public final class TypingEngine {
    public enum ClientOwner: String {
        case kakaoTalk = "com.kakao.KakaoTalkMac"
    }

    public nonisolated static let openAIKeyboardBundleID = "com.openai.codex"
    public static let directSourceID = "com.yeop.inputmethod.HannyeongDirectSource"
    public static var currentSourceID: String { DirectInputSource.current() }
    public nonisolated static var hasKeyboardAccess: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }

    public static func clientOwner(for bundleID: String?) -> ClientOwner? {
        bundleID.flatMap(ClientOwner.init(rawValue:))
    }

    private let runtime: DirectRuntime
    private var input: DirectInputTap!
    private var routeMonitor: InputRouteMonitor!
    private var panel: FeedbackPanel?
    private var previewGeneration = 0
    public var onPreview: ((String, String) -> Void)?
    public var enabled: Bool { input.enabled }
    public var passedKeyReason: StaticString { input.passedKeyReason }
    /// How the event tap routed the passed key, and what the focused element last was.
    public var passedKeyState: (keys: StaticString, route: StaticString) { (input.keyState, routeMonitor.routeCode) }

    public convenience init(resources: URL, changed: @escaping (Bool) -> Void, failure: @escaping (Error) -> Void) throws {
        try self.init(runtime: DirectRuntime.installed(resources: resources), sourceID: Self.directSourceID,
                      native: false, changed: changed, failure: failure)
    }

    public static func native(client: LocalDecisionClient, frequencies: WordFrequencies,
                              correctionsURL: URL, memory: CorrectionMemory, learnedWords: LearnedWordStore? = nil,
                              replaceNativeSheet: ((String, String) throws -> Void)? = nil,
                              replaceNativeText: ((Int, String) throws -> Void)? = nil,
                              resetNativeText: @escaping (NativeCaretReset) -> Void = { _ in },
                              advanceNativeText: @escaping (Int) -> Void = { _ in },
                              convertSelection: @escaping () -> Bool? = { nil },
                              commitForClick: @escaping (CGEvent) -> (() -> Void)? = { _ in nil },
                              failure: @escaping (Error) -> Void) throws -> TypingEngine {
        try TypingEngine(runtime: DirectRuntime(client: client, frequencies: frequencies, correctionsURL: correctionsURL, memory: memory,
                                                learned: learnedWords),
                         sourceID: "com.yeop.inputmethod.Hannyeong", native: true, changed: { _ in }, failure: failure,
                         replaceNativeSheet: replaceNativeSheet, replaceNativeText: replaceNativeText,
                         resetNativeText: resetNativeText, advanceNativeText: advanceNativeText,
                         convertSelection: convertSelection, commitForClick: commitForClick)
    }

    private init(runtime: DirectRuntime, sourceID: String, native: Bool,
                 changed: @escaping (Bool) -> Void, failure: @escaping (Error) -> Void,
                 replaceNativeSheet: ((String, String) throws -> Void)? = nil,
                 replaceNativeText: ((Int, String) throws -> Void)? = nil,
                 resetNativeText: @escaping (NativeCaretReset) -> Void = { _ in },
                 advanceNativeText: @escaping (Int) -> Void = { _ in },
                 convertSelection: @escaping () -> Bool? = { nil },
                 commitForClick: @escaping (CGEvent) -> (() -> Void)? = { _ in nil }) throws {
        self.runtime = runtime
        input = try DirectInputTap(decide: { try await runtime.decide($0) }, changed: changed, failure: failure,
            showFeedback: { [weak self] candidates, bounds in
                guard let self else { return }
                if self.panel == nil { self.panel = FeedbackPanel() }
                self.panel?.show(candidates: candidates, scope: DirectRuntime.feedbackScope,
                    at: NSRect(x: bounds.minX, y: NSScreen.screens.first!.frame.maxY - bounds.maxY,
                               width: bounds.width, height: bounds.height)) { [weak self] index in
                        self?.input.chooseFeedback(index)
                    }
            }, hideFeedback: { [weak self] in self?.panel?.hide() },
            feedbackCommand: { [weak self] code, text in self?.panel?.handle(code: code, text: text) == true },
            feedbackContains: { [weak self] in self?.panel?.contains($0) == true },
            correct: { try await runtime.correct($0, preferred: $1) },
            previewChanged: { [weak self] raw, displayed in
                guard let self, let preview = self.onPreview else { return }
                self.previewGeneration += 1
                let generation = self.previewGeneration
                DispatchQueue.main.async { [weak self] in
                    guard self?.previewGeneration == generation else { return }
                    preview(raw, displayed)
                }
            }, sourceID: sourceID, managesInputSource: !native, replaceNativeSheet: replaceNativeSheet,
            replaceNativeText: replaceNativeText, resetNativeText: resetNativeText, advanceNativeText: advanceNativeText,
            convertSelection: convertSelection, commitForClick: commitForClick,
            foreignOpenAIKeyboardTarget: { [weak self] pid in self?.routeMonitor?.setForeignKeyboardTarget(pid) },
            initialOpenAIRoute: { [weak self] pid in try self?.routeMonitor?.initialOpenAIRoute(for: pid) },
            invalidateRoute: { [weak self] in self?.routeMonitor?.invalidate() },
            refreshRoute: { [weak self] reason in self?.routeMonitor?.refresh(reason) })
        if runtime.learnsSwitches {
            input.learnSwitch = { word in Task { await runtime.learn(raw: word.raw, before: word.before, text: word.text) } }
        }
        routeMonitor = InputRouteMonitor(sourceID: sourceID, checking: { [weak self] in self?.input.beginRouteCheck() },
                                         foregroundChanged: { [weak self] app in
            guard native else { return }
            self?.input.openAIKeyboardPID = app?.bundleIdentifier == Self.openAIKeyboardBundleID ? app?.processIdentifier : nil
            self?.input.clientOwnedPID = Self.clientOwner(for: app?.bundleIdentifier) != nil ? app?.processIdentifier : nil
        }) { [weak self] target, known, keyboardPIDs in
            self?.input.systemKeyboardPIDs = keyboardPIDs
            self?.input.nonTextPID = self?.routeMonitor.nonTextPID
            self?.input.updateRoute(target, known: known)
        }
        routeMonitor.start()
    }

    public func prepare() async throws { _ = try await runtime.client.prepare() }
    public func start(restoring source: String? = nil) throws {
        try input.start(restoring: source)
        routeMonitor.resume()
    }
    public func pause() throws { try input.pause() }
    public func close() throws { routeMonitor.stop(); try input.close() }
    public func reset() { input.reset() }
    public func setNativeClientOwner(_ owner: ClientOwner?) { input.setNativeClientOwner(owner) }
    public func handleNative(_ event: CGEvent) -> Bool { input.receiveNative(event) }
    public func resumeAfterSecureInput() { routeMonitor.resume() }
    public func recheckInputTarget() { routeMonitor.refresh(.inputClientChanged) }
    public func dismissCandidates() { input.dismissCandidates() }
    public func configure(live: Bool, fixedEnglish: Bool?) {
        input.configure(live: live, fixedEnglish: fixedEnglish)
    }
}
