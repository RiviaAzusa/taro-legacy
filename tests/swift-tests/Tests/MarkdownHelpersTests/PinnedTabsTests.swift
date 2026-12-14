import XCTest
@testable import MarkdownHelpers

final class PinnedTabsTests: XCTestCase {
    func testBadge() {
        for (name, expected) in [("  🧑🏽‍💻 work", "🧑🏽‍💻"), ("📝 日记", "📝"), (" 架构设计", "架"),
                                 ("--readme", "R"), ("  123", "1"), ("---", "M"), ("#abc", "A")] {
            XCTAssertEqual(DocumentTab.badge(URL(fileURLWithPath: "/tmp/\(name).md")), expected)
        }
    }

    func testCloseAndNavigation() {
        let file = URL(fileURLWithPath: "/tmp/one.md")
        let pin = DocumentTab.pinned(file.path)
        let a = DocumentTab.regular(UUID()), b = DocumentTab.regular(UUID())
        let order = [pin, a, b]
        XCTAssertEqual(pin.closeAction(in: order), .select(a))
        XCTAssertEqual(pin.closeAction(in: [pin]), .closeWindow)
        XCTAssertEqual(a.closeAction(in: order), .closeTab)
        XCTAssertEqual(a.others(in: order, rightOnly: true), [b])
        XCTAssertEqual(b.others(in: order, rightOnly: false), [a])
        XCTAssertEqual(b.others(in: order, rightOnly: true), [])
        XCTAssertFalse(pin.requiresNewTab(current: file, target: URL(string: "file:///tmp/one.md#top")!))
        XCTAssertTrue(pin.requiresNewTab(current: file, target: URL(fileURLWithPath: "/tmp/two.md")))
    }

    @MainActor
    func testPersistenceAndFileLifecycle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = root.lastPathComponent
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let a = root.appendingPathComponent("a.md"), b = root.appendingPathComponent("b.md")
        let c = root.appendingPathComponent("c.md")
        try Data().write(to: a)
        try Data().write(to: b)
        defaults.set([a.path, a.path, b.path, c.path], forKey: "PinnedTabs")
        let store = PinnedTabsStore(defaults: defaults)
        XCTAssertEqual(store.paths, [a.persistedPath, b.persistedPath])
        store.move(b.persistedPath, to: a.persistedPath)
        try FileManager.default.moveItem(at: b, to: c)
        store.migrate(from: b, to: c)
        XCTAssertEqual(PinnedTabsStore(defaults: defaults).paths, [c.persistedPath, a.persistedPath])
        try FileManager.default.removeItem(at: a)
        XCTAssertEqual(PinnedTabsStore(defaults: defaults).paths, [c.persistedPath])
        store.remove(root)
        XCTAssertTrue(store.paths.isEmpty)
    }
}
