/// 한녕 declares one input mode because the macOS input menu lists only input modes and keyboard
/// layouts; a modeless input method is dropped from the menu and its icon is not redrawn.
/// The rest of the app keeps using the bundle ID, and only TIS calls see the mode ID.
public enum HannyeongSourceID {
    public static let bundle = "com.yeop.inputmethod.Hannyeong"
    public static let mode = "com.yeop.inputmethod.Hannyeong.Korean"
    public static func normalized(_ id: String) -> String { id == mode ? bundle : id }
    public static func selectable(_ id: String) -> String { id == bundle ? mode : id }
}
