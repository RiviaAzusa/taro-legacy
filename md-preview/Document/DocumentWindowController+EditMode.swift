import Cocoa

extension DocumentWindowController {
    var mainSplit: MainSplitViewController? {
        (documentWindow.contentViewController as? DocumentContentController)?.split as? MainSplitViewController
    }

    var editorMode: EditorMode { mainSplit?.editorViewController.mode ?? .wysiwyg }
    var canChangeEditorMode: Bool { mainSplit?.editorViewController.hasLoadedDocument == true }
    var canFormatMarkdown: Bool { canChangeEditorMode && editorMode == .wysiwyg }
    var hasPendingEditorChanges: Bool {
        hasUnsavedEditorChanges || isEditorCommitInFlight || mainSplit?.editorViewController.recoveryCopy != nil
    }

    func formatMarkdown(_ command: String) {
        guard canFormatMarkdown else { return }
        if command == "link" {
            showLinkEditor()
        } else {
            mainSplit?.editorViewController.exec(command)
        }
    }

    func commitPendingEditsForTermination(completion: @escaping (Bool) -> Void) {
        requestEndEditing(completion: completion)
    }

    private var editingModeLabel: String {
        NSLocalizedString("Editing Mode", comment: "Document mode toolbar item")
    }

    private func modeImage(_ mode: EditorMode) -> NSImage? {
        NSImage(systemSymbolName: mode.symbol, accessibilityDescription: mode.title)
    }

    /// Names the mode the button shows now and the one a click reaches, so the
    /// cycling is discoverable without opening the menu.
    private func modeToolTip(_ mode: EditorMode) -> String {
        String(
            format: NSLocalizedString("Editing mode: %1$@. Click for %2$@.",
                                      comment: "Mode toolbar tooltip: current mode, then the mode a click switches to"),
            mode.title,
            EditorModeCycle.next(after: mode).title
        )
    }

    func makeEditItem(willBeInsertedIntoToolbar: Bool) -> NSToolbarItem {
        let button = EditorModeButton(image: modeImage(editorMode) ?? NSImage(),
                                      target: self,
                                      action: #selector(cycleEditorMode(_:)))
        button.setButtonType(.momentaryPushIn)
        button.isBordered = true
        button.menuProvider = { [weak self] in
            guard let self else { return NSMenu() }
            return EditorModeMenu.make(current: editorMode,
                                       isEnabled: canChangeEditorMode,
                                       target: self,
                                       action: #selector(selectEditorMode(_:)))
        }
        let item = EditorModeToolbarItem.make(identifier: .editDocument,
                                              label: editingModeLabel,
                                              button: button)
        if willBeInsertedIntoToolbar {
            editorModeItem = item
            editorModeButton = button
        }
        refreshModeControl(item: item, button: button)
        return item
    }

    func updateEditToolbarItem() {
        refreshModeControl(item: editorModeItem, button: editorModeButton)
    }

    private func refreshModeControl(item: NSToolbarItem?, button: EditorModeButton?) {
        let mode = editorMode
        let isEnabled = canChangeEditorMode
        let tip = modeToolTip(mode)

        button?.image = modeImage(mode)
        button?.isEnabled = isEnabled
        button?.toolTip = tip
        button?.setAccessibilityLabel(editingModeLabel)
        button?.setAccessibilityValue(mode.title)

        guard let item else { return }
        item.isEnabled = isEnabled
        item.toolTip = tip
        // Overflowed into the toolbar's chevron menu there is no button left to
        // click, so the item needs a menu of its own to stay usable.
        let formItem = NSMenuItem(title: editingModeLabel, action: nil, keyEquivalent: "")
        formItem.image = modeImage(mode)
        formItem.submenu = EditorModeMenu.make(current: mode,
                                               isEnabled: isEnabled,
                                               target: self,
                                               action: #selector(selectEditorMode(_:)))
        item.menuFormRepresentation = formItem
    }

    func updateEditorModeUI() {
        updateEditToolbarItem()
        if canFormatMarkdown {
            showEditAccessory()
            if let state = mainSplit?.editorViewController.formatting {
                updateFormattingSelection(heading: state.heading ?? 0, commands: state.commands)
            }
        } else {
            dismissEditChrome()
        }
        if shouldFocusEditor, canChangeEditorMode {
            shouldFocusEditor = false
            if !(documentWindow.firstResponder is NavigatorOutlineView) {
                mainSplit?.editorViewController.focusEditor()
            }
        }
    }

    @objc func cycleEditorMode(_ sender: Any?) {
        guard canChangeEditorMode else { return }
        setEditorMode(EditorModeCycle.next(after: editorMode))
    }

    @objc func selectEditorMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = EditorMode(rawValue: raw) else { return }
        setEditorMode(mode)
    }

    func setEditorMode(_ mode: EditorMode) {
        mainSplit?.editorViewController.setMode(mode)
    }

    func toggleEditorSourceMode() {
        guard let editor = mainSplit?.editorViewController else { return }
        setEditorMode(EditorModeCycle.togglingSource(from: editorMode, returningTo: editor.sourceEntryMode))
    }
}
