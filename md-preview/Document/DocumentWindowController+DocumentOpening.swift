//
//  DocumentWindowController+DocumentOpening.swift
//  md-preview
//
//  Opening documents: tabs, windows, folders, and the open panel.
//

import Cocoa
import UniformTypeIdentifiers

extension DocumentWindowController {
    private struct ContextOpenPayload {
        let fileURL: URL
        let appURL: URL
    }

    func openInNewTab(_ fileURL: URL) {
        openDocumentWindow(for: fileURL, placement: .newTab)
    }

    func openInNewWindow(_ fileURL: URL) {
        openDocumentWindow(for: fileURL, placement: .newWindow)
    }

    func openDocumentWindow(for fileURL: URL, placement: DocumentOpenPlacements.Strategy? = nil, heading: Int? = nil) {
        let fragment = fileURL.fragment?.removingPercentEncoding
        let url = Self.fileURLWithoutFragment(fileURL)
        if let target = Self.openController(for: url) {
            target.focusTab()
            if let heading { target.mainSplit?.scrollToHeadingWhenReady(heading) }
            if let fragment { target.mainSplit?.scrollToAnchorWhenReady(fragment) }
            return
        }
        let documents = NSDocumentController.shared
        let placements = (documents as? MarkdownDocumentController)?.openPlacements
        let request = placement.flatMap { placements?.enqueue(url: url, strategy: $0, host: documentWindow) }
        documents.openDocument(withContentsOf: url, display: true) { [weak self] document, alreadyOpen, error in
            defer {
                if let request { placements?.finish(request) }
            }
            if let document, document.windowControllers.isEmpty {
                document.makeWindowControllers()
                document.showWindows()
            } else if alreadyOpen {
                (document?.windowControllers.first as? DocumentWindowController)?.focusTab()
            }
            if let heading, let controller = document?.windowControllers.first as? DocumentWindowController {
                controller.mainSplit?.scrollToHeadingWhenReady(heading)
            }
            if let fragment, let controller = document?.windowControllers.first as? DocumentWindowController {
                controller.mainSplit?.scrollToAnchorWhenReady(fragment)
            }
            guard let self, let error else { return }
            NSAlert(error: error).beginSheetModal(for: self.documentWindow)
        }
    }

    @objc func newDocument(_ sender: Any?) {
        newDocumentTab(sender)
    }

    @objc func newDocumentTab(_ sender: Any?) {
        guard let documents = NSDocumentController.shared as? MarkdownDocumentController else { return }
        do {
            _ = try documents.openPendingDocument(inHost: documentWindow)
        } catch CocoaError.userCancelled {
            return
        } catch {
            NSAlert(error: error).beginSheetModal(for: documentWindow)
        }
    }

    func showPendingDocument(_ id: UUID) {
        let target = NSApp.windows
            .compactMap { $0.windowController as? DocumentWindowController }
            .first { $0.pendingDocumentID == id }
        guard let target else { return }
        let browsingTree = documentWindow.firstResponder is NavigatorOutlineView
        target.focusTab()
        if browsingTree { target.mainSplit?.focusPendingFileRow(id) }
        NSApp.activate()
    }

    func openFolder(_ folderURL: URL) {
        let folderURL = folderURL.standardizedFileURL
        if currentFileURL == nil && markdownDocument?.folderURL != nil {
            documentWindow.title = folderURL.lastPathComponent
            tabs.refresh()
            updateWindowSubtitle()
        }
        mainSplit?
            .openFolder(folderURL, selectedFileURL: currentFileURL)
        documentWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
        syncSidebarToolbarState()
    }

    func contextMenuEditorItems(for fileURL: URL) -> [NSMenuItem] {
        let candidates = editorCandidates(for: fileURL)
        let defaultEditor = resolveDefaultEditor(among: candidates)

        var items: [NSMenuItem] = []

        let externalItem = NSMenuItem(
            title: NSLocalizedString("Open with External Editor", comment: "Context menu item"),
            action: #selector(contextLaunchEditor(_:)),
            keyEquivalent: ""
        )
        externalItem.image = NSImage(systemSymbolName: "arrow.up.right.square",
                                     accessibilityDescription: nil)
        if let defaultEditor {
            externalItem.target = self
            externalItem.representedObject = ContextOpenPayload(fileURL: fileURL, appURL: defaultEditor.url)
            externalItem.toolTip = localizedOpenIn(displayName(for: defaultEditor.url))
        } else {
            externalItem.isEnabled = false
        }
        items.append(externalItem)

        let openAs = NSMenuItem(
            title: NSLocalizedString("Open As", comment: "Context menu submenu"),
            action: nil,
            keyEquivalent: ""
        )
        let submenu = NSMenu()
        if candidates.isEmpty {
            submenu.addItem(disabledItem(NSLocalizedString("No editors available", comment: "Open As empty state")))
        } else {
            for candidate in candidates {
                let item = NSMenuItem(
                    title: displayName(for: candidate.url),
                    action: #selector(contextLaunchEditor(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = ContextOpenPayload(fileURL: fileURL, appURL: candidate.url)
                let icon = NSWorkspace.shared.icon(forFile: candidate.url.path)
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                if let defaultEditor, sameEditor(candidate, defaultEditor) {
                    item.state = .on
                }
                submenu.addItem(item)
            }
        }
        openAs.submenu = submenu
        items.append(openAs)

        return items
    }

    @objc private func contextLaunchEditor(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ContextOpenPayload else { return }
        if payload.fileURL.standardizedFileURL == currentFileURL?.standardizedFileURL {
            launchCurrentDocument(with: payload.appURL)
        } else {
            launch(payload.fileURL, with: payload.appURL)
        }
    }

    @IBAction func openDocument(_ sender: Any?) {
        promptForDocument()
    }

    private func promptForDocument() {
        let panel = makeOpenPanel()
        panel.beginSheetModal(for: documentWindow) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            if url.isExistingDirectory {
                self.openFolder(url)
                return
            }
            self.openDocumentWindow(for: url)
        }
    }

    private func makeOpenPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = NSLocalizedString(
            "Choose a Markdown file or folder",
            comment: "Open panel prompt"
        )
        panel.allowedContentTypes = MarkdownFileTypes.openPanelExtensions
            .compactMap { UTType(filenameExtension: $0) }
        return panel
    }

    func loadFile(at url: URL, silentOnFailure: Bool = false) {
        let indicatorRequestID = scheduleFileLoadIndicator(for: url)
        Task { @concurrent [weak self] in
            do {
                let text = try MarkdownDocument.readMarkdown(from: url)
                await self?.applyLoadedMarkdown(text, fileURL: url,
                                                indicatorRequestID: indicatorRequestID)
            } catch {
                // Wrap as NSError (Sendable) so the original presentation —
                // localizedDescription + recovery suggestion — survives the
                // hop back to MainActor.
                let nsError = error as NSError
                await self?.applyLoadFailure(error: nsError,
                                             fileURL: url,
                                             indicatorRequestID: indicatorRequestID,
                                             silentOnFailure: silentOnFailure)
            }
        }
    }

    /// Reading a cloud file that isn't on disk yet blocks until macOS
    /// downloads it. The sidebar keeps highlighting the previous file until
    /// the new one displays, so a read still running after this delay
    /// shows a spinner on the file's row. Local reads finish well inside
    /// it, so they never flash one.
    private static let fileLoadIndicatorDelay: TimeInterval = 0.2

    /// Returns this read's request ID; the newest read owns the spinner.
    func scheduleFileLoadIndicator(for url: URL) -> UUID {
        let url = url.standardizedFileURL
        let requestID = UUID()
        fileLoadIndicatorRequestID = requestID
        // A reload of the file already loading keeps its spinner; a new
        // file drops the abandoned one's straight away.
        guard fileLoadIndicatorURL != url else { return requestID }
        fileLoadIndicatorWork?.cancel()
        mainSplit?.setLoadingFile(nil)
        fileLoadIndicatorURL = url
        let work = DispatchWorkItem { [weak self] in
            self?.mainSplit?.setLoadingFile(url)
        }
        fileLoadIndicatorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fileLoadIndicatorDelay, execute: work)
        return requestID
    }

    func cancelFileLoadIndicator() {
        fileLoadIndicatorWork?.cancel()
        fileLoadIndicatorWork = nil
        fileLoadIndicatorURL = nil
        fileLoadIndicatorRequestID = nil
        mainSplit?.setLoadingFile(nil)
    }

    /// `loadFile` passes its read's request ID. A read that a newer one has
    /// superseded is dropped, so it can neither put older text on screen
    /// nor clear the newer read's spinner.
    func applyLoadedMarkdown(_ text: String, fileURL: URL, indicatorRequestID: UUID? = nil, newlyCreated: Bool = false) {
        guard currentFileURL?.standardizedFileURL == fileURL.standardizedFileURL else { return }
        if let indicatorRequestID, indicatorRequestID != fileLoadIndicatorRequestID { return }
        // The current file is on screen, so any other read in flight is
        // abandoned — including when Search for Document supplied the text.
        cancelFileLoadIndicator()
        reloadSession.diskMarkdown = text
        refreshOpenInLLMItem()
        updateEditToolbarItem()
        markdownDocument?.replaceContents(markdown: text, fileURL: fileURL)
        let preferred = SettingsModel.shared.openingMode(for: fileURL)
        renderCurrentDocument(text: text, fileURL: fileURL,
                              mode: newlyCreated && preferred == .readonly ? .wysiwyg : preferred)
    }

    /// Only the newest read may report a failure: an older read failing
    /// late — even of the same file — must not clear the newer read's
    /// spinner, or alert over the file now
    /// on screen.
    private func applyLoadFailure(error: NSError, fileURL: URL,
                                  indicatorRequestID: UUID, silentOnFailure: Bool) {
        guard indicatorRequestID == fileLoadIndicatorRequestID else { return }
        cancelFileLoadIndicator()
        guard !silentOnFailure else { return }
        NSAlert(error: error).beginSheetModal(for: documentWindow)
    }

    func renderCurrentDocument(text: String, fileURL: URL?, mode: EditorMode? = nil) {
        let openingMode = mode ?? SettingsModel.shared.openingMode(for: fileURL)
        mainSplit?.display(markdown: text, fileName: MarkdownDocument.displayName(for: fileURL),
                           url: fileURL, mode: openingMode)
    }

    func editorDidLoad() {
        refreshDocumentFind()
        recheckExternalChanges()
    }

    func requestExternalRecheck() {
        reloadSession.requestRecheck()
        recheckExternalChanges()
    }

    private var canApplyExternalChange: Bool {
        !hasUnsavedEditorChanges && !isEditorCommitInFlight && !isResolvingDocumentExit
            && mainSplit?.editorViewController.isComposing == false
    }

    func recheckExternalChanges() {
        guard !isEditorCommitInFlight, !isResolvingDocumentExit,
              mainSplit?.editorViewController.hasLoadedDocument == true,
              let read = reloadSession.beginRead(canApply: canApplyExternalChange) else { return }
        Task { @concurrent [weak self] in
            let markdown = try? MarkdownDocument.readMarkdown(from: read.fileURL)
            await self?.applyExternalRead(markdown, read: read)
        }
    }

    private func applyExternalRead(_ markdown: String?, read: DocumentReloadSession.Read) {
        guard reloadSession.generation == read.generation else { return }
        let editor = mainSplit?.editorViewController
        let ready = editor?.hasLoadedDocument == true && canApplyExternalChange
        guard let markdown = reloadSession.receiveDiskMarkdown(markdown, for: read, canApply: ready),
              let editor else {
            recheckExternalChanges()
            return
        }
        let revision = editorChangeRevision
        let version = editor.docVersion
        editor.reloadDocument(markdown: markdown) { [weak self, weak editor] result in
            guard let self, self.reloadSession.finishReload(read, result: result, markdown: markdown) else { return }
            switch result {
            case .applied:
                self.updateDiskBaseline(markdown)
                self.saveFeedback.reset()
                self.scheduleInspectorRefresh()
                self.refreshDocumentFind()
            case .dirty:
                if self.editorChangeRevision == revision { self.hasUnsavedEditorChanges = true }
            case .composing, .versionMismatch, .notReady:
                break
            }
            let completions = self.reloadSession.takeReloadCompletions()
            for completion in completions {
                completion(self.reloadSession.generation == read.generation)
            }
            let editorRecovered = editor?.hasLoadedDocument == true && editor?.docVersion != version
            // Availability/version failures wait for a new ready or watcher event.
            if editorRecovered || self.reloadSession.hasPendingRead || (result != .notReady && result != .versionMismatch) {
                self.recheckExternalChanges()
            }
        }
    }
}
