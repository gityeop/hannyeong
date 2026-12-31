import AppKit
import Carbon

@MainActor private final class State {
    var source: String
    var secure = false
    var sudoPassword = false
    var reads = 0
    var selected: [String] = []
    var entries = 0
    var restorations = 0
    var time: TimeInterval = 0
    var ascii: String? = "com.apple.keylayout.ABC"
    init(_ source: String) { self.source = source }
    func monitor(_ owner: String) -> DirectSecureInputSource {
        DirectSecureInputSource(sourceID: owner, entering: { self.entries += 1 }, restored: { self.restorations += 1 },
            isSecure: { self.secure || self.sudoPassword },
            currentSource: { self.reads += 1; return self.source },
            selectSource: { self.selected.append($0); self.source = $0 },
            asciiLayout: { self.ascii }, now: { self.time })
    }
    func settleExit(_ monitor: DirectSecureInputSource) {
        monitor.check()
        time += 0.21
        monitor.check()
        time += 0.21
        monitor.check()
    }
}

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw NSError(domain: "DirectSecureInputQA", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

@main private struct DirectSecureInputQA {
    @MainActor static func main() {
        do {
            try run(owner: "com.yeop.inputmethod.Hannyeong")
            try run(owner: "com.yeop.inputmethod.HannyeongDirectSource")
            try restoresWithoutWaitingForPolls()
            try goesOnAfterFailedSelection()
            print("PASS native and Direct shared secure input QA (mock sources; no real source changes, keys or text)") }
        catch { fputs("Direct secure input QA failed: \(error)\n", stderr); exit(1) }
    }

    /// Issue #92: every brief secure input leaves the English layout selected until the exit settles.
    /// The 0.2-second settling time must not grow to the next 0.1-second poll.
    @MainActor static func restoresWithoutWaitingForPolls() throws {
        let owner = "com.yeop.inputmethod.Hannyeong", abc = "com.apple.keylayout.ABC"
        let mode = RunLoop.Mode("DirectSecureInputQA")
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(mode.rawValue as CFString))
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        var source = owner, secure = false, releaseSeen: TimeInterval?, selected: TimeInterval?, resumed: TimeInterval?
        let m = DirectSecureInputSource(sourceID: owner, entering: {}, restored: { resumed = now() },
            isSecure: {
                if !secure, source == abc, releaseSeen == nil { releaseSeen = now() }
                return secure
            },
            currentSource: { source },
            selectSource: { source = $0; if $0 == owner { selected = now() } },
            asciiLayout: { abc })
        m.start(); defer { m.stop() }
        func wait(_ label: String, until done: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(2)
            while !done(), Date() < deadline { RunLoop.main.run(mode: mode, before: Date().addingTimeInterval(0.01)) }
            try require(done(), label)
        }
        var toSelection: [TimeInterval] = [], toResume: [TimeInterval] = []
        for _ in 0..<9 {
            releaseSeen = nil; selected = nil; resumed = nil
            secure = true
            try wait("Brief secure input was not seen") { source == abc }
            secure = false
            try wait("Brief secure input did not restore the owner") { resumed != nil }
            toSelection.append(selected! - releaseSeen!)
            toResume.append(resumed! - releaseSeen!)
        }
        // The median leaves out a run that a busy test machine delayed.
        let selection = toSelection.sorted()[4], resume = toResume.sorted()[4]
        let measured = String(format: "owner selected after %.3f s, settled after %.3f s", selection, resume)
        try require(toSelection.allSatisfy { $0 >= 0.2 } && zip(toResume, toSelection).allSatisfy { $0 - $1 >= 0.2 },
                    "Secure exit did not settle for 0.2 seconds: \(measured)")
        try require(selection < 0.25 && resume < 0.48, "Secure exit waited for the next poll: \(measured)")
        print("PASS brief secure input: \(measured)")
    }

    /// One source selection that fails, or that the system applies late, must not leave the English
    /// layout selected or end the switching for later password fields.
    @MainActor static func goesOnAfterFailedSelection() throws {
        let owner = "com.yeop.inputmethod.Hannyeong", abc = "com.apple.keylayout.ABC"
        enum Failure: CaseIterable { case refused, notApplied }
        for failure in Failure.allCases { for failing in [owner, abc] { for failures in [1, 2, 1_000] {
            var source = owner, secure = false, time = 0.0, left = failures, resumed = 0, attempts = 0
            let m = DirectSecureInputSource(sourceID: owner, entering: {}, restored: { resumed += 1 },
                isSecure: { secure }, currentSource: { source },
                selectSource: {
                    if $0 == failing { attempts += 1 }
                    if $0 == failing, left > 0 {
                        left -= 1
                        if failure == .refused { throw NSError(domain: "QA", code: -1) }
                        return
                    }
                    source = $0
                }, asciiLayout: { abc }, now: { time })
            func run(_ seconds: Double) { for _ in 0..<Int(seconds * 10) { time += 0.1; m.check() } }
            let label = "\(failure) \(failing == owner ? "return" : "switch to English"), \(failures) times"
            secure = true; run(3)
            if failing == abc, failures < 1_000 { try require(source == abc, "\(label): the password field kept Hannyeong") }
            secure = false; run(5)
            if failures < 1_000 {
                try require(source == owner && resumed == 1, "\(label): typing stayed in English; source=\(source) resumed=\(resumed)")
            } else {
                try require(attempts <= 5, "\(label): the selection was repeated \(attempts) times")
            }
            // A later password field is still protected.
            left = 0; source = owner; m.sourceChanged(); run(1)
            secure = true; run(0.3)
            try require(source == abc, "\(label): the next password field kept Hannyeong")
            secure = false; run(1)
            try require(source == owner, "\(label): the next secure exit did not return")
        } } }
        print("PASS a failed or late source selection is tried again a few times and later password fields still switch")
    }

    @MainActor static func run(owner: String) throws {
        let abc = "com.apple.keylayout.ABC"
        do {
            let s = State(owner), m = s.monitor(owner)
            s.secure = true; m.check()
            s.secure = false; m.check()
            s.time = 0.21; m.check()
            try require(s.source == owner && s.restorations == 0,
                        "The owner was not pending before secure input resumed")
            s.time = 0.26; s.secure = true; m.check()
            try require(s.source == abc && s.entries == 1 && s.restorations == 0,
                        "Secure input resumed during owner settling without selecting ABC")
            s.secure = false; s.settleExit(m)
            try require(s.source == owner && s.restorations == 1 && s.entries == 1 &&
                        s.selected == [abc, owner, abc, owner],
                        "Secure input resumed during owner settling did not restore the owner once")
            print("PASS secure input resumed during owner settling restores \(owner) once")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.secure = true; m.check()
            s.secure = false; m.check()
            s.time = 0.21; m.check()
            try require(s.source == owner && s.restorations == 0,
                        "Secure exit completed before the owner selection settled")
            s.time = 0.26; s.source = abc; m.sourceChanged()
            s.time = 0.47; m.check()
            try require(s.source == owner && s.restorations == 0,
                        "A late ABC restoration completed before the owner selection settled")
            s.time = 0.68; m.check(); m.sourceChanged()
            try require(s.source == owner && s.restorations == 1,
                        "A late ABC change after initial restoration left the owner inactive")
            let selected = s.selected
            let reads = s.reads
            for _ in 0..<10_000 { m.check() }
            try require(s.selected == selected && s.reads == reads && s.restorations == 1,
                        "A completed restoration kept polling sources or resumed more than once")
            s.source = abc; m.sourceChanged()
            s.time = 1; m.check()
            try require(s.source == abc && s.selected == selected,
                        "A completed restoration overrode a later manual ABC selection")
            print("PASS late ABC after initial restoration returns to \(owner) once")
        }
        do {
            // Issue #29: ABC disabled, another ASCII layout such as U.S. enabled.
            let us = "com.apple.keylayout.US"
            let s = State(owner), m = s.monitor(owner)
            s.ascii = us
            for cycle in 1...2 {
                s.secure = true; m.check(); m.sourceChanged()
                try require(s.source == us && m.isTemporaryABC(us) && !m.isTemporaryABC(abc),
                            "Secure entry without ABC did not select the enabled ASCII layout")
                s.secure = false; s.settleExit(m); m.sourceChanged()
                try require(s.source == owner && s.restorations == cycle && !m.isTemporaryABC(us),
                            "Secure exit without ABC did not restore \(owner) once")
            }
            try require(!s.selected.contains(abc) && s.selected == [us, owner, us, owner],
                        "A disabled ABC layout was selected")
            print("PASS secure input without ABC uses the enabled ASCII layout for \(owner)")
        }
        do {
            let us = "com.apple.keylayout.US"
            let s = State(owner), m = s.monitor(owner)
            s.ascii = us
            s.secure = true; m.check()
            s.secure = false; m.check(); s.secure = true
            s.source = owner; m.sourceChanged()
            try require(s.source == us && s.entries == 1, "macOS reselecting the owner during secure input did not reselect U.S.")
            s.secure = false; s.settleExit(m)
            try require(s.source == owner && s.restorations == 1, "Owner was not restored after U.S. secure input")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.ascii = nil
            s.secure = true; m.check(); m.sourceChanged()
            try require(s.source == owner && s.selected.isEmpty && s.entries == 1,
                        "Secure entry without any ASCII layout changed the source")
            s.secure = false; s.settleExit(m)
            try require(s.source == owner && s.restorations == 1 && s.selected.isEmpty,
                        "Secure exit without any ASCII layout did not resume typing")
            s.ascii = abc
            s.secure = true; m.check()
            try require(s.source == abc, "The monitor stopped working after an episode without an ASCII layout")
            print("PASS secure input without any ASCII layout keeps \(owner) and keeps monitoring")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.sudoPassword = true; m.check()
            try require(s.source == abc, "Sudo password without OS secure input did not select ABC")
            s.secure = true; s.sudoPassword = false; m.check()
            try require(s.source == abc, "OS secure input ended the sudo-owned episode early")
            s.secure = false; s.settleExit(m)
            try require(s.source == owner && s.entries == 1, "Combined password states did not restore Direct once")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            for _ in 0..<10_000 { m.check() }
            try require(s.reads == 1 && s.selected.isEmpty, "Idle polling queried input sources or changed the source")
            for cycle in 1...2 {
                s.secure = true; m.check(); m.sourceChanged()
                try require(s.source == abc && m.isTemporaryABC(abc), "Secure entry did not select temporary ABC")
                let reads = s.reads
                for _ in 0..<10_000 { m.check() }
                try require(s.reads == reads, "Unchanged secure ticks queried sources")
                s.secure = false; s.settleExit(m); m.sourceChanged()
                try require(s.source == owner && s.entries == cycle && !m.isTemporaryABC(abc), "Secure exit did not restore Direct once")
            }
            try require(s.selected == [abc, owner, abc, owner], "A secure transition was repeated")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.source = abc; s.secure = true; m.sourceChanged()
            try require(m.isTemporaryABC(abc) && s.selected.isEmpty, "System ABC selection lost Direct ownership")
            s.secure = false; s.settleExit(m)
            try require(s.source == owner && s.selected == [owner], "System-selected ABC was not restored to Direct")
        }
        for original in [abc, owner == "com.yeop.inputmethod.Hannyeong" ? "com.yeop.inputmethod.HannyeongDirectSource" : "com.yeop.inputmethod.Hannyeong"] {
            let s = State(original), m = s.monitor(owner)
            s.secure = true; m.check(); s.secure = false; s.settleExit(m)
            try require(s.source == original && s.selected.isEmpty && s.entries == 0, "Direct changed an unrelated input source")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.secure = true; m.check()
            s.source = "org.youknowone.inputmethod.Gureum.han2"; m.sourceChanged()
            s.secure = false; s.settleExit(m)
            try require(s.source == "org.youknowone.inputmethod.Gureum.han2" && s.selected == [abc], "Secure exit overrode a user's other source selection")
        }
        do {
            let s = State(abc), m = s.monitor(owner)
            s.secure = true; m.check(); s.source = owner; m.sourceChanged()
            try require(s.source == abc && s.entries == 1, "Selecting Direct during secure input did not select ABC")
            s.secure = false; s.settleExit(m)
            try require(s.source == owner, "Direct selected during secure input was not restored")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.secure = true; m.check()
            s.secure = false; m.check()
            try require(s.source == abc && m.isTemporaryABC(abc) && s.restorations == 0,
                        "Secure exit was completed before the login transition settled")
            s.time = 0.05; s.source = owner; m.sourceChanged()
            s.time = 0.075; s.source = abc; m.sourceChanged()
            s.time = 0.25; m.check()
            try require(s.source == abc && s.restorations == 0, "The final login source change was not allowed to settle")
            s.time = 0.3; m.check(); m.sourceChanged()
            try require(s.source == owner && s.restorations == 0,
                        "Enter login completed restoration before the owner selection settled")
            s.time = 0.51; m.check()
            try require(s.source == owner && s.restorations == 1 && s.selected == [abc, owner],
                        "A delayed ABC change during Enter login lost Hannyeong restoration")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.secure = true; m.check()
            s.secure = false; m.check()
            s.time = 0.1; s.secure = true; m.check()
            s.time = 0.25; m.check()
            try require(s.source == abc && s.restorations == 0 && s.entries == 1,
                        "A brief secure-input release completed or split the password episode")
            s.secure = false; s.settleExit(m)
            try require(s.source == owner && s.restorations == 1, "The settled secure exit did not resume typing once")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.secure = true; m.check()
            s.secure = false; m.check()
            s.source = "org.youknowone.inputmethod.Gureum.han2"; m.sourceChanged()
            s.time = 1; m.check()
            try require(s.source == "org.youknowone.inputmethod.Gureum.han2" && s.restorations == 0 && s.selected == [abc],
                        "Pending password restoration overrode a different input source")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.secure = true; m.check()
            s.secure = false; m.check()
            s.time = 0.21; m.check()
            try require(s.source == owner && s.restorations == 0,
                        "Owner settling was not pending before a different source was selected")
            s.time = 0.26; s.source = "org.youknowone.inputmethod.Gureum.han2"; m.sourceChanged()
            s.time = 1; m.check()
            try require(s.source == "org.youknowone.inputmethod.Gureum.han2" && s.restorations == 0 && s.selected == [abc, owner],
                        "Owner settling overrode a different input source")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            s.secure = true; m.check()
            s.secure = false; s.source = owner; s.settleExit(m)
            try require(s.selected == [abc] && s.restorations == 1,
                        "A source already restored by macOS was selected again or did not resume typing")
        }
        do {
            let s = State(owner), m = s.monitor(owner)
            let mode = RunLoop.Mode("DirectSecureInputQA")
            CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(mode.rawValue as CFString))
            m.start(); defer { m.stop() }
            s.secure = true
            let entryDeadline = Date().addingTimeInterval(1)
            while s.source != abc && Date() < entryDeadline { RunLoop.main.run(mode: mode, before: entryDeadline) }
            try require(s.source == abc, "Secure monitor did not run in a common tracking mode")
            s.secure = false
            s.time += 1
            m.check()
            s.time += 1
            let exitDeadline = Date().addingTimeInterval(1)
            while s.source != owner && Date() < exitDeadline { RunLoop.main.run(mode: mode, before: exitDeadline) }
            try require(s.source == owner, "Secure exit was not observed in a common tracking mode")
        }
    }
}
