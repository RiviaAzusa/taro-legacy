import Foundation

nonisolated struct PersistedViewState: Codable, Equatable, Sendable {
    var version = 1
    var documents: [String: DocumentViewState] = [:]
    var workspaces: [String: WorkspaceViewState] = [:]
}

nonisolated struct DocumentViewState: Codable, Equatable, Sendable {
    var lastAccessedAt: TimeInterval = 0
    var scrollY: Double?
    var position: ReadingPosition?
    var codeWrapOverrides: [String: Bool]?
    var foldedHeadings: [String]?
    var collapsedHeadings: [String]?

    mutating func compact() -> Bool {
        if let y = scrollY, !y.isFinite || y < 20 { scrollY = nil }
        if scrollY == nil { position = nil }
        if codeWrapOverrides?.isEmpty == true { codeWrapOverrides = nil }
        if let headings = foldedHeadings {
            foldedHeadings = headings.isEmpty ? nil : Set(headings).sorted()
        }
        if let headings = collapsedHeadings {
            collapsedHeadings = headings.isEmpty ? nil : Set(headings).sorted()
        }
        return scrollY == nil && codeWrapOverrides == nil && collapsedHeadings == nil && foldedHeadings == nil
    }
}

nonisolated struct WorkspaceViewState: Codable, Equatable, Sendable {
    var lastAccessedAt: TimeInterval
    var expandedFolders: [String]
}

@MainActor
final class ViewStateStore {
    static let shared = ViewStateStore(fileURL: FileManager.default.urls(for: .applicationSupportDirectory,
                                                                      in: .userDomainMask)[0]
        .appending(path: "Taro/view-state.json"))

    private struct Header: Decodable {
        let version: Int
    }

    private let fileURL: URL
    private var state = PersistedViewState()
    private var isReadOnly = false
    private var pendingWrite: DispatchWorkItem?
    private var needsWrite = false

    init(fileURL: URL) {
        self.fileURL = fileURL
        read()
    }

    func document(for url: URL) -> DocumentViewState? {
        let key = url.persistedPath
        guard state.documents[key] != nil else { return nil }
        state.documents[key]?.lastAccessedAt = Date.timeIntervalSinceReferenceDate
        return state.documents[key]
    }

    func updateDocument(for url: URL, _ update: (inout DocumentViewState) -> Void) {
        let key = url.persistedPath
        let previous = state.documents[key]
        var document = previous ?? DocumentViewState()
        update(&document)
        if document.compact() {
            guard previous != nil else { return }
            state.documents.removeValue(forKey: key)
        } else {
            guard document != previous else { return }
            document.lastAccessedAt = Date.timeIntervalSinceReferenceDate
            state.documents[key] = document
            Self.trim(&state.documents, to: 500, by: \.lastAccessedAt)
        }
        scheduleWrite()
    }

    func migrateDocument(from oldURL: URL, to newURL: URL) {
        let oldKey = oldURL.persistedPath
        let newKey = newURL.persistedPath
        guard oldKey != newKey, var document = state.documents.removeValue(forKey: oldKey) else { return }
        if let destination = state.documents[newKey] {
            if document.scrollY == nil {
                document.scrollY = destination.scrollY
                document.position = destination.position
            }
            document.codeWrapOverrides = document.codeWrapOverrides ?? destination.codeWrapOverrides
            document.foldedHeadings = document.foldedHeadings ?? destination.foldedHeadings
            document.collapsedHeadings = document.collapsedHeadings ?? destination.collapsedHeadings
        }
        document.lastAccessedAt = Date.timeIntervalSinceReferenceDate
        state.documents[newKey] = document
        scheduleWrite()
    }

    func expandedFolders(for root: URL) -> [String] {
        let key = root.persistedPath
        state.workspaces[key]?.lastAccessedAt = Date.timeIntervalSinceReferenceDate
        return state.workspaces[key]?.expandedFolders ?? []
    }

    func setFolder(_ relativePath: String, expanded: Bool, for root: URL) {
        let key = root.persistedPath
        var folders = Set(state.workspaces[key]?.expandedFolders ?? [])
        let changed = expanded ? folders.insert(relativePath).inserted : folders.remove(relativePath) != nil
        guard changed else { return }
        if folders.isEmpty {
            state.workspaces.removeValue(forKey: key)
        } else {
            state.workspaces[key] = WorkspaceViewState(lastAccessedAt: Date.timeIntervalSinceReferenceDate,
                                                      expandedFolders: folders.sorted())
            Self.trim(&state.workspaces, to: 100, by: \.lastAccessedAt)
        }
        scheduleWrite()
    }

    func flushSync() {
        pendingWrite?.cancel()
        pendingWrite = nil
        write()
    }

    private func read() {
        let decoder = JSONDecoder()
        guard let data = try? Data(contentsOf: fileURL),
              let header = try? decoder.decode(Header.self, from: data) else { return }
        guard header.version == 1 else {
            isReadOnly = true
            return
        }
        guard var saved = try? decoder.decode(PersistedViewState.self, from: data) else { return }
        saved.documents = saved.documents.compactMapValues { original in
            var document = original
            return document.compact() ? nil : document
        }
        saved.workspaces = saved.workspaces.filter { !$0.value.expandedFolders.isEmpty }
        Self.trim(&saved.documents, to: 500, by: \.lastAccessedAt)
        Self.trim(&saved.workspaces, to: 100, by: \.lastAccessedAt)
        state = saved
    }

    private static func trim<Value>(_ entries: inout [String: Value], to limit: Int,
                                    by access: KeyPath<Value, TimeInterval>) {
        guard entries.count > limit else { return }
        let oldest = entries.sorted {
            let (left, right) = ($0.value[keyPath: access], $1.value[keyPath: access])
            return left == right ? $0.key < $1.key : left < right
        }
        for entry in oldest.prefix(entries.count - limit) {
            entries.removeValue(forKey: entry.key)
        }
    }

    private func scheduleWrite() {
        needsWrite = true
        pendingWrite?.cancel()
        let write = DispatchWorkItem { [weak self] in
            self?.pendingWrite = nil
            self?.write()
        }
        pendingWrite = write
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: write)
    }

    private func write() {
        guard needsWrite, !isReadOnly else { return }
        do {
            let data = try JSONEncoder().encode(state)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            needsWrite = false
        } catch {
            // Keep the in-memory state available for the next write or flush.
        }
    }
}
