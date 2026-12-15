import AppKit
import XCTest
@testable import MarkdownHelpers

@MainActor
final class DocumentTabLayoutTests: XCTestCase {
    func testDragSlotsAndPinLifecycle() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let store = PinnedTabsStore(defaults: defaults)
        let urls = ["A.md", "B.md", "C.md"].map { root.appending(path: $0) }
        for url in urls { try Data().write(to: url) }
        store.pin(urls[0], at: -1)
        store.pin(urls[1], at: 20)
        let pins = store.paths.map { DocumentTabBar.Item(id: .pinned($0), title: $0, edited: false, canPin: true) }
        let note = DocumentTabBar.Item(id: .regular(UUID()), title: "C.md", edited: false, canPin: true)
        let draft = DocumentTabBar.Item(id: .regular(UUID()), title: "Draft", edited: true, canPin: false)
        let bar = DocumentTabBar()
        bar.show(pins + [note, draft], selected: note.id, alwaysVisible: true)
        bar.layoutSubtreeIfNeeded()
        XCTAssertFalse(bar.subviews.contains { $0 is NSBox })
        var destination: DocumentTabBar.Destination?
        bar.commitDrag = { _, target in
            destination = target
            if case .pinned(let index) = target { store.pin(urls[2], at: index) }
        }
        let button = bar.buttons[2]
        let next = bar.buttons[3]
        bar.track(button, x: 550, start: 200)
        XCTAssertTrue(button.superview === bar)
        XCTAssertEqual(next.frame.minX, 2)
        bar.finishDrag()
        XCTAssertEqual(destination, .regular(index: 1))
        bar.layoutSubtreeIfNeeded()
        bar.track(button, x: 40, start: 200)
        XCTAssertEqual(button.frame.width, 28)
        XCTAssertEqual(bar.buttons[1].frame.minX, 66)
        bar.finishDrag()
        XCTAssertEqual(destination, .pinned(index: 1))
        XCTAssertEqual(store.paths, [urls[0], urls[2], urls[1]].map(\.persistedPath))
        store.pin(urls[1], at: 0)
        XCTAssertEqual(store.paths.first, urls[1].persistedPath)
        bar.show(pins + [draft], selected: draft.id, alwaysVisible: true)
        bar.layoutSubtreeIfNeeded()
        XCTAssertTrue(bar.buttons.last === next)
        bar.track(next, x: -40, start: 200)
        XCTAssertEqual(next.frame.minX, 78)
        XCTAssertGreaterThan(next.frame.width, 28)
        bar.finishDrag()
        XCTAssertEqual(destination, .regular(index: 0))
        bar.layoutSubtreeIfNeeded()
        let pin = bar.buttons[0]
        bar.track(pin, x: 540, start: 24)
        XCTAssertGreaterThan(pin.frame.width, 28)
        bar.finishDrag()
        XCTAssertEqual(destination, .regular(index: 1))
        var opened: (@MainActor () -> Void)?
        store.unpin(urls[0]) { opened = $0 }
        XCTAssertTrue(store.contains(urls[0]))
        try XCTUnwrap(opened)()
        XCTAssertFalse(store.contains(urls[0]))
    }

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
        let canvas = NSView()
        EditorOverlayLayout.installCanvas(canvas, in: editor.view)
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
            for view in [canvas, find] {
                XCTAssertEqual(view.convert(view.bounds, to: nil).maxY,
                               expectedTop, accuracy: 0.5, line: line)
            }
            let point = find.convert(NSPoint(x: find.bounds.maxX - 25, y: 14), to: nil)
            XCTAssertTrue(window.contentView?.hitTest(point)?.isDescendant(of: find) == true, line: line)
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
