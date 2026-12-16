//
//  ProjectNavigatorView.swift
//  md-preview
//

import Cocoa
import UniformTypeIdentifiers

final class ProjectNavigatorView: NSView {

    var onSelectFile: ((URL) -> Void)?
    var onSelectPendingDocument: ((UUID) -> Void)?
    /// Asks the owner to show `folder` as the root, keeping the open file.
    var onRequestRoot: ((URL) -> Void)?

    private let scrollView = NSScrollView()
    let outlineView = NavigatorOutlineView()
    private var dragSources: [FileNode] = []
    private var springFolder: FileNode?
    private var springTimer: Timer?
    private var movedParents: Set<String> = []
    private var movingChildren: [FileNode: [FileNode]] = [:]
    private let clearFilterButton = NSButton()
    private var preview: NavigatorPreviewPanel?
    let filterBar = ProjectNavigatorFilterBar()
    /// The root folder above the tree. Its menu switches to a favorite or
    /// a recent folder.
    private let folderPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    /// The glass capsule around the pop-up, matching the filter bar.
    /// The bars above and below the tree: the folder capsule and the
    /// filter bar. On macOS 26.1 they are accessories of the sidebar's
    /// split view item, so the tree scrolls under them with the system's
    /// soft edge. Before that they are plain subviews.
    private let topBar = NSView()
    private let bottomBar = NSView()
    private var topAccessory: NSViewController?
    private var bottomAccessory: NSViewController?
    /// False while the sidebar shows the headings, which have no bars.
    var accessoriesActive = false { didSet { updateBarVisibility() } }
    private lazy var favoritesTip = FavoriteFoldersTipPresenter(anchor: folderPopUp)
    private var favoritesTipCheck: DispatchWorkItem?
    private var rootNode: FileNode?
    /// The outline uses object identity across its data source and selection queries.
    private var mergedRootChildren: [FileNode]?
    /// Paths of the files that match the filter bar, plus every folder
    /// between them and the root, while a filter is active. The data source
    /// hides all other rows of the same tree, so watching, selection and
    /// creating files need no filter cases.
    private var visiblePaths: Set<String>?
    /// Each folder's filtered children. NSOutlineView asks for children one
    /// index at a time, so filtering on every call would be quadratic.
    private var visibleChildren: [ObjectIdentifier: [FileNode]] = [:]
    private var filterTask: Task<Void, Never>?
    /// Set when a folder changes while filtering. A flag rather than a task
    /// argument, so a keystroke that replaces the pending task still drops
    /// the stale walk.
    private var indexIsStale = false
    /// The folders that were open before the filter took over the tree, so
    /// clearing the filter puts the tree back as the reader left it.
    private var expandedBeforeFilter: Set<URL> = []
    private var expansion: OutlineExpansion { outlineView.expansion }
    private var isFiltering: Bool { !filterBar.filterText.isEmpty || filterBar.showsRecentOnly }
    /// The file whose document is actually open. Keep this separate from the
    /// outline's transient click selection so a pending Save/Don't Save/Cancel
    /// decision cannot make the navigator disagree with the editor.
    private var currentFileURL: URL?
    private var currentPendingDocumentID: UUID?
    /// A file whose read is still in flight — typically a cloud file macOS
    /// is downloading. Its row shows a spinner because the highlight stays
    /// on `currentFileURL` until the new document actually displays.
    private var loadingFileURL: URL?
    // One watcher per loaded directory; kept in sync with which FileNodes
    // currently have a populated children cache.
    private var watchers: [URL: DirectoryWatcher] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        addSubview(scrollView)
        clearFilterButton.translatesAutoresizingMaskIntoConstraints = false
        clearFilterButton.isHidden = true
        clearFilterButton.isBordered = false
        clearFilterButton.target = self
        clearFilterButton.action = #selector(resetFilter)
        clearFilterButton.cell?.wraps = true
        addSubview(clearFilterButton)
        NSLayoutConstraint.activate([
            clearFilterButton.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 6),
            clearFilterButton.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -6),
            clearFilterButton.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor)
        ])

        outlineView.style = .sourceList
        outlineView.headerView = nil
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.setDraggingSourceOperationMask([.move, .link], forLocal: true)
        outlineView.registerForDraggedTypes([.fileURL])
        outlineView.setDraggingSourceOperationMask([], forLocal: false)
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.indentationPerLevel = 14
        outlineView.isEditingRowLabel = { [weak self] in self?.renameSession != nil }
        outlineView.canRenameRow = { [weak self] row in
            self?.outlineView.item(atRow: row) is FileNode
        }
        outlineView.onRenameRow = { [weak self] row in
            guard let self, let node = self.outlineView.item(atRow: row) as? FileNode else { return }
            self.beginRenaming(node.url, row: row)
        }
        outlineView.onPreviewRow = { [weak self] row in
            guard let self, !self.dismissPreview(),
                  let node = self.outlineView.item(atRow: row) as? FileNode else { return }
            if node.isDirectory { self.toggleExpansion(of: node) }
            else { self.showPreview(node) }
        }
        outlineView.dismissPreview = { [weak self] in self?.dismissPreview() ?? false }
        outlineView.onPreviewMove = { [weak self] step in self?.movePreview(step) ?? false }
        outlineView.onActivateRow = { [weak self] row in self?.activateRow(row) }
        outlineView.onTrashRow = { [weak self] row in
            guard let self, let node = self.outlineView.item(atRow: row) as? FileNode,
                  node.placeholderID == nil else { return }
            self.moveToTrash(node.url)
        }
        outlineView.canShowContextMenuAtRow = { [weak self] row in
            guard let self else { return false }
            let node = row >= 0 ? self.outlineView.item(atRow: row) as? FileNode : nil
            return ProjectNavigatorInteractionPolicy.canShowContextMenu(
                row: row,
                isPlaceholder: node?.placeholderID != nil
            ) && node != nil
        }

        let contextMenu = NSMenu()
        outlineView.contextMenuContent = { [weak self] row in self?.contextMenuContent(at: row) }
        contextMenu.delegate = outlineView
        // Keep the items the system appends to a context menu out of it.
        contextMenu.allowsContextMenuPlugIns = false
        outlineView.menu = contextMenu

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column

        scrollView.documentView = outlineView

        filterBar.translatesAutoresizingMaskIntoConstraints = false
        filterBar.makeAddMenu = { [weak self] in self?.makeAddMenu() ?? NSMenu() }
        filterBar.onFilterChange = { [weak self] in self?.applyFilter() }
        bottomBar.addSubview(filterBar)

        folderPopUp.isBordered = false
        folderPopUp.lineBreakMode = .byTruncatingMiddle
        folderPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderPopUp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let popUpRow = NSStackView(views: [folderPopUp])
        popUpRow.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 4)
        // The pop-up fills the capsule, so a click anywhere on it opens the menu.
        popUpRow.distribution = .fill
        let folderCapsule = ProjectNavigatorFilterBar.capsule(around: popUpRow)
        topBar.addSubview(folderCapsule)

        // The full menu is built only when it opens: it reads the disk,
        // and other windows change the favorites and the recent folders.
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(rebuildFolderMenu),
                                               name: NSPopUpButton.willPopUpNotification,
                                               object: folderPopUp)

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(favoriteFoldersDidChange),
                                               name: FavoriteFolders.didChangeNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(pendingPlaceholdersDidChange(_:)),
                                               name: PendingDocumentStore.didChangeNotification,
                                               object: PendingDocumentStore.shared)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self,
                                                   selector: #selector(windowKeyStateChanged(_:)),
                                                   name: name,
                                                   object: nil)
        }

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(splitViewDidResize(_:)),
                                               name: NSSplitView.didResizeSubviewsNotification,
                                               object: nil)

        NSLayoutConstraint.activate([
            folderCapsule.topAnchor.constraint(equalTo: topBar.topAnchor, constant: 4),
            folderCapsule.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 10),
            folderCapsule.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -10),
            folderCapsule.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -6),

            filterBar.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            filterBar.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            filterBar.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            filterBar.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        if #available(macOS 26.1, *) {
            // The bars become accessories in `installAccessories(on:)`.
            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            return
        }

        for bar in [topBar, bottomBar] {
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
        }
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    /// Hands the two bars to the sidebar's split view item as top and
    /// bottom accessories.
    @available(macOS 26.1, *)
    func installAccessories(on item: NSSplitViewItem) {
        let top = topAccessory as? NSSplitViewItemAccessoryViewController
            ?? MainSplitViewController.makeSoftEdgeAccessory(for: topBar)
        let bottom = bottomAccessory as? NSSplitViewItemAccessoryViewController
            ?? MainSplitViewController.makeSoftEdgeAccessory(for: bottomBar)
        topAccessory = top
        bottomAccessory = bottom
        updateBarVisibility()
        item.topAlignedAccessoryViewControllers = [top]
        item.bottomAlignedAccessoryViewControllers = [bottom]
    }

    /// The tip follows the folder button: on screen, in the key window.
    private var canShowFavoritesTip: Bool {
        accessoriesActive && rootNode != nil
            && folderPopUp.window?.isKeyWindow == true
            && !folderPopUp.isHiddenOrHasHiddenAncestor && !folderPopUp.visibleRect.isEmpty
    }

    /// Hides the tip at once, but shows it only after the state has been
    /// still for a moment: a mode switch or a sidebar toggle animates the
    /// button, and a popover opened on a moving button does not land.
    private func updateFavoritesTip() {
        favoritesTipCheck?.cancel()
        if !canShowFavoritesTip { favoritesTip.update(canShow: false) }
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.favoritesTip.update(canShow: self.canShowFavoritesTip)
        }
        favoritesTipCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: check)
    }

    /// A favorite added from any place, such as the File menu, means the
    /// reader found the feature.
    @objc private func favoriteFoldersDidChange() {
        if !FavoriteFolders.all.isEmpty { favoritesTip.invalidate() }
    }

    @objc private func windowKeyStateChanged(_ notification: Notification) {
        guard notification.object as? NSWindow === folderPopUp.window else { return }
        if notification.name == NSWindow.didResignKeyNotification { dismissPreview() }
        updateFavoritesTip()
    }

    /// The sidebar opened or closed, or changed its width.
    @objc private func splitViewDidResize(_ notification: Notification) {
        guard (notification.object as? NSView)?.window === folderPopUp.window else { return }
        updateFavoritesTip()
    }

    private func updateBarVisibility() {
        defer { updateFavoritesTip() }
        let hidesFolderBar = rootNode == nil
        topBar.isHidden = hidesFolderBar
        guard #available(macOS 26.1, *) else { return }
        (topAccessory as? NSSplitViewItemAccessoryViewController)?.isHidden = !accessoriesActive || hidesFolderBar
        (bottomAccessory as? NSSplitViewItemAccessoryViewController)?.isHidden = !accessoriesActive
    }

    @objc private func resetFilter() { filterBar.clearFilter() }

    func setRoot(_ url: URL?) {
        movingChildren.removeAll()
        movedParents.removeAll()
        springLoad(nil)
        dismissPreview()
        if rootNode?.url != url?.standardizedFileURL { filterBar.clearFilter() }
        clearFilterButton.isHidden = true
        cancelAllWatchers()
        filterTask?.cancel()
        visiblePaths = nil
        visibleChildren.removeAll()
        mergedRootChildren = nil
        expandedBeforeFilter = []
        rootNode = url.map { FileNode(url: $0.standardizedFileURL, isDirectory: true) }
        expansion.restore {
            outlineView.reloadData()
            if let rootNode { restoreSavedFolders(below: rootNode) }
        }
        if rootNode != nil { syncWatchers() }
        if let url { RecentFolders.record(url) }
        showRootOnFolderButton()
        updateBarVisibility()
        if isFiltering { applyFilter() }
    }

    // MARK: - Filtering

    /// Narrows the tree to the filter bar's matches. The match runs over the
    /// project file index rather than the outline's lazy nodes, so files in
    /// folders the reader never opened are found too. `reloadingIndex` drops
    /// the cached walk first, for changes on disk.
    private func applyFilter(reloadingIndex: Bool = false) {
        filterTask?.cancel()
        if reloadingIndex { indexIsStale = true }
        guard let rootNode, isFiltering else {
            clearFilter()
            return
        }
        let query = filterBar.filterText
        let recentPaths: Set<String>? = filterBar.showsRecentOnly
            ? Set(NSDocumentController.shared.recentDocumentURLs.map { urlInTree($0).path })
            : nil
        let root = rootNode.url
        filterTask = Task { [weak self] in
            // The field reports every key; wait for a pause in the typing.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            if self.indexIsStale {
                self.indexIsStale = false
                await ProjectFileIndex.shared.invalidate(root: root)
            }
            let snapshot = await ProjectFileIndex.shared.snapshot(for: root)
            let visible = await Self.visiblePaths(in: snapshot, query: query, recentPaths: recentPaths)
            guard !Task.isCancelled else { return }
            self.showFiltered(visible)
        }
    }

    /// The matching files plus every folder between them and the root.
    @concurrent
    private nonisolated static func visiblePaths(in snapshot: ProjectFileIndex.Snapshot,
                                                 query: String,
                                                 recentPaths: Set<String>?) async -> Set<String> {
        let rootPath = snapshot.root.standardizedFileURL.path
        var visible: Set<String> = [rootPath]
        for (index, candidate) in snapshot.candidates.enumerated() {
            guard query.isEmpty || candidate.fileName.localizedCaseInsensitiveContains(query),
                  var url = snapshot.url(at: index)?.standardizedFileURL,
                  recentPaths?.contains(url.path) ?? true else { continue }
            // Stops at the first folder already added; the root always is.
            while visible.insert(url.path).inserted {
                url = url.deletingLastPathComponent()
            }
        }
        return visible
    }

    private func showFiltered(_ visible: Set<String>) {
        let selectedURL = currentlySelectedURL()
        if visiblePaths == nil {
            expandedBeforeFilter = NavigatorOutlineRefresh.expandedURLs(in: outlineView)
        }
        visiblePaths = visible
        visibleChildren.removeAll()
        mergedRootChildren = nil
        expansion.restore {
            outlineView.reloadData()
            outlineView.expandItem(nil, expandChildren: true)
        }
        syncWatchers()
        restoreSelection(afterReload: selectedURL)
        clearFilterButton.isHidden = outlineView.numberOfRows > 0
        let format = filterBar.showsRecentOnly
            ? NSLocalizedString("No recent matches for “%@” · Clear filters", comment: "Empty navigator")
            : NSLocalizedString("No matches for “%@” · Clear filters", comment: "Empty navigator")
        clearFilterButton.title = filterBar.filterText.isEmpty
            ? NSLocalizedString("No recent files · Clear filters", comment: "Empty navigator")
            : String(format: format, filterBar.filterText)
    }

    private func clearFilter() {
        clearFilterButton.isHidden = true
        guard visiblePaths != nil else { return }
        expansion.restore {
            outlineView.collapseItem(nil, collapseChildren: true)
            visiblePaths = nil
            visibleChildren.removeAll()
            mergedRootChildren = nil
            outlineView.reloadData()
            if let rootNode {
                NavigatorOutlineRefresh.reExpand(rootNode, in: outlineView, expanded: expandedBeforeFilter)
            }
        }
        expandedBeforeFilter.removeAll()
        syncWatchers()
        updateSelection()
    }

    /// The children the outline shows: all of them, or the filter's matches.
    private func filteredChildren(of node: FileNode) -> [FileNode] {
        guard let visiblePaths else { return node.children() }
        let key = ObjectIdentifier(node)
        if let cached = visibleChildren[key] { return cached }
        let shown = node.children().filter { visiblePaths.contains($0.url.standardizedFileURL.path) }
        visibleChildren[key] = shown
        return shown
    }

    private func childrenShown(of node: FileNode) -> [FileNode] {
        if let moving = movingChildren[node] { return moving }
        guard node === rootNode else { return filteredChildren(of: node) }
        if let mergedRootChildren { return mergedRootChildren }
        let disk = filteredChildren(of: node)
        let diskURLs = Set(disk.map { $0.url.standardizedFileURL })
        let placeholders = PendingDocumentStore.shared.placeholders(in: node.url)
            .filter { !diskURLs.contains($0.url.standardizedFileURL) }
            .filter { placeholder in
                visiblePaths == nil || (!filterBar.showsRecentOnly &&
                    placeholder.name.localizedCaseInsensitiveContains(filterBar.filterText))
            }
            .map { FileNode(url: $0.url, isDirectory: false, placeholderID: $0.id) }
        let merged = placeholders.isEmpty ? disk : (disk + placeholders).sorted(by: FileNode.orderedBefore)
        mergedRootChildren = merged
        return merged
    }

    @objc private func pendingPlaceholdersDidChange(_ notification: Notification) {
        guard let root = notification.userInfo?[PendingDocumentStore.workspaceRootKey] as? URL,
              rootNode?.url == root else { return }
        if renameSession != nil {
            folderChangedWhileRenaming = true
            return
        }
        let selectedURL = currentlySelectedURL()
        mergedRootChildren = nil
        expansion.restore { outlineView.reloadData() }
        restoreSelection(afterReload: selectedURL)
    }

    // MARK: - Adding files

    private func makeAddMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let hasRoot = rootNode != nil
        let folderName = newFileFolder()?.lastPathComponent ?? ""
        add(String(format: NSLocalizedString("New File in “%@”", comment: "Project navigator add menu"), folderName),
            #selector(newEmptyFile), enabled: hasRoot)
        add(NSLocalizedString("New File from Clipboard", comment: "Project navigator add menu"),
            #selector(newFileFromClipboard),
            enabled: hasRoot && NSPasteboard.general.availableType(from: [.string]) != nil)
        menu.addItem(.separator())
        add(NSLocalizedString("New Folder", comment: "Project navigator add menu"),
            #selector(newFolder), enabled: hasRoot)
        menu.addItem(.separator())
        add(String(format: NSLocalizedString("Add Files to “%@”…", comment: "Project navigator add menu; folder name"), folderName),
            #selector(addFiles), enabled: hasRoot)
        // The root has no row to select, so it gets its own items when the
        // items above go into a folder inside it.
        if let root = rootNode?.url, newFileFolder()?.standardizedFileURL != root.standardizedFileURL {
            let rootName = FileManager.default.displayName(atPath: root.path)
            menu.addItem(.separator())
            add(String(format: NSLocalizedString("New File in “%@”", comment: "Project navigator add menu; root folder name"), rootName),
                #selector(newEmptyFileInRoot))
            add(String(format: NSLocalizedString("New Folder in “%@”", comment: "Project navigator add menu; root folder name"), rootName),
                #selector(newFolderInRoot))
        }
        return menu
    }

    @objc private func newEmptyFileInRoot() {
        createItem(contents: Data(), in: rootNode?.url)
    }

    @objc private func newFolderInRoot() {
        createItem(contents: nil, in: rootNode?.url)
    }

    @objc private func newEmptyFile() {
        createItem(contents: Data())
    }

    @objc private func newFileFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        createItem(contents: Data(text.utf8))
    }

    @objc private func newFolder() {
        createItem(contents: nil)
    }

    /// Makes a file with `contents`, or a folder when it is nil, at once
    /// under a default name, shows it in the tree, and puts its name into
    /// editing, as Xcode does. A file opens once the reader confirms the name.
    private func createItem(contents: Data?, in target: URL? = nil) {
        guard let folder = target ?? newFileFolder() else { return }
        let isFolder = contents == nil
        // A new "Untitled" row may not match the filter; show the full tree.
        filterBar.clearFilter()
        let base = isFolder
            ? NSLocalizedString("New Folder", comment: "Name of a new folder made from the project navigator")
            : MarkdownFileNaming.newFileBaseName
        let create = { () throws -> URL in
            if let contents {
                return try MarkdownFileNaming.createUniqueFile(in: folder, base: base, contents: contents,
                    excluding: Set(PendingDocumentStore.shared.placeholders(in: folder).map(\.name)))
            }
            let url = Self.uniqueURL(in: folder, base: base, extension: nil)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }
        FolderWriteAccess.withAccess(to: folder, presenting: window, grantRoot: rootNode?.url, create, then: { [weak self] url in
            guard let self else { return }
            self.handleFolderChange(changedDirectory: folder)
            if let row = self.reveal(url) {
                self.beginRenaming(url, row: row, openOnCommit: !isFolder)
            }
        })
    }

    /// Copies files the reader picks into the target folder.
    @objc private func addFiles() {
        guard let folder = newFileFolder(), let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = MarkdownFileTypes.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.prompt = NSLocalizedString("Add", comment: "Project navigator add files panel button")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            // The retry after an access prompt skips the files already copied.
            var remaining = panel.urls
            FolderWriteAccess.withAccess(to: folder, presenting: window, grantRoot: self.rootNode?.url, {
                while let source = remaining.first {
                    let name = source.deletingPathExtension().lastPathComponent
                    let target = Self.uniqueURL(in: folder, base: name, extension: source.pathExtension)
                    try FileManager.default.copyItem(at: source, to: target)
                    remaining.removeFirst()
                }
            }, then: { [weak self] in
                self?.handleFolderChange(changedDirectory: folder)
            })
        }
    }

    private func showError(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    // MARK: - Renaming in place

    /// The row whose name is being typed. Folder changes wait until it ends,
    /// because reloading the outline would throw the editing cell away.
    private var renameSession: ProjectNavigatorRename?
    private var folderChangedWhileRenaming = false

    private func beginRenaming(_ url: URL, row: Int, openOnCommit: Bool = false) {
        guard let node = outlineView.item(atRow: row) as? FileNode,
              let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileCellView else { return }
        renameSession = ProjectNavigatorRename(url: url, openOnCommit: openOnCommit)
        let id = node.placeholderID
        cell.validateName = { typed in
            let name = Self.normalizedName(typed, for: url)
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"),
                  id == nil || (name.hasSuffix(".md") && name.count > 3) else {
                return NSLocalizedString("Enter a valid name", comment: "Inline rename error")
            }
            if name == url.lastPathComponent { return nil }
            let folder = url.deletingLastPathComponent()
            let reserved = Set(PendingDocumentStore.shared.placeholders(in: folder).map(\.name))
            guard reserved.contains(name) || FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
                else { return nil }
            let base = (name as NSString).deletingPathExtension
            let suggestion = url.hasDirectoryPath ? Self.uniqueURL(in: folder, base: base, extension: nil).lastPathComponent
                : MarkdownFileNaming.availableFileName(in: folder, base: base, reserved: reserved)
            return String(format: NSLocalizedString("Name taken. Try %@", comment: "Inline rename conflict"), suggestion)
        }
        cell.beginRenaming(url, in: outlineView) { [weak self] label, commit in
            self?.endRenaming(label, commit: commit, placeholderID: id)
        }
    }

    private func endRenaming(_ label: NSTextField, commit: Bool, placeholderID: UUID?) {
        guard let session = renameSession else { return }
        renameSession = nil
        let url = session.url
        var finalURL = url
        var openFileRename: (controller: DocumentSession, original: URL)?
        let labelName = Self.normalizedName(label.stringValue, for: url)
        if let placeholderID {
            label.stringValue = url.lastPathComponent
            if commit, labelName != url.lastPathComponent,
               PendingDocumentStore.shared.rename(placeholderID, to: labelName) {
                let owner = DocumentSession.all
                    .first { $0.pendingDocumentID == placeholderID }
                owner?.title = (labelName as NSString).deletingPathExtension
            }
            if folderChangedWhileRenaming {
                folderChangedWhileRenaming = false
                handleFolderChange()
            }
            return
        }
        if commit, !labelName.isEmpty, labelName != ".", labelName != "..",
           !labelName.contains("/"), !labelName.contains(":"), labelName != url.lastPathComponent {
            let renamed = url.deletingLastPathComponent().appending(path: labelName,
                directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory)
            do {
                if url.hasDirectoryPath {
                    let sessions = DocumentSession.all
                    try DocumentFolderRename.move(from: url, to: renamed, sessions: sessions,
                                                  fileURL: \.currentFileURL) { owner, original, newURL in
                        owner.handleRename(to: newURL, originalURL: original)
                    }
                } else {
                    let original = URL(fileURLWithPath: url.persistedPath)
                    let controller = DocumentSession.openController(for: url)
                    let openURL = controller?.currentFileURL
                    let openPath = openURL?.persistedPath
                    try FileManager.default.moveItem(at: url, to: renamed)
                    PinnedTabsStore.shared.migrate(from: original, to: renamed)
                    let movesOpenFile = openURL == url.standardizedFileURL
                        || (openPath == original.path && renamed.persistedPath != original.path)
                    if let controller, movesOpenFile {
                        openFileRename = (controller, original)
                    } else {
                        ViewStateStore.shared.migrateDocument(from: original, to: renamed)
                    }
                }
                finalURL = renamed
            } catch {
                showError(error)
            }
        }
        label.stringValue = finalURL.lastPathComponent
        refreshRowTextColors()
        if folderChangedWhileRenaming {
            // Replay the change that waited: it also refreshes the file index.
            folderChangedWhileRenaming = false
            handleFolderChange()
        } else if finalURL != url {
            refreshTree()
        }
        if let openFileRename {
            openFileRename.controller.handleRename(to: finalURL, originalURL: openFileRename.original)
        } else {
            let accepted = commit && (finalURL != url || labelName == url.lastPathComponent)
            session.finish(at: finalURL, committed: accepted, reveal: { self.reveal($0) }, onSelectFile: { [weak self] url in
                self?.documentSession?.present(url: url, intent: .normal, newlyCreated: true)
            })
        }
    }

    private static func normalizedName(_ typed: String, for url: URL) -> String {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.hasDirectoryPath, !name.isEmpty, name != ".", name != "..",
              (name as NSString).pathExtension.isEmpty else { return name }
        return name + ".md"
    }

    /// Expands the tree down to `url`, selects its row and returns it; nil
    /// when the item is not in the tree or the filter hides it.
    @discardableResult
    private func reveal(_ url: URL) -> Int? {
        guard let rootNode else { return nil }
        var path: [FileNode] = []
        guard collectPath(to: url.standardizedFileURL, from: rootNode, into: &path),
              let leaf = path.last else { return nil }
        expansion.restore {
            for ancestor in path.dropLast() {
                outlineView.expandItem(ancestor)
            }
        }
        syncWatchers()
        let row = outlineView.row(forItem: leaf)
        guard row >= 0 else { return nil }
        selectRow(row)
        return row
    }

    private func selectRow(_ row: Int) {
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        refreshRowTextColors()
    }

    /// The selected folder, else the open file's folder, else the root.
    private func newFileFolder() -> URL? {
        let row = outlineView.selectedRow
        if row >= 0, let node = outlineView.item(atRow: row) as? FileNode, node.isDirectory {
            return node.url
        }
        if let rootNode, let currentFileURL, currentFileURL.isDescendantOrSame(of: rootNode.url) {
            return currentFileURL.deletingLastPathComponent()
        }
        return rootNode?.url
    }

    private static func uniqueURL(in folder: URL, base: String, extension ext: String?) -> URL {
        func url(_ name: String) -> URL {
            guard let ext, !ext.isEmpty else { return folder.appending(path: name, directoryHint: .isDirectory) }
            return folder.appending(path: "\(name).\(ext)")
        }
        var candidate = url(base)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url("\(base) \(number)")
            number += 1
        }
        return candidate
    }

    // MARK: - Folder watching

    private func syncWatchers() {
        var live: Set<URL> = []
        if let rootNode { collectLoadedDirectories(rootNode, into: &live) }
        for url in live where watchers[url] == nil {
            watchers[url] = DirectoryWatcher(url: url) { [weak self] changed in
                self?.handleFolderChange(changedDirectory: changed)
            }
        }
        for (url, watcher) in watchers where !live.contains(url) {
            watcher.cancel()
            watchers.removeValue(forKey: url)
        }
    }

    private func collectLoadedDirectories(_ node: FileNode, into set: inout Set<URL>) {
        guard node.isDirectory else { return }
        set.insert(node.url.standardizedFileURL)
        guard let kids = node.cachedChildren else { return }
        for child in kids where child.isDirectory {
            collectLoadedDirectories(child, into: &set)
        }
    }

    private func cancelAllWatchers() {
        for watcher in watchers.values { watcher.cancel() }
        watchers.removeAll()
    }

    /// Closing a window drops this view without switching roots, so the
    /// watchers and their folder descriptors have to stop here.
    isolated deinit {
        cancelAllWatchers()
    }

    /// A folder in the tree changed. When the event names a folder whose
    /// children are already loaded, only that node is reloaded: the other
    /// branches keep their caches, their rows and their watchers.
    private func handleFolderChange(changedDirectory: URL? = nil) {
        if renameSession != nil {
            folderChangedWhileRenaming = true
            return
        }
        if let directory = changedDirectory, movedParents.remove(directory.standardizedFileURL.path) != nil,
           let node = rootNode?.loadedNode(atPath: directory.standardizedFileURL.path) {
            let disk = FileNode(url: directory, isDirectory: true).children()
            let rows = childrenShown(of: node).filter { $0.placeholderID == nil }
            if disk.elementsEqual(rows, by: { $0.displayName == $1.displayName && $0.isDirectory == $1.isDirectory }) {
                return
            }
        }
        let selectedURL = currentlySelectedURL()
        mergedRootChildren = nil
        if !movingChildren.isEmpty || !refreshChildren(of: changedDirectory) { refreshTree() }
        restoreSelection(afterReload: selectedURL)
        // The file index is shared with Search for Document; drop its walk so
        // both see the change.
        if isFiltering {
            applyFilter(reloadingIndex: true)
        } else if let root = rootNode?.url {
            Task { await ProjectFileIndex.shared.invalidate(root: root) }
        }
    }

    /// Reloads just the children of `directory`, if the event can be placed
    /// in the tree. Returns false when it cannot, so the caller reloads all.
    private func refreshChildren(of directory: URL?) -> Bool {
        guard let rootNode, !isFiltering else { return false }
        let scope = FolderChangeScope.select(
            changedDirectory: directory,
            root: rootNode.url,
            loadedPaths: Set(watchers.keys.map(\.path)),
            isDirectory: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
        let refreshed = expansion.restore {
            NavigatorOutlineRefresh.children(of: scope, in: outlineView, of: rootNode)
        }
        guard refreshed else { return false }
        syncWatchers()
        return true
    }

    /// Reloads the outline from disk while preserving expansion state.
    /// Selection is left to the caller.
    private func refreshTree() {
        movingChildren.removeAll()
        let expandedURLs = NavigatorOutlineRefresh.expandedURLs(in: outlineView)
        if let rootNode { invalidateCaches(rootNode) }
        visibleChildren.removeAll()
        mergedRootChildren = nil
        expansion.restore {
            outlineView.reloadData()
            if let rootNode { NavigatorOutlineRefresh.reExpand(rootNode, in: outlineView, expanded: expandedURLs) }
        }
        syncWatchers()
    }

    private func invalidateCaches(_ node: FileNode) {
        guard node.isDirectory, let kids = node.cachedChildren else { return }
        for child in kids where child.isDirectory {
            invalidateCaches(child)
        }
        node.invalidateCache()
    }

    private func currentlySelectedURL() -> URL? {
        let row = outlineView.selectedRow
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? FileNode,
              node.placeholderID == nil else { return nil }
        return node.url.standardizedFileURL
    }

    func setCurrentFile(_ url: URL?) {
        let treeURL = url.map(urlInTree)
        let opensOtherFile = treeURL != currentFileURL
        currentFileURL = treeURL
        // A newly opened file has just become recent; let it show. Before
        // the first filter result arrives, the pending match still holds
        // the recent list from before this open, so it is redone too.
        if opensOtherFile, filterBar.showsRecentOnly, let treeURL,
           visiblePaths?.contains(treeURL.path) != true {
            applyFilter()
        }
        updateSelection()
    }

    func focusPendingFileRow(_ id: UUID) {
        guard currentPendingDocumentID == id, renameSession == nil,
              let window, window.attachedSheet == nil else { return }
        updateSelection()
        window.makeFirstResponder(outlineView)
    }

    func setCurrentPendingDocument(_ id: UUID?) {
        guard id != currentPendingDocumentID else { return }
        currentPendingDocumentID = id
        updateSelection()
    }

    func pendingDocumentDidMaterialize(_ url: URL) {
        currentPendingDocumentID = nil
        refreshTree()
        setCurrentFile(url)
    }

    private func restoreSelection(afterReload selectedURL: URL?) {
        if currentPendingDocumentID == nil, let selectedURL, reveal(selectedURL) != nil { return }
        updateSelection(refreshIfMissing: false)
    }

    private func updateSelection(refreshIfMissing: Bool = true) {
        if let id = currentPendingDocumentID, let rootNode,
           let node = childrenShown(of: rootNode).first(where: { $0.placeholderID == id }) {
            let row = outlineView.row(forItem: node)
            if row >= 0 {
                selectRow(row)
                return
            }
        }
        if let url = currentFileURL, let rootNode, url.isDescendantOrSame(of: rootNode.url) {
            if reveal(url) != nil { return }
            // The file may have just changed on disk, before the watcher fires.
            if refreshIfMissing, visiblePaths == nil {
                refreshTree()
                if reveal(url) != nil { return }
            }
        }
        outlineView.deselectAll(nil)
    }

    private func urlInTree(_ url: URL) -> URL {
        let url = url.standardizedFileURL
        guard let root = rootNode?.url, !url.isDescendantOrSame(of: root),
              let path = WorkspaceFolderPath.relative(URL(fileURLWithPath: url.persistedPath),
                                                      to: URL(fileURLWithPath: root.persistedPath)) else { return url }
        return root.appending(path: path)
    }

    func setLoadingFile(_ url: URL?) {
        let target = url.map(urlInTree)
        guard target != loadingFileURL else { return }
        loadingFileURL = target
        for row in 0..<outlineView.numberOfRows {
            guard let cell = outlineView.view(
                atColumn: 0, row: row, makeIfNecessary: false
            ) as? FileCellView,
                  let node = outlineView.item(atRow: row) as? FileNode else { continue }
            cell.isLoading = isLoading(node)
        }
    }

    private func isLoading(_ node: FileNode) -> Bool {
        node.placeholderID == nil && !node.isDirectory && node.url.standardizedFileURL == loadingFileURL
    }

    private func collectPath(to targetURL: URL,
                             from root: FileNode,
                             into path: inout [FileNode]) -> Bool {
        // Skip subtrees that can't contain the target.
        guard targetURL.isDescendantOrSame(of: root.url) else { return false }

        for child in root.children() {
            if child.url.standardizedFileURL == targetURL {
                path.append(child)
                return true
            }
            if child.isDirectory {
                path.append(child)
                if collectPath(to: targetURL, from: child, into: &path) { return true }
                path.removeLast()
            }
        }
        return false
    }

    @objc private func rowClicked() {
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return }
        let row = outlineView.clickedRow
        let node = row >= 0 ? outlineView.item(atRow: row) as? FileNode : nil
        let openInNewTab = node.map {
            ProjectNavigatorInteractionPolicy.shouldOpenFileInNewTab(
                modifiers: ProjectNavigatorInteractionPolicy.Modifiers(NSApp.currentEvent?.modifierFlags ?? []),
                isDirectory: $0.isDirectory,
                isPlaceholder: $0.placeholderID != nil
            )
        } ?? false
        activateRow(row, openInNewTab: openInNewTab)
    }

    @discardableResult
    private func dismissPreview() -> Bool {
        guard let preview else { return false }
        let wasVisible = preview.isVisible
        preview.parent?.removeChildWindow(preview)
        preview.close()
        self.preview = nil
        return wasVisible
    }

    private func movePreview(_ step: Int) -> Bool {
        guard preview?.isVisible == true else { return false }
        var row = outlineView.selectedRow + step
        while row >= 0 && row < outlineView.numberOfRows {
            if let node = outlineView.item(atRow: row) as? FileNode, !node.isDirectory {
                outlineView.selectRowIndexes([row], byExtendingSelection: false)
                outlineView.scrollRowToVisible(row)
                showPreview(node)
                break
            }
            row += step
        }
        return true
    }

    private func showPreview(_ node: FileNode) {
        guard let window else { return }
        let owner: DocumentSession?
        if let id = node.placeholderID {
            owner = DocumentSession.all
                .first { $0.pendingDocumentID == id }
        } else {
            owner = DocumentSession.openController(for: node.url)
        }
        let draft = node.placeholderID != nil || owner?.hasPendingEditorChanges == true
            ? owner?.panes.editorViewController.documentSnapshot?.markdown ?? "" : nil
        let panel = preview ?? NavigatorPreviewPanel()
        panel.displayFile(node.url, draft: draft)
        if panel.parent == nil {
            let bounds = window.frame
            panel.setFrameOrigin(NSPoint(x: bounds.midX - panel.frame.width / 2,
                                         y: bounds.midY - panel.frame.height / 2))
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        preview = panel
    }

    private func activateRow(_ row: Int, openInNewTab: Bool = false) {
        dismissPreview()
        guard row >= 0, let node = outlineView.item(atRow: row) as? FileNode else { return }
        if let id = node.placeholderID {
            if id != currentPendingDocumentID { onSelectPendingDocument?(id) }
            return
        }
        if node.isDirectory {
            // Disclosure buttons handle their own clicks in AppKit; this
            // action covers the folder's name, icon, remaining row area,
            // and keyboard activation.
            toggleExpansion(of: node)
        } else {
            if openInNewTab {
                documentSession?.openInNewTab(node.url)
                return
            }
            outlineView.activateFile(node.url, current: currentFileURL, onSelect: onSelectFile)
        }
    }

    private func toggleExpansion(of node: FileNode) {
        if outlineView.isItemExpanded(node) {
            outlineView.collapseItem(node)
        } else {
            outlineView.expandItem(node)
        }
    }

    private func menuItemURL(_ sender: NSMenuItem) -> URL? {
        if let target = sender.representedObject as? ProjectNavigatorContextMenuTarget {
            return target.url
        }
        return sender.representedObject as? URL
    }

    @objc private func showInFinder(_ sender: NSMenuItem) {
        guard let url = menuItemURL(sender) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func togglePinnedTab(_ sender: NSMenuItem) {
        if let url = menuItemURL(sender) { PinnedTabsStore.shared.toggle(url) }
    }

    @objc private func openInNewTab(_ sender: NSMenuItem) {
        guard let url = menuItemURL(sender),
              let controller = documentSession else { return }
        controller.openInNewTab(url)
    }

    @objc private func openInNewWindow(_ sender: NSMenuItem) {
        guard let url = menuItemURL(sender),
              let controller = documentSession else { return }
        controller.openInNewWindow(url)
    }

    @objc private func newFileFromContextMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ProjectNavigatorContextMenuTarget else { return }
        createItem(contents: Data(), in: target.creationFolderURL)
    }

    @objc private func newFolderFromContextMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ProjectNavigatorContextMenuTarget else { return }
        createItem(contents: nil, in: target.creationFolderURL)
    }

    @objc private func renameFromContextMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ProjectNavigatorContextMenuTarget,
              let row = target.renameRow else { return }
        beginRenaming(target.url, row: row)
    }

    @objc private func toggleFavorite(_ sender: NSMenuItem) {
        guard let url = menuItemURL(sender) else { return }
        FavoriteFolders.toggle(url)
    }

    @objc private func showFolderAsRoot(_ sender: NSMenuItem) {
        guard let url = menuItemURL(sender) else { return }
        onRequestRoot?(url)
    }

    private func folderMenuItem(_ folder: URL) -> NSMenuItem {
        // A long name must not widen the menu: cut it in the middle.
        // The tooltip has the full path.
        var name = FileManager.default.displayName(atPath: folder.path)
        let limit = 26
        if name.count > limit {
            let half = (limit - 1) / 2
            name = name.prefix(half) + "…" + name.suffix(limit - 1 - half)
        }
        let item = NSMenuItem(title: name, action: #selector(showFolderAsRoot(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = folder
        item.toolTip = (folder.path as NSString).abbreviatingWithTildeInPath
        let icon = NSWorkspace.shared.icon(forFile: folder.path)
        icon.size = NSSize(width: 16, height: 16)
        item.image = icon
        return item
    }

    /// Shows the root on the folder button. The button draws its own
    /// item, not the menu's selection, so a click on a menu item never
    /// shows on it. The rest of the menu waits for `rebuildFolderMenu`.
    private func showRootOnFolderButton() {
        folderPopUp.removeAllItems()
        guard let root = rootNode?.url, let cell = folderPopUp.cell as? NSPopUpButtonCell else { return }
        cell.usesItemFromMenu = false
        cell.menuItem = folderMenuItem(root)
        // A menu needs an item to open; `rebuildFolderMenu` replaces it.
        folderPopUp.menu?.addItem(folderMenuItem(root))
    }

    /// Fills the folder menu: the favorites, the folders shown last, and
    /// adding the root (shown on the button) to the favorites.
    @objc private func rebuildFolderMenu() {
        // Refilled in place: the menu is about to open.
        guard let menu = folderPopUp.menu, let root = rootNode?.url.standardizedFileURL else { return }
        // The user opened the menu the tip points to.
        favoritesTip.invalidate()
        menu.removeAllItems()
        // The button shows the root's item, wherever it is in the menu.
        var rootItem: NSMenuItem?
        defer { if let rootItem { folderPopUp.select(rootItem) } }

        // Favorites first. A root that is a favorite shows there only.
        let favorites = FavoriteFolders.all.filter(\.isExistingDirectory)
        if !favorites.isEmpty {
            menu.addItem(.sectionHeader(title: NSLocalizedString("Favorites", comment: "Project navigator root menu section")))
            for favorite in favorites {
                let item = folderMenuItem(favorite)
                if favorite == root { rootItem = item }
                menu.addItem(item)
            }
        }

        // Then the folders shown last. A root that is not a favorite is
        // the newest of them.
        let recents = RecentFolders.menuFolders(root: root, favorites: favorites)
        if !recents.isEmpty {
            if !favorites.isEmpty { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: NSLocalizedString("Recent", comment: "Project navigator root menu section")))
            for recent in recents {
                let item = folderMenuItem(recent)
                if recent == root { rootItem = item }
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let name = FileManager.default.displayName(atPath: root.path)
        let isFavorite = favorites.contains(root)
        let toggle = NSMenuItem(
            title: String(format: isFavorite
                ? NSLocalizedString("Remove “%@” from Favorites", comment: "Project navigator root menu; folder name")
                : NSLocalizedString("Add “%@” to Favorites", comment: "Project navigator root menu; folder name"),
                name),
            action: #selector(toggleFavorite(_:)),
            keyEquivalent: "")
        toggle.target = self
        toggle.representedObject = root
        menu.addItem(toggle)
    }

    @objc private func copyPath(_ sender: NSMenuItem) {
        guard let url = menuItemURL(sender) else { return }
        ContextMenuPasteboard.copyPath(of: url)
    }

    @objc private func copyContents(_ sender: NSMenuItem) {
        guard let url = menuItemURL(sender) else { return }
        let change = NSPasteboard.general.changeCount
        let controllers = DocumentSession.all
        let current = (window?.windowController as? DocumentWindowController)?.selected
        if let owner = ([current].compactMap { $0 } + controllers).first(where: {
            $0.currentFileURL?.standardizedFileURL == url.standardizedFileURL
        }) {
            let editor = owner.panes.editorViewController
            editor.fetchMarkdownSnapshot { [weak owner] snapshot in
                guard NSPasteboard.general.changeCount == change,
                      owner?.currentFileURL?.standardizedFileURL == url.standardizedFileURL else { return }
                switch snapshot {
                case .ready(let markdown): ContextMenuPasteboard.copyText(markdown)
                case .composing:
                    editor.showPasteHint(NSLocalizedString("Finish typing before copying the document.", comment: "Copy while composing"))
                case .unavailable: NSSound.beep()
                }
            }
            return
        }
        Task { @concurrent in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            await MainActor.run {
                guard NSPasteboard.general.changeCount == change else { return }
                ContextMenuPasteboard.copyText(text)
            }
        }
    }

    // MARK: - Moving to the Trash

    @objc private func moveToTrashFromMenu(_ sender: NSMenuItem) {
        guard let window, window.attachedSheet == nil, let url = menuItemURL(sender) else { return }
        moveToTrash(url)
    }

    private func moveToTrash(_ url: URL) {
        guard let window, let projectRoot = rootNode?.url, url.isDescendantOrSame(of: projectRoot) else { return }
        let history = SidebarTrashHistories.shared.history(for: projectRoot)
        guard let operation = history.begin(.trash, in: window) else { return }
        trash(url, projectRoot: projectRoot, history: history, operation: operation)
    }

    func routesTrashHistory(for projectRoot: URL?, inEmptyDocumentState: Bool) -> Bool {
        guard let projectRoot, projectRoot == rootNode?.url else { return false }
        return outlineView.routesTrashHistory(inEmptyDocumentState: inEmptyDocumentState)
    }

    func activateSelectedRowFromMainMenu(eventType: NSEvent.EventType?) -> Bool {
        outlineView.activateSelectedRowFromMainMenu(eventType: eventType)
    }

    func canPerformTrashHistory(_ operation: SidebarTrashHistory.Operation) -> Bool {
        guard let projectRoot = rootNode?.url else { return false }
        return SidebarTrashHistories.shared.canPerform(operation, for: projectRoot)
    }

    func performTrashHistory(_ direction: SidebarTrashHistory.Operation) {
        guard let window, let projectRoot = rootNode?.url,
              let started = SidebarTrashHistories.shared.begin(direction, for: projectRoot, in: window)
        else { return }
        let history = started.history
        let operation = started.id
        guard let item = history.currentItem(for: operation) else { history.cancel(operation); return }
        if direction == .redo {
            trash(item.originalURL, projectRoot: projectRoot, history: history, operation: operation, redoing: item)
            return
        }
        FolderWriteAccess.withAccess(to: item.originalURL.deletingLastPathComponent(), presenting: window,
                                     grantRoot: projectRoot, { [weak self] in
            guard history.isCurrent(operation), self?.rootNode?.url == projectRoot else {
                throw CocoaError(.userCancelled)
            }
            do {
                try item.putBack()
            } catch {
                guard !FolderWriteAccess.isPermissionError(error) else { throw error }
                history.discardFailedItem(operation, error: error)
                throw TrashFailure(
                    message: NSLocalizedString("Taro couldn’t put back “%@”.", comment: "Put Back failure message"),
                    url: item.originalURL, underlying: error)
            }
        }, then: { [weak self] in
            history.didRestore(operation)
            self?.didRestore(item.originalURL)
        }, cancel: { history.cancel(operation) })
    }

    private func confirmTrash(_ url: URL, reasons: DocumentTrashResolution.Confirmation,
                              in window: NSWindow, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(
            format: NSLocalizedString("Move “%@” to the Trash?", comment: "Trash confirmation title"),
            FileManager.default.displayName(atPath: url.path))
        var messages: [String] = []
        if reasons.contains(.nonEmptyFolder) {
            messages.append(NSLocalizedString("This folder is not empty. Everything inside it will be moved to the Trash.",
                                              comment: "Trash folder confirmation message"))
        }
        if reasons.contains(.unsavedDocuments) {
            messages.append(NSLocalizedString("Open documents affected by this move have unsaved changes. Those changes will be lost.",
                                              comment: "Trash unsaved changes confirmation"))
        } else if !DocumentSession.windows(showingDocumentAt: url).isEmpty {
            messages.append(NSLocalizedString("Documents inside it that are open in Taro will be closed.",
                                              comment: "Trash folder confirmation message"))
        }
        alert.informativeText = messages.joined(separator: " ")
        let move = alert.addButton(withTitle: NSLocalizedString("Move to Trash", comment: "Trash confirmation button"))
        move.hasDestructiveAction = true
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn)
        }
    }

    private enum TrashResult {
        case confirmation(DocumentTrashResolution.Confirmation)
        case trashed(SidebarTrashItem)
    }

    private func trash(_ url: URL, projectRoot: URL, history: SidebarTrashHistory, operation: UUID,
                       redoing item: SidebarTrashItem? = nil,
                       confirmed: DocumentTrashResolution.Confirmation = []) {
        guard history.isCurrent(operation), let window else { history.cancel(operation); return }
        FolderWriteAccess.withAccess(to: url.deletingLastPathComponent(), presenting: window,
                                     grantRoot: projectRoot, { [weak self] () throws -> TrashResult in
            guard history.isCurrent(operation), self?.rootNode?.url == projectRoot else {
                throw CocoaError(.userCancelled)
            }
            // Recheck on retries from the access panel, when another window may have changed.
            let hasUnsavedDocuments = DocumentSession.windows(showingDocumentAt: url).contains {
                $0.hasPendingEditorChanges || $0.panes.editorViewController.isComposing == true
            }
            let reasons = DocumentTrashResolution.confirmation(for: url, hasUnsavedDocuments: hasUnsavedDocuments)
            if !reasons.isSubset(of: confirmed) { return .confirmation(reasons) }
            do {
                return .trashed(try SidebarTrashItem.moveToTrash(url, redoing: item))
            } catch {
                guard !FolderWriteAccess.isPermissionError(error) else { throw error }
                history.discardFailedItem(operation, error: error)
                throw TrashFailure(
                    message: NSLocalizedString("Taro couldn’t move “%@” to the Trash.", comment: "Trash failure message"),
                    url: url, underlying: error)
            }
        }, then: { [weak self, weak window] result in
            switch result {
            case .confirmation(let reasons):
                guard let self, let window else { history.cancel(operation); return }
                self.confirmTrash(url, reasons: reasons, in: window) { [weak self] accepted in
                    guard accepted, let self else { history.cancel(operation); return }
                    self.trash(url, projectRoot: projectRoot, history: history, operation: operation,
                               redoing: item, confirmed: reasons)
                }
            case .trashed(let item):
                history.didTrash(item, for: operation)
                self?.didTrash(url)
            }
        }, cancel: { history.cancel(operation) })
    }

    private func didRestore(_ url: URL) {
        documentSession?.panes.setSidebarMode(.files)
        handleFolderChange(changedDirectory: url.deletingLastPathComponent())
        if reveal(url) == nil, isFiltering {
            filterBar.clearFilter()
            reveal(url)
        }
    }

    private func didTrash(_ url: URL) {
        DocumentSession.documentsLeftForTrash(at: url)
        handleFolderChange(changedDirectory: url.deletingLastPathComponent())
        // With nothing selected — the open file was the item — the folder
        // above takes the selection, as it does in Finder.
        let parent = url.deletingLastPathComponent().standardizedFileURL
        if outlineView.selectedRow == -1, let root = rootNode?.url,
           parent != root, parent.isDescendantOrSame(of: root) {
            reveal(parent)
        }
    }
}

private struct TrashFailure: LocalizedError {
    let message: String
    let url: URL
    let underlying: Error

    var errorDescription: String? {
        String(format: message, FileManager.default.displayName(atPath: url.path))
    }

    var recoverySuggestion: String? { underlying.localizedDescription }
}

extension ProjectNavigatorView {
    private func contextMenuContent(at row: Int) -> NavigatorOutlineView.MenuContent? {
        guard row >= 0, let node = outlineView.item(atRow: row) as? FileNode,
              node.placeholderID == nil else { return nil }
        let url = node.url
        let editorItems = node.isDirectory
            ? []
            : documentSession?.host.contextMenuEditorItems(for: url) ?? []
        let context: ContextMenuContext
        if node.isDirectory {
            context = .sidebarFolder(
                url: url,
                isFavorite: FavoriteFolders.contains(url),
                canSetAsRoot: url.standardizedFileURL != rootNode?.url.standardizedFileURL
            )
        } else {
            context = .sidebarFile(url: url, hasExternalEditor: editorItems.first?.isEnabled == true)
        }

        var editorItemOverrides: [ContextMenuItemID: NSMenuItem] = [:]
        for (id, item) in zip([ContextMenuItemID.openWithExternalEditor, .openAs], editorItems) {
            editorItemOverrides[id] = item
        }
        if !node.isDirectory && PinnedTabsStore.shared.contains(url) {
            let item = NSMenuItem(title: NSLocalizedString("Unpin Tab", comment: ""),
                                  action: #selector(togglePinnedTab(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.image = NSImage(systemSymbolName: "pin.slash", accessibilityDescription: nil)
            editorItemOverrides[.togglePinnedTab] = item
        }
        let builder = AppKitContextMenuBuilder(target: self, actions: [
            .togglePinnedTab: #selector(togglePinnedTab(_:)),
            .openInNewTab: #selector(openInNewTab(_:)),
            .openInNewWindow: #selector(openInNewWindow(_:)),
            .newFile: #selector(newFileFromContextMenu(_:)),
            .newFolder: #selector(newFolderFromContextMenu(_:)),
            .rename: #selector(renameFromContextMenu(_:)),
            .setAsRootFolder: #selector(showFolderAsRoot(_:)),
            .addToFavorites: #selector(toggleFavorite(_:)),
            .removeFromFavorites: #selector(toggleFavorite(_:)),
            .showInFinder: #selector(showInFinder(_:)),
            .copyFileContents: #selector(copyContents(_:)),
            .copyPath: #selector(copyPath(_:)),
            .moveToTrash: #selector(moveToTrashFromMenu(_:)),
        ])
        let resolved = ContextMenuResolution.resolve(
            context: context,
            blueprint: .sidebar(for: context.surface)
        )
        let target = ProjectNavigatorContextMenuTarget(
            url: url,
            isDirectory: node.isDirectory,
            row: row
        )
        return .init(builder: builder, resolved: resolved, target: target, overrides: editorItemOverrides)
    }

    private var documentSession: DocumentSession? {
        (outlineView.window?.windowController as? DocumentWindowController)?.selected
    }

    /// Theme accent for the selected file row before macOS 27 — the link
    /// color, matching the TOC outline's treatment. Nil without a link
    /// override. macOS 27 keeps the plain label color.
    fileprivate var themeAccent: NSColor? {
        let isDark = effectiveAppearance
            .bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return ThemeColorsSetting.current.color(.linkColor, isDark ? .dark : .light)
    }

    func refreshRowTextColors() {
        let accent = themeAccent ?? .controlAccentColor
        let selected = outlineView.selectedRow
        for row in 0..<outlineView.numberOfRows {
            guard let cell = outlineView.view(
                atColumn: 0, row: row, makeIfNecessary: false
            ) as? SidebarLabelCellView, !cell.label.isEditable else { continue }
            cell.label.textColor = SidebarLabelCellView.textColor(
                selected: row == selected, accent: accent)
        }
    }
}

extension ProjectNavigatorView: NSOutlineViewDataSource {

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? FileNode, node.placeholderID == nil else { return nil }
        return node.url as NSURL
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        dragSources = draggedItems.compactMap { $0 as? FileNode }
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragSources = []
        springLoad(nil)
    }

    private func springLoad(_ folder: FileNode?) {
        guard springFolder !== folder else { return }
        springTimer?.invalidate()
        springTimer = nil
        springFolder = folder
        guard let folder, !outlineView.isItemExpanded(folder), outlineView.isExpandable(folder) else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.45
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                guard let folder = self.springFolder, let window = self.window else { self.springLoad(nil); return }
                let outline = self.outlineView
                let point = outline.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                guard !self.isFiltering, outline.visibleRect.contains(point),
                      outline.row(at: point) == outline.row(forItem: folder) else {
                    self.springLoad(nil)
                    return
                }
                guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
                self.springLoad(nil)
                outline.animator().expandItem(folder)
            }
        }
        springTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func dropTarget(for item: FileNode?) -> FileNode? {
        guard item?.placeholderID == nil else { return nil }
        guard let item else { return rootNode }
        if item.isDirectory { return item }
        return (outlineView.parent(forItem: item) as? FileNode) ?? rootNode
    }

    func movable(_ sources: [FileNode], into folder: FileNode) -> [FileNode] {
        guard let rootNode, !isFiltering, renameSession == nil, folder.isDirectory,
              folder.placeholderID == nil, sources.allSatisfy({ $0.placeholderID == nil }) else { return [] }
        let root = rootNode.url.resolvingSymlinksInPath()
        let target = folder.url.resolvingSymlinksInPath()
        guard target.isDescendantOrSame(of: root),
              (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [] }
        let top = sources.filter { node in
            !sources.contains { $0 !== node && $0.isDirectory && node.url.isDescendantOrSame(of: $0.url) }
        }
        for node in top {
            let url = node.url.resolvingSymlinksInPath()
            guard url.path != root.path, url.isDescendantOrSame(of: root),
                  url.deletingLastPathComponent().path != target.path,
                  !target.isDescendantOrSame(of: url),
                  (try? node.url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return [] }
        }
        return top
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard info.draggingSource as? NSOutlineView === self.outlineView,
              let folder = dropTarget(for: item as? FileNode), !movable(dragSources, into: folder).isEmpty else {
            springLoad(nil)
            return []
        }
        springLoad(folder === rootNode ? nil : folder)
        outlineView.setDropItem(folder === rootNode ? nil : folder, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        springLoad(nil)
        guard info.draggingSource as? NSOutlineView === self.outlineView,
              let folder = dropTarget(for: item as? FileNode) else { return false }
        return moveNodes(dragSources, into: folder)
    }

    @discardableResult
    func moveNodes(_ nodes: [FileNode], into folder: FileNode) -> Bool {
        let sources = movable(nodes, into: folder)
        guard !sources.isEmpty, let rootNode else { return false }
        var names = Set<String>()
        let moves = sources.map { node in
            (node, folder.url.appendingPathComponent(node.displayName, isDirectory: node.isDirectory))
        }
        for (node, destination) in moves {
            guard names.insert(node.displayName).inserted,
                  !FileManager.default.fileExists(atPath: destination.path) else {
                showError(CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path]))
                return false
            }
        }
        // A grant may retry the operation. Keep the completed prefix so a
        // later permission failure cannot replay a successful move.
        var completed = 0
        func finish() {
            guard completed > 0 else { return }
            Task { await ProjectFileIndex.shared.invalidate(root: rootNode.url) }
            guard self.rootNode === rootNode else { return }
            let (source, destination) = moves[completed - 1]
            if moves.count == 1 {
                self.animateMove(source, into: folder, destination: destination)
            } else {
                self.refreshTree()
                self.reveal(destination)
            }
        }
        FolderWriteAccess.withAccess(to: folder.url, presenting: window, grantRoot: rootNode.url) {
            for (source, destination) in moves.dropFirst(completed) {
                let parent = source.url.deletingLastPathComponent()
                try FolderWriteAccess.withScopedAccess(to: parent) {
                    guard self.rootNode === rootNode, !self.movable([source], into: folder).isEmpty else {
                        throw CocoaError(.userCancelled)
                    }
                    guard !FileManager.default.fileExists(atPath: destination.path) else {
                        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
                    }
                    try DocumentFolderRename.move(from: source.url, to: destination, sessions: DocumentSession.all,
                                                  fileURL: \.currentFileURL) { owner, original, url in
                        owner.handleRename(to: url, originalURL: original)
                    }
                }
                completed += 1
                self.movedParents.formUnion([parent.standardizedFileURL.path, folder.url.standardizedFileURL.path])
            }
        } then: {
            finish()
        } cancel: {
            finish()
        }
        return true
    }

    private func animateMove(_ source: FileNode, into folder: FileNode, destination: URL) {
        guard outlineView.row(forItem: source) >= 0 else {
            refreshTree()
            reveal(destination)
            return
        }
        let oldParent = outlineView.parent(forItem: source) as? FileNode
        let newParent = folder === rootNode ? nil : folder
        let oldIndex = outlineView.childIndex(forItem: source)
        guard let rootNode, oldIndex >= 0,
              newParent == nil || outlineView.isItemExpanded(folder),
              !outlineView.isItemExpanded(source), !isFiltering else {
            refreshTree()
            reveal(destination)
            return
        }
        let old = oldParent ?? rootNode
        var before = childrenShown(of: old)
        var after = childrenShown(of: folder)
        guard before.indices.contains(oldIndex), before[oldIndex] === source,
              !after.contains(where: { $0.url == destination }) else {
            refreshTree()
            reveal(destination)
            return
        }
        let index = after.firstIndex { FileNode.orderedBefore(source, $0) } ?? after.count
        before.remove(at: oldIndex)
        after.insert(source, at: index)
        // AppKit tracks the row by identity until the animation finishes.
        movingChildren = [old: before, folder: after]
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, self.rootNode === rootNode, self.movingChildren[old] != nil else { return }
            self.refreshTree()
            self.reveal(destination)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            outlineView.beginUpdates()
            outlineView.moveItem(at: oldIndex, inParent: oldParent, to: index, inParent: newParent)
            outlineView.endUpdates()
        } completionHandler: {
            MainActor.assumeIsolated { finish() }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? FileNode { return childrenShown(of: node).count }
        return rootNode.map { childrenShown(of: $0).count } ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? FileNode { return childrenShown(of: node)[index] }
        return childrenShown(of: rootNode!)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? FileNode else { return false }
        return node.isDirectory && !childrenShown(of: node).isEmpty
    }
}
extension ProjectNavigatorView: NSOutlineViewDelegate {

    func outlineView(_ outlineView: NSOutlineView,
                     viewFor tableColumn: NSTableColumn?,
                     item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let cell = fileCell()

        cell.isLoading = isLoading(node)
        cell.label.stringValue = node.displayName
        let icon = node.placeholderID == nil
            ? NSWorkspace.shared.icon(forFile: node.url.path)
            : NSWorkspace.shared.icon(for: UTType(filenameExtension: "md") ?? .plainText)
        icon.size = NSSize(width: 16, height: 16)
        cell.imageView?.image = icon
        let row = outlineView.row(forItem: node)
        cell.label.textColor = SidebarLabelCellView.textColor(
            selected: row >= 0 && row == outlineView.selectedRow,
            accent: themeAccent ?? .controlAccentColor)
        return cell
    }

    private func fileCell() -> FileCellView {
        let identifier = NSUserInterfaceItemIdentifier("FileCell")
        let cell: FileCellView
        if let recycled = outlineView.makeView(withIdentifier: identifier, owner: self) as? FileCellView {
            cell = recycled
        } else {
            cell = FileCellView(identifier: identifier)
        }
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        QuietSelectionRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        return 24
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        refreshRowTextColors()
    }

    /// A pointer click must not move the selection away from the committed
    /// file: the highlight only follows after navigation actually succeeds
    /// (`setCurrentFile`). Keyboard navigation (`↑`/`↓`) moves selection so
    /// the user can browse and press Command-O to open. Directories stay
    /// selectable — they have no navigation side effect.
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? FileNode else { return false }
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return node.placeholderID == nil }
        return ProjectNavigatorSelectionPolicy.shouldSelectItem(
            eventType: NSApp.currentEvent?.type,
            isDirectory: node.isDirectory,
            placeholderID: node.placeholderID,
            currentPendingDocumentID: currentPendingDocumentID,
            itemURL: node.url,
            currentFileURL: currentFileURL
        )
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !expansion.isRestoring else { return }
        if let node = recordFolderExpansion(notification, expanded: true) {
            expansion.restore { restoreSavedFolders(below: node) }
        }
        // Newly loaded subtrees need watchers.
        syncWatchers()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        _ = recordFolderExpansion(notification, expanded: false)
    }

    private func recordFolderExpansion(_ notification: Notification, expanded: Bool) -> FileNode? {
        guard let node = notification.userInfo?["NSObject"] as? FileNode,
              expansion.shouldRecord(node, filtered: isFiltering || visiblePaths != nil),
              let root = rootNode?.url, let path = WorkspaceFolderPath.relative(node.url, to: root) else { return nil }
        ViewStateStore.shared.setFolder(path, expanded: expanded, for: root)
        return node
    }

    private func restoreSavedFolders(below node: FileNode) {
        guard let root = rootNode?.url else { return }
        let paths = ViewStateStore.shared.expandedFolders(for: root)
        guard !paths.isEmpty else { return }
        let urls = WorkspaceFolderPath.urls(for: paths, under: root)
        NavigatorOutlineRefresh.reExpand(node, in: outlineView, expanded: urls)
    }
}
