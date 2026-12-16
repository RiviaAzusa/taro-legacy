import AppKit

// The navigator runs offscreen without a document window or a WebKit process.
typealias QuietSelectionRowView = NSTableRowView

enum MainSplitViewController {
    @available(macOS 26.0, *)
    static func makeSoftEdgeAccessory(for view: NSView) -> NSSplitViewItemAccessoryViewController {
        fatalError("No split view in the navigator fixture")
    }
}

@MainActor final class DocumentWindowController: NSWindowController {
    var selected: DocumentSession?
}

@MainActor final class DocumentSession {
    static var all: [DocumentSession] = []
    static func openController(for url: URL) -> DocumentSession? {
        all.first { $0.currentFileURL?.persistedPath == url.persistedPath }
    }
    static func windows(showingDocumentAt url: URL) -> [DocumentSession] { [] }
    static func documentsLeftForTrash(at url: URL) {}

    var currentFileURL: URL?
    var pendingDocumentID: UUID?
    var title = ""
    var hasPendingEditorChanges = false
    var panes: DocumentSession { self }
    var host: DocumentSession { self }
    var editorViewController: DocumentSession { self }
    var documentSnapshot: EditorDocumentSnapshot?
    var isComposing = false
    enum Snapshot { case ready(String), composing, unavailable }
    enum Mode { case files, normal }
    func handleRename(to url: URL, originalURL: URL) { currentFileURL = url }
    func setSidebarMode(_ mode: Mode) {}
    func contextMenuEditorItems(for url: URL) -> [NSMenuItem] { [] }
    func fetchMarkdownSnapshot(_ completion: (Snapshot) -> Void) { completion(.unavailable) }
    func showPasteHint(_ text: String) {}
    func present(url: URL, intent: Mode, newlyCreated: Bool) {}
    func openInNewTab(_ url: URL) {}
    func openInNewWindow(_ url: URL) {}
}
