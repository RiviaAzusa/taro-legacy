import AppKit
import XCTest
@testable import MarkdownHelpers

@MainActor
final class DocumentTabLayoutTests: XCTestCase {
    func testInterruptedDragDoesNotCommitThePreviousTab() throws {
        _ = NSApplication.shared
        let bar = DocumentTabBar()
        let window = NSWindow(contentRect: bar.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = bar
        let items = ["A.md", "B.md"].map {
            DocumentTabBar.Item(id: .regular(UUID()), title: $0, edited: false, canPin: true)
        }
        bar.show(items, selected: items[0].id, alwaysVisible: true)
        bar.layoutSubtreeIfNeeded()
        let a = bar.buttons[0], b = bar.buttons[1]
        let host = try XCTUnwrap(a.superview)
        let original = a.frame
        var commits: [DocumentTab] = []
        bar.commitDrag = { id, target in
            commits.append(id)
            XCTAssertEqual(target, .regular(index: 0))
        }
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 18), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        a.mouseDown(with: try event(.leftMouseDown, 140))
        a.mouseDragged(with: try event(.leftMouseDragged, 20))
        XCTAssertTrue(a.superview === bar)
        b.mouseDown(with: try event(.leftMouseDown, 420))
        XCTAssertTrue(a.superview === host)
        XCTAssertNil(a.previewPinned)
        b.mouseDragged(with: try event(.leftMouseDragged, 120))
        a.mouseUp(with: try event(.leftMouseUp, 120))
        XCTAssertTrue(commits.isEmpty)
        b.mouseUp(with: try event(.leftMouseUp, 120))
        bar.layoutSubtreeIfNeeded()
        XCTAssertEqual(commits, [items[1].id])
        XCTAssertEqual(a.frame, original)

        bar.track(a, x: 20, start: 140)
        bar.track(b, x: 120, start: 420)
        XCTAssertTrue(a.superview === host)
        XCTAssertTrue(b.superview === bar)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertTrue(b.superview === host)
        bar.track(a, x: 20, start: 140)
        bar.show(items, selected: items[0].id, alwaysVisible: true)
        XCTAssertTrue(a.superview === host)
        bar.track(a, x: 20, start: 140)
        window.contentView = nil
        XCTAssertTrue(a.superview === host)
        XCTAssertEqual(commits, [items[1].id])
    }

    func testDragReservesVisualCenterAndSettlesClearOfNeighbors() {
        _ = NSApplication.shared
        let bar = DocumentTabBar()
        bar.setFrameSize(NSSize(width: 780, height: 36))
        let items = ["A", "B", "C", "计划", "Roadmap", "Notes"].enumerated().map { index, title in
            DocumentTabBar.Item(id: index < 3 ? .pinned("/" + title) : .regular(UUID()),
                                title: title, edited: false, canPin: true)
        }
        bar.show(items, selected: items[4].id, alwaysVisible: true)
        bar.layoutSubtreeIfNeeded()
        let button = bar.buttons[3]
        let original = button.convert(button.bounds, to: bar)
        var destination: DocumentTabBar.Destination?
        bar.commitDrag = { _, target in destination = target }
        for start in [156, original.minX + original.width * 0.1, original.maxX - original.width * 0.1] {
            for x in stride(from: 0, through: 780, by: 1) {
                bar.track(button, x: CGFloat(x), start: start)
                let pinned = x <= 107
                let origin: CGFloat = pinned ? 8 : 110
                let step: CGFloat = pinned ? 32 : 210
                let index = Int(floor((button.frame.midX - origin) / step))
                if x == 91 && start == 156 {
                    XCTAssertEqual(index, 2)
                    XCTAssertEqual(bar.buttons[2].frame.minX, 98)
                }
                bar.settleDrag()
                XCTAssertEqual(button.frame.midX, origin + (CGFloat(index) + 0.5) * step)
                for neighbor in bar.buttons where neighbor !== button {
                    let frame = neighbor.convert(neighbor.bounds, to: bar)
                    XCTAssertGreaterThanOrEqual(max(frame.minX - button.frame.maxX, button.frame.minX - frame.maxX), 4)
                }
                bar.finishDrag()
                XCTAssertEqual(destination, pinned ? .pinned(index: index) : .regular(index: index))
                bar.layoutSubtreeIfNeeded()
            }
        }
    }

    func testUnpinPreviewHasOpaqueBackingAndTracksGrabPoint() throws {
        _ = NSApplication.shared
        let bar = DocumentTabBar()
        let window = NSWindow(contentRect: bar.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = bar
        let pin = DocumentTabBar.Item(id: .pinned("/A"), title: "A", edited: false, canPin: true)
        let note = DocumentTabBar.Item(id: .regular(UUID()), title: "B", edited: false, canPin: true)
        bar.show([pin, note], selected: note.id, alwaysVisible: true)
        bar.layoutSubtreeIfNeeded()
        let button = bar.buttons[0]
        for (start, index) in [(12.8, 1), (35.2, 0)] {
            bar.track(button, x: 284, start: start)
            let bitmap = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds))
            button.cacheDisplay(in: button.bounds, to: bitmap)
            let pixel = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 4, y: bitmap.pixelsHigh / 2))
            XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 0.01)
            bar.settleDrag()
            XCTAssertEqual(button.frame.minX, CGFloat(10 + index * 276))
            bar.finishDrag()
            bar.layoutSubtreeIfNeeded()
            XCTAssertNil(button.previewPinned)
        }
    }

    func testEveryTabBarHitTargetRejectsWindowMovement() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 160),
                              styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.toolbar = NSToolbar(identifier: UUID().uuidString)
        window.contentView = NSView()
        let accessory = DocumentTabAccessory()
        defer { accessory.remove() }
        let bar = accessory.bar
        let items = [
            DocumentTabBar.Item(id: .pinned("/Pinned.md"), title: "Pinned.md", edited: false, canPin: true),
            DocumentTabBar.Item(id: .regular(UUID()), title: "A.md", edited: false, canPin: true),
            DocumentTabBar.Item(id: .regular(UUID()), title: "B.md", edited: false, canPin: true),
        ]
        bar.show(items, selected: items[1].id, alwaysVisible: true)
        accessory.install(in: window)
        window.contentView?.superview?.layoutSubtreeIfNeeded()

        func assertCannotMoveWindow(at point: NSPoint, _ label: String, line: UInt = #line) {
            let hit = bar.hitTest(point)
            XCTAssertNotNil(hit, label, line: line)
            XCTAssertEqual(hit?.mouseDownCanMoveWindow, false, label, line: line)
        }
        for button in bar.buttons {
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: bar)
            assertCannotMoveWindow(at: center, button.item.title)
            assertCannotMoveWindow(at: NSPoint(x: center.x, y: 1), "\(button.item.title) bottom margin")
            assertCannotMoveWindow(at: NSPoint(x: center.x, y: bar.bounds.height - 1), "\(button.item.title) top margin")
        }
        let a = bar.buttons[1].convert(bar.buttons[1].bounds, to: bar)
        let b = bar.buttons[2].convert(bar.buttons[2].bounds, to: bar)
        assertCannotMoveWindow(at: NSPoint(x: (a.maxX + b.minX) / 2, y: a.midY), "tab gap")
        assertCannotMoveWindow(at: NSPoint(x: 1, y: bar.bounds.midY), "left edge")
        assertCannotMoveWindow(at: NSPoint(x: bar.bounds.maxX - 1, y: bar.bounds.midY), "right edge")
        let plus = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSButton }.first)
        assertCannotMoveWindow(at: plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: bar), "plus")
    }

    func testReusedSelectedButtonDrawsSameTextInPaperAndDark() throws {
        _ = NSApplication.shared
        let previousColors = ThemeColorsSetting.current
        defer { ThemeColorsSetting.current = previousColors }
        let paper = try XCTUnwrap(ThemePreset.builtIn.first { $0.name == "Paper" })

        for scheme in ThemeColorScheme.allCases {
            ThemeColorsSetting.current = scheme == .light ? paper.setting : ThemeColorsSetting()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 36),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            let bar = DocumentTabBar()
            window.contentView = bar
            let items = ["A.md", "B.md"].map {
                DocumentTabBar.Item(id: .regular(UUID()), title: $0, edited: false, canPin: true)
            }
            bar.show(items, selected: items[0].id, alwaysVisible: true)
            bar.layoutSubtreeIfNeeded()
            let a = bar.buttons[0]
            let initial = try bitmap(for: a)
            assertTitlePixels(initial, scheme: scheme)

            bar.show(items, selected: items[1].id, alwaysVisible: true)
            bar.layoutSubtreeIfNeeded()
            XCTAssertTrue(bar.buttons[0] === a)
            bar.show(items, selected: items[0].id, alwaysVisible: true)
            bar.layoutSubtreeIfNeeded()
            XCTAssertTrue(bar.buttons[0] === a)
            let repeated = try bitmap(for: a)
            assertTitlePixels(repeated, scheme: scheme)
            XCTAssertEqual(initial.representation(using: .png, properties: [:]),
                           repeated.representation(using: .png, properties: [:]), scheme.rawValue)
        }
    }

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
        bar.track(button, x: 56, start: 200)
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

    private func bitmap(for button: TabButton) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: bitmap)
        return bitmap
    }

    private func assertTitlePixels(_ bitmap: NSBitmapImageRep, scheme: ThemeColorScheme,
                                   file: StaticString = #filePath, line: UInt = #line) {
        var count = 0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.alphaComponent > 0.9 else { continue }
                let channels = [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]
                if (scheme == .light && channels.allSatisfy { $0 < 0.35 })
                    || (scheme == .dark && channels.allSatisfy { $0 > 0.75 }) {
                    count += 1
                }
            }
        }
        XCTAssertGreaterThan(count, 10, "Missing crisp \(scheme.rawValue) title pixels", file: file, line: line)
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
