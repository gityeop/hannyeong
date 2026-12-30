import AppKit
import HannyeongInputRuntime

/// Games draw their own chat box, and Keynote, Pages and Numbers edit text on a canvas: both take
/// IMK marked text but expose no accessibility text field (iWork focuses a bare AXScrollArea),
/// so direct input never finds a route there and passes the keys through as ABC.
/// A System Settings pane field is edited in place by direct input until a replacement there is
/// not applied (`SettingsPane.editsInPlace`); after that it composes here.
/// iPhone Mirroring shows the iPhone's text field as a video frame (its focus is AXUnknown) and
/// hands the Mac's input client to the iPhone only while a field is being edited there.
/// Freeform edits its text boxes on a canvas like iWork's, with the same bare AXScrollArea focused.
/// These hosts compose through the IMK client instead, without committed-text edits.
@MainActor
enum MarkedTextHost {
    private static let gameBundleIDs: Set<String> = ["com.riotgames.LeagueofLegends.GameClient"]
    private static let canvasEditorBundleIDs: Set<String> = [
        "com.apple.iWork.Keynote", "com.apple.iWork.Pages", "com.apple.iWork.Numbers",
        // The Creator Studio editions ("Pages Creator Studio.app") drop the iWork prefix.
        "com.apple.Keynote", "com.apple.Pages", "com.apple.Numbers",
    ]
    private static let remoteScreenBundleIDs: Set<String> = ["com.apple.ScreenContinuity"]
    /// Kept apart from the canvas editors, whose words the typing record takes without a confirmed field.
    private static let boardBundleIDs: Set<String> = ["com.apple.freeform"]
    private enum Kind { case none, game, settingsPane }
    private static var kinds: [String: Kind] = [:]

    static func contains(_ bundleID: String?, bundleURL: (String) -> URL? = runningBundle) -> Bool {
        guard let bundleID else { return false }
        if gameBundleIDs.contains(bundleID) || canvasEditorBundleIDs.contains(bundleID) ||
            remoteScreenBundleIDs.contains(bundleID) || boardBundleIDs.contains(bundleID) { return true }
        switch kind(bundleID, bundleURL) {
        case .none: return false
        case .game: return true
        case .settingsPane: return !SettingsPane.editsInPlace
        }
    }

    /// iPhone Mirroring sends a click to the iPhone without telling the Mac's input client.
    static func missesClicks(_ bundleID: String?) -> Bool {
        bundleID.map(remoteScreenBundleIDs.contains) ?? false
    }

    /// Canvas editors span many lines and handle ⌥⌫/⌘⌫ themselves; only game chat boxes need them emulated.
    static func isCanvasEditor(_ bundleID: String?) -> Bool {
        bundleID.map(canvasEditorBundleIDs.contains) ?? false
    }

    /// A System Settings pane field is an ordinary text field that deletes words itself, and so is
    /// a field on the iPhone. Freeform's canvas deletes words itself too.
    static func deletesWords(_ bundleID: String?, bundleURL: (String) -> URL? = runningBundle) -> Bool {
        guard let bundleID else { return false }
        return canvasEditorBundleIDs.contains(bundleID) || remoteScreenBundleIDs.contains(bundleID) ||
            boardBundleIDs.contains(bundleID) || kind(bundleID, bundleURL) == .settingsPane
    }

    private static func kind(_ bundleID: String, _ bundleURL: (String) -> URL?) -> Kind {
        if let known = kinds[bundleID] { return known }
        let bundle = bundleURL(bundleID)
        let kind: Kind
        if SettingsPane.contains(bundle: bundle) { kind = .settingsPane }
        else {
            let category = bundle.flatMap(Bundle.init(url:))?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
            kind = isGameCategory(category) ? .game : .none
        }
        kinds[bundleID] = kind
        return kind
    }

    private nonisolated static func runningBundle(_ bundleID: String) -> URL? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL
    }

    nonisolated static func isGameCategory(_ category: String?) -> Bool {
        guard let category else { return false }
        return category == "public.app-category.games" || category.hasPrefix("public.app-category.") && category.hasSuffix("-games")
    }
}
