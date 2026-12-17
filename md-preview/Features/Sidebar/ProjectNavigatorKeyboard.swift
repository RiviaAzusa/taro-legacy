//
//  ProjectNavigatorKeyboard.swift
//  md-preview
//
//  Keyboard selection policy and outline view key handling for the project
//  navigator file tree.
//

import Cocoa

/// Finder-like file tree keys and native context-menu targeting, without
/// interfering with inline rename fields.
@MainActor
final class NavigatorOutlineView: PersistentOutlineView, NSMenuDelegate {
    struct MenuContent {
        let builder: AppKitContextMenuBuilder
        let resolved: ResolvedContextMenu
        let target: ProjectNavigatorContextMenuTarget
        let overrides: [ContextMenuItemID: NSMenuItem]
    }

    var contextMenuContent: ((Int) -> MenuContent?)?
    private var contextRow = -1
    var isEditingRowLabel: (() -> Bool)?
    var canRenameRow: ((Int) -> Bool)?
    var onRenameRow: ((Int) -> Void)?
    var onActivateRow: ((Int) -> Void)?
    var onTrashRow: ((Int) -> Void)?
    var canShowContextMenuAtRow: ((Int) -> Bool)?

    private var ownsTreeFocus: Bool {
        window?.firstResponder === self && !isEditingDescendant && !isHiddenOrHasHiddenAncestor
    }

    func routesTrashHistory(inEmptyDocumentState: Bool) -> Bool {
        guard let window, window.attachedSheet == nil else { return false }
        if ownsTreeFocus { return true }
        return inEmptyDocumentState && !isEditingDescendant
            && !(window.firstResponder is NSText) && !(window.firstResponder is NSTextField)
    }

    /// The main menu resolves Command-O before the view's key-equivalent chain.
    /// Only that keyboard invocation is rerouted; clicking File > Open keeps
    /// its normal document panel behavior.
    func activateSelectedRowFromMainMenu(eventType: NSEvent.EventType?) -> Bool {
        guard eventType == .keyDown,
              let window, window.attachedSheet == nil,
              ownsTreeFocus,
              selectedRow >= 0,
              item(atRow: selectedRow) != nil else { return false }
        onActivateRow?(selectedRow)
        return true
    }

    private var isEditingDescendant: Bool {
        if isEditingRowLabel?() == true { return true }
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder !== self && responder.isDescendant(of: self)
    }

    /// Returning super's menu preserves AppKit's context-target focus ring.
    /// Blank rows and pending placeholders never get an empty menu shell.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        contextRow = canShowContextMenuAtRow?(row) == true ? row : -1
        guard contextRow >= 0 else { return nil }
        return super.menu(for: event)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard contextRow >= 0, let content = contextMenuContent?(contextRow) else {
            menu.removeAllItems()
            return
        }
        content.builder.populate(menu, from: content.resolved, representedObject: content.target) {
            content.overrides[$0.spec.id]
        }
    }

    func activateFile(_ url: URL, current: URL?, onSelect: ((URL) -> Void)?) {
        // Opening from the tree keeps keyboard browsing in the tree.
        window?.makeFirstResponder(self)
        if url.standardizedFileURL != current { onSelect?(url) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleTrashShortcut(event) { return true }
        // Return must beat a default button. Command-O normally arrives via
        // activateSelectedRowFromMainMenu after the main menu resolves it.
        guard window?.firstResponder === self, selectedRow >= 0,
              let action = action(for: event) else {
            return super.performKeyEquivalent(with: event)
        }
        switch action {
        case .rename:
            renameOrActivateSelectedRow()
            return true
        case .activate:
            onActivateRow?(selectedRow)
            return true
        case .moveToTrash:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        if handleTrashShortcut(event) { return }
        guard ownsTreeFocus, selectedRow >= 0, let action = action(for: event) else {
            super.keyDown(with: event)
            return
        }
        switch action {
        case .rename:
            renameOrActivateSelectedRow()
        case .activate:
            onActivateRow?(selectedRow)
        case .moveToTrash:
            super.keyDown(with: event)
        }
    }

    private func renameOrActivateSelectedRow() {
        let row = selectedRow
        if canRenameRow?(row) == false {
            onActivateRow?(row)
        } else {
            onRenameRow?(row)
        }
    }

    private func action(for event: NSEvent) -> ProjectNavigatorKeyAction? {
        ProjectNavigatorInteractionPolicy.keyboardAction(
            characters: event.charactersIgnoringModifiers ?? "",
            modifiers: ProjectNavigatorInteractionPolicy.Modifiers(event.modifierFlags),
            isEditing: isEditingDescendant
        )
    }

    private func handleTrashShortcut(_ event: NSEvent) -> Bool {
        guard ownsTreeFocus, window?.attachedSheet == nil, selectedRow >= 0, let onTrashRow,
              event.type == .keyDown, action(for: event) == .moveToTrash else { return false }
        if !event.isARepeat { onTrashRow(selectedRow) }
        return true
    }
}

extension ProjectNavigatorInteractionPolicy.Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}
