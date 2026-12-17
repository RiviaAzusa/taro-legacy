import Foundation

struct ProjectNavigatorContextMenuTarget: Equatable {
    let url: URL
    let isDirectory: Bool
    let row: Int

    var creationFolderURL: URL {
        isDirectory ? url : url.deletingLastPathComponent()
    }

    var renameRow: Int? {
        row >= 0 ? row : nil
    }
}

struct ProjectNavigatorRename {
    let url: URL
    let openOnCommit: Bool

    func finish(at finalURL: URL, committed: Bool, reveal: (URL) -> Void, onSelectFile: ((URL) -> Void)?) {
        if committed && openOnCommit && !finalURL.hasDirectoryPath {
            onSelectFile?(finalURL)
        } else {
            reveal(finalURL)
        }
    }
}

enum ProjectNavigatorKeyAction {
    case rename
    case activate
    case moveToTrash
}

enum ProjectNavigatorInteractionPolicy {
    struct Modifiers: OptionSet, Hashable {
        let rawValue: Int

        static let command = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let control = Modifiers(rawValue: 1 << 2)
        static let shift = Modifiers(rawValue: 1 << 3)
    }

    static func keyboardAction(
        characters: String,
        modifiers: Modifiers,
        isEditing: Bool
    ) -> ProjectNavigatorKeyAction? {
        guard !isEditing else { return nil }
        if modifiers.isEmpty {
            switch characters {
            case "\r", "\u{3}": return .rename
            case " ": return .activate
            default: return nil
            }
        }
        guard modifiers == .command else { return nil }
        switch characters {
        case "o", "O", "\u{F701}": return .activate
        case "\u{7f}", "\u{8}": return .moveToTrash
        default: return nil
        }
    }

    static func shouldOpenFileInNewTab(
        modifiers: Modifiers,
        isDirectory: Bool,
        isPlaceholder: Bool
    ) -> Bool {
        modifiers == .command && !isDirectory && !isPlaceholder
    }

    static func canShowContextMenu(row: Int, isPlaceholder: Bool) -> Bool {
        row >= 0 && !isPlaceholder
    }
}
