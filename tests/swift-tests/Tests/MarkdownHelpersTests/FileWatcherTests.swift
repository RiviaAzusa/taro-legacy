import XCTest

@testable import MarkdownHelpers

/// Runs the real watcher against a temporary file: a save that deletes the
/// file and writes it again later must re-arm the watcher (#615).
@MainActor
final class FileWatcherTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileWatcherTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("note.md")
        try "# v1\n".write(to: fileURL, atomically: false, encoding: .utf8)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testReloadsAfterFileIsDeletedAndRecreatedLater() async throws {
        var changes = 0
        let watcher = FileWatcher(url: fileURL) { changes += 1 }
        defer { watcher.cancel() }

        try FileManager.default.removeItem(at: fileURL)
        // The old watcher gave up after one failed try.
        try await waitUntil { watcher.failedReopenCount >= 2 }
        XCTAssertEqual(changes, 0)

        try "# v2\n".write(to: fileURL, atomically: false, encoding: .utf8)
        try await waitUntil { changes > 0 }
        let afterRecreate = changes

        // The watcher is armed on the new file: a later in-place write reloads.
        try "# v3\n".write(to: fileURL, atomically: false, encoding: .utf8)
        try await waitUntil { changes > afterRecreate }
    }

    func testAtomicReplacementBurstRearmsOnLatestInode() async throws {
        let file = try XCTUnwrap(fileURL)
        var observed: String?
        let watcher = FileWatcher(url: file) {
            observed = try? String(contentsOf: file, encoding: .utf8)
        }
        defer { watcher.cancel() }

        for version in 2...10 {
            try "# v\(version)\n".write(to: fileURL, atomically: true, encoding: .utf8)
        }
        try await waitUntil { observed == "# v10\n" }
        try "# v11\n".write(to: fileURL, atomically: false, encoding: .utf8)
        try await waitUntil { observed == "# v11\n" }
    }

    func testFollowsFileThroughConsecutiveRenames() async throws {
        let first = directory.appendingPathComponent("first.md")
        let final = directory.appendingPathComponent("final.md")
        let watcher = FileWatcher(url: fileURL) {}
        defer { watcher.cancel() }
        var moved: URL?
        watcher.onRename = { moved = $0 }

        try FileManager.default.moveItem(at: fileURL, to: first)
        // A later move must be resolved from the still-open descriptor.
        try await Task.sleep(for: .milliseconds(50))
        try FileManager.default.moveItem(at: first, to: final)
        try await waitUntil { moved != nil }
        XCTAssertEqual(moved?.standardizedFileURL.resolvingSymlinksInPath(), final.resolvingSymlinksInPath())
    }

    func testUnopenedPinFollowsRenameAndDisappearsAfterDeletion() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PinnedTabsStore(defaults: defaults)
        store.toggle(directory)
        XCTAssertTrue(store.paths.isEmpty)
        store.toggle(fileURL)
        let target = directory.appendingPathComponent("moved.md")
        try FileManager.default.moveItem(at: fileURL, to: target)
        try await waitUntil { store.contains(target) }
        XCTAssertEqual(store.paths, [target.persistedPath])
        try FileManager.default.removeItem(at: target)
        try await waitUntil { store.paths.isEmpty }
        XCTAssertEqual(defaults.stringArray(forKey: "PinnedTabs"), [])
    }

    func testCancelStopsPendingRetries() async throws {
        var changes = 0
        let watcher = FileWatcher(url: fileURL) { changes += 1 }

        try FileManager.default.removeItem(at: fileURL)
        try await waitUntil { watcher.failedReopenCount >= 1 }
        watcher.cancel()

        // A leaked retry would reopen the recreated file.
        try "# v2\n".write(to: fileURL, atomically: false, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(changes, 0)
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                return XCTFail("condition not met within \(timeout)")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
