import AppKit
import Carbon

/// Shared by the integrated input method and the standalone Direct prototype.
@MainActor
public final class SecureInputMonitor: NSObject {
    private let sourceID: String
    private let entering: @MainActor () -> Void
    private let restored: @MainActor () -> Void
    private var activePID: pid_t?
    /// The secure input last written to the diagnostic log, and when its holder is looked up again.
    private var noted: (secure: Bool, holder: pid_t?, since: TimeInterval) = (false, nil, 0)
    private var nextHolderCheck: TimeInterval = 0
    private var nextReminder: TimeInterval = 0
    private lazy var sudoPassword: SudoPasswordMonitor = SudoPasswordMonitor { [weak self] in
        guard let self else { return }
        TrainingDataRecorder.shared.setSudoPrompt(self.sudoPassword.active)
        self.state.check()
    }
    private lazy var state: DirectSecureInputSource = DirectSecureInputSource(sourceID: sourceID, entering: entering, restored: restored,
        isSecure: { [weak self] in
            let secure = IsSecureEventInputEnabled()
            self?.note(secure)
            return secure || self?.sudoPassword.active == true
        },
        poll: { [weak self] in
            guard let self else { return }
            self.sudoPassword.refresh(rootPID: self.activePID, needed: self.state.shouldObserveSudo)
        })

    public init(sourceID: String, entering: @escaping @MainActor () -> Void,
                restored: @escaping @MainActor () -> Void = {}) {
        self.sourceID = sourceID
        self.entering = entering
        self.restored = restored
    }

    public func start() {
        activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(sourceNotification),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        state.start()
    }

    public func stop() {
        state.stop()
        sudoPassword.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private func note(_ secure: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard secure != noted.secure || (secure && now >= nextHolderCheck) else { return }
        nextHolderCheck = now + 1
        guard secure else {
            DiagnosticLog.shared.record("secure-input", ["state": "off", "seconds": .number(Int(now - noted.since)), "holder": .app(noted.holder)])
            noted = (false, nil, 0)
            return
        }
        let holder = Self.holder()
        if !noted.secure {
            TrainingDataRecorder.shared.dropRecent()
            noted = (true, holder, now)
            DiagnosticLog.shared.record("secure-input", ["state": "on", "holder": .app(holder), "active": .app(activePID)])
        } else if holder != noted.holder {
            noted.holder = holder
            DiagnosticLog.shared.record("secure-input", ["state": "holder-changed", "holder": .app(holder), "active": .app(activePID)])
        } else if now >= nextReminder {
            DiagnosticLog.shared.record("secure-input", ["state": "still-on", "seconds": .number(Int(now - noted.since)),
                                                         "holder": .app(holder), "active": .app(activePID)])
        } else { return }
        nextReminder = now + 300
    }

    /// The process that turned secure input on, as the window server reports it.
    private static func holder() -> pid_t? {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value
    }

    public func isTemporaryABC(_ source: String) -> Bool { state.isTemporaryABC(source) }
    public func sourceChanged() { state.sourceChanged() }

    @objc private func activated(_ notification: Notification) {
        activePID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
        state.check()
    }

    @objc private func sourceNotification() {
        DispatchQueue.main.async { [weak self] in self?.state.sourceChanged() }
    }
}
