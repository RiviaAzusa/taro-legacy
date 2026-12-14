import AppKit

/// NSDocument retains each controller. Only the selected controller owns the
/// visible window. The others keep their split view and toolbar in an ordered-out
/// window so background saves, file watching and responder chains stay local.
@MainActor
final class DocumentTabGroup: NSObject {
    private typealias Controller = DocumentWindowController
    private struct Member { weak var controller: Controller? }
    private var members: [Member] = []
    private weak var selected: Controller?
    private var closing = false
    func isSelected(_ controller: DocumentWindowController) -> Bool { selected === controller }
    private let bar = DocumentTabBar()
    private let store = PinnedTabsStore.shared
    private var controllers: [Controller] { members.compactMap(\.controller) }
    var count: Int { controllers.count }
    var alwaysVisible = false { didSet { refresh() } }
    var canToggle: Bool { store.paths.isEmpty && count == 1 }
    var tabs: [DocumentTab] { store.paths.map(DocumentTab.pinned) + controllers.map(\.tabID).filter { !$0.isPinned } }

    override init() {
        super.init()
        bar.create = { [weak self] in self?.selected?.newDocumentTab(nil) }
        bar.select = { [weak self] in self?.select($0) }
        bar.move = { [weak self] in self?.move($0, to: $1) }
        bar.perform = { [weak self] in self?.perform($1, on: $0) }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: PinnedTabsStore.changed, object: nil)
    }

    func add(_ controller: DocumentWindowController) {
        if selected === controller { refresh(); return }
        members.append(Member(controller: controller))
        controller.tabs = self
        activate(controller)
    }

    func activate(_ controller: DocumentWindowController) {
        guard members.contains(where: { $0.controller === controller }) else { return }
        if let previous = selected, previous !== controller {
            guard previous.documentWindow.attachedSheet == nil else { return }
            previous.exchangeWindow(with: controller)
        }
        selected = controller
        refresh()
    }

    @objc func refresh() {
        guard let selected, let window = selected.window else { return }
        let local = controllers.map { ($0.tabID, $0) }
        let owners = Dictionary(local, uniquingKeysWith: { first, _ in first })
        let order = store.paths.map(DocumentTab.pinned) + local.map { $0.0 }.filter { !$0.isPinned }
        let items = order.map { id -> DocumentTabBar.Item in
            let owner = owners[id]
            if case .pinned(let path) = id {
                return .init(id: id, title: (path as NSString).lastPathComponent,
                             edited: owner?.hasUnsavedEditorChanges == true, canPin: true)
            }
            return .init(id: id, title: owner?.window?.title ?? "",
                         edited: owner?.hasUnsavedEditorChanges == true, canPin: owner?.currentFileURL != nil)
        }
        bar.canDetach = count > 1
        bar.show(items, selected: selected.tabID, alwaysVisible: alwaysVisible)
        (window.contentViewController as? DocumentContentController)?.install(bar)
        bar.updateTheme()
    }

    func select(_ id: DocumentTab) {
        switch id {
        case .pinned(let path):
            let url = URL(fileURLWithPath: path)
            guard PinnedTabsStore.canPin(url) else { store.remove(url); return }
            if let existing = Controller.openController(for: url) { existing.focusTab() }
            else { selected?.openInNewTab(url) }
        case .regular:
            controllers.first { $0.tabID == id }?.focusTab()
        }
    }

    func cycle(_ offset: Int) {
        let order = tabs
        guard let selected, let index = order.firstIndex(of: selected.tabID) else { return }
        select(order[(index + offset + order.count) % order.count])
    }

    private func move(_ id: DocumentTab, to target: DocumentTab) {
        if case .pinned(let path) = id, case .pinned(let other) = target {
            store.move(path, to: other)
        } else if !id.isPinned, !target.isPinned,
                  let from = members.firstIndex(where: { $0.controller?.tabID == id }),
                  let to = members.firstIndex(where: { $0.controller?.tabID == target }) {
            members.insert(members.remove(at: from), at: to)
            refresh()
        }
    }

    private func neighbor(of controller: Controller) -> Controller? {
        let order = tabs
        guard let index = order.firstIndex(of: controller.tabID) else { return nil }
        let candidates = controllers.filter { $0 !== controller }
        for id in order.dropFirst(index + 1) + order.prefix(index).reversed() {
            if let next = candidates.first(where: { $0.tabID == id }) { return next }
        }
        return candidates.first
    }

    func remove(_ controller: DocumentWindowController) {
        let next = selected === controller ? neighbor(of: controller) : nil
        members.removeAll { $0.controller == nil || $0.controller === controller }
        if selected === controller {
            // The window is already closing. Bring the neighbor up in the same frame.
            let frame = controller.documentWindow.frame
            bar.removeFromSuperview()
            selected = next
            selected?.documentWindow.setFrame(frame, display: false)
            selected?.documentWindow.makeKeyAndOrderFront(nil)
        }
        refresh()
    }

    func closeCurrent() {
        guard let selected else { return }
        switch selected.tabID.closeAction(in: tabs) {
        case .select(let id): select(id)
        case .closeWindow: close(controllers)
        case .closeTab: close([selected])
        }
    }

    private func close(_ targets: [Controller], unpin: Bool = false) {
        guard let first = targets.first, first.tabs === self, first.window != nil else { return }
        guard !closing else { return }
        let id = first.tabID
        first.focusTab()
        guard selected === first, first.documentWindow.attachedSheet == nil else { return }
        closing = true
        first.requestEndEditing { [weak self, weak first] success in
            guard let self else { return }
            self.closing = false
            guard let first, success, first.tabs === self, first.tabID == id, first.window != nil else { return }
            if unpin, let url = first.currentFileURL { self.store.remove(url) }
            if self.selected === first, let next = self.neighbor(of: first) {
                self.activate(next)
            }
            first.documentWindow.close()
            self.close(Array(targets.dropFirst()))
        }
    }

    private func perform(_ action: DocumentTabBar.Action, on id: DocumentTab) {
        guard tabs.contains(id) else { return }
        let local = controllers.first { $0.tabID == id }
        switch action {
        case .pin:
            if let url = local?.currentFileURL { store.toggle(url) }
        case .unpin:
            if case .pinned(let path) = id { store.remove(URL(fileURLWithPath: path)) }
        case .close:
            if case .pinned(let path) = id {
                let url = URL(fileURLWithPath: path)
                if let owner = Controller.openController(for: url) { owner.tabs.close([owner], unpin: true) }
                else { store.remove(url) }
            } else if let local { close([local]) }
        case .others, .right:
            let ids = id.others(in: tabs, rightOnly: action == .right)
            close(controllers.filter { ids.contains($0.tabID) })
        case .detach:
            guard let local else { return }
            guard count > 1 else { return }
            if selected === local, let next = controllers.first(where: { $0 !== local }) { activate(next) }
            remove(local)
            let group = DocumentTabGroup()
            group.add(local)
            if let frame = selected?.documentWindow.frame {
                local.documentWindow.setFrame(frame.offsetBy(dx: 24, dy: -24), display: false)
            }
            local.focusTab()
        }
    }
}

extension DocumentWindowController {
    var tabID: DocumentTab {
        if let path = PinnedTabsStore.shared.pinnedPath(for: currentFileURL) { return .pinned(path) }
        return .regular(sessionID)
    }

    func focusTab() {
        tabs.activate(self)
        if tabs.isSelected(self) { documentWindow.makeKeyAndOrderFront(nil) }
    }

    func exchangeWindow(with next: DocumentWindowController) {
        prepareForTabSwitch()
        next.prepareForTabSwitch()
        let host = documentWindow
        let parked = next.documentWindow
        let frame = host.frame
        let currentContent = host.contentViewController
        let nextContent = parked.contentViewController
        let toolbar = host.toolbar
        let nextToolbar = parked.toolbar
        let titles = (host.title, parked.title)
        lastTabResponder = host.firstResponder as? NSView
        let responder = next.lastTabResponder
        host.delegate = nil
        parked.delegate = nil
        host.toolbar = nil
        parked.toolbar = nil
        host.contentViewController = nil
        parked.contentViewController = nil
        window = nil
        next.window = host
        window = parked
        parked.contentViewController = currentContent
        host.contentViewController = nextContent
        parked.toolbar = toolbar
        host.toolbar = nextToolbar
        parked.title = titles.0
        host.title = titles.1
        parked.delegate = self
        host.delegate = next
        if !host.styleMask.contains(.fullScreen) { host.setFrame(frame, display: true) }
        for controller in [self, next] {
            controller.documentWindow.isDocumentEdited = controller.hasUnsavedEditorChanges
            controller.updateWindowSubtitle()
            controller.observeWindowAppearance()
            controller.applyAlwaysOnTopLevel(isFullScreen: controller.documentWindow.styleMask.contains(.fullScreen))
            controller.syncSidebarToolbarState()
        }
        if let responder, responder.window === host { host.makeFirstResponder(responder) }
    }
}
