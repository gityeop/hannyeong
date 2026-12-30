import AppKit
import Carbon
import InputMethodKit
import HannyeongInputRuntime
import HannyeongCore
import os

/// Converts the selection in the active input client to the other layout.
/// Returns nil when nothing converted, otherwise whether the caret now follows Korean text.
@MainActor
protocol SelectionConverting: AnyObject {
    func convertSelection() -> Bool?
    /// How to commit the word being composed before a click or ⌘ shortcut reaches its app, or nil when
    /// it need not wait. The target process is looked up only while a word is composed there.
    func commitForClick(on process: () -> pid_t?) -> (() -> Void)?
}

@MainActor
final class NativeInputEngine: NSObject {
    static let shared = NativeInputEngine()
    private let sourceID = "com.yeop.inputmethod.Hannyeong"
    private let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "TypingEngine")
    private var engine: TypingEngine?
    private var failed = false
    private var waitingForKeyboardAccess = false
    private var prepared = false
    private var savePanel: NativeSheetReplacement?
    private weak var nativeOutput: NativeNotionOutput?
    /// The IMK controller whose client receives a right ⌘ selection conversion.
    weak var activeController: (any SelectionConverting)?
    var liveDetectionEnabled: Bool { CompositionPreviewSettings.liveEnabled(in: .standard) }

    func prepare() {
        guard !prepared else { return }
        prepared = true
        do {
            engine = try TypingEngine.native(client: LocalModelService.client(), frequencies: LocalModelService.wordFrequencies(),
                correctionsURL: CorrectionStore.shared.url, memory: CorrectionStore.shared.load(),
                learnedWords: LocalModelService.learnedWords,
                replaceNativeSheet: { [weak self] expected, replacement in
                    guard let self, let savePanel = self.savePanel else { throw NativeSheetReplacement.unavailable }
                    let began = DispatchTime.now().uptimeNanoseconds
                    try savePanel.replace(expected: expected, with: replacement)
                    let elapsed = (DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
                    self.logger.notice("Native sheet language reversal; removedUTF16=\(expected.utf16.count) insertedUTF16=\(replacement.utf16.count) ms=\(elapsed)")
                }, replaceNativeText: { [weak self] deletedUTF16, text in
                    guard let output = self?.nativeOutput else {
                        throw NativeNotionOutput.Failure(errorDescription: "The active native input controller is unavailable.")
                    }
                    try output.replace(deletingUTF16: deletedUTF16, with: text)
                }, resetNativeText: { [weak self] reason in
                    self?.nativeOutput?.reset(reason)
                },
                advanceNativeText: { [weak self] in self?.nativeOutput?.advance(utf16: $0) },
                convertSelection: { [weak self] in self?.convertSelection() },
                commitForClick: { [weak self] event in
                    self?.activeController?.commitForClick { Self.clickedProcess(event) }
                }) { [weak self] in self?.report($0) }
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(sourceChanged),
                name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged),
                name: UserDefaults.didChangeNotification, object: nil)
            engine?.configure(live: true, fixedEnglish: nil)
            synchronizeSource()
            DiagnosticLog.shared.record("engine", ["state": "prepared"])
            logger.notice("Shared nonblocking typing engine prepared; no IMK key queue or committed-text confirmation")
        } catch { report(error) }
    }

    func refreshConfiguration(savePanel: NativeSheetReplacement?) {
        self.savePanel = savePanel
        synchronizeSource()
    }

    func handleNative(_ event: NSEvent, output: NativeNotionOutput) -> Bool {
        if IsSecureEventInputEnabled() {
            recordPassedKey(event)
            deactivateNativeOutput(output)
            return false
        }
        guard let engine, engine.enabled, let keyboardEvent = event.cgEvent else {
            recordPassedKey(event)
            return false
        }
        if nativeOutput !== output {
            if let current = nativeOutput { deactivateNativeOutput(current) }
            nativeOutput = output
            if !output.usesClientRoute { engine.reset() }
            logger.notice("Native controller bound for IMK keys; clientOwned=\(output.usesClientRoute) sourcePID=\(keyboardEvent.getIntegerValueField(.eventSourceUnixProcessID)) targetPID=\(keyboardEvent.getIntegerValueField(.eventTargetUnixProcessID))")
        }
        if let owner = output.clientOwner { engine.setNativeClientOwner(owner) }
        let handled = engine.handleNative(keyboardEvent)
        if !handled { recordPassedKey(event) }
        return handled
    }

    /// A letter key that nothing composed: the host types it in English. Which letter is not recorded.
    func recordPassedKey(_ event: NSEvent, reason known: StaticString? = nil) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              event.characters?.unicodeScalars.first.map({ $0.isASCII && $0.properties.isAlphabetic }) == true else { return }
        let reason: StaticString
        if let known { reason = known }
        else if engine == nil { reason = "engine-not-prepared" }
        else if failed { reason = "typing-stopped-after-error" }
        else if waitingForKeyboardAccess { reason = "no-accessibility-permission" }
        else { reason = engine!.passedKeyReason }
        guard known == nil, let engine, engine.enabled else {
            DiagnosticLog.shared.record("passed-key", ["reason": .code(reason)])
            return
        }
        // Typing is on, so the tap saw this key: how it routed the key and what was focused say why.
        let state = engine.passedKeyState
        DiagnosticLog.shared.record("passed-key", ["reason": .code(reason), "keys": .code(state.keys), "route": .code(state.route)])
    }

    func commitNativeComposition(_ output: NativeNotionOutput) {
        guard nativeOutput === output else { return }
        engine?.reset()
    }

    func deactivateNativeOutput(_ output: NativeNotionOutput) {
        guard nativeOutput === output else { return }
        if output.usesClientRoute { engine?.setNativeClientOwner(nil) }
        else { engine?.reset() }
        nativeOutput = nil
    }

    func reset() { engine?.reset() }

    private static func clickedProcess(_ event: CGEvent) -> pid_t? {
        if event.type == .keyDown { return pid_t(exactly: event.getIntegerValueField(.eventTargetUnixProcessID)) }
        let window = CGWindowID(truncatingIfNeeded: event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
        guard window != 0, let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]] else { return nil }
        return list.first?[kCGWindowOwnerPID] as? pid_t
    }

    private func convertSelection() -> Bool? { activeController?.convertSelection() }
    func recheckInputTarget() { engine?.recheckInputTarget() }
    func resumeAfterSecureInput() {
        synchronizeSource()
        engine?.resumeAfterSecureInput()
    }
    func hidePalettes() { engine?.dismissCandidates() }
    func refreshPermissions() {
        if waitingForKeyboardAccess { synchronizeSource() }
    }
    func close() {
        do { try engine?.close() } catch { report(error) }
    }

    @objc private func sourceChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.failed = false
            DiagnosticLog.shared.record("input-source", ["selected": .system(TypingEngine.currentSourceID)])
            self.synchronizeSource()
        }
    }
    @objc private func preferencesChanged() {
        if !liveDetectionEnabled { synchronizeSource() }
    }

    private func synchronizeSource() {
        guard let engine else { return }
        do {
            let selected = TypingEngine.currentSourceID
            if selected == sourceID && liveDetectionEnabled {
                guard !failed else { return }
                if !engine.enabled {
                    guard TypingEngine.hasKeyboardAccess else {
                        if !waitingForKeyboardAccess {
                            logger.error("Accessibility permission is required for native typing")
                            DiagnosticLog.shared.record("engine", ["state": "no-accessibility-permission"])
                        }
                        waitingForKeyboardAccess = true
                        return
                    }
                    waitingForKeyboardAccess = false
                    try engine.start()
                    logger.notice("Native nonblocking typing enabled")
                }
            } else {
                if engine.enabled {
                    try engine.pause()
                    logger.notice("Native nonblocking typing paused; selectedSource=\(selected, privacy: .public) liveDetection=\(self.liveDetectionEnabled)")
                }
                failed = false
            }
        } catch { report(error) }
    }

    private func report(_ error: Error) {
        failed = true
        // Typing stays off, and so in English, until the input source changes.
        DiagnosticLog.shared.record("engine", ["state": "stopped-after-error", "error": .error(error)])
        if let failure = error as? DirectFailure { logger.error("Native typing error: \(failure.detail, privacy: .public)") }
        else if let failure = error as? NativeSheetReplacement.Failure {
            logger.error("Native save-field replacement failed: \(failure.localizedDescription, privacy: .public)")
        }
        else if let failure = error as? NativeNotionOutput.Failure {
            logger.error("Native text replacement failed: \(failure.localizedDescription, privacy: .public)")
        }
        else { logger.error("Native typing error: \(String(describing: error), privacy: .private)") }
    }
}
