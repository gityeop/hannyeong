import AppKit

/// Games draw their own chat box: it takes IMK marked text but exposes no accessibility
/// text field, so direct input never finds a route there and passes the keys through as ABC.
/// These hosts compose through the IMK client instead.
@MainActor
enum MarkedTextHost {
    private static let bundleIDs: Set<String> = ["com.riotgames.LeagueofLegends.GameClient"]
    private static var categories: [String: Bool] = [:]

    static func contains(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        if bundleIDs.contains(bundleID) { return true }
        if let known = categories[bundleID] { return known }
        let category = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL
            .flatMap(Bundle.init(url:))?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        let game = isGameCategory(category)
        categories[bundleID] = game
        return game
    }

    nonisolated static func isGameCategory(_ category: String?) -> Bool {
        guard let category else { return false }
        return category == "public.app-category.games" || category.hasPrefix("public.app-category.") && category.hasSuffix("-games")
    }
}
