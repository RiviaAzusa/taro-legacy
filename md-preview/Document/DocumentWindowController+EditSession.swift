import Cocoa

extension DocumentWindowController {
    func connectEditor() {
        guard let split = mainSplit else { return }
        let editor = split.editorViewController
        editor.pendingImageDestination = { [weak self] in
            guard let id = self?.pendingDocumentID else { return nil }
            return PendingDocumentStore.shared.placeholder(id)?.url
        }
        editor.onDirtyChange = { [weak self] dirty in
            guard let self else { return }
            self.hasUnsavedEditorChanges = dirty
            if dirty { self.startAutoSaveTimerIfNeeded() }
            else { self.recheckExternalChanges() }
        }
        editor.onCompositionChange = { [weak self] isComposing in
            if !isComposing {
                self?.resumeAutoSaveAfterComposition()
                self?.materializeAfterFirstEdit()
                self?.recheckExternalChanges()
            }
        }
        editor.onContentChange = { [weak self] dirty in
            guard let self else { return }
            self.editorChangeRevision += 1
            self.hasUnsavedEditorChanges = dirty
            if dirty {
                self.stopAutoSaveTimer()
                self.startAutoSaveTimerIfNeeded()
                self.materializeAfterFirstEdit()
            }
            self.scheduleInspectorRefresh()
        }
        editor.onDocumentDetailsChange = { [weak self] in self?.scheduleInspectorRefresh() }
        editor.onFindResultChange = { [weak self] queryID, result in
            self?.updateDocumentFind(queryID: queryID, result: result)
        }
        editor.onModeChange = { [weak self] in self?.updateEditorModeUI() }
        editor.onSelectionChange = { [weak self] formatting, selection in
            self?.updateFormattingSelection(heading: formatting.heading ?? 0, commands: formatting.commands)
            self?.mainSplit?.updateInspectorSelection(selection)
        }
        split.onLiveMetadataNeedsRefresh = { [weak self] in self?.scheduleInspectorRefresh() }
    }

    func scheduleInspectorRefresh() {
        guard let split = mainSplit, split.isInspectorVisible else { return }
        pendingInspectorComputation?.cancel()
        guard pendingInspectorRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self, weak split] in
            guard let self, let split else { return }
            self.pendingInspectorRefresh = nil
            let editor = split.editorViewController
            guard let snapshot = self.liveDocumentSnapshot else { return }
            let version = editor.docVersion
            let mode = editor.mode
            let revision = snapshot.details?.contentRevision
            let fileURL = self.currentFileURL
            let work = DispatchWorkItem { @Sendable [weak self] in
                let metadata = DocumentMetadata.make(url: fileURL, snapshot: snapshot)
                DispatchQueue.main.async {
                    guard let self, let split = self.mainSplit, split.isInspectorVisible,
                          self.currentFileURL == fileURL,
                          split.editorViewController.docVersion == version,
                          split.editorViewController.mode == mode,
                          self.liveDocumentSnapshot?.details?.contentRevision == revision else { return }
                    split.applyLiveInspectorUpdate(metadata)
                }
            }
            self.pendingInspectorComputation = work
            self.inspectorComputationQueue.async(execute: work)
        }
        pendingInspectorRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.inspectorRefreshInterval, execute: work)
    }

    func requestEndEditing(forNavigation: Bool = false, completion: @escaping (Bool) -> Void) {
        if isResolvingDocumentExit {
            pendingDocumentExitCompletions.append(completion)
            return
        }
        if reloadSession.isApplying {
            reloadSession.deferUntilReloadFinishes { [weak self] current in
                guard current, let self else { completion(false); return }
                self.requestEndEditing(forNavigation: forNavigation, completion: completion)
            }
            return
        }
        // A pending document uses this commit for both the permission sheet
        // and the first write. Wait through the save acknowledgment before closing.
        if isEditorCommitInFlight {
            pendingCommitCompletions.append { [weak self] outcome in
                guard let self else { completion(false); return }
                switch outcome {
                case .saved: self.requestEndEditing(forNavigation: forNavigation, completion: completion)
                case .recoveryCopyExported: completion(true)
                case .failed, .deferredForComposition: completion(false)
                }
            }
            return
        }
        guard let editor = mainSplit?.editorViewController, editor.hasLoadedDocument else {
            guard hasPendingEditorChanges else { completion(true); return }
            pendingDocumentExitCompletions.append(completion)
            isResolvingDocumentExit = true
            resolveDocumentExit(forNavigation: forNavigation)
            return
        }
        pendingDocumentExitCompletions.append(completion)
        isResolvingDocumentExit = true
        stopAutoSaveTimer()
        let revision = editorChangeRevision
        editor.fetchDirty { [weak self] dirty in
            guard let self else { return }
            guard let dirty else {
                if self.mainSplit?.editorViewController.recoveryCopy != nil {
                    self.resolveDocumentExit(forNavigation: forNavigation)
                } else {
                    self.finishDocumentExit(false)
                }
                return
            }
            if self.editorChangeRevision == revision { self.hasUnsavedEditorChanges = dirty }
            self.resolveDocumentExit(forNavigation: forNavigation)
        }
    }

    private func finishDocumentExit(_ success: Bool) {
        isResolvingDocumentExit = false
        if hasUnsavedEditorChanges { startAutoSaveTimerIfNeeded() }
        let completions = pendingDocumentExitCompletions
        pendingDocumentExitCompletions.removeAll()
        completions.forEach { $0(success) }
        recheckExternalChanges()
    }

    private func resolveDocumentExit(forNavigation: Bool) {
        let hadChanges = hasPendingEditorChanges
        resolveUnsavedEdits(forNavigation: forNavigation) { [weak self] resolution in
            guard let self else { return }
            switch resolution {
            case .save:
                self.commitEditorChanges(resolvingDocumentExit: true) { [weak self] outcome in
                    guard let self else { return }
                    switch outcome {
                    case .saved:
                        if self.hasUnsavedEditorChanges { self.resolveDocumentExit(forNavigation: forNavigation) }
                        else { self.finishDocumentExit(true) }
                    case .recoveryCopyExported:
                        self.finishDocumentExit(true)
                    case .failed, .deferredForComposition:
                        self.finishDocumentExit(false)
                    }
                }
            case .discard:
                if hadChanges, let baseline = self.currentMarkdown {
                    let latest = self.currentFileURL.flatMap { try? MarkdownDocument.readMarkdown(from: $0) }
                        ?? baseline
                    self.adoptExternalMarkdown(latest)
                }
                self.finishDocumentExit(true)
            case .cancel:
                self.finishDocumentExit(false)
            }
        }
    }

    func commitEdits() {
        commitEditorChanges()
    }

    func commitEditorChanges(resolvingDocumentExit: Bool = false,
                             completion: ((EditorCommitOutcome) -> Void)? = nil) {
        guard !isResolvingDocumentExit || resolvingDocumentExit else { completion?(.failed); return }
        if reloadSession.isApplying {
            reloadSession.deferUntilReloadFinishes { [weak self] current in
                guard current, let self else { completion?(.failed); return }
                self.commitEditorChanges(resolvingDocumentExit: resolvingDocumentExit, completion: completion)
            }
            return
        }
        if let completion { pendingCommitCompletions.append(completion) }
        guard !isEditorCommitInFlight else {
            pendingEditorCommitRequested = true
            return
        }
        if !isPerformingAutomaticSave, let copy = mainSplit?.editorViewController.recoveryCopy {
            isEditorCommitInFlight = true
            exportRecoveryCopy(copy)
            return
        }
        guard let editor = mainSplit?.editorViewController, editor.hasLoadedDocument else {
            finishEditorCommit(hasUnsavedEditorChanges ? .failed : .saved)
            return
        }
        isEditorCommitInFlight = true
        let generation = reloadSession.generation
        let version = editor.docVersion
        editor.fetchMarkdownSnapshot { [weak self, weak editor] snapshot in
            guard let self, let editor, self.reloadSession.generation == generation else { return }
            guard version == editor.docVersion else {
                self.finishEditorCommit(.failed)
                return
            }
            let body: String
            switch snapshot {
            case .ready(let markdown):
                body = markdown
            case .composing:
                self.finishEditorCommit(.deferredForComposition)
                return
            case .unavailable:
                self.finishEditorCommit(.failed)
                return
            }
            let baseline = self.currentMarkdown
            if let baseline, body.utf8.elementsEqual(baseline.utf8), self.currentFileURL != nil {
                self.requestExternalRecheck()
                editor.markSaved(body) { [weak self] applied in
                    guard let self, self.reloadSession.generation == generation else { return }
                    if applied { self.saveFeedback.autoSaveFeedback = .none }
                    self.finishEditorCommit(applied ? .saved : .failed)
                }
                return
            }
            let didSave: (EditedMarkdownSaveResult) -> Void = { [weak self, weak editor] result in
                guard let self, self.reloadSession.generation == generation else { return }
                switch result {
                case .saved:
                    self.updateDiskBaseline(body)
                    self.saveFeedback.recordSave()
                    self.requestExternalRecheck()
                    guard let editor else { self.finishEditorCommit(.saved); return }
                    editor.markSaved(body) { [weak self] applied in
                        guard let self, self.reloadSession.generation == generation else { return }
                        if applied { self.scheduleInspectorRefresh() }
                        self.finishEditorCommit(applied ? .saved : .failed)
                    }
                case .reloaded(let markdown):
                    self.adoptExternalMarkdown(markdown)
                    self.finishEditorCommit(.saved)
                case .cancelled:
                    self.finishEditorCommit(.failed)
                }
            }
            if self.isPendingNewDocument {
                self.materializePendingDocument(body, stillCurrent: { [weak self, weak editor] in
                    self?.reloadSession.generation == generation && editor?.docVersion == version
                }, completion: { saved in
                    didSave(saved ? .saved : .cancelled)
                })
            } else if let url = self.currentFileURL, let baseline {
                self.persistEditedMarkdown(body, to: url, expecting: .markdown(baseline), completion: didSave)
            } else {
                self.finishEditorCommit(.failed)
            }
        }
    }

    private func finishEditorCommit(_ outcome: EditorCommitOutcome) {
        isEditorCommitInFlight = false
        if pendingEditorCommitRequested, outcome == .saved || isPerformingAutomaticSave {
            pendingEditorCommitRequested = false
            isPerformingAutomaticSave = false
            commitEditorChanges()
            return
        }
        pendingEditorCommitRequested = false
        if hasUnsavedEditorChanges { startAutoSaveTimerIfNeeded() }
        else { stopAutoSaveTimer() }
        let completions = pendingCommitCompletions
        pendingCommitCompletions.removeAll()
        completions.forEach { $0(outcome) }
        recheckExternalChanges()
    }

    func updateDiskBaseline(_ markdown: String) {
        reloadSession.diskMarkdown = markdown
        if let url = currentFileURL { markdownDocument?.replaceContents(markdown: markdown, fileURL: url) }
        else { markdownDocument?.replaceContents(markdown: markdown) }
    }

    private func adoptExternalMarkdown(_ markdown: String) {
        updateDiskBaseline(markdown)
        saveFeedback.reset()
        hasUnsavedEditorChanges = false
        renderCurrentDocument(text: markdown, fileURL: currentFileURL, mode: editorMode)
        requestExternalRecheck()
    }

    private func resolveUnsavedEdits(
        forNavigation: Bool,
        completion: @escaping (UnsavedEditResolution) -> Void
    ) {
        guard hasPendingEditorChanges else {
            completion(.discard)
            return
        }

        if forNavigation && AutoSaveSession.shouldSaveOnNavigation(
            enabled: AutoSaveSetting.interval != nil, hasFile: currentFileURL != nil,
            recovering: mainSplit?.editorViewController.recoveryCopy != nil
        ) {
            completion(.save)
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString(
            "Do you want to save your changes?",
            comment: "Unsaved changes alert title"
        )
        let fileName = currentFileURL?.lastPathComponent
            ?? NSLocalizedString("this document", comment: "Fallback document name in alerts")
        alert.informativeText = String(
            format: NSLocalizedString(
                "Your changes to %@ will be lost if you don’t save them.",
                comment: "Unsaved changes alert message"
            ),
            fileName
        )
        if mainSplit?.editorViewController.recoveryCopy != nil {
            alert.messageText = NSLocalizedString("The Markdown editor could not load.", comment: "Editor load error")
            alert.informativeText = recoveryCopyExplanation
            alert.addButton(withTitle: recoveryCopyTitle)
        } else {
            alert.addButton(withTitle: NSLocalizedString("Save", comment: "Alert button"))
        }
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Don’t Save", comment: "Alert button"))
        if !tabs.isSelected(self) { focusTab() }
        alert.beginSheetModal(for: documentWindow) { response in
            switch response {
            case .alertFirstButtonReturn:
                completion(.save)
            case .alertThirdButtonReturn:
                completion(.discard)
            default:
                completion(.cancel)
            }
        }
    }

    private var recoveryCopyTitle: String {
        NSLocalizedString("Save Recovery Copy…", comment: "Editor recovery export action")
    }

    private var recoveryCopyExplanation: String {
        NSLocalizedString("The recovery copy contains the last draft Taro received. Recent edits may be missing.",
                          comment: "Editor recovery export explanation")
    }

    private func exportRecoveryCopy(_ copy: EditorRecoveryCopy) {
        let generation = reloadSession.generation
        let panel = NSSavePanel()
        let originalURL = currentFileURL
        panel.directoryURL = originalURL?.deletingLastPathComponent() ?? pendingNewDocument?.workspaceRoot
        let name = MarkdownDocument.displayName(for: originalURL?.deletingPathExtension())
        let ext = originalURL?.pathExtension ?? ""
        let suffix = NSLocalizedString("Recovered", comment: "Recovery filename suffix")
        panel.nameFieldStringValue = "\(name) (\(suffix)).\(ext.isEmpty ? "md" : ext)"
        panel.title = recoveryCopyTitle
        panel.message = recoveryCopyExplanation
        panel.beginSheetModal(for: documentWindow) { [weak self] response in
            guard let self, self.reloadSession.generation == generation else { return }
            guard response == .OK, let url = panel.url, self.currentFileURL == originalURL else {
                self.finishEditorCommit(.failed)
                return
            }
            switch copy.export(to: url, originalURL: self.currentFileURL, presenter: self.markdownDocument) {
            case .saved:
                self.finishEditorCommit(.recoveryCopyExported)
            case .failed(let failure):
                self.makeWriteFailureAlert(failure).beginSheetModal(for: self.documentWindow) { _ in
                    guard self.reloadSession.generation == generation else { return }
                    self.finishEditorCommit(.failed)
                }
            case .changed, .missing:
                self.finishEditorCommit(.failed)
            }
        }
    }

    private func persistEditedMarkdown(
        _ text: String,
        to url: URL,
        expecting baseline: DocumentFileWriter.Baseline,
        mayRequestPermission: Bool = true,
        completion: @escaping (EditedMarkdownSaveResult) -> Void
    ) {
        // A conflict or permission sheet can outlive a rename.
        guard currentFileURL?.standardizedFileURL == url.standardizedFileURL else {
            completion(.cancelled)
            return
        }
        let result = DocumentFileWriter().commit(text, to: url, expecting: baseline, presenter: markdownDocument)
        if case .saved = result {
            completion(.saved)
            return
        }
        guard !isPerformingAutomaticSave else {
            completion(.cancelled)
            return
        }
        switch result {
        case .saved:
            break
        case .changed(let diskMarkdown):
            presentExternalEditConflict(localMarkdown: text, diskMarkdown: diskMarkdown,
                                        fileURL: url, completion: completion)
        case .missing:
            presentMissingFileConflict(localMarkdown: text, fileURL: url, completion: completion)
        case .failed(let failure):
            if failure.kind == .permission, mayRequestPermission {
                presentSaveDestination(text, source: url, baseline: baseline, requestsPermission: true,
                                       completion: completion)
            } else {
                let alert = makeWriteFailureAlert(failure)
                alert.addButton(withTitle: NSLocalizedString("Save As…", comment: "Save failure action"))
                alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
                alert.beginSheetModal(for: documentWindow) { [weak self] response in
                    guard let self, response == .alertFirstButtonReturn,
                          self.currentFileURL?.standardizedFileURL == url.standardizedFileURL else {
                        completion(.cancelled)
                        return
                    }
                    self.presentSaveDestination(text, source: url, baseline: baseline, requestsPermission: false,
                                                completion: completion)
                }
            }
        }
    }

    private func presentExternalEditConflict(
        localMarkdown: String,
        diskMarkdown: String,
        fileURL: URL,
        completion: @escaping (EditedMarkdownSaveResult) -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString(
            "This document changed on disk",
            comment: "External edit conflict alert title"
        )
        alert.informativeText = String(
            format: NSLocalizedString(
                "Another app changed %@. Cancel keeps your changes unsaved. Choose which version to keep.",
                comment: "External edit conflict alert message"
            ),
            fileURL.lastPathComponent
        )
        alert.addButton(withTitle: NSLocalizedString("Keep My Changes", comment: "Conflict alert button"))
        alert.addButton(withTitle: NSLocalizedString("Reload from Disk", comment: "Conflict alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.beginSheetModal(for: documentWindow) { [weak self] response in
            guard let self,
                  self.currentFileURL?.standardizedFileURL == fileURL.standardizedFileURL else {
                completion(.cancelled)
                return
            }
            switch response {
            case .alertFirstButtonReturn:
                self.persistEditedMarkdown(localMarkdown, to: fileURL, expecting: .markdown(diskMarkdown),
                                           completion: completion)
            case .alertSecondButtonReturn:
                // The sheet may remain open while another editor writes
                // again. Reload the latest bytes instead of the snapshot
                // captured when the conflict was first detected.
                if let latestMarkdown = try? MarkdownDocument.readMarkdown(from: fileURL) {
                    completion(.reloaded(latestMarkdown))
                } else {
                    completion(.cancelled)
                }
            default:
                completion(.cancelled)
            }
        }
    }

    private func presentMissingFileConflict(
        localMarkdown: String,
        fileURL: URL,
        completion: @escaping (EditedMarkdownSaveResult) -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("The file was removed while it was open.",
                                              comment: "Missing file conflict alert")
        alert.addButton(withTitle: NSLocalizedString("Recreate File", comment: "Missing file conflict button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.beginSheetModal(for: documentWindow) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else {
                completion(.cancelled)
                return
            }
            self.persistEditedMarkdown(localMarkdown, to: fileURL, expecting: .missing, completion: completion)
        }
    }

    private func presentSaveDestination(
        _ text: String,
        source: URL,
        baseline: DocumentFileWriter.Baseline,
        requestsPermission: Bool,
        completion: @escaping (EditedMarkdownSaveResult) -> Void
    ) {
        let panel = NSSavePanel()
        panel.directoryURL = source.deletingLastPathComponent()
        panel.nameFieldStringValue = source.lastPathComponent
        if requestsPermission {
            panel.message = NSLocalizedString(
                "Taro needs your permission to save this file.",
                comment: "Save panel permission message"
            )
        }
        panel.beginSheetModal(for: documentWindow) { [weak self] response in
            guard let self, response == .OK, let chosen = panel.url?.standardizedFileURL,
                  self.currentFileURL?.standardizedFileURL == source.standardizedFileURL else {
                completion(.cancelled)
                return
            }
            if DocumentFileWriter.isSameFile(chosen, source) {
                self.persistEditedMarkdown(text, to: source, expecting: baseline,
                                           mayRequestPermission: false, completion: completion)
                return
            }
            switch DocumentFileWriter().commit(text, to: chosen, expecting: .savePanelDestination, excluding: source) {
            case .saved:
                self.handleRename(to: chosen)
                completion(.saved)
            case .failed(let failure):
                self.makeWriteFailureAlert(failure).beginSheetModal(for: self.documentWindow) { _ in
                    completion(.cancelled)
                }
            case .changed, .missing:
                completion(.cancelled)
            }
        }
    }

    private func makeWriteFailureAlert(_ failure: DocumentFileWriter.Failure) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch failure.kind {
        case .outOfSpace:
            alert.messageText = NSLocalizedString("There isn’t enough space to save the document.",
                                                  comment: "Disk full while saving")
        case .permission, .io:
            alert.messageText = NSLocalizedString("The document could not be saved.",
                                                  comment: "Document save error")
        }
        alert.informativeText = failure.error.localizedDescription
        return alert
    }
}
