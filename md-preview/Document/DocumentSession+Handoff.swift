import Cocoa

extension DocumentSession {
    func prepareHandoff(embeddingMarkdown: Bool = false, deliver: @escaping (URL, String?) -> Void) {
        guard !isResolvingDocumentExit, currentFileURL != nil || isPendingNewDocument else { return }
        if reloadSession.isApplying {
            reloadSession.deferUntilReloadFinishes { [weak self] current in
                if current { self?.prepareHandoff(embeddingMarkdown: embeddingMarkdown, deliver: deliver) }
            }
            return
        }
        let editor = panes.editorViewController
        guard editor.hasLoadedDocument,
              editor.recoveryCopy == nil, !editor.isComposing else { NSSound.beep(); return }

        let generation = reloadSession.generation
        let version = editor.docVersion
        // A save can bind an untitled document or finish while the user is typing.
        // Re-read the acknowledged document before handing out its path.
        let afterSave: (EditorCommitOutcome) -> Void = { [weak self] outcome in
            guard let self, outcome == .saved, self.reloadSession.generation == generation,
                  self.panes.editorViewController.docVersion == version,
                  self.currentFileURL != nil else { return }
            self.prepareHandoff(embeddingMarkdown: embeddingMarkdown, deliver: deliver)
        }
        if isEditorCommitInFlight {
            pendingCommitCompletions.append(afterSave)
            return
        }

        let revision = editorChangeRevision
        editor.fetchMarkdownSnapshot { [weak self, weak editor] snapshot in
            guard let self, let editor, self.reloadSession.generation == generation,
                  editor.docVersion == version, !self.isResolvingDocumentExit else { return }
            guard !editor.isComposing else { NSSound.beep(); return }
            if self.reloadSession.isApplying || self.isEditorCommitInFlight || self.editorChangeRevision != revision {
                self.prepareHandoff(embeddingMarkdown: embeddingMarkdown, deliver: deliver)
                return
            }
            switch DocumentHandoff.prepare(snapshot: snapshot, fileURL: self.currentFileURL,
                                           baseline: self.currentMarkdown, embed: embeddingMarkdown) {
            case .stop: NSSound.beep()
            case .save: self.commitEditorChanges(completion: afterSave)
            case .open(let url): deliver(url, nil)
            case .embed(let url, let markdown): deliver(url, markdown)
            }
        }
    }

}

extension DocumentWindowController {
    func showHandoffError(_ message: String, error: Error? = nil) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = error?.localizedDescription ?? ""
        alert.beginSheetModal(for: documentWindow)
    }

    nonisolated func showOpenFailure(_ appURL: URL, error: Error? = nil) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let format = NSLocalizedString("Could not open %@.", comment: "External application launch failure")
            showHandoffError(String(format: format, displayName(for: appURL)), error: error)
        }
    }

    func showPromptCopied() {
        let message = NSLocalizedString("Prompt copied. Paste it in the app.", comment: "Clipboard handoff feedback")
        documentWindow.subtitle = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.documentWindow.subtitle == message else { return }
            self.selected?.updateWindowSubtitle()
        }
    }
}
