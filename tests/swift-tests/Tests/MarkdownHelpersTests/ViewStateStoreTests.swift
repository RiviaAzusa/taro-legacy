import Foundation
import XCTest
@testable import MarkdownHelpers

final class ViewStateStoreTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    @MainActor
    func testRoundTripThroughSymlinkAndRename() throws {
        let directory = try makeDirectory()
        let file = directory.appending(path: "original.md")
        let alias = directory.appending(path: "alias.md")
        let moved = directory.appending(path: "moved.md")
        try Data().write(to: file)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        let stateURL = directory.appending(path: "support/view-state.json")
        let store = ViewStateStore(fileURL: stateURL)
        store.updateDocument(for: alias) {
            $0.scrollY = 240
            $0.codeWrapOverrides = ["12345678#0": false]
            $0.collapsedHeadings = ["L1:Heading#0"]
            $0.foldedHeadings = ["L2:B#1", "L1:A#0", "L2:B#1"]
        }
        store.setFolder("one", expanded: true, for: directory)
        store.setFolder("one/two", expanded: true, for: directory)
        store.flushSync()

        let reopened = ViewStateStore(fileURL: stateURL)
        XCTAssertEqual(reopened.document(for: file)?.scrollY, 240)
        XCTAssertEqual(reopened.expandedFolders(for: directory), ["one", "one/two"])

        try FileManager.default.moveItem(at: file, to: moved)
        reopened.migrateDocument(from: file, to: moved)
        reopened.migrateDocument(from: file, to: moved)
        reopened.flushSync()
        let migrated = ViewStateStore(fileURL: stateURL)
        XCTAssertNil(migrated.document(for: file))
        XCTAssertEqual(migrated.document(for: moved)?.scrollY, 240)
        XCTAssertEqual(migrated.document(for: moved)?.codeWrapOverrides, ["12345678#0": false])
        XCTAssertEqual(migrated.document(for: moved)?.foldedHeadings, ["L1:A#0", "L2:B#1"])
        XCTAssertEqual(migrated.document(for: moved)?.collapsedHeadings, ["L1:Heading#0"])
    }

    @MainActor
    func testSparseDeletion() throws {
        let directory = try makeDirectory()
        let file = directory.appending(path: "notes.md")
        let stateURL = directory.appending(path: "view-state.json")
        let store = ViewStateStore(fileURL: stateURL)
        store.updateDocument(for: file) { $0.scrollY = 20 }
        store.updateDocument(for: file) {
            $0.scrollY = 19
            $0.codeWrapOverrides = [:]
            $0.collapsedHeadings = []
            $0.foldedHeadings = []
        }
        store.setFolder("folder", expanded: true, for: directory)
        store.setFolder("folder", expanded: false, for: directory)
        store.flushSync()
        let persisted = try JSONDecoder().decode(PersistedViewState.self, from: Data(contentsOf: stateURL))
        XCTAssertTrue(persisted.documents.isEmpty)
        XCTAssertTrue(persisted.workspaces.isEmpty)
    }

    @MainActor
    func testReadsRefreshLRUAtBothCapacityLimits() throws {
        let directory = try makeDirectory()
        let stateURL = directory.appending(path: "view-state.json")
        let store = ViewStateStore(fileURL: stateURL)
        for index in 0..<500 {
            store.updateDocument(for: directory.appending(path: "doc-\(index).md")) { $0.scrollY = 100 }
        }
        for index in 0..<100 {
            store.setFolder("folder", expanded: true, for: directory.appending(path: "workspace-\(index)"))
        }
        XCTAssertNotNil(store.document(for: directory.appending(path: "doc-0.md")))
        XCTAssertEqual(store.expandedFolders(for: directory.appending(path: "workspace-0")), ["folder"])
        store.updateDocument(for: directory.appending(path: "doc-500.md")) { $0.scrollY = 100 }
        store.setFolder("folder", expanded: true, for: directory.appending(path: "workspace-100"))
        store.flushSync()
        let persisted = try JSONDecoder().decode(PersistedViewState.self, from: Data(contentsOf: stateURL))
        XCTAssertEqual(persisted.documents.count, 500)
        XCTAssertEqual(persisted.workspaces.count, 100)
        XCTAssertNotNil(persisted.documents[directory.appending(path: "doc-0.md").persistedPath])
        XCTAssertNil(persisted.documents[directory.appending(path: "doc-1.md").persistedPath])
        XCTAssertNotNil(persisted.workspaces[directory.appending(path: "workspace-0").persistedPath])
        XCTAssertNil(persisted.workspaces[directory.appending(path: "workspace-1").persistedPath])
    }

    @MainActor
    func testRecoversFromMalformedFileAndDebouncesWrites() async throws {
        let directory = try makeDirectory()
        let stateURL = directory.appending(path: "view-state.json")
        let invalid = Data("invalid".utf8)
        try invalid.write(to: stateURL)
        let store = ViewStateStore(fileURL: stateURL)
        let file = directory.appending(path: "notes.md")
        XCTAssertNil(store.document(for: file))
        store.updateDocument(for: file) { $0.scrollY = 30 }
        store.updateDocument(for: file) { $0.scrollY = 60 }
        XCTAssertEqual(try Data(contentsOf: stateURL), invalid)

        let deadline = Date().addingTimeInterval(3)
        while try Data(contentsOf: stateURL) == invalid, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let persisted = try JSONDecoder().decode(PersistedViewState.self, from: Data(contentsOf: stateURL))
        XCTAssertEqual(persisted.documents.values.first?.scrollY, 60)
    }

    @MainActor
    func testReadsDoNotWriteAndNewerVersionIsPreserved() throws {
        let directory = try makeDirectory()
        let stateURL = directory.appending(path: "view-state.json")
        let file = directory.appending(path: "notes.md")
        let store = ViewStateStore(fileURL: stateURL)
        store.updateDocument(for: file) { $0.scrollY = 40 }
        store.setFolder("folder", expanded: true, for: directory)
        store.flushSync()
        let baseline = try Data(contentsOf: stateURL)
        XCTAssertEqual(store.document(for: file)?.scrollY, 40)
        XCTAssertEqual(store.expandedFolders(for: directory), ["folder"])
        store.flushSync()
        XCTAssertEqual(try Data(contentsOf: stateURL), baseline)

        let newer = Data(#"{"version":2,"newSchema":true}"#.utf8)
        try newer.write(to: stateURL)
        let reopened = ViewStateStore(fileURL: stateURL)
        reopened.updateDocument(for: file) { $0.scrollY = 80 }
        reopened.flushSync()
        XCTAssertEqual(try Data(contentsOf: stateURL), newer)
    }

}
