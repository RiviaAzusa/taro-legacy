//
//  DocumentSession+FileSearch.swift
//  md-preview
//
//  Wires the Search for Document palette to the window: which project it
//  searches, and what opening a result actually does.
//

import Cocoa

extension DocumentSession {

    /// The folder the sidebar has mounted. The search palette looks at exactly
    /// this, so what it offers always agrees with what the navigator shows.
    var projectRootURL: URL? {
        panes.projectRootURL
    }

    func searchForDocument(_ sender: Any?) {
        let split = panes
        // Keep modal document operations in control of keyboard focus.
        guard documentWindow.attachedSheet == nil else {
            NSSound.beep()
            return
        }

        if let existing = fileSearchPalette {
            existing.view.window?.makeKeyAndOrderFront(nil)
            return
        }
        let palette = FileSearchPanelController(projectRoot: split.projectRootURL)
        palette.currentURL = currentFileURL ?? pendingDocumentID.flatMap { PendingDocumentStore.shared.placeholder($0)?.url }
        palette.onOpen = { [weak self] url, target, heading in
            self?.openSearchResult(url, in: target, heading: heading)
        }
        palette.onRequestOpenFolder = { [weak self] in
            self?.openDocument(nil)
        }
        palette.onDismiss = { [weak self] in self?.fileSearchPalette = nil }
        fileSearchPalette = palette
        palette.present(relativeTo: documentWindow)
    }

    func openSearchResult(_ url: URL, in target: FileSearchPanelController.OpenTarget, heading: Int?) {
        if let id = pendingDocumentID, PendingDocumentStore.shared.placeholder(id)?.url == url {
            if let heading { panes.scrollToHeadingWhenReady(heading) }
        } else if target == .currentTab || Self.openController(for: url) != nil {
            present(url: url, intent: .normal, heading: heading)
        } else {
            openDocumentWindow(for: url, placement: target, heading: heading)
        }
    }
}

extension DocumentWindowController {
    /// File → Add to Favorites: adds the file sidebar's folder to the
    /// favorites, or removes it.
    @objc func toggleFolderInFavorites(_ sender: Any?) {
        guard let folder = projectRootURL else { return }
        FavoriteFolders.toggle(folder)
    }

    @objc func searchForDocument(_ sender: Any?) {
        selected?.searchForDocument(sender)
    }

    /// Offered in Customize Toolbar but deliberately absent from the default
    /// set: the toolbar already carries a search *field* for in-document find,
    /// and two magnifiers side by side would read as the same feature twice.
    /// A distinct symbol for the same reason — this one searches for a
    /// document, the field searches inside one.
    func makeSearchForDocumentItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .searchForDocument)
        let label = NSLocalizedString("Search for Document", comment: "Search for Document toolbar item label")
        item.label = label
        item.paletteLabel = label
        item.toolTip = NSLocalizedString("Search for a file by name",
                                         comment: "Search for Document toolbar item tooltip")
        item.image = NSImage(systemSymbolName: "doc.text.magnifyingglass",
                             accessibilityDescription: label)
        item.isBordered = true
        item.action = #selector(searchForDocument(_:))
        return item
    }

    /// Recent files are available even without a mounted project.
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard item.action == #selector(searchForDocument(_:)) else { return true }
        return true
    }

}
