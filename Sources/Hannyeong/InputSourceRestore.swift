import AppKit
import Carbon
import HannyeongInputRuntime
import os

/// macOS (hiservices) sometimes switches the selection to ABC when another window takes key focus,
/// such as Notification Center, a launcher panel or another app, and does not switch back.
/// 한녕 types English itself, so leaving it is almost always a deliberate input source command:
/// the system shortcuts, the globe key, Caps Lock switching or the input menu. When 한녕 is replaced
/// without any of those, select it again. Keys are read from a listen-only event tap: the system
/// input source shortcuts are consumed before NSEvent monitors see them.
@MainActor
final class InputSourceRestore: NSObject {
    private struct HotKey: Sendable {
        let keyCode: UInt16
        let modifiers: NSEvent.ModifierFlags
    }

    private nonisolated static let comparedModifiers: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
    /// A key command switches the source within a fraction of a second.
    private static let keyWindow: TimeInterval = 1
    /// The input menu opens on mouse down and selects later, after the user reads it.
    private static let menuWindow: TimeInterval = 10
    /// A second replacement right after a restore means something keeps choosing that source; leave it.
    private static let restoreCooldown: TimeInterval = 3

    private let sourceID: String
    private let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "InputSourceRestore")
    private var monitors: [Any] = []
    // The tap callback runs on the main run loop but outside actor isolation; it touches only these.
    private nonisolated(unsafe) var keyTap: CFMachPort?
    private var keySource: CFRunLoopSource?
    private var previousSource: String?
    private nonisolated(unsafe) var lastKeyCommand: TimeInterval = -.infinity
    private var lastMenuBarClick: TimeInterval = -.infinity
    private var lastRestore: TimeInterval = -.infinity
    private var pending: DispatchWorkItem?

    init(sourceID: String) {
        self.sourceID = sourceID
        super.init()
    }

    func start() {
        previousSource = TypingEngine.currentSourceID
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(sourceChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        startKeyTap()
        // Mouse monitors need no permission and see clicks on the menu bar, including the input menu.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in self?.observeClick() }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            self?.observeClick()
            return event
        }) {
            monitors.append(local)
        }
    }

    private func startKeyTap() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, type, event, context in
                let owner = Unmanaged<InputSourceRestore>.fromOpaque(context!).takeUnretainedValue()
                owner.observeKey(type, event)
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            // Without Accessibility permission the tap is refused; every replacement then counts as a system one.
            logger.error("Input source restore key observer could not be created")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)!
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        keyTap = tap
        keySource = source
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let keyTap { CFMachPortInvalidate(keyTap) }
        if let keySource { CFRunLoopRemoveSource(CFRunLoopGetMain(), keySource, .commonModes) }
        keyTap = nil
        keySource = nil
        pending?.cancel()
        pending = nil
    }

    private nonisolated func observeKey(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let keyTap { CGEvent.tapEnable(tap: keyTap, enable: true) }
            return
        }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .keyDown:
            let modifiers = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)).intersection(Self.comparedModifiers)
            if Self.switchHotKeys().contains(where: { $0.keyCode == keyCode && $0.modifiers == modifiers }) {
                lastKeyCommand = now
            }
        case .flagsChanged:
            // 57 is Caps Lock and 63 is fn/globe; each switches sources only when the user turned that on.
            if keyCode == 57, Self.preference("TISRomanSwitchState", in: kCFPreferencesAnyApplication) == 1 {
                lastKeyCommand = now
            } else if keyCode == 63, Self.preference("AppleFnUsageType", in: "com.apple.HIToolbox" as CFString) == 1 {
                lastKeyCommand = now
            }
        default:
            break
        }
    }

    private func observeClick() {
        let location = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }),
           location.y >= screen.frame.maxY - max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY) {
            lastMenuBarClick = ProcessInfo.processInfo.systemUptime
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
    private nonisolated static func switchHotKeys() -> [HotKey] {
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

    private nonisolated static func preference(_ key: String, in domain: CFString) -> Int? {
        CFPreferencesCopyAppValue(key as CFString, domain) as? Int
    }
}
