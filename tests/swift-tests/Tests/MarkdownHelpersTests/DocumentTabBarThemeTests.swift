import AppKit
import XCTest
@testable import MarkdownHelpers
@MainActor
final class DocumentTabBarThemeTests: XCTestCase {
    func testCapsuleTintFallsBackToTheDefaultSurface() {
        var colors = ThemeColorsSetting()
        colors.setHex("#FBF6E8", .windowBackground, .light)
        XCTAssertEqual(DocumentTabBarTheme.capsuleTint(colors: colors, scheme: .light),
                       ThemeColorsSetting.defaultColor(.codeBlockBackground, .light))
        colors.setHex("#F6EDDB", .codeBlockBackground, .light)
        XCTAssertEqual(DocumentTabBarTheme.capsuleTint(colors: colors, scheme: .light),
                       ThemeColorsSetting.color(fromHex: "#F6EDDB"))
    }

    func testBarLayoutActionsAndMenus() throws {
        _ = NSApplication.shared
        let bar = DocumentTabBar()
        let pin = DocumentTabBar.Item(id: .pinned("/📝 Diary.md"), title: "Diary", edited: false, canPin: true)
        let other = DocumentTabBar.Item(id: .pinned("/二.md"), title: "二", edited: true, canPin: true)
        let draft = DocumentTabBar.Item(id: .regular(UUID()), title: "Draft", edited: true, canPin: false)
        bar.show([draft], selected: draft.id, alwaysVisible: false)
        XCTAssertTrue(bar.isHidden)
        bar.show([draft], selected: draft.id, alwaysVisible: true)
        XCTAssertFalse(bar.isHidden)
        bar.show([pin], selected: pin.id, alwaysVisible: false)
        XCTAssertFalse(bar.isHidden)
        bar.show([pin, other, draft], selected: pin.id, alwaysVisible: false)
        bar.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(bar.buttons.first)
        XCTAssertEqual(button.frame.size, NSSize(width: 28, height: 28))
        XCTAssertEqual(button.layer?.cornerRadius, 14)
        XCTAssertNil(button.toolTip)
        XCTAssertTrue(button.subviews.isEmpty)
        let pinMenu = bar.menu(for: pin)
        XCTAssertEqual(pinMenu.items.count, 4)
        var action: DocumentTabBar.Action?
        bar.perform = { id, choice in
            XCTAssertEqual(id, pin.id)
            action = choice
        }
        pinMenu.performActionForItem(at: 0)
        XCTAssertEqual(action, .unpin)
        let menu = bar.menu(for: draft)
        for action in [DocumentTabBar.Action.reveal, .pin, .others, .right] {
            let entry = try XCTUnwrap(menu.items.first {
                ($0.representedObject as? (DocumentTab, DocumentTabBar.Action))?.1 == action
            })
            XCTAssertFalse(entry.isEnabled)
        }
        var clicked: DocumentTab?
        bar.select = { clicked = $0 }
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertEqual(clicked, pin.id)
        var moves: [DocumentTab] = []
        bar.move = { moves += [$0, $1] }
        bar.reorder(pin.id, over: draft.id)
        XCTAssertTrue(moves.isEmpty)
        let second = bar.buttons[1]
        func event(_ type: NSEvent.EventType, at tab: TabButton) throws -> NSEvent {
            let point = tab.convert(NSPoint(x: 14, y: 14), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        second.mouseDown(with: try event(.leftMouseDown, at: second))
        second.mouseDragged(with: try event(.leftMouseDragged, at: button))
        second.mouseUp(with: try event(.leftMouseUp, at: button))
        XCTAssertEqual(moves, [other.id, pin.id])
        bar.show([other, pin, draft], selected: other.id, alwaysVisible: false)
        XCTAssertEqual(bar.buttons.first?.accessibilityValue() as? Bool, true)
        XCTAssertEqual(bar.buttons.last?.accessibilityValue() as? Bool, false)
    }
}
