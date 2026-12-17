import AppKit

extension DocumentWindowController {
    private var bar: DocumentTabBar { accessory.bar }
    var sessions: [DocumentSession] { members.compactMap(\.session) }
    var count: Int { sessions.count }
    var canToggle: Bool { store.paths.isEmpty && count == 1 }
    var tabs: [DocumentTab] { store.paths.map(DocumentTab.pinned) + sessions.map(\.tabID).filter { !$0.isPinned } }

    func configureTabs() {
        bar.create = { [weak self] in self?.selected?.newDocumentTab(nil) }
        bar.select = { [weak self] in self?.select($0) }
        bar.commitDrag = { [weak self] in self?.move($0, to: $1) }
        bar.perform = { [weak self] in self?.perform($1, on: $0) }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: PinnedTabsStore.changed, object: nil)
    }

    func add(_ session: DocumentSession) {
        if !sessions.contains(where: { $0 === session }) {
            members.append(Member(session: session))
            session.host = self
        }
        activate(session)
    }

    func activate(_ session: DocumentSession) {
        guard sessions.contains(where: { $0 === session }) else { return }
        guard selected !== session else { refresh(); return }
        guard documentWindow.attachedSheet == nil else { return }

        let browsingFiles = documentWindow.firstResponder is NavigatorOutlineView
        if let previous = selected {
            previous.lastTabResponder = documentWindow.firstResponder as? NSView
            previous.toolbarQuery = searchField?.stringValue ?? previous.toolbarQuery
            previous.linkPopover?.close()
            documentWindow.makeFirstResponder(nil)
        }
        selected = session
        mainSplit.show(session.panes)
        documentWindow.title = session.title
        documentWindow.isDocumentEdited = session.hasUnsavedEditorChanges
        session.updateWindowSubtitle()
        if isToolbarAttached {
            syncSidebarToolbarState()
            refreshInspectorToggleItem()
            updateNavigationItem()
            refreshOpenTargets()
            updateEditToolbarItem()
        } else {
            attachToolbarIfNeeded()
        }
        bindSearchField()
        refresh()
        if browsingFiles {
            session.shouldFocusEditor = false
            session.panes.focusSidebarRows()
        } else if let responder = session.lastTabResponder, responder.window === documentWindow {
            documentWindow.makeFirstResponder(responder)
        } else if session.canChangeEditorMode {
            session.panes.editorViewController.focusEditor()
        }
    }

    @objc func refresh() {
        guard let selected, let window else { return }
        let local = sessions.map { ($0.tabID, $0) }
        let owners = Dictionary(local, uniquingKeysWith: { first, _ in first })
        let order = store.paths.map(DocumentTab.pinned) + local.map { $0.0 }.filter { !$0.isPinned }
        let items = order.map { id -> DocumentTabBar.Item in
            let owner = owners[id]
            if case .pinned(let path) = id {
                return .init(id: id, title: (path as NSString).lastPathComponent,
                             edited: owner?.hasUnsavedEditorChanges == true, canPin: true)
            }
            return .init(id: id, title: owner?.title ?? "",
                         edited: owner?.hasUnsavedEditorChanges == true, canPin: owner?.currentFileURL != nil)
        }
        bar.canDetach = count > 1
        bar.show(items, selected: selected.tabID, alwaysVisible: alwaysVisible)
        accessory.install(in: window)
        bar.updateTheme()
    }

    func select(_ id: DocumentTab) {
        switch id {
        case .pinned(let path):
            let url = URL(fileURLWithPath: path)
            guard PinnedTabsStore.canPin(url) else { store.remove(url); return }
            if let existing = DocumentSession.openController(for: url) { existing.focusTab() }
            else { selected?.openInNewTab(url) }
        case .regular:
            sessions.first { $0.tabID == id }?.focusTab()
        }
    }

    func cycle(_ offset: Int) {
        let order = tabs
        guard let selected, let index = order.firstIndex(of: selected.tabID) else { return }
        select(order[(index + offset + order.count) % order.count])
    }

    private func move(_ id: DocumentTab, to destination: DocumentTabBar.Destination) {
        guard tabs.contains(id) else { return }
        let local = sessions.first { $0.tabID == id }
        switch destination {
        case .pinned(let index):
            if case .pinned(let path) = id {
                store.pin(URL(fileURLWithPath: path), at: index)
            } else if let url = local?.currentFileURL {
                store.pin(url, at: index)
            }
        case .regular(let index):
            if let local {
                placeRegular(local, at: index)
                if local.tabID.isPinned, let url = local.currentFileURL { store.remove(url) }
                refresh()
            } else if case .pinned(let path) = id {
                let url = URL(fileURLWithPath: path)
                store.unpin(url) { ready in openForUnpin(url, at: index, ready: ready) }
            }
        }
    }

    private func placeRegular(_ session: DocumentSession, at index: Int) {
        guard let from = members.firstIndex(where: { $0.session === session }) else { return }
        let member = members.remove(at: from)
        let slots = members.indices.filter { members[$0].session?.tabID.isPinned == false }
        members.insert(member, at: slots.dropFirst(index).first ?? members.endIndex)
    }

    private func openForUnpin(_ url: URL, at index: Int, ready: @escaping @MainActor () -> Void) {
        if let existing = DocumentSession.openController(for: url) {
            existing.focusTab()
            return
        }
        guard let documents = NSDocumentController.shared as? MarkdownDocumentController else { return }
        let placements = documents.openPlacements
        let request = placements.enqueue(url: url, strategy: .newTab, host: documentWindow)
        documents.openDocument(withContentsOf: url, display: true) { [weak self] document, alreadyOpen, error in
            defer { placements.finish(request) }
            guard let self else { return }
            if let error {
                NSAlert(error: error).beginSheetModal(for: self.documentWindow)
                return
            }
            guard let document = document as? MarkdownDocument else { return }
            if document.session == nil || alreadyOpen { document.showWindows() }
            guard let session = document.session, session.host === self, sessions.contains(where: { $0 === session }),
                  session.tabID == .pinned(url.persistedPath) else { return }
            self.placeRegular(session, at: index)
            ready()
        }
    }

    private func neighbor(of controller: DocumentSession) -> DocumentSession? {
        let order = tabs
        guard let index = order.firstIndex(of: controller.tabID) else { return nil }
        let candidates = sessions.filter { $0 !== controller }
        for id in order.dropFirst(index + 1) + order.prefix(index).reversed() {
            if let next = candidates.first(where: { $0.tabID == id }) { return next }
        }
        return candidates.first
    }

    func remove(_ session: DocumentSession) {
        if selected === session, let next = neighbor(of: session) { activate(next) }
        members.removeAll { $0.session == nil || $0.session === session }
        if members.isEmpty {
            selected = nil
            close()
        } else {
            refresh()
        }
    }

    func closeCurrent() {
        guard let selected else { return }
        switch selected.tabID.closeAction(in: tabs) {
        case .select(let id): select(id)
        case .closeWindow: closeWindow()
        case .closeTab: close(.tabs([selected.tabID]))
        }
    }

    func closeWindow() {
        guard let selected else { return }
        let ordered = [selected] + sessions.filter { $0 !== selected }
        close(.window(ordered.map(\.sessionID)))
    }

    private func close(_ request: TabCloseSequence.Request) {
        closer.start(request, members: { [weak self] in self?.sessions ?? [] },
                     confirm: { [weak self] owner, completion in
            owner.focusTab()
            guard self?.selected === owner, owner.documentWindow.attachedSheet == nil else {
                completion(false)
                return
            }
            owner.requestEndEditing { [weak owner] success in
                // A completed sheet can still be attached during AppKit's callback.
                if owner?.documentWindow.attachedSheet != nil { DispatchQueue.main.async { completion(success) } }
                else { completion(success) }
            }
        }, close: { [weak self] owner, unpin in
            guard let self, owner.host === self else { return }
            if unpin, let file = owner.currentFileURL { self.store.remove(file) }
            owner.markdownDocument?.close()
        })
    }

    private func perform(_ action: DocumentTabBar.Action, on id: DocumentTab) {
        guard tabs.contains(id) else { return }
        let local = sessions.first { $0.tabID == id }
        switch action {
        case .reveal:
            let url: URL?
            if case .pinned(let path) = id { url = URL(fileURLWithPath: path) }
            else { url = local?.currentFileURL }
            guard let url else { return }
            selectFilesMode(nil)
            mainSplit.navigator.revealFile(url)
        case .pin:
            if let url = local?.currentFileURL { store.toggle(url) }
        case .unpin:
            if case .pinned(let path) = id { store.remove(URL(fileURLWithPath: path)) }
        case .close:
            if case .pinned(let path) = id {
                let url = URL(fileURLWithPath: path)
                if let owner = DocumentSession.openController(for: url) { owner.host.close(.tabs([id])) }
                else { store.remove(url) }
            } else { close(.tabs([id])) }
        case .others, .right:
            let ids = id.others(in: tabs, rightOnly: action == .right)
            close(.tabs(ids))
        case .detach:
            guard let local, count > 1, documentWindow.attachedSheet == nil else { return }
            let frame = documentWindow.frame.offsetBy(dx: 24, dy: -24)
            remove(local)
            let destination = DocumentWindowController()
            destination.add(local)
            destination.documentWindow.setFrame(frame, display: false)
            local.focusTab()
        }
    }
}
