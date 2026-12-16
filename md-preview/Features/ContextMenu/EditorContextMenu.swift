import Foundation

enum WebKitMenuItem {
    static func allowed(_ identifier: String?, tag: Int = 0, editable: Bool, selected: Bool) -> Bool {
        switch identifier {
        case "WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierTranslate":
            return selected
        // WebMenuItemTagSpellingGuess shares its selector with Ignore and Learn.
        case "forwardContextMenuAction:" where tag == 15:
            return editable
        case "WKMenuItemIdentifierSpellingGuess":
            return editable
        default:
            return false
        }
    }
}

extension ContextMenuItemSpec {
    static var externalEditor: Self {
        Self(id: .openWithExternalEditor, titleKey: "Open with External Editor",
             symbolName: "arrow.up.right.square", isEnabled: { $0.hasExternalEditor })
    }
    static var newTab: Self { Self(id: .openInNewTab, titleKey: "Open in New Tab", symbolName: "macwindow") }
    static var newWindow: Self { Self(id: .openInNewWindow, titleKey: "Open in New Window", symbolName: "macwindow.badge.plus") }
    static var finder: Self { Self(id: .showInFinder, titleKey: "Show in Finder", symbolName: "folder") }
    static var path: Self { Self(id: .copyPath, titleKey: "Copy Path", symbolName: "document.on.document") }
    static var copy: Self { Self(id: .copy, titleKey: "Copy") }
    static var cut: Self { Self(id: .cut, titleKey: "Cut") }
    static var paste: Self { Self(id: .paste, titleKey: "Paste") }
}

extension ContextMenuBlueprint {
    static func headingItems(current: Int? = nil) -> [ContextMenuItemSpec] {
        ContextMenuItemID.headings.enumerated().map { level, id in
            ContextMenuItemSpec(id: id, titleKey: level == 0 ? "Body" : "Heading \(level)",
                                state: { _ in current == level ? .on : .off })
        }
    }

    private static var format: Self {
        Self(sections: [
            [.init(id: .bold, titleKey: "Bold"), .init(id: .italic, titleKey: "Italic"),
             .init(id: .strikethrough, titleKey: "Strikethrough"), .init(id: .inlineCode, titleKey: "Inline Code")],
            headingItems() + [.init(id: .blockQuote, titleKey: "Block Quote")],
            [.init(id: .bulletedList, titleKey: "Bulleted List"), .init(id: .orderedList, titleKey: "Numbered List"),
             .init(id: .taskList, titleKey: "Task List")]
        ])
    }

    private static var insert: Self {
        Self(sections: [[
            .init(id: .insertTable, titleKey: "Table"), .init(id: .insertCodeBlock, titleKey: "Code Block"),
            .init(id: .insertQuote, titleKey: "Block Quote"), .init(id: .insertHorizontalRule, titleKey: "Horizontal Rule"),
            .init(id: .insertLink, titleKey: "Link…"), .init(id: .insertTaskList, titleKey: "Task List")
        ]])
    }

    private static var tableActions: [[ContextMenuItemSpec]] {
        [
            [.init(id: .insertRowAbove, titleKey: "Insert Row Above"),
             .init(id: .insertRowBelow, titleKey: "Insert Row Below"),
             .init(id: .insertColumnLeft, titleKey: "Insert Column Left"),
             .init(id: .insertColumnRight, titleKey: "Insert Column Right")],
            [.init(id: .deleteRow, titleKey: "Delete Row"), .init(id: .deleteColumn, titleKey: "Delete Column"),
             .init(id: .deleteTable, titleKey: "Delete Table")],
        ]
    }

    static func editor(_ context: ContextMenuContext, localMarkdown: Bool = false,
                       localImage: Bool = false, linked: Bool = false, inTable: Bool = false, wrapping: Bool = false) -> Self {
        typealias Item = ContextMenuItemSpec
        let rich = context.editorMode == .richText
        let edit = Item(id: .editLink, titleKey: "Edit Link…")
        let remove = Item(id: .removeLink, titleKey: "Remove Link")
        switch context.hitTarget {
        case .table where rich:
            return Self(sections: tableActions + [[.cut, .copy, .paste]])
        case .link:
            let address = Item(id: .copyLinkAddress, titleKey: "Copy Link Address")
            return Self(sections: [
                [Item(id: .openLink, titleKey: "Open Link")] + (localMarkdown ? [.newTab] : []),
                rich ? [edit, address, remove] : [address],
                rich && inTable ? [Item(id: .tableActions, titleKey: "Table", submenu: Self(sections: tableActions))] : []
            ])
        case .image:
            return Self(sections: [
                (rich ? [Item(id: .adjustImageSize, titleKey: "Adjust Image Size…")] : []) +
                    [Item(id: .copyImage, titleKey: "Copy Image"), Item(id: .copyImagePath, titleKey: "Copy Image Path")] +
                    (localImage ? [.finder] : []),
                rich ? [Item(id: .deleteImage, titleKey: "Delete Image")] : []
            ])
        case .codeBlock:
            return Self(sections: [
                context.hasSelection ? [Item(id: .copyAsPlainText, titleKey: "Copy Selected Text"),
                                        Item(id: .findSelection, titleKey: "Find in Document")] : [],
                [Item(id: .copyCode, titleKey: "Copy Entire Code Block")] +
                    (rich ? [Item(id: .changeCodeLanguage, titleKey: "Change Code Language…")] : []) +
                    [Item(id: .toggleCodeWrapping, titleKey: "Toggle Word Wrap", state: { _ in wrapping ? .on : .off })],
                rich ? [Item(id: .deleteCodeBlock, titleKey: "Delete Code Block")] : []
            ])
        case .mermaid:
            return Self(sections: [
                context.hasSelection ? [.copy] : [],
                [Item(id: .copyMermaidAsImage, titleKey: "Copy as Image"), Item(id: .copyMermaidSource, titleKey: "Copy Source")] +
                    (rich ? [Item(id: .editMermaid, titleKey: "Edit Mermaid…")] : []),
                rich ? [Item(id: .deleteMermaid, titleKey: "Delete Diagram")] : []
            ])
        default: break
        }

        let plain = Item(id: .copyAsPlainText, titleKey: "Copy as Plain Text")
        let source = context.editorMode == .markdownSource
        if context.hasSelection {
            let clipboard: [Item] = rich ? [.cut, .copy, plain, .paste] : source ? [.cut, .copy, .paste] : [.copy, plain]
            let formatting = [Item(id: .format, titleKey: "Format", submenu: .format)] +
                (linked ? [edit, remove] : [Item(id: .addLink, titleKey: "Add Link…")])
            return Self(sections: [clipboard, rich ? formatting : [],
                                   [Item(id: .findSelection, titleKey: "Find Selection in Document")]])
        }
        let paste: [Item] = [.paste, source ? Item(id: .selectAll, titleKey: "Select All") :
                                Item(id: .pasteAsPlainText, titleKey: "Paste as Plain Text")]
        return Self(sections: [
            rich || source ? paste : [],
            rich ? [Item(id: .insert, titleKey: "Insert", submenu: .insert)] : [],
            [Item(id: .editMode, titleKey: "Editing Mode")],
            context.fileURL == nil ? [] : [
                .externalEditor,
                .finder, .path
            ]
        ])
    }
}

extension ContextMenuItemID {
    static let headings: [Self] = [.body, .heading1, .heading2, .heading3, .heading4, .heading5, .heading6]

    var editorCommand: String? {
        if let level = Self.headings.firstIndex(of: self) { return "h\(level)" }
        return switch self {
        case .bold, .italic, .strikethrough, .inlineCode, .orderedList, .taskList, .insertTable: rawValue
        case .insertRowAbove: "addRowBefore"
        case .insertRowBelow: "addRowAfter"
        case .insertColumnLeft: "addColumnBefore"
        case .insertColumnRight: "addColumnAfter"
        case .deleteRow, .deleteColumn, .deleteTable: rawValue
        case .blockQuote, .insertQuote: "blockquote"
        case .bulletedList: "bulletList"
        case .removeLink: "link"
        case .insertCodeBlock: "codeBlock"
        case .insertHorizontalRule: "horizontalRule"
        case .insertTaskList: "taskList"
        default: nil
        }
    }
}
