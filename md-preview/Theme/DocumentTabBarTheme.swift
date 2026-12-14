import AppKit

enum DocumentTabBarTheme {
    static func capsuleTint(colors: ThemeColorsSetting, scheme: ThemeColorScheme) -> NSColor {
        colors.color(.codeBlockBackground, scheme) ?? ThemeColorsSetting.defaultColor(.codeBlockBackground, scheme)
    }
}
