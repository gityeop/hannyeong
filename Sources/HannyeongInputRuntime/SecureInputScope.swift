import AppKit
import Carbon
import IOKit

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

    public static func active() -> Bool {
        guard IsSecureEventInputEnabled() else { return false }
        return applies(owner: owner(), frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    /// Unknown owners, unknown frontmost apps and non-regular owners keep the conservative secure behavior.
    public static func applies(owner: Owner, frontmost: pid_t?) -> Bool {
        guard case .regularApp(let pid) = owner, let frontmost else { return true }
        return pid == frontmost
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
