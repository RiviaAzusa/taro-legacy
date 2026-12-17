import AppKit
import SwiftUI
import XCTest
@testable import MarkdownHelpers

final class ShortcutTests: XCTestCase {
    @MainActor
    func testRegistryHasUniqueValidCustomizableDefaults() async {
        let store = makeStore()
        let defaults = ShortcutRegistry.commands.flatMap(\.defaults)
        XCTAssertEqual(Set(defaults).count, defaults.count)
        XCTAssertEqual(ShortcutRegistry.all.count, ShortcutRegistry.byID.count)
        for command in ShortcutRegistry.commands {
            XCTAssertEqual(store.validate(.restoreDefault, for: command.id), .allowed, command.id)
        }
        for id in ["mode.wysiwyg", "mode.readonly", "mode.source", "toggleSource", "appearance.light",
                   "width.fullWidth", "horizontalRule", "insertTable"] {
            XCTAssertEqual(ShortcutRegistry.byID[id]?.defaults, [], id)
        }
        XCTAssertEqual(ShortcutRegistry.byID["exportPDF"]?.defaults, [.init("e", [.command, .shift])])
        XCTAssertEqual(ShortcutRegistry.byID["codeBlock"]?.defaults, [.init("c", [.command, .option])])
    }

    func testFileTreeShortcutsDescribeRenameOpenNewTabAndTrash() {
        XCTAssertEqual(
            ShortcutRegistry.byID["File Tree.Rename Selected Item"]?.defaults,
            [.init("\r", []), .init("\u{3}", [])]
        )
        XCTAssertEqual(
            ShortcutRegistry.byID["File Tree.Open Selected File or Toggle Folder"]?.defaults,
            [.init("o"), .init(ShortcutBinding.functionKey(NSDownArrowFunctionKey), .command)]
        )
        XCTAssertEqual(ShortcutRegistry.byID["File Tree.Open File in New Tab"]?.defaults, [.init("Click")])
        XCTAssertEqual(ShortcutRegistry.byID["File Tree.Move to Trash"]?.defaults, [.init("\u{7f}")])
        XCTAssertEqual(
            ShortcutRegistry.byID["File Tree.Preview File or Toggle Folder"]?.defaults,
            [.init(" ", [])]
        )
        XCTAssertNil(ShortcutRegistry.byID["File Tree.Open Selected File"])
    }

    @MainActor
    func testSettingsSearchIncludesFixedBindingsAndTheirScopes() async {
        let store = makeStore()
        let results = ShortcutSearch.results(for: "", filter: .all, store: store)
        let grouped = Dictionary(grouping: results.filter { $0.category == .customizable }, by: \.group).mapValues { $0.map(\.id) }
        XCTAssertEqual(grouped, [
            .file: ["exportPDF", "pinTab", "settings", "searchDocument"] + (1...9).map { "tab.\($0)" },
            .view: ["actualSize", "zoomIn", "zoomOut", "alwaysOnTop", "sidebar", "outline", "navigator", "inspector",
                    "mode.wysiwyg", "mode.readonly", "mode.source", "toggleSource",
                    "appearance.automatic", "appearance.light", "appearance.dark", "width.normal", "width.fullWidth"],
            .navigation: ["back", "forward", "previousHeading", "nextHeading"],
            .format: (0...6).map { "h\($0)" } + ["bold", "italic", "strikethrough", "code", "link", "bulletList",
                      "orderedList", "taskList", "quote", "codeBlock", "horizontalRule", "insertTable"],
        ])
        let readOnly = ShortcutRegistry.system + ShortcutRegistry.contextual
        XCTAssertEqual(results.filter { $0.category != .customizable }.map(\.id), readOnly.map(\.id))
        for query in ["Take a Screenshot", "Paste Image", "Confirm or Cancel Dialog", "⌘c", "⌘f"] {
            XCTAssertFalse(ShortcutSearch.results(for: query, filter: .all, store: store).isEmpty, query)
        }
        let enter = ShortcutSearch.results(for: "", binding: .init("\r", []), filter: .all, store: store)
        XCTAssertTrue(enter.contains { $0.group == .fileTree })
        XCTAssertTrue(ShortcutRegistry.byID["previousHeading"]!.defaults[0].isParagraphMovement)
        XCTAssertFalse(ShortcutBinding("k").isParagraphMovement)
    }

    @MainActor
    func testSearchFiltersAllAndCustomizedByCurrentBindings() async {
        let store = makeStore()
        XCTAssertEqual(ShortcutSearch.Filter.allCases, [.all, .customized])
        XCTAssertTrue(ShortcutSearch.results(for: "", filter: .customized, store: store).isEmpty)
        XCTAssertEqual(ShortcutSearch.results(for: "select last tab", filter: .all, store: store).map(\.id), ["tab.9"])

        XCTAssertEqual(store.apply(.binding(.init("o", [.control, .command])), to: "searchDocument"), .allowed)
        XCTAssertEqual(store.apply(.unbound, to: "tab.9"), .allowed)
        XCTAssertEqual(ShortcutSearch.results(for: " ", filter: .customized, store: store).map(\.id), ["searchDocument", "tab.9"])
        XCTAssertEqual(ShortcutSearch.results(for: "file ⌘⌃o", filter: .customized, store: store).map(\.id), ["searchDocument"])
        XCTAssertTrue(ShortcutSearch.results(for: "⇧⌘o", filter: .all, store: store).isEmpty)
        XCTAssertEqual(ShortcutSearch.results(for: "select last tab", filter: .customized, store: store).map(\.id), ["tab.9"])
        XCTAssertEqual(store.apply(.restoreDefault, to: "tab.9"), .allowed)
        XCTAssertTrue(ShortcutSearch.results(for: "select last tab", filter: .customized, store: store).isEmpty)
    }

    func testKeycapGlyphsSeparateModifiersAndKeepSpecialKeysTogether() {
        XCTAssertEqual(ShortcutBinding("o", [.command, .shift]).keycapGlyphs, ["⇧", "⌘", "O"])
        XCTAssertEqual(ShortcutBinding("q", [.command, .control]).keycapGlyphs, ["⌃", "⌘", "Q"])
        XCTAssertEqual(ShortcutBinding("t", [.command, .option]).keycapGlyphs, ["⌥", "⌘", "T"])
        XCTAssertEqual(ShortcutBinding(" ", [.command, .shift, .option, .control]).keycapGlyphs, ["⌃", "⌥", "⇧", "⌘", "␣"])
        XCTAssertEqual(ShortcutBinding(ShortcutBinding.functionKey(NSF12FunctionKey), []).keycapGlyphs, ["F12"])
        XCTAssertEqual(ShortcutBinding(ShortcutBinding.functionKey(NSUpArrowFunctionKey), .option).keycapGlyphs, ["⌥", "↑"])
        XCTAssertEqual(ShortcutBinding("+", [.command, .shift]).keycapGlyphs, ["⌘", "+"])
    }

    @MainActor
    func testFormatMenuBindsEveryRegistryCommand() async {
        let bindings = ShortcutMenuBindings(store: makeStore())
        let target = MenuTarget()
        let menu = bindings.makeFormatMenu(action: #selector(MenuTarget.invoke(_:)), target: target)
        let commands = ShortcutRegistry.commands.filter { $0.group == .format }
        let items = menu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(items.compactMap { $0.representedObject as? String }, commands.map(\.id))
        var assigned = Set<ShortcutBinding>()
        for (item, command) in zip(items, commands) {
            XCTAssertEqual(item.keyEquivalent, command.defaults.first?.key ?? "", command.id)
            XCTAssertEqual(item.keyEquivalentModifierMask, command.defaults.first?.modifiers ?? [], command.id)
            if !item.keyEquivalent.isEmpty {
                let binding = ShortcutBinding(item.keyEquivalent, item.keyEquivalentModifierMask)
                XCTAssertTrue(assigned.insert(binding).inserted, command.id)
            }
        }
    }

    @MainActor
    func testEditorSurfaceRoutesCurrentMenuKeysAndRespectsValidation() async throws {
        let app = NSApplication.shared
        let original = app.mainMenu
        defer { app.mainMenu = original }

        let store = makeStore()
        let bindings = ShortcutMenuBindings(store: store)
        let target = MenuTarget()
        let menu = bindings.makeFormatMenu(action: #selector(MenuTarget.invoke(_:)), target: target)
        let root = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        root.submenu = menu
        let mainMenu = NSMenu()
        mainMenu.addItem(root)
        let edit = NSMenu(title: "Edit")
        edit.autoenablesItems = false
        let editRoot = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editRoot.submenu = edit
        mainMenu.addItem(editRoot)
        let standard: [(String, String, UInt16, NSEvent.ModifierFlags)] = [
            ("cut:", "x", 7, .command), ("copy:", "c", 8, .command), ("paste:", "v", 9, .command),
            ("selectAll:", "a", 0, .command), ("undo:", "z", 6, .command),
            ("redo:", "z", 6, [.command, .shift]), ("pasteAsPlainText:", "v", 9, [.command, .option]),
        ]
        for (selector, _, _, _) in standard {
            let item = NSMenuItem(title: selector, action: NSSelectorFromString(selector), keyEquivalent: "")
            item.target = target
            edit.addItem(item)
            bindings.attach(item, to: "system.\(selector)")
        }
        let reassignedCut = NSMenuItem(title: "Cut", action: NSSelectorFromString("cut:"), keyEquivalent: "y")
        reassignedCut.keyEquivalentModifierMask = [.command, .control]
        reassignedCut.target = target
        edit.addItem(reassignedCut)
        app.mainMenu = mainMenu

        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let surface = EditorSurfaceView()
        let editor = NSView()
        let other = NSTextView()
        surface.addSubview(editor)
        surface.addSubview(other)
        surface.editorView = editor
        window.contentView = surface
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertTrue(surface.ownsEditorFocus)
        for (_, key, code, flags) in standard {
            XCTAssertFalse(surface.performKeyEquivalent(with: try event(key, flags: flags, keyCode: code)))
        }
        let matchStyle = try XCTUnwrap(edit.item(withTitle: "pasteAsPlainText:"))
        matchStyle.action = #selector(MenuTarget.pasteAsPlainTextFromMenu(_:))
        let matchStyleKey = try event("v", flags: [.command, .option], keyCode: 9)
        XCTAssertTrue(surface.performKeyEquivalent(with: matchStyleKey))
        XCTAssertEqual(target.matchStylePastes, 1)
        XCTAssertFalse(surface.performKeyEquivalent(with: try event("y", flags: [.command, .control], keyCode: 16)))
        surface.pasteImageShortcut = { true }
        XCTAssertTrue(surface.performKeyEquivalent(with: try event("v", flags: .command, keyCode: 9)))

        let bold = try event("b", flags: .command, keyCode: 11)
        let italic = try event("i", flags: .command, keyCode: 34)
        let shiftedBold = try event("B", flags: [.command, .shift], keyCode: 11)
        XCTAssertTrue(surface.performKeyEquivalent(with: bold))
        XCTAssertTrue(surface.performKeyEquivalent(with: italic))

        XCTAssertEqual(store.apply(.binding(.init("b", [.command, .shift])), to: "bold"), .allowed)
        XCTAssertFalse(surface.performKeyEquivalent(with: bold))
        XCTAssertTrue(surface.performKeyEquivalent(with: shiftedBold))
        XCTAssertEqual(store.apply(.unbound, to: "bold"), .allowed)
        XCTAssertFalse(surface.performKeyEquivalent(with: shiftedBold))
        XCTAssertFalse(surface.performKeyEquivalent(with: bold))

        target.allowsActions = false
        XCTAssertFalse(surface.performKeyEquivalent(with: italic))
        XCTAssertFalse(try XCTUnwrap(menu.item(withTitle: "Italic")).isEnabled)
        target.allowsActions = true
        XCTAssertTrue(window.makeFirstResponder(other))
        XCTAssertFalse(surface.performKeyEquivalent(with: italic))
        XCTAssertFalse(surface.performKeyEquivalent(with: matchStyleKey))
        XCTAssertEqual(target.matchStylePastes, 1)
        XCTAssertEqual(target.titles, ["Bold", "Italic", "Bold"])
    }

    @MainActor
    func testEditorLeavesServicesToAppKitAndPreservesShiftedMenuKeys() async throws {
        let app = NSApplication.shared
        let original = app.mainMenu
        let originalServices = app.servicesMenu
        defer {
            app.mainMenu = original
            app.servicesMenu = originalServices
        }
        let target = MenuTarget()
        let bindings = ShortcutMenuBindings(store: makeStore())
        let main = NSMenu()
        let services = NSMenu(title: "Services")
        let edit = NSMenu(title: "Edit")
        for submenu in [services, edit] {
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            main.addItem(item)
        }
        let service = NSMenuItem(title: "Search man Page Index", action: #selector(MenuTarget.invoke(_:)), keyEquivalent: "A")
        service.target = target
        services.addItem(service)
        let systemItem = NSMenuItem(title: "System command", action: #selector(MenuTarget.invoke(_:)), keyEquivalent: "b")
        systemItem.target = target
        edit.addItem(systemItem)
        let all = NSMenuItem(title: "Select All", action: NSSelectorFromString("selectAll:"), keyEquivalent: "")
        edit.addItem(all)
        bindings.attach(all, to: "system.selectAll:")
        let bold = NSMenuItem(title: "Bold", action: #selector(MenuTarget.invoke(_:)), keyEquivalent: "")
        bold.target = target
        edit.addItem(bold)
        bindings.attach(bold, to: "bold")
        app.mainMenu = main
        app.servicesMenu = services

        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let surface = EditorSurfaceView()
        let editor = NSView()
        surface.addSubview(editor)
        surface.editorView = editor
        window.contentView = surface
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(surface.performKeyEquivalent(with: try event("a", flags: .command, keyCode: 0)))
        XCTAssertFalse(surface.performKeyEquivalent(with: try event("A", flags: [.command, .shift], keyCode: 0)))
        XCTAssertTrue(target.titles.isEmpty)
        XCTAssertTrue(surface.performKeyEquivalent(with: try event("b", flags: .command, keyCode: 11)))
        XCTAssertEqual(target.titles, ["Bold"])

        bold.keyEquivalent = "B"
        bold.keyEquivalentModifierMask = .command
        XCTAssertEqual(ShortcutBinding(menuItem: bold), .init("b", [.command, .shift]))
        XCTAssertFalse(surface.performKeyEquivalent(with: try event("b", flags: .command, keyCode: 11)))
        XCTAssertTrue(surface.performKeyEquivalent(with: try event("B", flags: [.command, .shift], keyCode: 11)))
        XCTAssertEqual(target.titles, ["Bold", "Bold"])
    }

    @MainActor
    func testNormalizesModifiersAndFindsShortcutsByTitleGroupKeywordAndKey() async throws {
        let binding = ShortcutBinding("B", [.command, .shift, .capsLock, .numericPad])
        XCTAssertEqual(binding, .init("b", [.command, .shift]))
        XCTAssertEqual(binding.display, "⇧⌘B")
        XCTAssertEqual(ShortcutBinding("+", [.command, .shift]), .init("+"))
        XCTAssertEqual(ShortcutBinding(ShortcutBinding.functionKey(NSF8FunctionKey), []).display, "F8")

        let documentSearch = try XCTUnwrap(ShortcutRegistry.byID["searchDocument"])
        XCTAssertTrue(ShortcutSearch.matches("file ⌘⇧o", descriptor: documentSearch, bindings: documentSearch.defaults))
        XCTAssertFalse(ShortcutSearch.matches("⌘b", descriptor: documentSearch, bindings: documentSearch.defaults))

        let source = try XCTUnwrap(ShortcutRegistry.byID["mode.source"])
        XCTAssertTrue(ShortcutSearch.matches("Source", descriptor: source, bindings: []))
        XCTAssertTrue(ShortcutSearch.matches("编辑模式", descriptor: source, bindings: []))
    }

    @MainActor
    func testCapturedChordFindsExactEffectiveBindings() async throws {
        let store = makeStore()
        var capture = ShortcutSettingsCapture()
        capture.setQuery("bold")
        capture.startFilter()
        let shifted = try event("O", flags: [.command, .shift, .capsLock, .numericPad], keyCode: 31)
        XCTAssertTrue(capture.handle(shifted, store: store))
        XCTAssertFalse(capture.isCapturingFilter)
        XCTAssertEqual(capture.query, "")
        XCTAssertEqual(capture.binding, ShortcutBinding("o", [.command, .shift]))
        XCTAssertEqual(ShortcutSearch.results(for: capture.query, binding: capture.binding, filter: .all, store: store)
            .map(\.id), ["searchDocument"])
        XCTAssertTrue(ShortcutSearch.results(for: "", binding: ShortcutBinding("o"), filter: .all, store: store).contains { $0.group == .fileTree })
        XCTAssertTrue(ShortcutSearch.results(for: "", binding: capture.binding, filter: .customized, store: store).isEmpty)

        let custom = ShortcutBinding("p", [.command, .shift])
        XCTAssertEqual(store.apply(.binding(custom), to: "searchDocument"), .allowed)
        XCTAssertTrue(ShortcutSearch.results(for: "", binding: capture.binding, filter: .all, store: store).isEmpty)
        for filter in ShortcutSearch.Filter.allCases {
            XCTAssertEqual(ShortcutSearch.results(for: "", binding: custom, filter: filter, store: store)
                .map(\.id), ["searchDocument"])
        }

        capture.startFilter()
        let plus = try menuEvent(keyCode: 24, flags: [.maskCommand, .maskShift])
        XCTAssertTrue(capture.handle(plus, store: store))
        XCTAssertEqual(capture.binding, ShortcutBinding("+"))
        XCTAssertEqual(ShortcutSearch.results(for: "", binding: capture.binding, filter: .all, store: store)
            .map(\.id), ["zoomIn"])
        XCTAssertEqual(ShortcutSearch.results(for: "", binding: ShortcutBinding("="), filter: .all, store: store)
            .map(\.id), ["zoomIn"])

        capture.startFilter()
        let optionUp = try menuEvent(keyCode: 126, flags: .maskAlternate)
        XCTAssertTrue(capture.handle(optionUp, store: store))
        XCTAssertEqual(capture.binding, ShortcutBinding(ShortcutBinding.functionKey(NSUpArrowFunctionKey), .option))
        XCTAssertEqual(ShortcutSearch.results(for: "", binding: capture.binding, filter: .all, store: store)
            .map(\.id), ["previousHeading"])
    }

    @MainActor
    func testFilterCaptureIgnoresTextAndCanCancelOrClear() async throws {
        let store = makeStore()
        var capture = ShortcutSettingsCapture()
        capture.setQuery("Heading")
        capture.startFilter()
        let letter = try event("E", flags: .capsLock, keyCode: 14)
        XCTAssertTrue(capture.handle(letter, store: store))
        let shiftedLetter = try event("E", flags: .shift, keyCode: 14)
        XCTAssertTrue(capture.handle(shiftedLetter, store: store))
        XCTAssertTrue(capture.isCapturingFilter)
        XCTAssertNil(capture.binding)
        XCTAssertEqual(capture.query, "Heading")

        let tab = try event("\t", flags: .shift, keyCode: 48)
        XCTAssertFalse(capture.handle(tab, store: store))
        let escape = try event("\u{1b}", flags: [], keyCode: 53)
        XCTAssertTrue(capture.handle(escape, store: store))
        XCTAssertFalse(capture.isCapturingFilter)
        XCTAssertEqual(capture.query, "Heading")
        XCTAssertFalse(capture.handle(letter, store: store))

        let f8 = try menuEvent(keyCode: 100, flags: [])
        let binding = ShortcutBinding(ShortcutBinding.functionKey(NSF8FunctionKey), [])
        XCTAssertEqual(store.apply(.binding(binding), to: "bold"), .allowed)
        capture.startFilter()
        XCTAssertTrue(capture.handle(f8, store: store))
        XCTAssertEqual(capture.binding, binding)
        XCTAssertFalse(capture.isCapturingFilter)
        XCTAssertEqual(capture.query, "")
        capture.setQuery("")
        XCTAssertEqual(capture.binding, binding)

        capture.startFilter()
        XCTAssertTrue(capture.handle(escape, store: store))
        XCTAssertEqual(capture.binding, binding)
        capture.startFilter()
        capture.clearFilter()
        XCTAssertNil(capture.binding)
        XCTAssertFalse(capture.isCapturingFilter)

        capture.startFilter()
        XCTAssertTrue(capture.handle(f8, store: store))
        capture.setQuery("Italic")
        XCTAssertNil(capture.binding)
        XCTAssertEqual(capture.query, "Italic")
    }

    @MainActor
    func testFilterCaptureAndBindingRecordingAreMutuallyExclusive() async throws {
        let store = makeStore()
        var capture = ShortcutSettingsCapture()
        capture.startRecording("bold")
        let italic = try event("i", flags: .command, keyCode: 34)
        XCTAssertTrue(capture.handle(italic, store: store))
        XCTAssertEqual(capture.pending, .binding(ShortcutBinding("i")))

        capture.startFilter()
        XCTAssertTrue(capture.isCapturingFilter)
        XCTAssertNil(capture.id)
        XCTAssertNil(capture.pending)
        XCTAssertNil(capture.validation)
        XCTAssertTrue(capture.handle(italic, store: store))
        XCTAssertEqual(capture.binding, ShortcutBinding("i"))
        XCTAssertFalse(store.isCustomized("bold"))
        XCTAssertFalse(store.isCustomized("italic"))

        capture.startFilter()
        capture.startRecording("italic")
        XCTAssertFalse(capture.isCapturingFilter)
        XCTAssertEqual(capture.id, "italic")
        XCTAssertEqual(capture.binding, ShortcutBinding("i"))
        XCTAssertTrue(capture.handle(try event("e", flags: .command, keyCode: 14), store: store))
        XCTAssertNil(capture.id)
        XCTAssertNil(capture.binding)
        let descriptor = try XCTUnwrap(ShortcutRegistry.byID["italic"])
        XCTAssertEqual(store.bindings(for: descriptor), [ShortcutBinding("e")])
    }

    @MainActor
    func testClearingBindingDismissesFilterWhenCommandStopsMatching() async throws {
        let store = makeStore()
        let descriptor = try XCTUnwrap(ShortcutRegistry.byID["italic"])
        var capture = ShortcutSettingsCapture()
        capture.startFilter()
        XCTAssertTrue(capture.handle(try event("i", flags: .command, keyCode: 34), store: store))
        XCTAssertEqual(capture.binding, ShortcutBinding("i"))

        capture.apply(.restoreDefault, to: descriptor.id, store: store)
        XCTAssertEqual(capture.binding, ShortcutBinding("i"))

        capture.apply(.unbound, to: descriptor.id, store: store)
        XCTAssertTrue(store.bindings(for: descriptor).isEmpty)
        XCTAssertNil(capture.binding)
    }

    @MainActor
    func testPersistenceDistinguishesClearedAndRestoredBindings() async throws {
        let defaults = makeDefaults()
        let store = ShortcutStore(defaults: defaults)
        let bold = try XCTUnwrap(ShortcutRegistry.byID["bold"])
        let custom = ShortcutBinding("b", [.control, .command])
        XCTAssertEqual(store.apply(.binding(custom), to: bold.id), .allowed)
        XCTAssertEqual(ShortcutStore(defaults: defaults).bindings(for: bold), [custom])

        XCTAssertEqual(store.apply(.unbound, to: bold.id), .allowed)
        let reopened = ShortcutStore(defaults: defaults)
        XCTAssertEqual(reopened.bindings(for: bold), [])
        XCTAssertTrue(reopened.isCustomized(bold.id))

        XCTAssertEqual(reopened.apply(.restoreDefault, to: bold.id), .allowed)
        XCTAssertEqual(ShortcutStore(defaults: defaults).bindings(for: bold), bold.defaults)
        XCTAssertFalse(reopened.isCustomized(bold.id))

        reopened.apply(.unbound, to: bold.id)
        reopened.resetAll()
        XCTAssertEqual(ShortcutStore(defaults: defaults).bindings(for: bold), bold.defaults)

        let reset = expectation(forNotification: ShortcutStore.didReset, object: reopened)
        reopened.resetAll()
        await fulfillment(of: [reset], timeout: 1)
    }

    @MainActor
    func testReservedAndLocalKeysAreRejected() async {
        let store = makeStore()
        for binding: ShortcutBinding in [
            .init("q"), .init("h"), .init("h", [.option, .command]), .init("`"),
            .init("c"), .init("v"), .init("w"), .init("s"), .init("z"), .init("f"),
            .init("3", [.shift, .command]), .init("4", [.shift, .command]),
            .init("5", [.shift, .command]), .init("q", [.control, .command]),
            .init("v", [.option, .command]), .init("\r"), .init("a", .control),
        ] {
            guard case .reserved = store.apply(.binding(binding), to: "bold") else {
                XCTFail("Accepted \(binding.display)")
                continue
            }
        }
        for binding: ShortcutBinding in [.init("b", []), .init("b", .option), .init("b", .shift), .init("")] {
            XCTAssertEqual(store.apply(.binding(binding), to: "bold"), .invalid)
        }
        XCTAssertEqual(store.apply(.unbound, to: "system.terminate:"), .invalid)
        XCTAssertEqual(store.validate(.binding(.init(ShortcutBinding.functionKey(NSF9FunctionKey), [])), for: "bold"), .allowed)
        XCTAssertEqual(store.validate(.restoreDefault, for: "previousHeading"), .allowed)
        XCTAssertEqual(store.apply(.binding(.init("1")), to: "bold"), .conflict(["tab.1"]))
        XCTAssertEqual(store.apply(.binding(.init("9")), to: "bold"), .conflict(["tab.9"]))
    }

    @MainActor
    func testReplacementAndResetRequireApprovalForEveryCurrentOwner() async throws {
        let defaults = makeDefaults()
        let store = ShortcutStore(defaults: defaults)
        let zoom = try XCTUnwrap(ShortcutRegistry.byID["zoomIn"])
        let replacement = ShortcutStore.Change.binding(.init("="))
        XCTAssertEqual(store.apply(replacement, to: "bold"), .conflict(["zoomIn"]))
        XCTAssertEqual(store.apply(replacement, to: "bold", replacing: ["zoomIn"]), .allowed)
        XCTAssertEqual(ShortcutStore(defaults: defaults).bindings(for: zoom), [])

        XCTAssertEqual(store.apply(.binding(.init("+")), to: "italic"), .allowed)
        XCTAssertEqual(store.apply(.restoreDefault, to: zoom.id), .conflict(["bold", "italic"]))
        XCTAssertEqual(store.apply(.restoreDefault, to: zoom.id, replacing: ["bold"]), .conflict(["bold", "italic"]))
        XCTAssertEqual(store.apply(.restoreDefault, to: zoom.id, replacing: ["bold", "italic"]), .allowed)
        XCTAssertEqual(store.bindings(for: zoom), zoom.defaults)
        XCTAssertTrue(store.isCustomized("bold"))
        XCTAssertTrue(store.isCustomized("italic"))
    }

    @MainActor
    func testAppKitMenuUpdatesKeysAndHiddenAliasOnStoreChanges() async throws {
        let store = makeStore()
        let bindings = ShortcutMenuBindings(store: store)
        let menu = NSMenu()
        let action = #selector(MenuTarget.invoke(_:))
        let target = MenuTarget()
        let zoom = NSMenuItem(title: "Zoom In", action: action, keyEquivalent: "")
        let hidden = NSMenuItem(title: "Select Tab 1", action: action, keyEquivalent: "")
        hidden.isHidden = true
        hidden.allowsKeyEquivalentWhenHidden = true
        zoom.target = target
        hidden.target = target
        menu.addItem(zoom)
        menu.addItem(hidden)
        bindings.attach(zoom, to: "zoomIn")
        bindings.attach(hidden, to: "tab.1")

        let alias = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "=" })
        XCTAssertTrue(alias.isHidden && alias.allowsKeyEquivalentWhenHidden)
        XCTAssertTrue(alias.target === target)
        XCTAssertEqual(zoom.keyEquivalent, "+")
        XCTAssertEqual(hidden.keyEquivalent, "1")

        store.apply(.binding(.init("z", [.control, .command])), to: "zoomIn")
        store.apply(.unbound, to: "tab.1")
        XCTAssertEqual(zoom.keyEquivalent, "z")
        XCTAssertEqual(zoom.keyEquivalentModifierMask, [.control, .command])
        XCTAssertEqual(hidden.keyEquivalent, "")
        XCTAssertTrue(hidden.allowsKeyEquivalentWhenHidden)
        XCTAssertEqual(alias.keyEquivalent, "")
        store.resetAll()
        XCTAssertEqual(zoom.keyEquivalent, "+")
        XCTAssertEqual(alias.keyEquivalent, "=")
        XCTAssertEqual(hidden.keyEquivalent, "1")
    }

    @MainActor
    func testAppKitDispatchesShiftedKeysAndZoomAliases() async throws {
        _ = NSApplication.shared
        let store = makeStore()
        let menuBindings = ShortcutMenuBindings(store: store)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let target = MenuTarget()
        for id in ["searchDocument", "bulletList", "zoomIn"] {
            let item = NSMenuItem(title: id, action: #selector(MenuTarget.invoke(_:)), keyEquivalent: "")
            item.target = target
            menu.addItem(item)
            menuBindings.attach(item, to: id)
        }

        let bulletList = try XCTUnwrap(menu.item(withTitle: "bulletList"))
        XCTAssertEqual(bulletList.keyEquivalent, "7")
        XCTAssertEqual(bulletList.keyEquivalentModifierMask, [.command, .shift])

        // AppKit uses hardware key codes when resolving shifted equivalents.
        let search = try menuEvent(keyCode: 31, flags: [.maskCommand, .maskShift])
        let bullet = try menuEvent(keyCode: 26, flags: [.maskCommand, .maskShift])
        let plus = try menuEvent(keyCode: 24, flags: [.maskCommand, .maskShift])
        let equals = try menuEvent(keyCode: 24, flags: .maskCommand)
        XCTAssertTrue(menu.performKeyEquivalent(with: search))
        XCTAssertTrue(menu.performKeyEquivalent(with: bullet))
        XCTAssertTrue(menu.performKeyEquivalent(with: plus))
        XCTAssertTrue(menu.performKeyEquivalent(with: equals))
        XCTAssertEqual(target.titles, ["searchDocument", "bulletList", "zoomIn", "zoomIn"])

        store.apply(.unbound, to: "zoomIn")
        XCTAssertFalse(menu.performKeyEquivalent(with: plus))
        XCTAssertFalse(menu.performKeyEquivalent(with: equals))
    }

    @MainActor
    func testOffscreenSettingsRecordingAndCancel() async throws {
        _ = NSApplication.shared
        let store = makeStore()
        let host = NSHostingController(rootView: ShortcutsSettingsView(store: store))
        let window = NSWindow(contentViewController: host)
        let size = host.sizeThatFits(in: CGSize(width: 580, height: 540))
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(size.height, 540, accuracy: 0.5)

        var recording = ShortcutSettingsCapture()
        recording.startRecording("bold")
        let reserved = try event("q", flags: .command, keyCode: 12)
        XCTAssertTrue(recording.handle(reserved, store: store))
        XCTAssertEqual(recording.validation, .reserved("system.terminate:"))
        let conflict = try event("i", flags: .command, keyCode: 34)
        XCTAssertTrue(recording.handle(conflict, store: store))
        XCTAssertEqual(recording.conflicts, ["italic"])
        XCTAssertEqual(recording.pending, .binding(ShortcutBinding("i")))
        let text = try event("a", flags: [], keyCode: 0)
        XCTAssertTrue(recording.handle(text, store: store))
        XCTAssertEqual(recording.conflicts, ["italic"])
        XCTAssertFalse(store.isCustomized("italic"))

        let escape = try event("\u{1b}", flags: [], keyCode: 53)
        XCTAssertTrue(recording.handle(escape, store: store))
        XCTAssertNil(recording.id)
        XCTAssertNil(recording.pending)
        XCTAssertFalse(store.isCustomized("bold"))

        recording.startRecording("bold")
        XCTAssertTrue(recording.handle(conflict, store: store))
        let confirm = try event("\r", flags: [], keyCode: 36)
        XCTAssertTrue(recording.handle(confirm, store: store))
        XCTAssertNil(recording.id)
        XCTAssertTrue(store.isCustomized("italic"))
        XCTAssertTrue(store.isCustomized("bold"))
    }

    @MainActor
    private func menuEvent(keyCode: CGKeyCode, flags: CGEventFlags) throws -> NSEvent {
        let source = CGEventSource(stateID: .hidSystemState)
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true))
        event.flags = flags
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    @MainActor
    private func event(_ key: String, flags: NSEvent.ModifierFlags, keyCode: UInt16) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                     timestamp: 0, windowNumber: 0, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode))
    }

    @MainActor
    private func makeStore() -> ShortcutStore {
        ShortcutStore(defaults: makeDefaults())
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ShortcutTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }
}

@MainActor
private final class MenuTarget: NSObject, NSMenuItemValidation {
    private(set) var titles: [String] = []
    private(set) var matchStylePastes = 0
    var allowsActions = true

    @objc func invoke(_ sender: NSMenuItem) { titles.append(sender.title) }
    @objc func pasteAsPlainTextFromMenu(_ sender: NSMenuItem) { matchStylePastes += 1 }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { allowsActions }
}
