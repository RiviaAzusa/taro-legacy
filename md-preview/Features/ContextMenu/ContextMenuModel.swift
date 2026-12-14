import Foundation

enum ContextMenuSurface: String, CaseIterable {
    case sidebarFile
    case sidebarFolder
    case editorCanvas
    case outline
    case fileSearch
    case inspector
}

/// Stable identifiers are independent of titles, localization and presentation.
enum ContextMenuItemID: String, CaseIterable {
    case openLink
    case openInNewTab
    case openInNewWindow
    case openWithExternalEditor
    case openAs
    case noEditorsAvailable
    case newFile
    case newFolder
    case rename
    case showInFinder
    case togglePinnedTab
    case copyFileContents
    case copyPath
    case moveToTrash
    case setAsRootFolder
    case addToFavorites
    case removeFromFavorites

    case lookUp
    case translate
    case spellingSuggestion
    case cut
    case copy
    case copyAsPlainText
    case paste
    case pasteAsPlainText
    case selectAll
    case findSelection

    case format
    case bold
    case italic
    case strikethrough
    case inlineCode
    case body
    case heading1
    case heading2
    case heading3
    case heading4
    case heading5
    case heading6
    case blockQuote
    case bulletedList
    case orderedList
    case taskList
    case addLink
    case editLink
    case removeLink
    case copyLinkAddress

    case insert
    case insertTable
    case insertCodeBlock
    case insertQuote
    case insertHorizontalRule
    case insertLink
    case insertTaskList
    case editMode
    case richTextMode
    case readMode
    case markdownSourceMode

    case adjustImageSize
    case copyImage
    case copyImagePath
    case deleteImage
    case copyCode
    case changeCodeLanguage
    case toggleCodeWrapping
    case deleteCodeBlock
    case copyMermaidAsImage
    case copyMermaidSource
    case editMermaid
    case deleteMermaid

    case tableActions
    case insertRowAbove
    case insertRowBelow
    case insertColumnLeft
    case insertColumnRight
    case deleteRow
    case deleteColumn
    case deleteTable

    case copyHeading
    case copySectionMarkdown
    case copyAnchorLink
    case copyValue
}

enum ContextMenuEditorMode {
    case richText
    case readOnly
    case markdownSource
}

nonisolated enum ContextMenuHitTarget: String, Decodable {
    case canvas
    case text
    case link
    case image
    case codeBlock
    case mermaid
    case table
}

/// An immutable snapshot of everything menu visibility and actions may need.
/// New surfaces can add state here without changing existing blueprint calls.
struct ContextMenuContext {
    let surface: ContextMenuSurface
    let fileURL: URL?
    let isDirectory: Bool
    let isFavorite: Bool
    let canSetAsRoot: Bool
    let hasExternalEditor: Bool
    let editorMode: ContextMenuEditorMode?
    let hasSelection: Bool
    let hitTarget: ContextMenuHitTarget?
    let docVersion: Int?

    init(
        surface: ContextMenuSurface,
        fileURL: URL? = nil,
        isDirectory: Bool = false,
        isFavorite: Bool = false,
        canSetAsRoot: Bool = false,
        hasExternalEditor: Bool = false,
        editorMode: ContextMenuEditorMode? = nil,
        hasSelection: Bool = false,
        hitTarget: ContextMenuHitTarget? = nil,
        docVersion: Int? = nil
    ) {
        self.surface = surface
        self.fileURL = fileURL
        self.isDirectory = isDirectory
        self.isFavorite = isFavorite
        self.canSetAsRoot = canSetAsRoot
        self.hasExternalEditor = hasExternalEditor
        self.editorMode = editorMode
        self.hasSelection = hasSelection
        self.hitTarget = hitTarget
        self.docVersion = docVersion
    }

    static func sidebarFile(
        url: URL,
        hasExternalEditor: Bool
    ) -> ContextMenuContext {
        ContextMenuContext(
            surface: .sidebarFile,
            fileURL: url,
            hasExternalEditor: hasExternalEditor
        )
    }

    static func sidebarFolder(
        url: URL,
        isFavorite: Bool,
        canSetAsRoot: Bool
    ) -> ContextMenuContext {
        ContextMenuContext(
            surface: .sidebarFolder,
            fileURL: url,
            isDirectory: true,
            isFavorite: isFavorite,
            canSetAsRoot: canSetAsRoot
        )
    }
}

struct ContextMenuModifiers: OptionSet, Hashable {
    let rawValue: Int

    static let command = ContextMenuModifiers(rawValue: 1 << 0)
    static let option = ContextMenuModifiers(rawValue: 1 << 1)
    static let control = ContextMenuModifiers(rawValue: 1 << 2)
    static let shift = ContextMenuModifiers(rawValue: 1 << 3)
}

struct ContextMenuShortcut: Equatable {
    let key: String
    let modifiers: ContextMenuModifiers

    init(_ key: String, modifiers: ContextMenuModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

enum ContextMenuItemState {
    case off
    case on
    case mixed
}

/// Presentation and predicates for one action. The resolver owns all decisions
/// about visibility; the AppKit adapter only renders the resulting snapshot.
struct ContextMenuItemSpec {
    let id: ContextMenuItemID
    let titleKey: String
    let symbolName: String?
    let toolTip: String?
    let shortcut: ContextMenuShortcut?
    let submenu: ContextMenuBlueprint?
    let state: (ContextMenuContext) -> ContextMenuItemState
    let isVisible: (ContextMenuContext) -> Bool
    let isEnabled: (ContextMenuContext) -> Bool

    init(
        id: ContextMenuItemID,
        titleKey: String,
        symbolName: String? = nil,
        toolTip: String? = nil,
        shortcut: ContextMenuShortcut? = nil,
        submenu: ContextMenuBlueprint? = nil,
        state: @escaping (ContextMenuContext) -> ContextMenuItemState = { _ in .off },
        isVisible: @escaping (ContextMenuContext) -> Bool = { _ in true },
        isEnabled: @escaping (ContextMenuContext) -> Bool = { _ in true }
    ) {
        self.id = id
        self.titleKey = titleKey
        self.symbolName = symbolName
        self.toolTip = toolTip
        self.shortcut = shortcut
        self.submenu = submenu
        self.state = state
        self.isVisible = isVisible
        self.isEnabled = isEnabled
    }
}

struct ContextMenuSection {
    let items: [ContextMenuItemSpec]

    init(_ items: [ContextMenuItemSpec]) {
        self.items = items
    }
}

/// Sections are semantic groups. Separators are derived only between non-empty
/// resolved sections, so hiding an item can never leave a stray separator.
struct ContextMenuBlueprint {
    let sections: [ContextMenuSection]

    init(sections: [ContextMenuSection]) {
        self.sections = sections
    }

    init(sections: [[ContextMenuItemSpec]]) {
        self.sections = sections.map(ContextMenuSection.init)
    }
}
