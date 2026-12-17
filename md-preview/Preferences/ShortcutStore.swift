import AppKit
import Combine

@MainActor
final class ShortcutStore: NSObject, ObservableObject {
    enum Change: Codable, Equatable {
        case binding(ShortcutBinding)
        case unbound
        case restoreDefault
    }

    enum Validation: Equatable {
        case allowed
        case invalid
        case reserved(String)
        case conflict([String])
    }

    static let shared = ShortcutStore()
    static let didChange = Notification.Name("ShortcutStoreDidChange")
    static let didReset = Notification.Name("ShortcutStoreDidReset")

    private static let defaultsKey = "MarkdownPreview.shortcuts"
    private let defaults: UserDefaults
    @Published private var overrides: [String: Change]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let data = defaults.data(forKey: Self.defaultsKey)
        overrides = data.flatMap { try? JSONDecoder().decode([String: Change].self, from: $0) } ?? [:]
        super.init()
    }

    func isCustomized(_ id: String) -> Bool {
        overrides[id] != nil
    }

    func bindings(for descriptor: ShortcutDescriptor) -> [ShortcutBinding] {
        bindings(for: descriptor, change: overrides[descriptor.id] ?? .restoreDefault)
    }

    private func bindings(for descriptor: ShortcutDescriptor, change: Change) -> [ShortcutBinding] {
        switch change {
        case .binding(let binding): [binding]
        case .unbound: []
        case .restoreDefault: descriptor.defaults
        }
    }

    func validate(_ change: Change, for id: String) -> Validation {
        guard let descriptor = ShortcutRegistry.byID[id], descriptor.category == .customizable else { return .invalid }
        let proposed = bindings(for: descriptor, change: change)
        let keys = Set(proposed)
        for binding in proposed {
            if let reserved = ShortcutRegistry.system.first(where: { $0.defaults.contains(binding) }) {
                return .reserved(reserved.id)
            }
            guard binding.isValid else { return .invalid }
            if let reserved = ShortcutRegistry.contextual.first(where: { $0.defaults.contains(binding) }) {
                return .reserved(reserved.id)
            }
        }
        let conflicts = ShortcutRegistry.commands.filter { other in
            other.id != id && bindings(for: other).contains(where: keys.contains)
        }
        return conflicts.isEmpty ? .allowed : .conflict(conflicts.map(\.id))
    }

    /// The expected owner prevents confirmation from replacing a different shortcut.
    @discardableResult
    func apply(_ change: Change, to id: String, replacing owners: [String] = []) -> Validation {
        let validation = validate(change, for: id)
        var updated = overrides
        switch validation {
        case .allowed:
            break
        case .conflict(let conflicts) where conflicts == owners:
            for conflict in conflicts { updated[conflict] = .unbound }
        default:
            return validation
        }
        if let descriptor = ShortcutRegistry.byID[id], bindings(for: descriptor, change: change) == descriptor.defaults {
            updated.removeValue(forKey: id)
        } else {
            updated[id] = change
        }
        persist(updated)
        return .allowed
    }

    func resetAll() {
        persist([:])
        NotificationCenter.default.post(name: Self.didReset, object: self)
    }

    private func persist(_ updated: [String: Change]) {
        guard updated != overrides, let data = try? JSONEncoder().encode(updated) else { return }
        if updated.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        overrides = updated
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

@MainActor
final class ShortcutMenuBindings: NSObject {
    private static let identifierPrefix = "taro.shortcut."
    private let store: ShortcutStore
    private var items: [String: [NSMenuItem]] = [:]

    init(store: ShortcutStore) {
        self.store = store
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: ShortcutStore.didChange, object: store)
    }

    func makeFormatMenu(action: Selector, target: AnyObject) -> NSMenu {
        let menu = NSMenu(title: NSLocalizedString("Format", comment: ""))
        for command in ShortcutRegistry.commands where command.group == .format {
            if ["bold", "bulletList"].contains(command.id) {
                menu.addItem(.separator())
            }
            let title = NSLocalizedString(command.id == "link" ? "Link" : command.titleKey, comment: "")
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = command.id
            menu.addItem(item)
            attach(item, to: command.id)
        }
        return menu
    }

    func attach(_ item: NSMenuItem, to id: String) {
        guard let descriptor = ShortcutRegistry.byID[id], descriptor.category != .contextual else {
            assertionFailure("Unknown menu shortcut: \(id)")
            return
        }
        var equivalents = [item]
        for _ in descriptor.defaults.dropFirst() {
            let alias = NSMenuItem(title: item.title, action: item.action, keyEquivalent: "")
            alias.target = item.target
            alias.isHidden = true
            alias.allowsKeyEquivalentWhenHidden = true
            item.menu?.addItem(alias)
            equivalents.append(alias)
        }
        items[id] = equivalents
        for equivalent in equivalents {
            equivalent.identifier = NSUserInterfaceItemIdentifier(Self.identifierPrefix + id)
        }
        update(equivalents, for: descriptor)
    }

    static func owns(_ item: NSMenuItem) -> Bool {
        guard let identifier = item.identifier?.rawValue,
              identifier.hasPrefix(identifierPrefix) else { return false }
        return ShortcutRegistry.byID[String(identifier.dropFirst(identifierPrefix.count))] != nil
    }

    @objc private func refresh() {
        for (id, equivalents) in items {
            if let descriptor = ShortcutRegistry.byID[id] {
                update(equivalents, for: descriptor)
            }
        }
    }

    private func update(_ items: [NSMenuItem], for descriptor: ShortcutDescriptor) {
        let bindings = store.bindings(for: descriptor)
        for (index, item) in items.enumerated() {
            let binding = bindings.indices.contains(index) ? bindings[index] : nil
            item.keyEquivalent = binding?.key ?? ""
            item.keyEquivalentModifierMask = binding?.modifiers ?? []
        }
    }
}
