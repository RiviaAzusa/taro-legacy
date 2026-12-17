import WebKit

@MainActor
enum EditorWebConfiguration {
    private static let reportMissingTextExtractionSetter: Void = {
        NSLog("WebKit text extraction could not be disabled because _setTextExtractionEnabled: is unavailable.")
    }()

    static func make() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.writingToolsBehavior = .none
        disableTextExtraction(in: config.preferences)
        return config
    }

    static func disableTextExtraction(in preferences: NSObject) {
        let setter = NSSelectorFromString("_setTextExtractionEnabled:")
        guard preferences.responds(to: setter), let implementation = preferences.method(for: setter) else {
            _ = reportMissingTextExtractionSetter
            return
        }
        typealias SetEnabled = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
        unsafeBitCast(implementation, to: SetEnabled.self)(preferences, setter, false)
    }
}
