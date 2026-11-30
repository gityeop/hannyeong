import AppKit
import Carbon
import HannyeongInputRuntime
import os

/// macOS (hiservices) sometimes switches the selection to ABC when another window takes key focus,
/// such as Notification Center, a launcher panel or another app, and does not switch back.
/// 한녕 types English itself, so leaving it is almost always a deliberate input source command:
/// the system shortcuts, the globe key, Caps Lock switching or the input menu. When 한녕 is replaced
/// without any of those, select it again.
@MainActor
final class InputSourceRestore {
    private struct HotKey {
        let keyCode: UInt16
        let modifiers: NSEvent.ModifierFlags
    }

    private static let comparedModifiers: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
    /// A key command switches the source within a fraction of a second.
    private static let keyWindow: TimeInterval = 1
    /// The input menu opens on mouse down and selects later, after the user reads it.
    private static let menuWindow: TimeInterval = 10
    /// A second replacement right after a restore means something keeps choosing that source; leave it.
    private static let restoreCooldown: TimeInterval = 3

    private let sourceID: String
    private let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "InputSourceRestore")
    private var monitors: [Any] = []
    private var previousSource: String?
    private var lastKeyCommand: TimeInterval = -.infinity
    private var lastMenuBarClick: TimeInterval = -.infinity
    private var lastRestore: TimeInterval = -.infinity
    private var pending: DispatchWorkItem?

    init(sourceID: String) { self.sourceID = sourceID }

    func start() {
        previousSource = TypingEngine.currentSourceID
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(sourceChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.observe($0) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.observe(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        pending?.cancel()
        pending = nil
    }

    private func observe(_ event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        switch event.type {
        case .keyDown:
            let modifiers = event.modifierFlags.intersection(Self.comparedModifiers)
            if Self.switchHotKeys().contains(where: { $0.keyCode == event.keyCode && $0.modifiers == modifiers }) {
                lastKeyCommand = now
            }
        case .flagsChanged:
            // 57 is Caps Lock and 63 is fn/globe; each switches sources only when the user turned that on.
            if event.keyCode == 57, Self.preference("TISRomanSwitchState", in: kCFPreferencesAnyApplication) == 1 {
                lastKeyCommand = now
            } else if event.keyCode == 63, Self.preference("AppleFnUsageType", in: "com.apple.HIToolbox" as CFString) == 1 {
                lastKeyCommand = now
            }
        case .leftMouseDown:
            let location = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }),
               location.y >= screen.frame.maxY - max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY) {
                lastMenuBarClick = now
            }
        default:
            break
        }
    }

    @objc private func sourceChanged() {
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    private func update() {
        let current = TypingEngine.currentSourceID
        let previous = previousSource
        previousSource = current
        guard previous == sourceID, current != sourceID, !IsSecureEventInputEnabled() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - HannyeongSourceID.lastOwnSelection < Self.keyWindow { return }
        if now - lastKeyCommand < Self.keyWindow || now - lastMenuBarClick < Self.menuWindow {
            logger.notice("Input source changed by the user: \(current, privacy: .public)")
            return
        }
        if now - lastRestore < Self.restoreCooldown {
            logger.notice("Input source replaced again after a restore; leaving \(current, privacy: .public)")
            return
        }
        pending?.cancel()
        // Focus changes can settle in more than one step; restore only if the replacement stays.
        let work = DispatchWorkItem { [weak self] in self?.restore(replacing: current) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func restore(replacing replacement: String) {
        pending = nil
        guard TypingEngine.currentSourceID == replacement, !IsSecureEventInputEnabled() else { return }
        let matches = TISCreateInputSourceList([kTISPropertyInputSourceID: HannyeongSourceID.mode] as CFDictionary, false)?
            .takeRetainedValue() as? [TISInputSource]
        guard let source = matches?.first else {
            logger.error("Input source restore: 한녕 is not enabled")
            return
        }
        lastRestore = ProcessInfo.processInfo.systemUptime
        HannyeongSourceID.noteOwnSelection()
        let status = TISSelectInputSource(source)
        guard status == noErr else {
            logger.error("Input source restore failed: status=\(status)")
            return
        }
        logger.notice("Restored 한녕 after the system selected \(replacement, privacy: .public)")
    }

    /// "Select the previous input source" (60) and "Select next source in Input menu" (61).
    private static func switchHotKeys() -> [HotKey] {
        guard let hotKeys = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
                                                      "com.apple.symbolichotkeys" as CFString) as? [String: Any] else { return [] }
        return ["60", "61"].compactMap { id in
            guard let entry = hotKeys[id] as? [String: Any], (entry["enabled"] as? Bool) == true,
                  let value = entry["value"] as? [String: Any],
                  let parameters = value["parameters"] as? [Int], parameters.count == 3 else { return nil }
            let modifiers = NSEvent.ModifierFlags(rawValue: UInt(parameters[2])).intersection(comparedModifiers)
            return HotKey(keyCode: UInt16(parameters[1]), modifiers: modifiers)
        }
    }

    private static func preference(_ key: String, in domain: CFString) -> Int? {
        CFPreferencesCopyAppValue(key as CFString, domain) as? Int
    }
}
