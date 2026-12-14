//
//  DocumentSession+Autosave.swift
//  md-preview
//
//  Automatic saving of edited documents.
//

import Cocoa

extension DocumentSession {
    // MARK: - Autosave

    func applyAutoSaveIntervalSetting() {
        updateWindowSubtitle()
        stopAutoSaveTimer()
        startAutoSaveTimerIfNeeded()
    }

    func startAutoSaveTimerIfNeeded() {
        guard autoSaveTimer == nil,
              !isResolvingDocumentExit,
              currentFileURL != nil,
              panes.editorViewController.hasLoadedDocument,
              hasUnsavedEditorChanges,
              let interval = AutoSaveSetting.interval else { return }
        guard !autoSaveSession.deferIfComposing(panes.editorViewController.isComposing) else { return }
        let timerID = UUID()
        autoSaveTimerID = timerID
        autoSaveTimer = Timer.scheduledTimer(
            withTimeInterval: interval,
            repeats: false
        ) { [weak self, timerID] _ in
            Task { @MainActor [weak self] in
                guard let self, self.autoSaveTimerID == timerID else { return }
                self.autoSaveTimer = nil
                self.autoSaveTimerID = nil
                self.performAutomaticSave()
            }
        }
    }

    func stopAutoSaveTimer() {
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil
        autoSaveTimerID = nil
    }

    private func performAutomaticSave() {
        guard hasUnsavedEditorChanges,
              !isEditorCommitInFlight,
              !isResolvingDocumentExit,
              currentFileURL != nil else { return }
        guard !autoSaveSession.deferIfComposing(panes.editorViewController.isComposing) else { return }

        let generation = reloadSession.generation
        isPerformingAutomaticSave = true
        commitEditorChanges { [weak self] outcome in
            guard let self, self.reloadSession.generation == generation else { return }
            self.isPerformingAutomaticSave = false
            if outcome.reportsAutoSaveFailure {
                self.saveFeedback.autoSaveFeedback = .failed
            }
        }
    }

    func resumeAutoSaveAfterComposition() {
        if autoSaveSession.compositionDidEnd() { startAutoSaveTimerIfNeeded() }
    }

    func updateWindowSubtitle() {
        guard isSelected else { return }
        if let pendingNewDocument, !hasUnsavedEditorChanges {
            documentWindow.subtitle = String(format: NSLocalizedString("First edit will save to %@",
                comment: "Destination of a new document"), pendingNewDocument.workspaceRoot.lastPathComponent)
            return
        }
        documentWindow.subtitle = saveFeedback.subtitle(
            isPending: isPendingNewDocument,
            isDirty: hasUnsavedEditorChanges,
            isAutoSaveEnabled: AutoSaveSetting.interval != nil
        )
    }
}
