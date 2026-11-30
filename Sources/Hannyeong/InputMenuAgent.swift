import Darwin
import os

/// macOS's input menu (TextInputMenuAgent) keeps the input source names and icons it read at
/// launch. After 한녕 registers its bundle again, the menu still draws the new input mode as a
/// blank row until the agent restarts, so restart it once; launchd starts it again right away.
enum InputMenuAgent {
    static func restart(_ logger: Logger) {
        let agents = agentPIDs()
        guard !agents.isEmpty else {
            logger.notice("Input menu agent is not running; nothing to refresh")
            return
        }
        for pid in agents where kill(pid, SIGTERM) != 0 {
            logger.error("Input menu refresh failed: errno=\(errno)")
        }
        logger.notice("Input menu refreshed after input source registration")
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
