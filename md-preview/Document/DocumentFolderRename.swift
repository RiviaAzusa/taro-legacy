import Foundation

/// Capture canonical paths while the source directory still exists. A watcher
/// on a child file does not necessarily receive its parent's rename event.
@MainActor
enum DocumentFolderRename {
    static func move<Session>(
        from source: URL, to destination: URL,
        sessions: [Session], fileURL: (Session) -> URL?,
        pins: PinnedTabsStore = .shared,
        state: ViewStateStore = .shared,
        didMove: (Session, URL, URL) -> Void
    ) throws {
        let directory = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let root = URL(fileURLWithPath: source.persistedPath, isDirectory: directory)
        var affected: [(Session, URL, URL)] = []
        for session in sessions {
            guard let file = fileURL(session) else { continue }
            let original = URL(fileURLWithPath: file.persistedPath, isDirectory: false)
            if !directory {
                if original.path == root.path { affected.append((session, original, destination)) }
                continue
            }
            guard let relative = WorkspaceFolderPath.relative(original, to: root) else { continue }
            affected.append((session, original, destination.appending(path: relative, directoryHint: .notDirectory)))
        }

        try FileManager.default.moveItem(at: source, to: destination)
        for (session, original, newURL) in affected {
            didMove(session, original, newURL)
        }
        pins.migrate(from: root, to: destination)
        if directory {
            state.migrateFolder(from: root, to: destination)
        } else {
            state.migrateDocument(from: root, to: destination)
        }
    }
}

extension ViewStateStore {
    // The store exposes individual document keys. Walk the moved files once,
    // including closed documents, without following directory symlinks.
    func migrateFolder(from old: URL, to new: URL) {
        guard let files = FileManager.default.enumerator(at: new, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let file as URL in files {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let relative = WorkspaceFolderPath.relative(file, to: new) else { continue }
            migrateDocument(from: old.appending(path: relative, directoryHint: .notDirectory), to: file)
        }
    }
}
