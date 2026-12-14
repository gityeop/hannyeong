import Foundation

/// A second copy must not serve input while the first holds the lock, and must be able to once it is gone.
@main
struct ServerLockQA {
    static func main() throws {
        let arguments = CommandLine.arguments
        if arguments.count == 3, arguments[1] == "--hold" {
            let lock = try ServerLock.acquire(at: URL(fileURLWithPath: arguments[2]), wait: 0)
            print("held"); fflush(stdout)
            _ = readLine()
            lock.release()
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hannyeong-server-lock-\(getpid())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("nested/server.lock")

        func holder() throws -> (Process, Pipe) {
            let process = Process(), output = Pipe(), input = Pipe()
            process.executableURL = URL(fileURLWithPath: arguments[0])
            process.arguments = ["--hold", url.path]
            process.standardOutput = output
            process.standardInput = input
            try process.run()
            let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            precondition(line == "held\n", "the first copy did not take the lock: \(line)")
            return (process, input)
        }
        func expectHeld(by pid: pid_t, wait: TimeInterval = 0) {
            do {
                _ = try ServerLock.acquire(at: url, wait: wait)
                preconditionFailure("a second copy took the lock")
            } catch let held as ServerLock.Held {
                precondition(held.pid == pid, "holder pid \(String(describing: held.pid)) != \(pid)")
            } catch { preconditionFailure("unexpected error: \(error)") }
        }

        // A running server keeps every later copy out and names itself.
        let (first, firstInput) = try holder()
        expectHeld(by: first.processIdentifier)
        let began = Date()
        expectHeld(by: first.processIdentifier, wait: 0.3)
        precondition(Date().timeIntervalSince(began) >= 0.3, "the wait for a closing server was skipped")

        // A server that is shutting down hands over within the wait.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { firstInput.fileHandleForWriting.closeFile() }
        let next = try ServerLock.acquire(at: url, wait: 5)
        first.waitUntilExit()
        precondition(first.terminationStatus == 0)
        next.release()

        // A killed server leaves no stale lock behind.
        let (second, _) = try holder()
        expectHeld(by: second.processIdentifier)
        kill(second.processIdentifier, SIGKILL)
        second.waitUntilExit()
        let afterKill = try ServerLock.acquire(at: url, wait: 5)
        expectHeld(by: getpid())
        afterKill.release()
        try ServerLock.acquire(at: url, wait: 0).release()

        precondition(ServerLock.unknownOption(in: ["Hannyeong"]) == nil)
        precondition(ServerLock.unknownOption(in: ["Hannyeong", "--settings", "--request-accessibility", "--input-source-guide"]) == nil)
        precondition(ServerLock.unknownOption(in: ["Hannyeong", "-NSDocumentRevisionsDebugMode", "YES"]) == nil)
        precondition(ServerLock.unknownOption(in: ["Hannyeong", "--help"]) == "--help")
        precondition(ServerLock.unknownOption(in: ["Hannyeong", "--settings", "--version"]) == "--version")
        print("ServerLockQA passed")
    }
}
