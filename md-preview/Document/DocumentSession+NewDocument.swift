import Cocoa

extension DocumentSession {
    var isPendingNewDocument: Bool { pendingNewDocument != nil }
    var pendingDocumentID: UUID? { pendingNewDocument?.id }

    func registerPendingPlaceholder(_ pending: PendingNewDocument) -> PendingDocumentPlaceholder {
        let placeholder = PendingDocumentStore.shared.register(
            id: pending.id, workspaceRoot: pending.workspaceRoot)
        panes.setCurrentPendingDocument(placeholder.id)
        return placeholder
    }

    func removePendingPlaceholder() {
        guard let id = pendingDocumentID else { return }
        panes.setCurrentPendingDocument(nil)
        PendingDocumentStore.shared.remove(id)
    }

    func materializeAfterFirstEdit() {
        guard pendingNewDocument?.phase == .awaitingEdit,
              hasUnsavedEditorChanges, !isEditorCommitInFlight,
              panes.editorViewController.isComposing == false else { return }
        commitEdits()
    }

    func materializePendingDocument(
        _ body: String,
        stillCurrent: @escaping () -> Bool,
        completion: @escaping (Bool) -> Void
    ) {
        guard let pending = pendingNewDocument,
              pendingNewDocument?.beginMaterialization() == true else {
            completion(false)
            return
        }
        let folder = pending.workspaceRoot
        FolderWriteAccess.withAccess(to: folder, presenting: documentWindow, {
            // The permission sheet may outlive the editor process.
            guard stillCurrent() else { throw CocoaError(.userCancelled) }
            let store = PendingDocumentStore.shared
            let reserved = Set(store.placeholders(in: folder).filter { $0.id != pending.id }.map(\.name))
            let base = store.placeholder(pending.id)?.url.deletingPathExtension().lastPathComponent
                ?? MarkdownFileNaming.newFileBaseName
            return try MarkdownFileNaming.createUniqueFile(in: folder,
                                                          base: base,
                                                          contents: Data(body.utf8),
                                                          preferring: store.name(for: pending.id),
                                                          excluding: reserved)
        }, then: { [weak self] url in
            guard let self else { completion(false); return }
            self.bindMaterializedFile(url, body: body, placeholderID: pending.id)
            completion(true)
        }, cancel: { [weak self] in
            if self?.pendingDocumentID == pending.id {
                self?.pendingNewDocument?.materializationFailed()
            }
            completion(false)
        })
    }

    private func bindMaterializedFile(_ url: URL, body: String, placeholderID: UUID) {
        pendingNewDocument = nil
        PendingDocumentStore.shared.remove(placeholderID)
        // Install the bytes before starting the watcher or checking the disk.
        reloadSession.diskMarkdown = body
        reloadSession.move(to: url)
        markdownDocument?.replaceContents(markdown: body, fileURL: url)
        title = MarkdownDocument.displayName(for: url)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        panes.pendingDocumentDidMaterialize(url)
        activeHost?.refreshOpenTargets()
        activeHost?.updateEditToolbarItem()
        startWatching(url)
    }
}
