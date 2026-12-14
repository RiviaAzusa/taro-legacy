//
//  MarkdownDocumentController.swift
//  md-preview
//

import Cocoa
import UniformTypeIdentifiers

final class MarkdownDocumentController: NSDocumentController {
    let openPlacements = DocumentOpenPlacements()

    override var currentDocument: NSDocument? {
        (NSApp.mainWindow?.windowController as? DocumentWindowController)?.selected?.markdownDocument
            ?? super.currentDocument
    }

    static let recentDocumentsDidClear = Notification.Name("MarkdownDocumentController.recentDocumentsDidClear")

    override func clearRecentDocuments(_ sender: Any?) {
        super.clearRecentDocuments(sender)
        NotificationCenter.default.post(name: Self.recentDocumentsDidClear, object: self)
    }

    override func beginOpenPanel(
        _ openPanel: NSOpenPanel,
        forTypes inTypes: [String]?
    ) async -> Int {
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = true
        openPanel.message = NSLocalizedString(
            "Choose a Markdown file or folder",
            comment: "Open panel prompt"
        )
        openPanel.allowedContentTypes = MarkdownFileTypes.openPanelExtensions
            .compactMap { UTType(filenameExtension: $0) }
        return await super.beginOpenPanel(openPanel, forTypes: inTypes)
    }

    override func openDocument(
        withContentsOf url: URL,
        display displayDocument: Bool,
        completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void
    ) {
        let appDelegate = NSApp.delegate as? AppDelegate
        if url.isExistingDirectory, let appDelegate {
            appDelegate.openFolder(url)
            completionHandler(nil, false, nil)
            return
        }
        appDelegate?.documentOpenDidStart()
        if let owner = DocumentSession.openController(for: url), let document = owner.markdownDocument {
            if displayDocument { owner.focusTab() }
            completionHandler(document, true, nil)
            return
        }

        super.openDocument(
            withContentsOf: url,
            display: displayDocument,
            completionHandler: completionHandler
        )
    }

    override func newDocument(_ sender: Any?) {
        do {
            let host = (NSApp.delegate as? AppDelegate)?.activeDocumentWindowController?.documentWindow
            _ = try openPendingDocument(inHost: host)
        } catch CocoaError.userCancelled {
            return
        } catch {
            presentError(error)
        }
    }

    override func openUntitledDocumentAndDisplay(_ displayDocument: Bool) throws -> NSDocument {
        try openPendingDocument(display: displayDocument)
    }

    func openPendingDocument(
        display: Bool = true,
        inHost host: NSWindow? = nil
    ) throws -> NSDocument {
        let workspace = try newDocumentWorkspace(host: host)
        // A window on the empty page gets the document in place of it,
        // rather than in a tab beside it.
        if display, let controller = (host?.windowController as? DocumentWindowController)?.selected,
           controller.isShowingEmptyState, let document = controller.markdownDocument {
            controller.showPendingDocument(inPlaceWith: workspace)
            return document
        }
        let document = try makeMarkdownDocument()
        document.newDocumentWorkspace = workspace
        document.newDocumentTabHost = host
        if display {
            document.makeWindowControllers()
            document.showWindows()
        }
        return document
    }

    /// The folder a new document goes into: the host window's project, a
    /// favorite, or the folder of a recent document — failing all that,
    /// the reader's own pick.
    func newDocumentWorkspace(host: NSWindow? = nil) throws -> URL {
        let current = (host?.windowController as? DocumentWindowController)
            ?? (NSApp.delegate as? AppDelegate)?.activeDocumentWindowController
        guard let workspace = PendingNewDocument.workspaceRoot(
            current: current?.projectRootURL,
            favorite: FavoriteFolders.folderForEmptyApp,
            recentDocuments: recentDocumentURLs,
            recentFolders: RecentFolders.recorded
        ) ?? chooseWorkspace() else {
            throw CocoaError(.userCancelled)
        }
        return workspace
    }

    func openFolderWindow(_ folder: URL) throws {
        let document = try makeMarkdownDocument()
        document.prepareFolderWindow(folder)
        document.makeWindowControllers()
        document.showWindows()
    }

    private func makeMarkdownDocument() throws -> MarkdownDocument {
        let document = try super.openUntitledDocumentAndDisplay(false)
        guard let markdownDocument = document as? MarkdownDocument else {
            document.close()
            throw CocoaError(.fileWriteUnknown)
        }
        return markdownDocument
    }

    private func chooseWorkspace() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = NSLocalizedString("Choose a workspace folder for the new document.",
                                          comment: "New document workspace picker")
        guard panel.runModal() == .OK, let folder = panel.url else { return nil }
        FolderWriteAccess.remember(folder)
        return folder
    }
}
