import Foundation

/// Capture canonical paths while the source directory still exists. A watcher
/// on a child file does not necessarily receive its parent's rename event.
@MainActor
enum DocumentFolderRename {
    static func move<Session>(
        from source: URL, to destination: URL,
        sessions: [Session], fileURL: (Session) -> URL?,
        pins: PinnedTabsStore = .shared,
        didMove: (Session, URL, URL) -> Void
    ) throws {
        let root = URL(fileURLWithPath: source.persistedPath, isDirectory: true)
        var affected: [(Session, URL, URL)] = []
        for session in sessions {
            guard let file = fileURL(session) else { continue }
            let original = URL(fileURLWithPath: file.persistedPath, isDirectory: false)
            guard let relative = WorkspaceFolderPath.relative(original, to: root) else { continue }
            affected.append((session, original, destination.appending(path: relative, directoryHint: .notDirectory)))
        }

        try FileManager.default.moveItem(at: source, to: destination)
        for (session, original, newURL) in affected {
            didMove(session, original, newURL)
        }
        pins.migrate(from: root, to: destination)
    }
}
