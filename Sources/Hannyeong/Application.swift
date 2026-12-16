import AppKit
import Carbon
import InputMethodKit
import HannyeongCore
import HannyeongInputRuntime
import os

private let bundleID = "com.yeop.inputmethod.Hannyeong"
private let sourceID = bundleID
private let modeID = HannyeongSourceID.mode

private func sourceProperty(_ source: TISInputSource, _ key: CFString) -> String {
    guard let value = TISGetInputSourceProperty(source, key) else { return "" }
    return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
}

private func sources() -> [TISInputSource] {
    TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource]
}

private func source(_ id: String) -> TISInputSource? {
    sources().first { sourceProperty($0, kTISPropertyInputSourceID) == id }
}

/// Before 0.4.27 한녕 had no input mode, so an update leaves only the bundle source enabled and selected.
/// Sparkle replaces the bundle without telling the text input system, which keeps the old modeless
/// record, so register the bundle again when the mode is unknown and have the input menu reread it.
/// Then enable the mode and move the selection to it. The input menu list itself is kept by macOS
/// from System Settings, so this cannot add 한녕 there; the setup guide, shown after this, covers
/// re-adding it.
@MainActor
private func migrateToInputMode(_ logger: Logger) {
    if source(modeID) == nil {
        let status = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
        logger.notice("Input mode missing; bundle registration requested; status=\(status)")
        guard source(modeID) != nil else {
            logger.error("Input mode is not registered: \(modeID, privacy: .public)")
            return
        }
        InputMenuAgent.restart(logger)
    }
    guard let mode = source(modeID) else {
        logger.error("Input mode is not registered: \(modeID, privacy: .public)")
        return
    }
    if (try? sourceFlag(mode, kTISPropertyInputSourceIsEnabled)) != true {
        let status = TISEnableInputSource(mode)
        logger.notice("Input mode enable requested; status=\(status)")
    }
    let current = sourceProperty(TISCopyCurrentKeyboardInputSource().takeRetainedValue(), kTISPropertyInputSourceID)
    if current == sourceID {
        let status = TISSelectInputSource(mode)
        logger.notice("Input mode selected after migration; status=\(status)")
    }
}

private func sourceFlag(_ source: TISInputSource, _ key: CFString) throws -> Bool {
    guard let value = TISGetInputSourceProperty(source, key) else {
        throw SetupError("Input source property is unavailable: \(key)")
    }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue())
}

private func setupCommand(_ command: String) throws {
    switch command {
    case "--register-input-source":
        // Versions before 0.2.0 registered as JevType; turn that source off so only one 한녕 remains.
        for legacy in sources() where sourceProperty(legacy, kTISPropertyInputSourceID) == LegacyMigration.bundleID {
            let disabled = TISDisableInputSource(legacy)
            print("Legacy input source disabled: \(LegacyMigration.bundleID) status=\(disabled)")
        }
        let status = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
        guard status == noErr else { throw SetupError("Input source registration failed: \(status)") }
        guard let source = sources().first(where: { sourceProperty($0, kTISPropertyInputSourceID) == sourceID }) else {
            throw SetupError("한녕 was not found after registration.")
        }
        let enabled = TISEnableInputSource(source)
        guard enabled == noErr else { throw SetupError("Input source enable failed: \(enabled)") }
        guard let mode = sources().first(where: { sourceProperty($0, kTISPropertyInputSourceID) == modeID }) else {
            throw SetupError("한녕 input mode was not found after registration.")
        }
        let modeEnabled = TISEnableInputSource(mode)
        guard modeEnabled == noErr else { throw SetupError("Input mode enable failed: \(modeEnabled)") }
        print("Registration and enable commands accepted: \(sourceID), \(modeID)")
    case "--select-input-source":
        guard let source = sources().first(where: { sourceProperty($0, kTISPropertyInputSourceID) == modeID }) else {
            throw SetupError("한녕 is not registered.")
        }
        let status = TISSelectInputSource(source)
        guard status == noErr else { throw SetupError("Input source selection failed: \(status)") }
        print("Selected: \(modeID)")
    case "--list-input-sources":
        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        print("Current: \(sourceProperty(current, kTISPropertyInputSourceID))")
        for source in sources() where [sourceID, modeID].contains(sourceProperty(source, kTISPropertyInputSourceID)) {
            print("한녕: \(sourceProperty(source, kTISPropertyInputSourceID)) \(sourceProperty(source, kTISPropertyLocalizedName))")
        }
    case "--verify-input-source":
        let matches = sources().filter { sourceProperty($0, kTISPropertyInputSourceID) == modeID }
        guard matches.count == 1 else {
            throw SetupError("Expected one 한녕 input source, found \(matches.count).")
        }
        let source = matches[0]
        guard try sourceFlag(source, kTISPropertyInputSourceIsEnabled) else {
            throw SetupError("한녕 is registered but is not enabled.")
        }
        guard try sourceFlag(source, kTISPropertyInputSourceIsSelectCapable) else {
            throw SetupError("한녕 is not selectable.")
        }
        print("Verified one enabled, selectable input source: \(modeID)")
    default: throw SetupError("Unknown setup command: \(command)")
    }
}

private struct SetupError: LocalizedError {
    let detail: String
    init(_ detail: String) { self.detail = detail }
    var errorDescription: String? { detail }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var server: IMKServer?
    private let secureInputSource = SecureInputSource()
    private let rightCommandSource = RightCommandSourceSelection(sourceID: sourceID)

    func applicationDidFinishLaunching(_ notification: Notification) {
        LegacyMigration.run()
        NativeInputEngine.shared.prepare()
        if let model = try? LocalModelService.personalState().modelID {
            TrainingDataRecorder.shared.start(appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "", modelID: model)
        }
        guard let connectionName = Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
              !connectionName.isEmpty else {
            Logger(subsystem: bundleID, category: "Lifecycle").error("InputMethodConnectionName is missing")
            return
        }
        server = IMKServer(name: connectionName, bundleIdentifier: bundleID)
        guard server != nil else {
            Logger(subsystem: bundleID, category: "Lifecycle").error("IMKServer initialization failed")
            DiagnosticLog.shared.record("app", ["state": "input-server-failed"])
            return
        }
        AppSupport.shared.prepareLaunch(arguments: CommandLine.arguments)
        migrateToInputMode(Logger(subsystem: bundleID, category: "Lifecycle"))
        InputSourceSetupGuide.shared.showIfNeeded()
        secureInputSource.start()
        rightCommandSource.start()
        AppUpdater.shared.start()
        Logger(subsystem: bundleID, category: "Lifecycle").notice("Input method server started")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Logger(subsystem: bundleID, category: "Lifecycle").notice("Application reopen received")
        AppSupport.shared.showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        secureInputSource.stop()
        rightCommandSource.stop()
        NativeInputEngine.shared.close()
        UsageStats.shared.flush()
        TrainingDataRecorder.shared.flush()
        DiagnosticLog.shared.record("app", ["state": "quit"])
        DiagnosticLog.shared.flush()
    }
}

@main
struct HannyeongApplication {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--verify-local-model" {
            let application = NSApplication.shared
            application.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    let local = try LocalModelService.client()
                    let info = try await local.prepare()
                    let candidates = try CandidateBuilder.candidates(for: "dkssud", includeSplits: true)
                    let decision = try await local.decide(raw: "dkssud", before: "", candidates: candidates)
                    print("Verified bundled local runtime: \(info.modelID), predicted=\(decision.predicted), API calls=0")
                    exit(0)
                } catch {
                    fputs("Local runtime verification failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
            application.run()
            return
        }
        if let argument = CommandLine.arguments.dropFirst().first,
           ["--register-input-source", "--select-input-source", "--list-input-sources", "--verify-input-source"].contains(argument) {
            do { try setupCommand(argument); exit(0) }
            catch { fputs("Error: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        let lifecycle = Logger(subsystem: bundleID, category: "Lifecycle")
        if let option = ServerLock.unknownOption(in: CommandLine.arguments) {
            lifecycle.error("Unknown option; not starting: \(option, privacy: .public)")
            fputs("Error: Unknown option: \(option)\n", stderr)
            exit(2)
        }
        let serverLock: ServerLock
        do {
            serverLock = try ServerLock.acquire(at: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Hannyeong/server.lock"))
        } catch {
            lifecycle.error("Input server not started: \(error.localizedDescription, privacy: .public)")
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        DiagnosticLog.shared.open()
        let version = Bundle.main.infoDictionary
        DiagnosticLog.shared.record("app", ["state": "started", "version": .system(version?["CFBundleShortVersionString"] as? String),
                                            "build": .system(version?["CFBundleVersion"] as? String)])
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        application.run()
        withExtendedLifetime((delegate, serverLock)) {}
    }
}
