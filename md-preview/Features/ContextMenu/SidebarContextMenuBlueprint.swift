import Foundation

extension ContextMenuBlueprint {
    static func sidebar(for surface: ContextMenuSurface) -> ContextMenuBlueprint {
        switch surface {
        case .sidebarFile:
            return .sidebarFile
        case .sidebarFolder:
            return .sidebarFolder
        case .editorCanvas, .outline, .fileSearch, .inspector:
            return ContextMenuBlueprint(sections: [ContextMenuSection]())
        }
    }

    static var sidebarFile: ContextMenuBlueprint {
        ContextMenuBlueprint(sections: [
            [
                .newTab,
                .newWindow,
                .externalEditor,
                ContextMenuItemSpec(
                    id: .openAs,
                    titleKey: "Open As",
                    submenu: ContextMenuBlueprint(sections: [[
                        ContextMenuItemSpec(
                            id: .noEditorsAvailable,
                            titleKey: "No editors available",
                            isVisible: { !$0.hasExternalEditor },
                            isEnabled: { _ in false }
                        ),
                    ]])
                ),
                ContextMenuItemSpec(id: .togglePinnedTab, titleKey: "Pin to Tab Bar", symbolName: "pin"),
            ],
            [
                ContextMenuItemSpec(id: .newFile, titleKey: "New File", symbolName: "doc.badge.plus"),
                ContextMenuItemSpec(id: .newFolder, titleKey: "New Folder", symbolName: "folder.badge.plus"),
                ContextMenuItemSpec(id: .rename, titleKey: "Rename", symbolName: "pencil"),
            ],
            [
                .finder,
                ContextMenuItemSpec(id: .copyFileContents, titleKey: "Copy File Contents", symbolName: "document.on.clipboard"),
                .path,
            ],
            [
                ContextMenuItemSpec(
                    id: .moveToTrash,
                    titleKey: "Move to Trash",
                    symbolName: "trash",
                    shortcut: ContextMenuShortcut("\u{7f}", modifiers: .command)
                ),
            ],
        ])
    }

    static var sidebarFolder: ContextMenuBlueprint {
        ContextMenuBlueprint(sections: [
            [
                ContextMenuItemSpec(id: .newFile, titleKey: "New File", symbolName: "doc.badge.plus"),
                ContextMenuItemSpec(id: .newFolder, titleKey: "New Folder", symbolName: "folder.badge.plus"),
                ContextMenuItemSpec(id: .rename, titleKey: "Rename", symbolName: "pencil"),
            ],
            [
                ContextMenuItemSpec(
                    id: .setAsRootFolder,
                    titleKey: "Set as Root Folder",
                    symbolName: "folder.badge.gearshape",
                    isVisible: { $0.canSetAsRoot }
                ),
                ContextMenuItemSpec(
                    id: .addToFavorites,
                    titleKey: "Add to Favorites",
                    symbolName: "star",
                    isVisible: { !$0.isFavorite }
                ),
                ContextMenuItemSpec(
                    id: .removeFromFavorites,
                    titleKey: "Remove from Favorites",
                    symbolName: "star.slash",
                    isVisible: { $0.isFavorite }
                ),
            ],
            [
                .finder,
                .path,
            ],
            [
                ContextMenuItemSpec(
                    id: .moveToTrash,
                    titleKey: "Move to Trash",
                    symbolName: "trash",
                    shortcut: ContextMenuShortcut("\u{7f}", modifiers: .command)
                ),
            ],
        ])
    }
}
