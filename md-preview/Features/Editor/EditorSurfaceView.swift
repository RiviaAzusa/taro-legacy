import AppKit

final class EditorSurfaceView: NSView {
    weak var editorView: NSView?
    var appearanceChanged: (() -> Void)?
    var pasteImageShortcut: (() -> Bool)?

    private static let standardEditingActions: Set<Selector> = Set([
        "cut:", "copy:", "paste:", "pasteAsPlainText:", "selectAll:", "undo:", "redo:",
        "pasteFromMenu:", "editHistoryFromMenu:",
    ].map(NSSelectorFromString))

    var ownsEditorFocus: Bool {
        guard let editorView, let responder = window?.firstResponder as? NSView else { return false }
        return responder === editorView || responder.isDescendant(of: editorView)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "v", pasteImageShortcut?() == true {
            return true
        }
        if ownsEditorFocus, window?.attachedSheet == nil, let menu = NSApp.mainMenu,
           performMenuKeyEquivalent(with: event, in: menu) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func performMenuKeyEquivalent(with event: NSEvent, in menu: NSMenu) -> Bool {
        let binding = ShortcutBinding(event: event)
        guard binding.isValid, let item = menu.shortcutItem(for: binding),
              let action = item.action, !Self.standardEditingActions.contains(action),
              let owner = item.menu else { return false }
        owner.update()
        guard item.isEnabled, let index = owner.items.firstIndex(of: item) else { return false }
        owner.performActionForItem(at: index)
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        appearanceChanged?()
    }
}

private extension NSMenu {
    @MainActor
    func shortcutItem(for binding: ShortcutBinding) -> NSMenuItem? {
        guard self !== NSApp.servicesMenu else { return nil }
        for item in items where !item.isHiddenOrHasHiddenAncestor || item.allowsKeyEquivalentWhenHidden {
            if let match = item.submenu?.shortcutItem(for: binding) { return match }
            if ShortcutMenuBindings.owns(item), item.action != nil, !item.keyEquivalent.isEmpty,
               ShortcutBinding(menuItem: item) == binding {
                return item
            }
        }
        return nil
    }
}
