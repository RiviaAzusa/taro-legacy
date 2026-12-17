import AppKit

struct ShortcutBinding: Codable, Hashable {
    let key: String
    private let modifierBits: UInt

    var modifiers: NSEvent.ModifierFlags { .init(rawValue: modifierBits) }

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
        let relevant = modifiers.intersection([.control, .option, .shift, .command])
        self.key = key.precomposedStringWithCanonicalMapping.lowercased()
        modifierBits = (key == "+" ? relevant.subtracting(.shift) : relevant).rawValue
    }

    init(event: NSEvent) {
        let unmodified = event.charactersIgnoringModifiers ?? ""
        // AppKit's modifier translation can replace function and navigation keys with control characters.
        if let scalar = unmodified.unicodeScalars.first, unmodified.unicodeScalars.count == 1,
           (NSUpArrowFunctionKey...NSModeSwitchFunctionKey).contains(Int(scalar.value)) {
            self.init(unmodified, event.modifierFlags)
            return
        }
        let shift: NSEvent.ModifierFlags = event.modifierFlags.intersection(.shift)
        let characters = event.characters(byApplyingModifiers: [.command, shift]) ?? unmodified
        let unshifted = event.characters(byApplyingModifiers: .command) ?? ""
        let key = unshifted.isEmpty ? event.characters(byApplyingModifiers: []) ?? characters : unshifted
        // A plus can be a shifted character or have a dedicated key.
        self.init(characters == "+" || unmodified == "+" ? "+" : key, event.modifierFlags)
    }

    init(menuItem: NSMenuItem) {
        let key = menuItem.keyEquivalent
        var modifiers = menuItem.keyEquivalentModifierMask
        if key != key.lowercased() { modifiers.insert(.shift) }
        self.init(key, modifiers)
    }

    static func functionKey(_ code: Int) -> String {
        UnicodeScalar(code).map(String.init) ?? ""
    }

    private var functionCode: Int? {
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first else { return nil }
        return Int(scalar.value)
    }

    var isParagraphMovement: Bool {
        modifiers == .option && (functionCode == NSUpArrowFunctionKey || functionCode == NSDownArrowFunctionKey)
    }

    var isValid: Bool {
        guard let code = functionCode else { return false }
        if (NSF1FunctionKey...NSF35FunctionKey).contains(code) { return true }
        if isParagraphMovement { return true }
        guard !modifiers.intersection([.command, .control]).isEmpty else { return false }
        switch code {
        case 0x08, 0x09, 0x0D, 0x20, 0x7F, NSUpArrowFunctionKey...NSRightArrowFunctionKey,
             NSInsertFunctionKey, NSDeleteFunctionKey, NSHomeFunctionKey, NSEndFunctionKey,
             NSPageUpFunctionKey, NSPageDownFunctionKey:
            return true
        default:
            guard let scalar = UnicodeScalar(code) else { return false }
            return Self.printableKeys.contains(scalar)
        }
    }

    private static let printableKeys = CharacterSet.alphanumerics
        .union(.punctuationCharacters).union(.symbols)

    var display: String { keycapGlyphs.joined() }

    var keycapGlyphs: [String] {
        let flags = modifiers
        let glyphs = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return glyphs.compactMap { flags.contains($0.0) ? $0.1 : nil } + [keyLabel]
    }

    private var keyLabel: String {
        if let code = functionCode {
            switch code {
            case NSUpArrowFunctionKey: return "↑"
            case NSDownArrowFunctionKey: return "↓"
            case NSLeftArrowFunctionKey: return "←"
            case NSRightArrowFunctionKey: return "→"
            case NSHomeFunctionKey: return "↖"
            case NSEndFunctionKey: return "↘"
            case NSPageUpFunctionKey: return "⇞"
            case NSPageDownFunctionKey: return "⇟"
            case NSDeleteFunctionKey: return "⌦"
            case NSF1FunctionKey...NSF35FunctionKey: return "F\(code - NSF1FunctionKey + 1)"
            default: break
            }
        }
        switch key {
        case "\r": return "↩"
        case "\u{3}": return "⌤"
        case "\t": return "⇥"
        case "\u{1b}": return "⎋"
        case "\u{8}", "\u{7f}": return "⌫"
        case " ": return "␣"
        case "click": return NSLocalizedString("Click", comment: "Keyboard modifier with mouse click")
        default: return key.uppercased()
        }
    }
}

struct ShortcutDescriptor: Identifiable {
    enum Category {
        case customizable, system, contextual
    }

    enum Group: String, CaseIterable {
        case file = "File and Tabs"
        case view = "View and Window"
        case navigation = "Navigation"
        case format = "Format"
        case system = "System Shortcuts"
        case fileTree = "File Tree"
        case fileSearch = "Document Search"
        case find = "Find Bar"
        case dialogs = "Dialogs and Popovers"
        case editor = "Editor"
    }

    let id: String
    let titleKey: String
    let group: Group
    let category: Category
    var defaults: [ShortcutBinding] = []
    var keywords = ""
    var xibAction: String?
    var xibTag = 0
}

enum ShortcutRegistry {
    typealias Group = ShortcutDescriptor.Group

    static let commands: [ShortcutDescriptor] =
        [
            command("exportPDF", "Export as PDF…", .file, .init("e", [.command, .shift]), keywords: "pdf export 导出"),
            command("pinTab", "Pin Tab", .file, keywords: "unpin 取消固定标签页"),
            command("settings", "Settings…", .file, .init(","), keywords: "preferences 偏好设置"),
            command("searchDocument", "Search for Document…", .file, .init("o", [.command, .shift]),
                    keywords: "quick open 快速打开"),
        ] + (1...9).map { number in
            command("tab.\(number)", number == 9 ? "Select Last Tab" : "Select Tab \(number)",
                    .file, .init(String(number)))
        } + [
            command("actualSize", "Actual Size", .view, .init("0"), action: "resetDocumentZoom:"),
            command("zoomIn", "Zoom In", .view, .init("+"), action: "zoomInDocument:", aliases: [.init("=")]),
            command("zoomOut", "Zoom Out", .view, .init("-"), action: "zoomOutDocument:"),
            command("alwaysOnTop", "Always on Top", .view, .init("t", [.control, .command]), action: "toggleAlwaysOnTop:"),
            command("sidebar", "Toggle Sidebar", .view, .init("l")),
            command("outline", "Table of Contents", .view, .init("2", [.control, .command]), keywords: "outline 大纲"),
            command("navigator", "Project Navigator", .view, .init("3", [.control, .command]), keywords: "files 文件树"),
            command("inspector", "Toggle Inspector", .view, .init("i", [.option, .command])),
            command("mode.wysiwyg", "Rich Text", .view, keywords: "editing mode wysiwyg 编辑模式"),
            command("mode.readonly", "Read Mode", .view, keywords: "editing mode 编辑模式 阅读模式"),
            command("mode.source", "Markdown Source", .view, keywords: "editing mode 编辑模式"),
            command("toggleSource", "Toggle Markdown Source", .view, keywords: "editing mode 编辑模式 切换源码模式"),
            command("appearance.automatic", "Automatic Appearance", .view),
            command("appearance.light", "Light Appearance", .view),
            command("appearance.dark", "Dark Appearance", .view),
            command("width.normal", "Normal Content Width", .view),
            command("width.fullWidth", "Full Content Width", .view),
            command("back", "Back", .navigation, .init("[")),
            command("forward", "Forward", .navigation, .init("]")),
            command("previousHeading", "Previous Heading", .navigation, fn(NSUpArrowFunctionKey, .option),
                    keywords: "previous heading paragraph 上一个标题 段首"),
            command("nextHeading", "Next Heading", .navigation, fn(NSDownArrowFunctionKey, .option),
                    keywords: "next heading paragraph 下一个标题 段尾"),
        ] + (0...6).map { level in
            command("h\(level)", level == 0 ? "Body" : "Heading \(level)", .format,
                    .init(String(level), [.option, .command]))
        } + [
            command("bold", "Bold", .format, .init("b")),
            command("italic", "Italic", .format, .init("i")),
            command("strikethrough", "Strikethrough", .format, .init("x", [.command, .shift])),
            command("code", "Inline Code", .format, .init("m", [.command, .shift])),
            command("link", "Insert Link", .format, .init("k")),
            command("bulletList", "Bulleted List", .format, .init("7", [.command, .shift]), keywords: "unordered 无序列表"),
            command("orderedList", "Numbered List", .format, .init("9", [.command, .shift]), keywords: "ordered 有序列表"),
            command("taskList", "Checklist", .format, .init("l", [.command, .shift])),
            command("quote", "Block Quote", .format, .init("'")),
            command("codeBlock", "Code Block", .format, .init("c", [.option, .command])),
            command("horizontalRule", "Horizontal Rule", .format),
            command("insertTable", "Insert Table", .format),
        ]

    static let system: [ShortcutDescriptor] = [
        standard("Quit Taro", .init("q"), "terminate:"),
        standard("Hide Taro", .init("h"), "hide:"),
        standard("Hide Others", .init("h", [.command, .option]), "hideOtherApplications:"),
        standard("New Document", .init("n"), "newDocument:"),
        standard("Open Document", .init("o"), "openDocument:"),
        standard("Close Window", .init("w"), "performClose:"),
        standard("Save", .init("s"), "saveDocument:"),
        standard("Undo", .init("z"), "undo:"),
        standard("Redo", .init("z", [.command, .shift]), "redo:"),
        standard("Cut", .init("x"), "cut:"),
        standard("Copy", .init("c"), "copy:"),
        standard("Paste", .init("v"), "paste:"),
        ShortcutDescriptor(id: "system.pasteAsPlainText:", titleKey: "Paste and Match Style", group: .system,
                           category: .system, defaults: [.init("v", [.command, .option]),
                                                         .init("v", [.command, .option, .shift])],
                           xibAction: "pasteAsPlainText:"),
        standard("Select All", .init("a"), "selectAll:"),
        standard("Find…", .init("f"), "performFindPanelAction:", tag: 1),
        standard("Find Next", .init("g"), "performFindPanelAction:", tag: 2),
        standard("Find Previous", .init("g", [.command, .shift]), "performFindPanelAction:", tag: 3),
        standard("Toggle Toolbar", .init("t", [.command, .option]), "toggleToolbarShown:"),
        standard("Minimize", .init("m"), "performMiniaturize:"),
        standard("Toggle Full Screen", .init("f", [.control, .command]), "toggleFullScreen:"),
        ShortcutDescriptor(id: "cycleWindows", titleKey: "Cycle Through Windows", group: .system, category: .system,
                           defaults: [.init("`"), .init("`", [.command, .shift])]),
        ShortcutDescriptor(id: "screenshot", titleKey: "Take a Screenshot", group: .system, category: .system,
                           defaults: ["3", "4", "5", "6"].map { .init($0, [.command, .shift]) }
                               + ["3", "4"].map { .init($0, [.control, .command, .shift]) }),
        standard("Lock Screen", .init("q", [.control, .command])),
        standard("Force Quit", .init("\u{1b}", [.option, .command])),
        standard("Switch Apps", .init("\t")),
        standard("Switch Apps in Reverse", .init("\t", [.command, .shift])),
        standard("Spotlight", .init(" ")),
        standard("Switch Input Source", .init(" ", .control)),
    ]

    static let contextual: [ShortcutDescriptor] = [
        local("Rename Selected Item", .fileTree, [.init("\r", []), .init("\u{3}", [])]),
        local("Open Selected File or Toggle Folder", .fileTree, [.init("o"), fn(NSDownArrowFunctionKey, .command)]),
        local("Preview File or Toggle Folder", .fileTree, [.init(" ", [])]),
        local("Open File in New Tab", .fileTree, [.init("Click")]),
        local("Move to Trash", .fileTree, [.init("\u{7f}")]),
        local("Clear File Filter", .fileTree, [.init("\u{1b}", [])]),
        local("Confirm or Cancel Rename", .fileTree, [.init("\r", []), .init("\u{1b}", [])]),
        local("Navigate Search Results", .fileSearch, navigationKeys),
        local("Open Result in Current Tab", .fileSearch, [.init("\r", [])]),
        local("Open Result in New Tab", .fileSearch, [.init("\r")]),
        local("Open Result in New Window", .fileSearch, [.init("\r", .option)]),
        local("Close Document Search", .fileSearch, [.init("\u{1b}", [])]),
        local("Next Match", .find, [.init("\r", [])]),
        local("Previous Match", .find, [.init("\r", .shift)]),
        local("Close Find Bar", .find, [.init("\u{1b}", [])]),
        local("Confirm or Cancel Dialog", .dialogs, [.init("\r", []), .init("\u{1b}", [])]),
        local("Close Theme Popover", .dialogs, [.init("\u{1b}", [])]),
        local("Choose Code Language", .dialogs,
              [fn(NSUpArrowFunctionKey), fn(NSDownArrowFunctionKey), .init("\r", []), .init("\u{1b}", [])]),
        local("Create a Document from the Empty View", .editor, [.init("\r", [])]),
        local("Paste Image", .editor, [.init("v")]),
        local("Navigate Text", .editor, [fn(NSLeftArrowFunctionKey), fn(NSRightArrowFunctionKey)] + navigationKeys),
        local("Move to Start or End of Line", .editor, [.init("a", .control), .init("e", .control)]),
        local("Delete Text", .editor, [.init("\u{7f}", []), .init("\u{7f}"), .init("\u{7f}", .shift),
                                       .init("\u{7f}", .option), fn(NSDeleteFunctionKey), fn(NSDeleteFunctionKey, .command),
                                       fn(NSDeleteFunctionKey, .option), .init("h", .control), .init("d", .control),
                                       .init("\u{7f}", [.control, .option]), .init("d", .option)]),
        local("Start a New Paragraph or List Item", .editor, [.init("\r", [])]),
        local("Indent or Outdent in Rich Text", .editor, [.init("\t", []), .init("\t", .shift)]),
        local("Indent in Markdown Source", .editor, [.init("\t", [])]),
        local("Exit Inline Code", .editor, [fn(NSRightArrowFunctionKey)]),
        local("Exit Code Block", .editor, [.init("\r")]),
        local("Convert Empty Code Block to Paragraph", .editor, [.init("\u{7f}", [])]),
        local("Navigate Table Cells", .editor, [.init("\t", []), .init("\t", .shift), .init("\r", []),
                                               fn(NSUpArrowFunctionKey), fn(NSDownArrowFunctionKey)]),
        local("Insert a Line Break in a Table Cell", .editor, [.init("\r", .shift)]),
        local("Delete Selected Table", .editor, [.init("\u{7f}", []), .init("\u{7f}"),
                                                fn(NSDeleteFunctionKey), fn(NSDeleteFunctionKey, .command)]),
        local("Open Link in New Tab", .editor, [.init("Click")]),
    ]

    static let all = commands + system + contextual
    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    private static var navigationKeys: [ShortcutBinding] {
        [NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSHomeFunctionKey,
         NSEndFunctionKey, NSPageUpFunctionKey, NSPageDownFunctionKey].map { fn($0) }
    }

    private static func command(_ id: String, _ title: String, _ group: Group, _ binding: ShortcutBinding? = nil,
                                keywords: String = "", action: String? = nil,
                                aliases: [ShortcutBinding] = []) -> ShortcutDescriptor {
        ShortcutDescriptor(id: id, titleKey: title, group: group, category: .customizable,
                           defaults: binding.map { [$0] + aliases } ?? [], keywords: keywords, xibAction: action)
    }

    private static func standard(_ title: String, _ binding: ShortcutBinding, _ action: String? = nil,
                                 tag: Int = 0) -> ShortcutDescriptor {
        ShortcutDescriptor(id: "system." + (action ?? title) + (tag == 0 ? "" : String(tag)),
                           titleKey: title, group: .system, category: .system,
                           defaults: [binding], xibAction: action, xibTag: tag)
    }

    private static func local(_ title: String, _ group: Group, _ bindings: [ShortcutBinding]) -> ShortcutDescriptor {
        ShortcutDescriptor(id: group.rawValue + "." + title, titleKey: title, group: group,
                           category: .contextual, defaults: bindings)
    }

    private static func fn(_ key: Int, _ modifiers: NSEvent.ModifierFlags = []) -> ShortcutBinding {
        ShortcutBinding(ShortcutBinding.functionKey(key), modifiers)
    }
}
