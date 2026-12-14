import Foundation

/// Held by the one process that serves input. macOS moves an app's input session to the copy
/// that registered last and leaves it on that copy after it exits; the app then loses keys
/// until it restarts.
struct ServerLock {
    struct Held: LocalizedError {
        let pid: pid_t?
        var errorDescription: String? {
            "한녕 is already running\(pid.map { " (pid \($0))" } ?? ""); this copy will not serve input."
        }
    }

    private let descriptor: Int32

    /// `wait` covers a previous server that is still shutting down.
    static func acquire(at url: URL, wait: TimeInterval = 1) throws -> ServerLock {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno)!) }
        let deadline = Date().addingTimeInterval(wait)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                close(descriptor)
                throw POSIXError(POSIXErrorCode(rawValue: code)!)
            }
            guard Date() < deadline else {
                var bytes = [UInt8](repeating: 0, count: 16)
                let count = pread(descriptor, &bytes, bytes.count, 0)
                close(descriptor)
                throw Held(pid: count > 0 ? pid_t(String(decoding: bytes[..<count], as: UTF8.self)) : nil)
            }
            usleep(50_000)
        }
        let owner = Array(String(getpid()).utf8)
        guard ftruncate(descriptor, 0) == 0, pwrite(descriptor, owner, owner.count, 0) == owner.count else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code)!)
        }
        return ServerLock(descriptor: descriptor)
    }

    func release() { close(descriptor) }

    /// An unrecognized option must not start a server: `Hannyeong --help` used to start a second one.
    static func unknownOption(in arguments: [String]) -> String? {
        arguments.dropFirst().first {
            $0.hasPrefix("--") && !["--settings", "--request-accessibility", "--input-source-guide"].contains($0)
        }
    }
}
