public enum HannyeongSourceID {
    public static let bundle = "com.yeop.inputmethod.Hannyeong"
    public static let mode = "com.yeop.inputmethod.Hannyeong.Korean"
    public static func normalized(_ id: String) -> String { id == mode ? bundle : id }
    public static func selectable(_ id: String) -> String { id == bundle ? mode : id }
}
