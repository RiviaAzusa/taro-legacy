//
//  DocumentWindowController+EmptyState.swift
//  md-preview
//
//  What happens to windows whose document left for the Trash.
//

import Cocoa

extension DocumentWindowController {
    var isShowingEmptyState: Bool {
        mainSplit?.editorViewController.canvas.isEmpty == true
    }

    /// The windows whose open document is `url` itself or inside it, so a
    /// file or folder about to be trashed can say what it takes with it.
    static func windows(showingDocumentAt url: URL) -> [DocumentWindowController] {
        NSDocumentController.shared.documents
            .flatMap(\.windowControllers)
            .compactMap { $0 as? DocumentWindowController }
            .filter { $0.showsDocument(at: url) }
    }

    /// True when the open file, or the folder an unwritten document is
    /// about to be made in, is `url` or inside it.
    func showsDocument(at url: URL) -> Bool {
        if let currentFileURL, DocumentTrashResolution.affects(currentFileURL, trashed: url) { return true }
        if let workspace = pendingNewDocument?.workspaceRoot,
           DocumentTrashResolution.affects(workspace, trashed: url) { return true }
        return false
    }

    /// `url` has left for the Trash. Every window showing it, or something
    /// inside it, drops that document at once: the reader threw the file
    /// away, so there is nothing to save and nothing to warn about. A window
    /// left without a tab keeps its folder and shows the empty page; with
    /// other tabs, the tab closes and the window moves on to its neighbor.
    static func documentsLeftForTrash(at url: URL) {
        PinnedTabsStore.shared.remove(url)
        let controllers = windows(showingDocumentAt: url)
        // Every session ends before any window closes, so each window is
        // counted as a tab while the others decide.
        for controller in controllers { controller.endDocumentSession() }
        for controller in controllers {
            let isOnlyTab = controller.tabs.count <= 1
            let disposition = DocumentTrashResolution.disposition(
                isOnlyTab: isOnlyTab, hasFolder: controller.mainSplit?.projectRootURL != nil)
            switch disposition {
            case .showEmptyState: controller.showEmptyDocumentState()
            case .closeWindow: controller.documentWindow.close()
            }
        }
    }

    /// Stops the watch, cancels pending loads and saves, and forgets the
    /// unsaved changes. The document is gone: the window must not ask about
    /// it, recreate it, or offer to save it.
    private func endDocumentSession() {
        removePendingPlaceholder()
        pendingNewDocument = nil
        navigationRequestID = nil
        pendingInspectorRefresh?.cancel()
        pendingInspectorRefresh = nil
        pendingInspectorComputation?.cancel()
        pendingInspectorComputation = nil
        replaceReloadSession(with: DocumentReloadSession())
        hasUnsavedEditorChanges = false
        cancelFileLoadIndicator()
        fileWatcher?.cancel()
        fileWatcher = nil
        backHistory.removeAll()
        forwardHistory.removeAll()
        updateNavigationItem()
        resetDocumentFind()
    }

    /// Shows the empty page in this window: no document, the folder still in
    /// the sidebar, and New Document or a click in the tree back in a
    /// document. The document object stays, unbound, as the shell of the
    /// window; the next file opened here takes it over.
    func showEmptyDocumentState() {
        guard let split = mainSplit else { return }
        endDocumentSession()
        if let document = markdownDocument {
            document.replaceContents(markdown: "")
            document.replaceFileURL(nil)
        }
        defer { tabs.refresh() }
        split.clearContent()
        // Run after clearContent() so find-bar teardown runs synchronously
        // once hasLoadedDocument is false, rather than racing docVersion.
        resetDocumentFind()
        split.showEmptyDocumentState(
            onNewDocument: { [weak self] in self?.newDocument(nil) },
            onOpenDocument: { [weak self] in self?.openDocument(nil) })
        split.openFileClosed()
        // The tree is the way forward from here; show it.
        split.setSidebarMode(.files)
        split.showSidebar()
        documentWindow.title = split.projectRootURL
            .map { FileManager.default.displayName(atPath: $0.path) }
            ?? "Taro"
        updateWindowSubtitle()
        refreshOpenWithItem()
        refreshOpenInLLMItem()
        refreshOpenActionsItem()
        updateEditorModeUI()
    }

    /// A new document written straight into this window, replacing the
    /// empty page — as a tab would, without the extra window.
    func showPendingDocument(inPlaceWith workspace: URL) {
        pendingNewDocument = PendingNewDocument(workspaceRoot: workspace)
        display(markdown: "", fileURL: nil, tabHost: nil)
    }
}
