//
//  MarkdownDocument.swift
//  md-preview
//

import Cocoa
import Synchronization

final class MarkdownDocument: NSDocument {

    private nonisolated let markdownStorage = Mutex("")
    private nonisolated let folderStorage = Mutex<URL?>(nil)

    var markdown: String {
        markdownStorage.withLock { $0 }
    }

    var folderURL: URL? {
        folderStorage.withLock { $0 }
    }

    private(set) var session: DocumentSession?
    var newDocumentWorkspace: URL?
    weak var newDocumentTabHost: NSWindow?

    override init() {
        super.init()
        hasUndoManager = false
    }

    override nonisolated class var autosavesInPlace: Bool {
        false
    }

    override var isDocumentEdited: Bool {
        false
    }

    override var allowsDocumentSharing: Bool {
        guard let fileURL else { return false }
        return !fileURL.isExistingDirectory
    }

    override func makeWindowControllers() {
        guard session == nil else { return }
        let signpost = LaunchSignposts.begin("makeWindowController")
        defer { LaunchSignposts.end(signpost) }
        let workspace = folderURL ?? (fileURL == nil ? newDocumentWorkspace : nil)
        let tabHost = newDocumentTabHost
        newDocumentWorkspace = nil
        newDocumentTabHost = nil

        let placements = (NSDocumentController.shared as? MarkdownDocumentController)?.openPlacements
        let placement = fileURL.flatMap { placements?.consume(for: $0) }
        let host = DocumentWindowController.destination(preferredHost: tabHost, placement: placement)
        let session = DocumentSession(document: self, host: host)
        self.session = session
        if let workspace {
            session.pendingNewDocument = PendingNewDocument(workspaceRoot: workspace)
            session.display(markdown: "", fileURL: nil)
        } else {
            session.display(markdown: markdown, fileURL: fileURL)
        }
    }

    override func showWindows() {
        if session == nil { makeWindowControllers() }
        session?.focusTab()
    }

    override func close() {
        if let session {
            self.session = nil
            session.host.remove(session)
            session.finish()
        }
        super.close()
    }

    nonisolated func prepareFolderWindow(_ folder: URL) {
        folderStorage.withLock { $0 = folder.standardizedFileURL }
        markdownStorage.withLock { $0 = "" }
    }

    override nonisolated func read(from url: URL, ofType typeName: String) throws {
        if url.isExistingDirectory {
            prepareFolderWindow(url)
            return
        }

        let data = try Data(contentsOf: url)
        try read(from: data, ofType: typeName)
    }

    nonisolated static func readMarkdown(from url: URL) throws -> String {
        try decodeMarkdown(Data(contentsOf: url))
    }

    private nonisolated static func decodeMarkdown(_ data: Data) throws -> String {
        // The UTF-8 BOM belongs to the document bytes.
        guard let text = String(validating: data, as: UTF8.self) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return text
    }

    override nonisolated func read(from data: Data, ofType typeName: String) throws {
        let text = try Self.decodeMarkdown(data)
        folderStorage.withLock { $0 = nil }
        markdownStorage.withLock { $0 = text }
    }

    override nonisolated func data(ofType typeName: String) throws -> Data {
        throw CocoaError(.fileWriteNoPermission)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        // Saving goes through the edit session, never through NSDocument.
        case #selector(save(_:)):
            return false
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    func replaceContents(markdown: String, fileURL: URL) {
        markdownStorage.withLock { $0 = markdown }
        replaceFileURL(fileURL)
    }

    func replaceContents(markdown: String) {
        markdownStorage.withLock { $0 = markdown }
        updateChangeCount(.changeCleared)
    }

    static func displayName(for fileURL: URL?) -> String {
        fileURL?.lastPathComponent
            ?? NSLocalizedString("Untitled", comment: "Window title when no document is open")
    }

    /// Binds the document to `fileURL`, or to none — the shell of a
    /// window showing the empty page.
    func replaceFileURL(_ fileURL: URL?) {
        folderStorage.withLock { $0 = nil }
        self.fileURL = fileURL
        updateChangeCount(.changeCleared)
    }
}
