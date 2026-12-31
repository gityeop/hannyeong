import AppKit
import Carbon
import os

/// Observes system state only; secure text and keyboard events never enter this monitor.
@MainActor
final class DirectSecureInputSource: NSObject {
    private static let abc = "com.apple.keylayout.ABC"
    private let sourceID: String
    private let isSecure: @MainActor () -> Bool
    private let currentSource: @MainActor () -> String
    private let selectSource: @MainActor (String) throws -> Void
    private let asciiLayout: @MainActor () -> String?
    private let entering: @MainActor () -> Void
    private let restored: @MainActor () -> Void
    private let poll: @MainActor () -> Void
    private let now: @MainActor () -> TimeInterval
    private let logger = Logger(subsystem: "com.yeop.HannyeongInputRuntime", category: "SecureInput")
    private var timer: Timer?
    private var previousSource: String
    /// The enabled ASCII keyboard layout used while secure input is active. ABC can be disabled, so it is looked up per episode.
    private var ascii: String?
    private var secure = false
    private var restoreDirect = false
    private var exitCandidate: (source: String, since: TimeInterval)?
    /// How long the source and the secure exit must stay unchanged. Login and authentication windows
    /// release secure input for up to about 0.2 seconds before they turn it on again.
    private static let settlingTime: TimeInterval = 0.2
    /// A selection that is not seen applied yet. macOS can refuse one or apply it late.
    private var selection: (target: String, attempts: Int, last: TimeInterval)?
    private static let selectionAttempts = 3
    private static let selectionInterval: TimeInterval = 0.5

    init(sourceID: String, entering: @escaping @MainActor () -> Void,
         restored: @escaping @MainActor () -> Void = {},
         isSecure: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() },
         currentSource: @escaping @MainActor () -> String = DirectSecureInputSource.systemSource,
         selectSource: @escaping @MainActor (String) throws -> Void = DirectSecureInputSource.systemSelect,
         asciiLayout: @escaping @MainActor () -> String? = DirectSecureInputSource.systemASCIILayout,
         poll: @escaping @MainActor () -> Void = {},
         now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.sourceID = sourceID
        self.entering = entering
        self.restored = restored
        self.isSecure = isSecure
        self.currentSource = currentSource
        self.selectSource = selectSource
        self.asciiLayout = asciiLayout
        self.poll = poll
        self.now = now
        previousSource = currentSource()
    }

    func start() {
        let timer = Timer(timeInterval: 0.1, target: self, selector: #selector(check), userInfo: nil, repeats: true)
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        check()
        logger.notice("Secure input source monitor active")
    }

    func stop() { timer?.invalidate(); timer = nil }

    @objc func check() {
        poll()
        let enabled = isSecure()
        // The secure episode stays open while its exit settles. Other unchanged ticks do no source lookup.
        guard enabled != secure || exitCandidate != nil || selection != nil else { return }
        update(enabled: enabled, source: currentSource())
    }

    func sourceChanged() {
        update(enabled: isSecure(), source: currentSource())
    }

    func isTemporaryABC(_ source: String) -> Bool {
        secure && restoreDirect && source == ascii
    }

    var shouldObserveSudo: Bool { previousSource == sourceID || restoreDirect }

    private func update(enabled: Bool, source: String) {
        // Done, or asked for the other side of an episode that has turned around since.
        if let target = selection?.target, target == source || (target == sourceID) == enabled { selection = nil }
        if enabled {
            exitCandidate = nil
            if !secure {
                ascii = asciiLayout()
                restoreDirect = source == sourceID || (source == ascii && previousSource == sourceID)
                secure = true
                if restoreDirect { entering(); logger.notice("Secure input entered; remembering selected input source") }
            }
            guard source == sourceID else { selection = nil; return }
            if !restoreDirect { restoreDirect = true; entering() }
            guard let ascii else {
                logger.error("Secure input has no enabled ASCII keyboard layout; keeping the current source")
                DiagnosticLog.shared.record("secure-input-source", ["state": "no-english-layout"])
                return
            }
            if select(ascii) == .applied {
                logger.notice("Secure input source selected: \(ascii, privacy: .public)")
                DiagnosticLog.shared.record("secure-input-source", ["state": "switched-to-english-layout", "source": .system(ascii)])
            }
            return
        }
        let restore = secure && restoreDirect && (source == ascii || source == sourceID)
        if restore {
            // Login submission can briefly release secure input before its final
            // source change. Finish only after the source and secure exit are quiet.
            let time = now()
            guard let candidate = exitCandidate, candidate.source == source else {
                settle(source, since: time)
                return
            }
            guard time - candidate.since >= Self.settlingTime else { return }
            if source == ascii {
                switch select(sourceID) {
                case .applied: settle(sourceID, since: time)
                case .waiting: break
                case .gaveUp: finish(source)
                }
                return
            }
        }
        finish(source)
        if restore {
            restored()
            logger.notice("Secure input ended; input source restored")
            DiagnosticLog.shared.record("secure-input-source", ["state": "restored", "source": .system(source)])
        }
    }

    private func finish(_ source: String) {
        previousSource = source
        secure = false
        restoreDirect = false
        exitCandidate = nil
        ascii = nil
        selection = nil
    }

    private enum Selection { case applied, waiting, gaveUp }

    /// Asks for a source, and asks again while it is not applied. One failure must neither leave the
    /// English layout selected nor end the switching for later password fields.
    private func select(_ target: String) -> Selection {
        let time = now(), attempts = selection?.attempts ?? 0
        if let selection, time - selection.last < Self.selectionInterval { return .waiting }
        guard attempts < Self.selectionAttempts else {
            // The entry side is asked on every poll and says so once.
            if attempts == Self.selectionAttempts {
                selection = (target, attempts + 1, time)
                logger.error("Secure input source selection gave up: \(target, privacy: .public)")
                DiagnosticLog.shared.record("secure-input-source", ["state": "gave-up", "source": .system(target)])
            }
            return .gaveUp
        }
        selection = (target, attempts + 1, time)
        do { try selectSource(target) }
        catch {
            logger.error("Secure input source selection failed: \(String(describing: error), privacy: .public)")
            DiagnosticLog.shared.record("secure-input-source", ["state": "selection-failed", "source": .system(target), "error": .error(error)])
            return .waiting
        }
        guard currentSource() == target else { return .waiting }
        selection = nil
        return .applied
    }

    /// Checks again right when the settling time ends. The polls go on meanwhile to see secure input
    /// that resumes, but waiting for the next one would keep the English layout up to 0.1 seconds longer.
    private func settle(_ source: String, since time: TimeInterval) {
        exitCandidate = (source, time)
        guard self.timer != nil else { return }
        let timer = Timer(timeInterval: Self.settlingTime, target: self, selector: #selector(check), userInfo: nil, repeats: false)
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func systemSource() -> String {
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)!
        return HannyeongSourceID.normalized(Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String)
    }

    /// Prefers ABC, then the last used ASCII layout, then any enabled ASCII layout.
    private static func systemASCIILayout() -> String? {
        let filter = [kTISPropertyInputSourceType: kTISTypeKeyboardLayout!,
                      kTISPropertyInputSourceIsASCIICapable: true,
                      kTISPropertyInputSourceIsSelectCapable: true] as CFDictionary
        // A filter with no enabled match returns NULL, not an empty list.
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return nil }
        let ids = list.compactMap(id)
        if ids.contains(abc) { return abc }
        if let last = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let lastID = id(last), ids.contains(lastID) { return lastID }
        return ids.first
    }

    private static func id(_ source: TISInputSource) -> String? {
        guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    private static func systemSelect(_ id: String) throws {
        // Disabled or unknown IDs return NULL, not an empty list.
        guard let sources = TISCreateInputSourceList([kTISPropertyInputSourceID: HannyeongSourceID.selectable(id)] as CFDictionary, false)?
                .takeRetainedValue() as? [TISInputSource],
              let source = sources.first else {
            throw NSError(domain: "HannyeongDirect.SecureInput", code: -1, userInfo: [NSLocalizedDescriptionKey: "Input source unavailable: \(id)"])
        }
        let status = TISSelectInputSource(source)
        guard status == noErr else { throw NSError(domain: "HannyeongDirect.SecureInput", code: Int(status)) }
    }
}
