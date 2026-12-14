import AppKit

enum NavigationScrollTarget {
    case anchor(String)
    case heading(Int)
    case position(CGFloat)
    case history(DocumentSession.HistoryEntry)
}

@MainActor
final class DocumentPanes {
    let sidebarViewController = SidebarViewController()
    let inspectorViewController = InspectorViewController()
    weak var split: MainSplitViewController?
    var sidebarCollapsed = SidebarVisibility.read()
    var inspectorCollapsed = true
    var prefersInspector = false
    var isInspectorVisible: Bool { split?.isInspectorVisible == true }
    var isSidebarVisible: Bool { split?.isSidebarVisible == true }

    let editorViewController = EditorViewController()
    var onSelectFile: ((URL) -> Void)?
    var onSelectPendingDocument: ((UUID) -> Void)?
    var onOpenMarkdownLink: ((URL, Bool) -> Void)?
    var onLoad: (() -> Void)?
    var onLiveMetadataNeedsRefresh: (() -> Void)?
    private var fileName = ""
    private var pendingScroll: NavigationScrollTarget?

    init() {
        let sidebarVC = sidebarViewController
        sidebarVC.headingAtIndex = { [weak self] index in
            self?.editorViewController.headingMenuTarget(at: index)
        }
        sidebarVC.onSelectHeading = { [weak self] index, _ in
            self?.sidebarViewController.setActiveHeading(index)
            self?.editorViewController.scrollToHeading(index)
        }
        sidebarVC.onSelectFile = { [weak self] url in self?.onSelectFile?(url) }
        sidebarVC.onSelectPendingDocument = { [weak self] id in self?.onSelectPendingDocument?(id) }

        editorViewController.onOutlineChange = { [weak self] outline in
            guard let self else { return }
            if self.isInspectorVisible { self.onLiveMetadataNeedsRefresh?() }
            self.sidebarViewController.refreshOutline(outline: outline.tree, fileName: self.fileName)
        }
        editorViewController.onActiveHeadingChange = { [weak self] index in
            self?.sidebarViewController.setActiveHeading(index >= 0 ? index : nil)
        }
        editorViewController.onOpenMarkdownLink = { [weak self] url, openInNewTab in
            self?.onOpenMarkdownLink?(url, openInNewTab)
        }
        editorViewController.onLoad = { [weak self] in
            guard let self else { return }
            self.editorViewController.restoreNavigationScroll(to: self.pendingScroll)
            self.pendingScroll = nil
            self.onLoad?()
        }
    }

    func display(markdown: String, fileName: String, url: URL?, mode: EditorMode) {
        sidebarViewController.loadViewIfNeeded()
        self.fileName = fileName
        sidebarViewController.prepare(for: url)
        sidebarViewController.setActiveHeading(nil)
        sidebarViewController.refreshOutline(outline: [], fileName: fileName)
        inspectorViewController.setSelectedText(nil)
        editorViewController.load(markdown: markdown, fileURL: url, mode: mode)
        if isInspectorVisible { onLiveMetadataNeedsRefresh?() }
    }

    func updateInspectorSelection(_ text: String?) {
        inspectorViewController.setSelectedText(text)
    }

    func applyLiveInspectorUpdate(_ metadata: DocumentMetadata) {
        var metadata = metadata
        if editorViewController.hasLoadedDocument {
            metadata.headingCount = editorViewController.headings.count
        }
        let editor = editorViewController
        let version = editor.docVersion
        let revision = editor.documentSnapshot?.details?.contentRevision
        inspectorViewController.locateProperty = { [weak editor] key in
            guard let revision else { return }
            editor?.locateProperty(key, version: version, revision: revision)
        }
        inspectorViewController.display(metadata: metadata)
    }

    func openFileURLDidChange(_ url: URL) {
        updateFileURL(url)
        sidebarViewController.openFileURLDidChange(url)
        onLiveMetadataNeedsRefresh?()
    }

    func setCurrentPendingDocument(_ id: UUID?) {
        sidebarViewController.loadViewIfNeeded()
        sidebarViewController.setCurrentPendingDocument(id)
    }

    func pendingDocumentDidMaterialize(_ url: URL) {
        updateFileURL(url)
        sidebarViewController.pendingDocumentDidMaterialize(url)
        onLiveMetadataNeedsRefresh?()
    }

    private func updateFileURL(_ url: URL) {
        fileName = MarkdownDocument.displayName(for: url)
        editorViewController.sourceFileURLDidChange(url)
        inspectorViewController.updateFileURL(url)
    }

    func openFolder(_ folderURL: URL, selectedFileURL: URL?, revealSidebar: Bool = true) {
        sidebarViewController.loadViewIfNeeded()
        sidebarViewController.openFolder(folderURL, selectedFileURL: selectedFileURL)
        setSidebarMode(.files)
        if revealSidebar { showSidebar() }
    }

    func setLoadingFile(_ fileURL: URL?) {
        sidebarViewController.setLoadingFile(fileURL)
        editorViewController.setLoading(fileURL != nil)
    }

    func clearContent() {
        pendingScroll = nil
        editorViewController.clearDocument()
        sidebarViewController.setActiveHeading(nil)
        sidebarViewController.refreshOutline(outline: [], fileName: "")
        inspectorViewController.setSelectedText(nil)
    }

    /// The window keeps its folder but holds no document: the page area
    /// shows the empty page, and the inspector reports nothing.
    func showEmptyDocumentState(onNewDocument: @escaping () -> Void, onOpenDocument: @escaping () -> Void) {
        editorViewController.showEmptyStatePage(onNewDocument: onNewDocument, onOpenDocument: onOpenDocument)
        if isInspectorVisible { inspectorViewController.display(metadata: DocumentMetadata()) }
    }

    /// The open file left and nothing took its place: the tree keeps its
    /// root and loses its selection, so the next click is a fresh open.
    func openFileClosed() {
        sidebarViewController.openFileClosed()
    }

    func prepareToScrollAfterNavigation(to target: NavigationScrollTarget?) {
        pendingScroll = target
    }

    func scrollToHeadingWhenReady(_ index: Int) {
        if editorViewController.hasLoadedDocument { editorViewController.scrollToHeading(index) }
        else { pendingScroll = .heading(index) }
    }

    func scrollToAnchorWhenReady(_ fragment: String) {
        if editorViewController.hasLoadedDocument { editorViewController.scrollToAnchor(fragment) }
        else { pendingScroll = .anchor(fragment) }
    }

    var sidebarMode: SidebarViewController.Mode {
        sidebarViewController.currentMode
    }

    func setSidebarMode(_ mode: SidebarViewController.Mode) {
        sidebarViewController.setMode(mode)
        if mode == .outline { editorViewController.refreshActiveHeading() }
    }

    func focusSidebarRows() {
        sidebarViewController.focusRows { [weak self] in self?.editorViewController.returnFromSidebar() }
    }

    func focusPendingFileRow(_ id: UUID) {
        guard isSidebarVisible else { return }
        sidebarViewController.focusPendingFileRow(id)
    }

    func revealOpenFileInNavigator() {
        sidebarViewController.revealOpenFile()
    }

    func applyThemeColors() {
        editorViewController.applyAppearance()
        sidebarViewController.refreshRowTextColors()
    }

    func applyTextSizeSetting() {
        editorViewController.setZoom(TextSizeSetting.currentZoom, persist: false)
    }

    func installFormattingBar(_ bar: NSView) {
        editorViewController.installFormattingBar(bar)
    }

    func removeFormattingBar() {
        editorViewController.removeFormattingBar()
    }

    func installFindOverlay(_ bar: NSView) {
        editorViewController.installFindOverlay(bar)
    }

    /// The project the sidebar has mounted, which the document search
    /// palette searches.
    var projectRootURL: URL? { sidebarViewController.projectRootURL }

    var trashHistoryNavigator: ProjectNavigatorView? {
        sidebarViewController.trashHistoryNavigator(inEmptyDocumentState: editorViewController.canvas.isEmpty)
    }

    func activateMainMenuOpen(eventType: NSEvent.EventType?) -> Bool {
        sidebarViewController.activateMainMenuOpen(eventType: eventType)
    }

    func showSidebar() {
        sidebarCollapsed = false
        split?.showSidebar()
    }
}
