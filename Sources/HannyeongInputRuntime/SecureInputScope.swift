import AppKit
import Carbon
import IOKit
import os

/// macOS reports secure input for the whole session, even when the field that enabled it sits in a background app.
/// Hannyeong yields only when secure input belongs to the app the user is typing in.
public enum SecureInputScope {
    public enum Owner: Equatable {
        case unknown
        /// A regular app with windows: its secure field cannot hold the keyboard focus while another app is frontmost.
        case regularApp(pid_t)
        /// loginwindow, helpers and accessory apps can show secure fields over the frontmost app.
        case other(pid_t)
    }

    private static let logger = Logger(subsystem: "com.yeop.HannyeongInputRuntime", category: "SecureInputScope")
    nonisolated(unsafe) private static var lastDecision = ""

    public static func active() -> Bool {
        guard IsSecureEventInputEnabled() else { record("off"); return false }
        let owner = owner()
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let focused = focusedPID()
        let secure = applies(owner: owner, frontmost: frontmost, focused: focused)
        record("owner=\(owner) frontmost=\(frontmost.map(String.init) ?? "nil") focused=\(focused.map(String.init) ?? "nil") secure=\(secure)")
        return secure
    }

    /// Secure input applies when its owner is the frontmost app or the app holding the keyboard focus.
    /// Panels can take focus without activating their app. Unknown and non-regular owners stay secure.
    public static func applies(owner: Owner, frontmost: pid_t?, focused: pid_t? = nil) -> Bool {
        guard case .regularApp(let pid) = owner, let frontmost else { return true }
        return pid == frontmost || pid == focused
    }

    private static func record(_ decision: String) {
        guard decision != lastDecision else { return }
        lastDecision = decision
        logger.notice("Secure input scope \(decision, privacy: .public)")
    }

    /// The app whose element has the keyboard focus, read through Accessibility with a short timeout.
    private static func focusedPID() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(value as! AXUIElement, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    static func owner() -> Owner {
        guard let pid = ownerPID() else { return .unknown }
        let app = NSRunningApplication(processIdentifier: pid)
        return app?.activationPolicy == .regular ? .regularApp(pid) : .other(pid)
    }

    /// WindowServer publishes the secure input owner on the console user's session entry.
    private static func ownerPID() -> pid_t? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != MACH_PORT_NULL else { return nil }
        defer { IOObjectRelease(root) }
        guard let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [[String: Any]] else { return nil }
        let uid = getuid()
        let session = users.first { ($0["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value == uid && $0["kCGSSessionSecureInputPID"] != nil }
            ?? users.first { $0["kCGSSessionSecureInputPID"] != nil }
        guard let pid = (session?["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, pid > 0 else { return nil }
        return pid
    }
}
