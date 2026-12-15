//
//  DocumentWindowController+AlwaysOnTop.swift
//  md-preview
//
//  The Always-on-Top toggle and menu validation.
//

import Cocoa

extension DocumentWindowController {
    /// The toolbar button and the menu item both drive the one app-wide
    /// preference, so the toggle goes through the settings store rather than
    /// changing this window: every open window follows, not just this one.
    @objc func toggleAlwaysOnTop(_ sender: Any?) {
        SettingsModel.shared.setAlwaysOnTop(!isAlwaysOnTop)
    }

    /// Takes the current setting: called on every open window when it changes,
    /// and once on a window being created so it opens already floating.
    func applyAlwaysOnTopSetting() {
        applyAlwaysOnTopLevel(isFullScreen: documentWindow.styleMask.contains(.fullScreen))
        alwaysOnTopButton?.state = isAlwaysOnTop ? .on : .off
    }

    /// The pin is intent, not the level itself: the level is recomputed on both
    /// full-screen transitions, so the toolbar toggle stays lit across them and
    /// the window floats again on the way out.
    func applyAlwaysOnTopLevel(isFullScreen: Bool) {
        documentWindow.level = NSWindow.Level(
            rawValue: AlwaysOnTopPolicy.windowLevel(isPinned: isAlwaysOnTop,
                                                    isFullScreen: isFullScreen)
        )
    }

    var isAlwaysOnTop: Bool { AlwaysOnTopPolicy.isEnabled }

    /// The pin icon doubles as the state indicator. An `NSMenuItem` draws its
    /// image and its check mark in the same leading slot, so beside an icon the
    /// tick is easy to miss and the item reads as neither on nor off. Filling
    /// the pin makes the state legible at a glance; `state` is still set, so
    /// VoiceOver and the menu's own semantics stay correct.
    private static func alwaysOnTopMenuImage(isPinned: Bool) -> NSImage? {
        let image = NSImage(
            systemSymbolName: isPinned ? "pin.fill" : "pin",
            accessibilityDescription: NSLocalizedString("Always on Top",
                                                        comment: "Always on Top menu item")
        )
        image?.isTemplate = true
        return image
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(navigateBack(_:)) { return !backHistory.isEmpty }
        if menuItem.action == #selector(navigateForward(_:)) { return !forwardHistory.isEmpty }
        if menuItem.action == #selector(exportPDF(_:)) { return canExportPDF }
        if menuItem.action == #selector(saveDocument(_:)) {
            return canChangeEditorMode || selected?.hasPendingEditorChanges == true
        }
        if menuItem.action == #selector(selectEditorMode(_:)) {
            menuItem.state = (menuItem.representedObject as? String) == editorMode.rawValue ? .on : .off
            return canChangeEditorMode
        }
        if menuItem.action == #selector(searchForDocument(_:)) {
            return true
        }
        if menuItem.action == #selector(toggleFolderInFavorites(_:)) {
            let isFavorite = projectRootURL.map(FavoriteFolders.contains) ?? false
            menuItem.title = isFavorite ? L("Remove from Favorites") : L("Add to Favorites")
            return projectRootURL != nil
        }
        if menuItem.action == #selector(toggleAlwaysOnTop(_:)) {
            menuItem.state = isAlwaysOnTop ? .on : .off
            menuItem.image = Self.alwaysOnTopMenuImage(isPinned: isAlwaysOnTop)
            return true
        }
        if menuItem.action == #selector(toggleInspector(_:)) {
            // The title says what the click does, so the item carries no
            // check mark — the split's state is not a preference.
            let isVisible = mainSplit.isInspectorVisible
            menuItem.title = ViewMenuToggle.inspector.title(isVisible: isVisible)
            menuItem.state = .off
            return true
        }
        syncSidebarToolbarState()
        return true
    }
}
