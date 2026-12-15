import AppKit
import XCTest
@testable import MarkdownHelpers

@MainActor
final class NavigatorDragTests: XCTestCase {
    func testMoveAndValidateOutlineRows() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        let key = "ProjectNavigator.RecentFolders"
        let recent = UserDefaults.standard.object(forKey: key)
        defer {
            UserDefaults.standard.set(recent, forKey: key)
            DocumentSession.all = []
            try? fm.removeItem(at: root)
        }
        let file = root.appending(path: "A.md")
        let target = root.appending(path: "Target", directoryHint: .isDirectory)
        let nested = root.appending(path: "Folder/sub", directoryHint: .isDirectory)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("saved".utf8).write(to: file)
        try Data().write(to: target.appending(path: "Z.md"))
        let session = DocumentSession()
        session.currentFileURL = file
        session.hasPendingEditorChanges = true
        DocumentSession.all = [session]
        let view = ProjectNavigatorView(frame: NSRect(x: 0, y: 0, width: 300, height: 500))
        view.setRoot(root)
        let outline = view.outlineView
        func row(_ name: String) throws -> FileNode {
            try XCTUnwrap((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? FileNode }
                .first { $0.displayName == name })
        }
        let source = try row("A.md")
        let folder = try row("Folder")
        let to = try row("Target")
        let top = try XCTUnwrap(view.dropTarget(for: nil))
        XCTAssertTrue(view.dropTarget(for: source) === top)
        XCTAssertNotNil(view.outlineView(outline, pasteboardWriterForItem: folder))
        let pending = FileNode(url: file, isDirectory: false, placeholderID: UUID())
        XCTAssertNil(view.outlineView(outline, pasteboardWriterForItem: pending))
        XCTAssertTrue(view.movable([pending], into: to).isEmpty)
        XCTAssertFalse(view.moveNodes([source], into: top))
        XCTAssertFalse(view.moveNodes([folder], into: folder))
        outline.expandItem(folder)
        let child = try row("sub")
        XCTAssertFalse(view.moveNodes([folder], into: child))
        XCTAssertEqual(view.movable([folder, child], into: to), [folder])
        func field(_ view: NSView) -> NSTextField? {
            if let text = view as? NSTextField, text.isEditable { return text }
            return view.subviews.lazy.compactMap(field).first
        }
        let filter = try XCTUnwrap(field(view.filterBar))
        filter.stringValue = "A"
        XCTAssertFalse(view.moveNodes([source], into: to))
        filter.stringValue = ""
        let destination = target.appending(path: "A.md")
        try Data("existing".utf8).write(to: destination)
        XCTAssertFalse(view.moveNodes([source], into: to))
        XCTAssertEqual(try Data(contentsOf: destination), Data("existing".utf8))
        try fm.removeItem(at: destination)
        outline.expandItem(to)
        XCTAssertTrue(view.moveNodes([source], into: to))
        XCTAssertEqual(session.currentFileURL?.persistedPath, destination.persistedPath)
        XCTAssertTrue(session.hasPendingEditorChanges)
        XCTAssertEqual(try Data(contentsOf: destination), Data("saved".utf8))
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(try row("A.md").url.persistedPath, destination.persistedPath)
        XCTAssertTrue(view.moveNodes([try row("Folder")], into: try row("Target")))
        XCTAssertTrue(fm.fileExists(atPath: target.appending(path: "Folder/sub").path))
        let movedFile = try row("A.md")
        XCTAssertTrue(view.dropTarget(for: movedFile) === (try row("Target")))
        XCTAssertTrue(view.moveNodes([movedFile, try row("Z.md")], into: top))
        XCTAssertEqual(session.currentFileURL?.persistedPath, file.persistedPath)
        XCTAssertTrue(fm.fileExists(atPath: root.appending(path: "Z.md").path))
        XCTAssertEqual(try row("A.md").url.persistedPath, file.persistedPath)
    }

    func testClosedDocumentStateAndOpenDraftFollowFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let old = root.appending(path: "old", directoryHint: .isDirectory)
        let new = root.appending(path: "new", directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let store = PinnedTabsStore(defaults: defaults)
        let state = ViewStateStore(fileURL: root.appending(path: "state.json"))
        try FileManager.default.createDirectory(at: old.appending(path: "sub"), withIntermediateDirectories: true)
        let file = old.appending(path: "sub/closed.md")
        let open = old.appending(path: "open.md")
        try Data().write(to: file)
        try Data().write(to: open)
        store.pin(file, at: 0)
        state.updateDocument(for: file) { $0.scrollY = 420; $0.collapsedHeadings = ["intro"] }
        let session = DocumentSession()
        session.currentFileURL = open
        session.hasPendingEditorChanges = true
        try DocumentFolderRename.move(from: old, to: new, sessions: [session], fileURL: \.currentFileURL,
                                      pins: store, state: state) { owner, original, url in
            owner.handleRename(to: url, originalURL: original)
        }
        XCTAssertEqual(session.currentFileURL?.path, new.appending(path: "open.md").path)
        XCTAssertTrue(session.hasPendingEditorChanges)
        let moved = new.appending(path: "sub/closed.md")
        XCTAssertTrue(store.contains(moved))
        XCTAssertNil(state.document(for: file))
        XCTAssertEqual(state.document(for: moved)?.scrollY, 420)
        XCTAssertEqual(state.document(for: moved)?.collapsedHeadings, ["intro"])
        state.flushSync()
    }
}
