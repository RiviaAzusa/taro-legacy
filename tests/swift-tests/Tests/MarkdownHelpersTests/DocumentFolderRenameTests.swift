import XCTest
@testable import MarkdownHelpers

@MainActor
final class DocumentFolderRenameTests: XCTestCase {
    func testMoveRebindsDescendantsAcrossWindowsAndKeepsPinOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = root.appendingPathComponent("old", isDirectory: true)
        let new = root.appendingPathComponent("new", isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let store = PinnedTabsStore(defaults: defaults)
        let files = ["old/A.md", "old/sub/B.md", "old/sub/C.md", "old-other/D.md", "old/slot.md"]
        let urls = files.map { root.appending(path: $0, directoryHint: .notDirectory) }
        for url in urls {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        for i in [1, 4, 0] { store.toggle(urls[i]) }
        var open: [URL?] = Array(urls.prefix(4)) + [nil]
        let original = urls.map(\.persistedPath)
        try DocumentFolderRename.move(from: old, to: new, sessions: Array(open.indices),
                                      fileURL: { open[$0] }, pins: store) { i, source, destination in
            XCTAssertEqual(source.path, original[i])
            open[i] = destination
            store.migrate(from: source, to: destination)
        }
        let expected = ["sub/B.md", "slot.md", "A.md"].map { new.appending(path: $0).persistedPath }
        XCTAssertEqual(store.paths, expected)
        XCTAssertEqual(open[0]?.persistedPath, expected[2])
        XCTAssertEqual(open[1]?.persistedPath, expected[0])
        XCTAssertEqual(open[2]?.persistedPath, new.appending(path: "sub/C.md").persistedPath)
        XCTAssertEqual(open[3], urls[3])
        XCTAssertNil(open[4])
        XCTAssertEqual(open.compactMap { store.pinnedPath(for: $0) }.count, 2)
        XCTAssertThrowsError(try DocumentFolderRename.move(from: new, to: root, sessions: Array(open.indices),
                                                          fileURL: { open[$0] }, pins: store) { _, _, _ in
            XCTFail("Failed move changed a session")
        })
        XCTAssertEqual(store.paths, expected)
    }
}
