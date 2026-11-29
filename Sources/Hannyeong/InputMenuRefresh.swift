import AppKit
import Carbon
import Darwin
import HannyeongInputRuntime
import os

/// macOS's input menu (TextInputMenuAgent) redraws when the selection moves to ABC or a
/// mode-based input method, but keeps the previous icon when it moves to 한녕, which has
/// no input modes. After secure input this left "A" in the menu bar while 한녕 was selected.
/// A relaunched agent draws the current source correctly, so restart it after such a switch.
@MainActor
final class InputMenuRefresh: NSObject {
    private let sourceID: String
    private let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "InputMenu")
    private var previousSource: String?
    private var pending: DispatchWorkItem?
    private var lastRestart: TimeInterval?
    /// launchd relaunches the agent at most once every 10 seconds, so a second restart
    /// sooner than that would leave the menu bar without an input menu until then.
    private let relaunchInterval: TimeInterval = 11

    init(sourceID: String) {
        self.sourceID = sourceID
    }

    func start() {
        previousSource = TypingEngine.currentSourceID
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(sourceChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
    }

    func stop() {
        pending?.cancel()
        pending = nil
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func sourceChanged() {
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    private func update() {
        let current = TypingEngine.currentSourceID
        let previous = previousSource
        previousSource = current
        guard current == sourceID, let previous, previous != sourceID else { return }
        // Secure input restoration and shortcut switches can settle in more than one step.
        schedule(after: 0.4)
    }

    private func schedule(after delay: TimeInterval) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.restartIfStillSelected() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func restartIfStillSelected() {
        pending = nil
        guard TypingEngine.currentSourceID == sourceID, !IsSecureEventInputEnabled() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastRestart, now - lastRestart < relaunchInterval {
            schedule(after: relaunchInterval - (now - lastRestart))
            return
        }
        let agents = Self.agentPIDs()
        guard !agents.isEmpty else {
            logger.notice("Input menu agent is not running; nothing to refresh")
            return
        }
        lastRestart = now
        for pid in agents {
            // launchd starts the agent again immediately, and the new instance draws 한녕.
            if kill(pid, SIGTERM) != 0 {
                logger.error("Input menu refresh failed: errno=\(errno)")
            }
        }
        logger.notice("Input menu refreshed after switching to Hannyeong")
    }

    /// The agent is started by launchd, so it is looked up by process name for the current user.
    private static func agentPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        let uid = getuid()
        return pids.prefix(Int(filled)).filter { pid in
            guard pid > 0 else { return false }
            var name = [CChar](repeating: 0, count: 64)
            guard proc_name(pid, &name, UInt32(name.count)) > 0,
                  String(cString: name) == "TextInputMenuAgent" else { return false }
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return false }
            return info.pbsi_uid == uid
        }
    }
}
