import Foundation

@MainActor
final class PinnedTabsStore {
    static let shared = PinnedTabsStore()
    static let changed = Notification.Name("PinnedTabsChanged")
    private let defaults: UserDefaults
    private var watchers: [String: FileWatcher] = [:]
    private(set) var paths: [String] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: "PinnedTabs") ?? []
        let files = saved.map { URL(fileURLWithPath: $0) }.filter(Self.canPin)
        update(files.map(\.persistedPath))
        if saved != paths { defaults.set(paths, forKey: "PinnedTabs") }
    }

    nonisolated static func canPin(_ url: URL) -> Bool {
        url.isFileURL && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func pinnedPath(for url: URL?) -> String? {
        guard !paths.isEmpty, let url else { return nil }
        let path = url.persistedPath
        return watchers[path] == nil ? nil : path
    }

    func contains(_ url: URL?) -> Bool { pinnedPath(for: url) != nil }

    func toggle(_ url: URL) {
        if contains(url) { remove(url) }
        else if Self.canPin(url) { update(paths + [url.persistedPath]) }
    }

    func pin(_ url: URL, at index: Int) {
        let path = url.persistedPath
        guard paths.contains(path) || Self.canPin(url) else { return }
        var ordered = paths.filter { $0 != path }
        ordered.insert(path, at: min(max(0, index), ordered.count))
        update(ordered)
    }

    // Keep the shortcut visible until its window has a regular tab ready.
    func unpin(_ url: URL, afterOpening open: (@escaping @MainActor () -> Void) -> Void) {
        guard let path = pinnedPath(for: url) else { return }
        open { [weak self] in
            guard let self, self.pinnedPath(for: url) == path else { return }
            self.remove(url)
        }
    }

    func remove(_ url: URL) {
        let path = url.persistedPath
        update(paths.filter { $0 != path && !$0.hasPrefix(path + "/") })
    }

    func migrate(from old: URL, to new: URL) {
        let source = old.persistedPath
        if new.pathComponents.contains(".Trash") || new.pathComponents.contains(".Trashes") {
            remove(old)
            return
        }
        let destination = new.persistedPath
        update(paths.map { path in
            guard path == source || path.hasPrefix(source + "/") else { return path }
            return destination + path.dropFirst(source.count)
        })
    }

    func move(_ path: String, to target: String) {
        guard let from = paths.firstIndex(of: path), let to = paths.firstIndex(of: target) else { return }
        var ordered = paths
        ordered.insert(ordered.remove(at: from), at: to)
        update(ordered)
    }

    private func update(_ ordered: [String]) {
        var seen = Set<String>()
        let unique = ordered.filter { seen.insert($0).inserted }
        guard unique != paths else { return }
        paths = unique
        defaults.set(paths, forKey: "PinnedTabs")
        for key in watchers.keys where !seen.contains(key) {
            watchers.removeValue(forKey: key)?.cancel()
        }
        // A slot can outlive its document and still follow Finder moves.
        for path in paths where watchers[path] == nil {
            let url = URL(fileURLWithPath: path)
            let watcher = FileWatcher(url: url) {}
            watcher.onRename = { [weak self] in self?.migrate(from: url, to: $0) }
            watcher.onMissing = { [weak self] in self?.remove(url) }
            watchers[path] = watcher
        }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

enum DocumentTab: Hashable {
    case pinned(String)
    case regular(UUID)

    var isPinned: Bool {
        if case .pinned = self { return true }
        return false
    }

    static func badge(_ url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent.drop(while: \.isWhitespace)
        if let first = name.first, let scalar = first.unicodeScalars.first,
           scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji &&
            (first.unicodeScalars.count > 1 || scalar.value > 127)) {
            return String(first)
        }
        guard let first = name.first(where: { $0.isLetter || $0.isNumber }) else { return "M" }
        return String(first.uppercased().prefix(1))
    }

    enum CloseAction: Equatable {
        case select(DocumentTab), closeWindow, closeTab
    }

    func closeAction(in tabs: [DocumentTab]) -> CloseAction {
        guard isPinned else { return .closeTab }
        if let next = tabs.first(where: { !$0.isPinned }) { return .select(next) }
        return .closeWindow
    }

    func others(in tabs: [DocumentTab], rightOnly: Bool) -> [DocumentTab] {
        guard let index = tabs.firstIndex(of: self) else { return [] }
        return tabs.enumerated().compactMap { offset, tab in
            !tab.isPinned && tab != self && (!rightOnly || offset > index) ? tab : nil
        }
    }

    func requiresNewTab(current: URL?, target: URL) -> Bool {
        isPinned && current?.persistedPath != target.persistedPath
    }
}
