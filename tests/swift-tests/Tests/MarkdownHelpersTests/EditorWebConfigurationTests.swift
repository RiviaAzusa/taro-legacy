import WebKit
import XCTest
@testable import MarkdownHelpers

final class EditorWebConfigurationTests: XCTestCase {
    @MainActor
    func testEditorDisablesWritingTools() async {
        let view = WKWebView(frame: .zero, configuration: EditorWebConfiguration.make())
        XCTAssertEqual(view.configuration.writingToolsBehavior, .none)
    }

    @MainActor
    func testDisablesTextExtractionWhenSetterIsPresent() async {
        let preferences = TextExtractionPreferences()
        XCTAssertTrue(preferences.enabled)
        EditorWebConfiguration.disableTextExtraction(in: preferences)
        XCTAssertFalse(preferences.enabled)
    }

    @MainActor
    func testMissingSetterIsSafe() async {
        let preferences = NSObject()
        XCTAssertFalse(preferences.responds(to: NSSelectorFromString("_setTextExtractionEnabled:")))
        EditorWebConfiguration.disableTextExtraction(in: preferences)
    }

    @MainActor
    func testWebKitConfigurationDisablesTextExtractionWhenSupported() async throws {
        let preferences = EditorWebConfiguration.make().preferences
        let getter = NSSelectorFromString("_textExtractionEnabled")
        guard preferences.responds(to: getter),
              preferences.responds(to: NSSelectorFromString("_setTextExtractionEnabled:")) else {
            throw XCTSkip("WebKit does not expose the text extraction preference")
        }
        let implementation = try XCTUnwrap(preferences.method(for: getter))
        typealias IsEnabled = @convention(c) (AnyObject, Selector) -> ObjCBool
        XCTAssertFalse(unsafeBitCast(implementation, to: IsEnabled.self)(preferences, getter).boolValue)
    }
}

private final class TextExtractionPreferences: NSObject {
    private(set) var enabled = true

    @objc(_setTextExtractionEnabled:)
    func setEnabled(_ value: Bool) { enabled = value }
}
