import Foundation

/// The log must stay small, keep the last state of a burst, and have no way to hold typed text.
@main
struct DiagnosticLogQA {
    struct Quoting: LocalizedError { var errorDescription: String? { "secret 비밀" } }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hannyeong-diagnostic-log-\(getpid())")
        defer { try? FileManager.default.removeItem(at: root) }
        func lines(_ directory: URL, _ name: String = "diagnostic.log") throws -> [String] {
            try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8).split(separator: "\n").map(String.init)
        }

        let unopened = DiagnosticLog()
        unopened.record("app", ["state": "started"])
        unopened.flush()
        precondition(!FileManager.default.fileExists(atPath: root.path), "a log that was not opened wrote a file")

        let first = root.appendingPathComponent("first")
        let log = DiagnosticLog(window: 0.5, linesPerWindow: 5)
        log.open(directory: first)
        log.record("client", ["state": "activated", "app": .bundle("com.example.App")])
        for _ in 0..<500 { log.record("route", ["result": "text-field"]) }
        log.record("route", ["result": "menu-open"])
        log.record("engine", ["state": "failed", "error": .error(Quoting()), "source": .system("a b\n한글")])
        log.flush()
        var written = try lines(first)
        precondition(written.count == 5, "repeated lines were not folded: \(written)")
        precondition(written[0].hasSuffix("client state=activated app=com.example.App"), written[0])
        precondition(written[2].hasSuffix("route result=text-field omittedLines=499"), written[2])
        precondition(written[3].hasSuffix("route result=menu-open"), written[3])
        precondition(!written[4].contains("secret") && written[4].allSatisfy(\.isASCII) && written[4].hasSuffix("source=a?b???"), written[4])

        // A burst of changing lines is cut, and its last state still arrives without another event.
        for index in 1...100 { log.record("keys", ["state": "flapping", "previousKeys": .number(index)]) }
        Thread.sleep(forTimeInterval: 1.2)
        written = try lines(first).filter { $0.contains("] keys ") }
        precondition(written.count == 6 && written[5].hasSuffix("previousKeys=100 omittedLines=95"), "burst: \(written)")

        for _ in 0..<45 { log.recordWord(korean: false, source: "model") }
        log.recordWord(korean: true, source: "manual")
        log.flush()
        written = try lines(first).filter { $0.contains("] word ") }
        precondition(written.map { String($0.split(separator: " ").first { $0.hasPrefix("inARow") }!) }
            == ["inARow=1", "inARow=20", "inARow=40", "inARow=1"] && written[3].hasSuffix("previousRun=45"), "words: \(written)")

        // A removed file comes back with the next line.
        try FileManager.default.removeItem(at: first)
        log.record("app", ["state": "quit"])
        log.flush()
        written = try lines(first)
        precondition(written.count == 1, "the log did not return after its folder was removed")

        let rotated = root.appendingPathComponent("rotated")
        let small = DiagnosticLog(sizeLimit: 2_000, fileCount: 3, window: 60, linesPerWindow: 10_000)
        small.open(directory: rotated)
        for index in 1...500 { small.record("keys", ["state": "composing", "previousKeys": .number(index)]) }
        small.flush()
        let files = try FileManager.default.contentsOfDirectory(atPath: rotated.path).sorted()
        precondition(files == ["diagnostic.1.log", "diagnostic.2.log", "diagnostic.log"], "files: \(files)")
        for file in files {
            let attributes = try FileManager.default.attributesOfItem(atPath: rotated.appendingPathComponent(file).path)
            precondition((attributes[.size] as! Int) <= 2_200, "\(file) outgrew its limit")
            precondition((attributes[.posixPermissions] as! Int) == 0o600, "\(file) is readable by others")
        }
        written = try lines(rotated)
        precondition(written.last!.hasSuffix("previousKeys=500"), "the newest line is not in diagnostic.log")
        print("PASS diagnostic log: folded repeats, cut bursts, word runs, rotation, private files, no free text")
    }
}
