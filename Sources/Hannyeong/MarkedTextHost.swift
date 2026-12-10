import AppKit

/// Games draw their own chat box, and Keynote, Pages and Numbers edit text on a canvas: both take
/// IMK marked text but expose no accessibility text field (iWork focuses a bare AXScrollArea),
/// so direct input never finds a route there and passes the keys through as ABC.
/// These hosts compose through the IMK client instead, without committed-text edits.
@MainActor
enum MarkedTextHost {
    private static let gameBundleIDs: Set<String> = ["com.riotgames.LeagueofLegends.GameClient"]
    private static let canvasEditorBundleIDs: Set<String> = [
        "com.apple.iWork.Keynote", "com.apple.iWork.Pages", "com.apple.iWork.Numbers",
        // The Creator Studio editions ("Pages Creator Studio.app") drop the iWork prefix.
        "com.apple.Keynote", "com.apple.Pages", "com.apple.Numbers",
    ]
    private static var categories: [String: Bool] = [:]

    static func contains(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        if gameBundleIDs.contains(bundleID) || canvasEditorBundleIDs.contains(bundleID) { return true }
        if let known = categories[bundleID] { return known }
        let category = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL
            .flatMap(Bundle.init(url:))?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        let game = isGameCategory(category)
        categories[bundleID] = game
        return game
    }

    /// Canvas editors span many lines and handle ⌥⌫/⌘⌫ themselves; only game chat boxes need them emulated.
    static func isCanvasEditor(_ bundleID: String?) -> Bool {
        bundleID.map(canvasEditorBundleIDs.contains) ?? false
    }

    nonisolated static func isGameCategory(_ category: String?) -> Bool {
        guard let category else { return false }
        return category == "public.app-category.games" || category.hasPrefix("public.app-category.") && category.hasSuffix("-games")
    }
}
