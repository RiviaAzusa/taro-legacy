import AppKit
import XCTest
@testable import MarkdownHelpers

@MainActor
final class DocumentTabLayoutTests: XCTestCase {
    func testTabVisibilityAndSwitchingLeaveChromeClickable() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .resizable, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.tabbingMode = .disallowed
        let toolbar = NSToolbar(identifier: UUID().uuidString)
        window.toolbar = toolbar
        let split = NSSplitViewController()
        let sidebar = DocumentPaneHost()
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 230
        side.canCollapse = true
        side.isCollapsed = true
        split.addSplitViewItem(side)
        let editor = NSViewController()
        editor.view = NSView()
        let slot = FormattingBarSlot()
        let canvas = NSView()
        EditorChromeLayout.install(in: editor.view, chrome: NSStackView(), slot: slot, editor: canvas)
        let button = NSButton(title: "Format", target: nil, action: nil)
        slot.host(button)
        let find = NSView()
        EditorOverlayLayout.pinFindOverlay(find, in: editor.view, above: canvas, topAnchorView: canvas)
        find.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let editorHost = DocumentPaneHost()
        editorHost.show(editor)
        split.addSplitViewItem(NSSplitViewItem(viewController: editorHost))
        let content = DocumentContentController(split: split)
        window.contentViewController = content
        let accessory = DocumentTabAccessory()
        let bar = accessory.bar
        let regular = DocumentTabBar.Item(id: .regular(UUID()), title: "Note", edited: false, canPin: true)
        let pin = DocumentTabBar.Item(id: .pinned("/Note.md"), title: "Note", edited: false, canPin: true)
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        let initialTop = window.contentLayoutRect.maxY
        func check(_ items: [DocumentTabBar.Item], always: Bool = false, visible: Bool = true,
                   line: UInt = #line) {
            bar.show(items, selected: items[0].id, alwaysVisible: always)
            accessory.install(in: window)
            frame.layoutSubtreeIfNeeded()
            let expectedTop = initialTop - (visible ? 36 : 0)
            XCTAssertEqual(window.contentLayoutRect.maxY, expectedTop, accuracy: 0.5, line: line)
            XCTAssertEqual(split.splitView.convert(split.splitView.bounds, to: nil).maxY,
                           window.frame.height, accuracy: 0.5, line: line)
            if visible {
                XCTAssertEqual(bar.convert(bar.bounds, to: nil).minY, expectedTop, accuracy: 0.5, line: line)
                XCTAssertEqual(bar.frame.height, 36, line: line)
            }
            XCTAssertEqual(slot.convert(slot.bounds, to: nil).maxY, expectedTop, accuracy: 0.5, line: line)
            for view in [canvas, find] {
                XCTAssertEqual(view.convert(view.bounds, to: nil).maxY,
                               expectedTop - FormattingBarMetrics.slotHeight, accuracy: 0.5, line: line)
            }
            let point = button.convert(NSPoint(x: button.bounds.maxX - 25, y: 14), to: nil)
            XCTAssertTrue(window.contentView?.hitTest(point)?.isDescendant(of: button) == true, line: line)
        }
        check([regular], visible: false)
        check([regular], always: true)
        check([regular], visible: false)
        check([pin])
        side.isCollapsed = false
        check([pin, regular])
        let other = NSViewController()
        other.view = NSView(frame: content.view.frame)
        let titlebar = window.titlebarAccessoryViewControllers
        editorHost.show(other)
        XCTAssertNil(editor.view.window)
        XCTAssertNil(editor.parent)
        XCTAssertTrue(other.view.window === window)
        editorHost.show(editor)
        XCTAssertTrue(window.toolbar === toolbar)
        XCTAssertTrue(window.contentViewController === content)
        XCTAssertTrue(split.splitViewItems.first === side)
        XCTAssertEqual(window.titlebarAccessoryViewControllers, titlebar)
        check([pin, regular])
        side.isCollapsed = true
        check([pin])
        accessory.remove()
    }

    func testSidebarSwitchOnlyReplacesHostedPane() {
        _ = NSApplication.shared
        let sidebar = DocumentPaneHost()
        let accessory = NSViewController()
        sidebar.addChild(accessory)
        let first = NSViewController()
        let second = NSViewController()
        first.view = NSView()
        second.view = NSView()
        for pane in [first, second, first, second] {
            sidebar.show(pane)
            XCTAssertEqual(sidebar.view.subviews, [pane.view])
            XCTAssertTrue(accessory.parent === sidebar)
            XCTAssertTrue(pane.parent === sidebar)
            XCTAssertEqual(sidebar.children.count, 2)
        }
        let detached = DocumentPaneHost()
        sidebar.show(first)
        detached.show(second)
        XCTAssertEqual(sidebar.view.subviews, [first.view])
        XCTAssertEqual(detached.view.subviews, [second.view])
        XCTAssertTrue(second.parent === detached)
    }
}
