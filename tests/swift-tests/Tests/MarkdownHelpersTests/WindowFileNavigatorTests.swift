import AppKit
import XCTest
@testable import MarkdownHelpers

@MainActor
final class WindowFileNavigatorTests: XCTestCase {
    private var root: URL!
    private var oldRecent: Any?
    private var oldMode: Any?

    override func setUp() async throws {
        _ = NSApplication.shared
        oldRecent = UserDefaults.standard.object(forKey: "ProjectNavigator.RecentFolders")
        oldMode = UserDefaults.standard.object(forKey: "Sidebar.Mode")
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(oldRecent, forKey: "ProjectNavigator.RecentFolders")
        UserDefaults.standard.set(oldMode, forKey: "Sidebar.Mode")
        try FileManager.default.removeItem(at: root)
    }

    private func file(_ path: String) throws -> URL {
        let url = root.appending(path: path).standardizedFileURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# \(path)".utf8).write(to: url)
        return url
    }

    private func row(_ url: URL, in tree: ProjectNavigatorView) throws -> Int {
        try XCTUnwrap((0..<tree.outlineView.numberOfRows).first {
            (tree.outlineView.item(atRow: $0) as? FileNode)?.url.standardizedFileURL == url.standardizedFileURL
        })
    }

    private func selected(in tree: ProjectNavigatorView) -> URL? {
        (tree.outlineView.item(atRow: tree.outlineView.selectedRow) as? FileNode)?.url.standardizedFileURL
    }

    func testSwitchingDocumentsPreservesWindowTreeAndRoutesOpenToActiveDocument() throws {
        let firstFile = try file("workspace/Folder/first.md")
        let otherFile = try file("elsewhere/pinned.md")
        let workspace = root.appending(path: "workspace").standardizedFileURL
        for index in 0..<50 { _ = try file("workspace/row-\(index).md") }
        let tree = ProjectNavigatorView()
        tree.setRoot(workspace)
        let first = SidebarViewController(navigator: tree)
        let second = SidebarViewController(navigator: tree)
        first.prepare(for: firstFile)
        second.prepare(for: otherFile)
        first.setMode(.files)
        second.setMode(.files)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = first
        first.attachNavigator(tree)
        first.view.layoutSubtreeIfNeeded()
        tree.revealFile(firstFile)
        let folder = try XCTUnwrap(tree.outlineView.item(atRow: 0) as? FileNode)
        XCTAssertTrue(tree.outlineView.isItemExpanded(folder))
        let browseFile = root.appending(path: "workspace/row-30.md").standardizedFileURL
        let browseRow = try row(browseFile, in: tree)
        tree.outlineView.selectRowIndexes([browseRow], byExtendingSelection: false)
        tree.outlineView.scrollRowToVisible(browseRow)
        let scroll = try XCTUnwrap(tree.outlineView.enclosingScrollView)
        let position = scroll.contentView.bounds.origin
        var firstOpened: [URL] = []
        var secondOpened: [URL] = []
        first.onSelectFile = { firstOpened.append($0) }
        second.onSelectFile = { secondOpened.append($0) }
        var returnedToSecond = false
        second.onReturnToDocument = { returnedToSecond = true }

        first.detachNavigator()
        window.contentViewController = second
        second.attachNavigator(tree)
        second.view.layoutSubtreeIfNeeded()
        tree.outlineView.returnToDocument?()
        XCTAssertTrue(returnedToSecond)
        XCTAssertEqual(tree.rootURL, workspace)
        XCTAssertEqual(selected(in: tree), browseFile)
        XCTAssertTrue(tree.outlineView.isItemExpanded(folder))
        XCTAssertEqual(scroll.contentView.bounds.origin, position)
        second.focusRows(returnToDocument: {})
        tree.outlineView.onActivateRow?(browseRow)
        XCTAssertEqual(secondOpened.map(\.standardizedFileURL), [browseFile])
        XCTAssertTrue(firstOpened.isEmpty)
        XCTAssertTrue(window.firstResponder === tree.outlineView)

        // Background document events cannot move the active navigator.
        first.prepare(for: try file("third/background.md"))
        first.setCurrentPendingDocument(UUID())
        first.openFileClosed()
        XCTAssertEqual(selected(in: tree), browseFile)
        XCTAssertEqual(tree.rootURL, workspace)
        XCTAssertEqual(scroll.contentView.bounds.origin, position)

        // The locate button uses the active document, including one outside the workspace.
        XCTAssertTrue(tree.revealButton.isEnabled)
        tree.revealButton.performClick(nil)
        XCTAssertEqual(tree.rootURL, otherFile.deletingLastPathComponent())
        XCTAssertEqual(selected(in: tree), otherFile)
        second.prepare(for: nil)
        XCTAssertFalse(tree.revealButton.isEnabled)
        window.contentViewController = nil
    }

    func testExplicitLocateExpandsCurrentWorkspaceWithoutChangingRoot() throws {
        let url = try file("Folder/nested/document.md")
        let tree = ProjectNavigatorView()
        tree.setRoot(root)
        tree.setCurrentFile(url)
        XCTAssertEqual(tree.outlineView.numberOfRows, 1)
        XCTAssertEqual(tree.outlineView.selectedRow, -1)
        tree.revealFile(url)
        XCTAssertEqual(tree.rootURL, root)
        XCTAssertEqual(selected(in: tree), url)
        tree.setCurrentFile(nil)
        XCTAssertEqual(selected(in: tree), url)
    }

    func testDeletionSelectsNextThenPreviousAndKeepsTreeFocus() throws {
        let files = try ["A.md", "B.md", "C.md"].map(file)
        let tree = ProjectNavigatorView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let window = NSWindow(contentRect: tree.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = tree
        tree.setRoot(root)
        tree.outlineView.selectRowIndexes([try row(files[1], in: tree)], byExtendingSelection: false)
        XCTAssertTrue(window.makeFirstResponder(tree.outlineView))
        for (removed, expected) in [(files[1], files[2]), (files[2], files[0])] {
            let neighbors = tree.neighborsAfterRemoving(removed)
            try FileManager.default.removeItem(at: removed)
            tree.didTrash(removed, neighbors: neighbors, focusTree: true)
            XCTAssertEqual(selected(in: tree), expected)
            XCTAssertTrue(window.firstResponder === tree.outlineView)
        }
        let neighbors = tree.neighborsAfterRemoving(files[0])
        try FileManager.default.removeItem(at: files[0])
        tree.didTrash(files[0], neighbors: neighbors, focusTree: true)
        XCTAssertEqual(tree.outlineView.selectedRow, -1)
        XCTAssertTrue(window.firstResponder === tree.outlineView)
        window.contentView = nil
    }

    func testDeletingExpandedFolderSkipsItsDescendants() throws {
        let nested = try file("Folder/child.md")
        let next = try file("Z.md")
        let tree = ProjectNavigatorView()
        tree.setRoot(root)
        tree.revealFile(nested)
        let folder = nested.deletingLastPathComponent()
        XCTAssertEqual(tree.neighborsAfterRemoving(folder).map(\.standardizedFileURL), [next])
    }

    func testEachDocumentKeepsItsOwnOutline() throws {
        let tree = ProjectNavigatorView()
        let first = SidebarViewController(navigator: tree)
        let second = SidebarViewController(navigator: tree)
        first.prepare(for: try file("a.md"))
        second.prepare(for: try file("b.md"))
        first.refreshOutline(outline: MarkdownTOC.parse("# Alpha"), fileName: "a.md")
        second.refreshOutline(outline: MarkdownTOC.parse("# Beta"), fileName: "b.md")
        func outline(in view: NSView) -> NSOutlineView? {
            if let outline = view as? NSOutlineView { return outline }
            return view.subviews.lazy.compactMap { outline(in: $0) }.first
        }
        let a = try XCTUnwrap(outline(in: first.view))
        let b = try XCTUnwrap(outline(in: second.view))
        XCTAssertEqual((a.item(atRow: 1) as? TOCNode)?.title, "Alpha")
        XCTAssertEqual((b.item(atRow: 1) as? TOCNode)?.title, "Beta")
    }

    func testTabMenuOffersLocateForSavedAndPinnedDocuments() {
        let bar = DocumentTabBar()
        for (id, saved) in [(DocumentTab.regular(UUID()), true), (.pinned("/tmp/pinned.md"), true), (.regular(UUID()), false)] {
            let item = DocumentTabBar.Item(id: id, title: "file", edited: false, canPin: saved)
            let menu = bar.menu(for: item)
            let action = menu.items.last
            XCTAssertEqual((action?.representedObject as? (DocumentTab, DocumentTabBar.Action))?.1, .reveal)
            XCTAssertTrue(menu.items[menu.items.count - 2].isSeparatorItem)
            XCTAssertEqual(action?.isEnabled, saved)
        }
    }
}
