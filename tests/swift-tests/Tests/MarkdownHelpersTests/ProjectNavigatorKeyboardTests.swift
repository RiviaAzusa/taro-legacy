import AppKit
import XCTest
@testable import MarkdownHelpers

@MainActor
final class ProjectNavigatorKeyboardTests: XCTestCase {
    private final class StubDataSource: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        let items = ["Alpha.md", "Folder", "Beta.md"]
        var directories: Set<Int> = [1]
        var useFileCells = false

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            item == nil ? items.count : 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            items[index] as NSString
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            false
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            if useFileCells { return FileCellView(identifier: .init("FileCell")) }
            let cell = NSTableCellView()
            let label = NSTextField(string: (item as? NSString as String?) ?? "")
            label.isBordered = false
            label.drawsBackground = false
            label.isEditable = false
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }

    private func makeKeyEvent(
        type: NSEvent.EventType = .keyDown,
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        isRepeat: Bool = false
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isRepeat,
            keyCode: keyCode
        )!
    }

    private func makeMenuEvent(at point: NSPoint, window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    private func makeWindowWithOutline() -> (NSWindow, NavigatorOutlineView, StubDataSource) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 320))
        window.contentView = content

        let outline = NavigatorOutlineView(frame: NSRect(x: 0, y: 0, width: 320, height: 320))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        let source = StubDataSource()
        outline.dataSource = source
        outline.delegate = source
        content.addSubview(outline)
        outline.reloadData()
        window.layoutIfNeeded()
        return (window, outline, source)
    }

    func testMenuForEventRejectsBlankAndPlaceholderTargetsButKeepsNativeMenuPath() {
        let (window, outline, _) = makeWindowWithOutline()
        let menu = NSMenu()
        outline.menu = menu
        outline.canShowContextMenuAtRow = { $0 == 1 }
        window.layoutIfNeeded()

        func event(atRow row: Int) -> NSEvent {
            let rect = outline.rect(ofRow: row)
            let point = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            return makeMenuEvent(at: point, window: window)
        }

        XCTAssertNil(outline.menu(for: event(atRow: 0)))
        XCTAssertTrue(outline.menu(for: event(atRow: 1)) === menu)
        let blank = outline.convert(NSPoint(x: outline.bounds.midX, y: 1), to: nil)
        XCTAssertEqual(outline.row(at: outline.convert(blank, from: nil)), -1)
        XCTAssertNil(outline.menu(for: makeMenuEvent(at: blank, window: window)))
    }

    func testSelectionPolicyAllowsKeyboardEventsButKeepsMouseAntiBounce() {
        let currentURL = URL(fileURLWithPath: "/tmp/docs/current.md")
        let otherURL = URL(fileURLWithPath: "/tmp/docs/other.md")
        let folderURL = URL(fileURLWithPath: "/tmp/docs/subfolder")
        let currentPlaceholder = UUID()
        let otherPlaceholder = UUID()

        // Mouse clicks block selecting a different file (anti-bounce).
        for eventType in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            XCTAssertFalse(ProjectNavigatorSelectionPolicy.shouldSelectItem(
                eventType: eventType,
                isDirectory: false,
                placeholderID: nil,
                currentPendingDocumentID: nil,
                itemURL: otherURL,
                currentFileURL: currentURL
            ))
        }
        XCTAssertTrue(ProjectNavigatorSelectionPolicy.shouldSelectItem(
            eventType: .leftMouseDown,
            isDirectory: false,
            placeholderID: nil,
            currentPendingDocumentID: nil,
            itemURL: currentURL,
            currentFileURL: currentURL
        ))
        XCTAssertTrue(ProjectNavigatorSelectionPolicy.shouldSelectItem(
            eventType: .leftMouseDown,
            isDirectory: true,
            placeholderID: nil,
            currentPendingDocumentID: nil,
            itemURL: folderURL,
            currentFileURL: currentURL
        ))
        XCTAssertFalse(ProjectNavigatorSelectionPolicy.shouldSelectItem(
            eventType: .leftMouseDown,
            isDirectory: false,
            placeholderID: otherPlaceholder,
            currentPendingDocumentID: currentPlaceholder,
            itemURL: otherURL,
            currentFileURL: currentURL
        ))

        // Keyboard arrow navigation allows moving selection to any row.
        for eventType in [NSEvent.EventType.keyDown, .keyUp] {
            XCTAssertTrue(ProjectNavigatorSelectionPolicy.shouldSelectItem(
                eventType: eventType,
                isDirectory: false,
                placeholderID: nil,
                currentPendingDocumentID: nil,
                itemURL: otherURL,
                currentFileURL: currentURL
            ))
            XCTAssertTrue(ProjectNavigatorSelectionPolicy.shouldSelectItem(
                eventType: eventType,
                isDirectory: false,
                placeholderID: otherPlaceholder,
                currentPendingDocumentID: currentPlaceholder,
                itemURL: otherURL,
                currentFileURL: currentURL
            ))
        }
    }

    func testReturnRenamesSpacePreviewsAndCommandOpens() {
        let (window, outline, _) = makeWindowWithOutline()
        XCTAssertFalse(outline.refusesFirstResponder)
        XCTAssertTrue(outline.acceptsFirstResponder)
        XCTAssertTrue(window.makeFirstResponder(outline))

        var renamedRows: [Int] = []
        var activatedRows: [Int] = []
        var previewRows: [Int] = []
        outline.onPreviewRow = { previewRows.append($0) }
        outline.onRenameRow = { renamedRows.append($0) }
        outline.onActivateRow = { activatedRows.append($0) }

        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        outline.keyDown(with: makeKeyEvent(characters: "\r", keyCode: 36))
        outline.keyDown(with: makeKeyEvent(characters: "\u{03}", keyCode: 76, modifiers: [.numericPad]))
        outline.keyDown(with: makeKeyEvent(characters: " ", keyCode: 49))
        XCTAssertEqual(renamedRows, [0, 0])

        // Modified Return must not rename or activate.
        outline.keyDown(with: makeKeyEvent(characters: "\r", keyCode: 36, modifiers: [.command]))
        XCTAssertEqual(renamedRows, [0, 0])
        XCTAssertEqual(previewRows, [0])
        XCTAssertTrue(activatedRows.isEmpty)
        XCTAssertTrue(window.firstResponder === outline)

        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        outline.keyDown(with: makeKeyEvent(characters: " ", keyCode: 49))
        outline.keyDown(with: makeKeyEvent(characters: "\r", keyCode: 36))
        outline.keyDown(with: makeKeyEvent(characters: "o", keyCode: 31, modifiers: [.command]))
        outline.keyDown(with: makeKeyEvent(characters: "\u{F701}", keyCode: 126, modifiers: [.command]))
        XCTAssertEqual(renamedRows, [0, 0, 1])
        XCTAssertEqual(previewRows, [0, 1])
        XCTAssertEqual(activatedRows, [1, 1])
        XCTAssertTrue(window.firstResponder === outline)
    }

    func testPerformKeyEquivalentBeatsDefaultButtonOnlyWhenOutlineIsFocused() {
        let (window, outline, _) = makeWindowWithOutline()
        var defaultButtonTriggered = false
        let target = ClosureButtonTarget { defaultButtonTriggered = true }
        let defaultButton = NSButton(title: "New Document", target: target, action: #selector(ClosureButtonTarget.invoke))
        defaultButton.keyEquivalent = "\r"
        window.contentView?.addSubview(defaultButton)

        var renamedRows: [Int] = []
        outline.onRenameRow = { renamedRows.append($0) }
        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)

        // Focused outline consumes Return in performKeyEquivalent ahead of the default button.
        XCTAssertTrue(window.makeFirstResponder(outline))
        let returnEvent = makeKeyEvent(characters: "\r", keyCode: 36)
        XCTAssertTrue(window.contentView?.performKeyEquivalent(with: returnEvent) == true)
        XCTAssertEqual(renamedRows, [2])
        XCTAssertFalse(defaultButtonTriggered)

        // When outline is not first responder, the default button still handles Return.
        window.makeFirstResponder(nil)
        XCTAssertTrue(window.contentView?.performKeyEquivalent(with: returnEvent) == true)
        XCTAssertEqual(renamedRows, [2])
        XCTAssertTrue(defaultButtonTriggered)
    }

    func testReturnFallbackAndSpacePreviewAreIndependent() {
        let (window, outline, _) = makeWindowWithOutline()
        var renamedRows: [Int] = []
        var activatedRows: [Int] = []
        outline.canRenameRow = { $0 != 0 }
        outline.onRenameRow = { renamedRows.append($0) }
        outline.onActivateRow = { activatedRows.append($0) }
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(window.makeFirstResponder(outline))
        let event = makeKeyEvent(characters: "\r", keyCode: 36)

        outline.keyDown(with: event)
        XCTAssertTrue(outline.performKeyEquivalent(with: event))

        XCTAssertTrue(outline.performKeyEquivalent(with: makeKeyEvent(characters: " ", keyCode: 49)))
        XCTAssertTrue(renamedRows.isEmpty)
        XCTAssertEqual(activatedRows, [0, 0])
        XCTAssertTrue(window.firstResponder === outline)
    }

    func testMainMenuOpenRouteRequiresKeyboardAndValidTreeFocus() {
        let (window, outline, _) = makeWindowWithOutline()
        var activatedRows: [Int] = []
        var renaming = false
        outline.isEditingRowLabel = { renaming }
        outline.onActivateRow = { activatedRows.append($0) }
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertTrue(window.makeFirstResponder(outline))

        XCTAssertFalse(outline.activateSelectedRowFromMainMenu(eventType: .leftMouseDown))
        XCTAssertTrue(outline.activateSelectedRowFromMainMenu(eventType: .keyDown))
        XCTAssertEqual(activatedRows, [1])

        window.makeFirstResponder(nil)
        XCTAssertFalse(outline.activateSelectedRowFromMainMenu(eventType: .keyDown))
        XCTAssertTrue(window.makeFirstResponder(outline))
        renaming = true
        XCTAssertFalse(outline.activateSelectedRowFromMainMenu(eventType: .keyDown))
        renaming = false

        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.beginSheet(sheet)
        defer { if window.attachedSheet === sheet { window.endSheet(sheet) } }
        XCTAssertFalse(outline.activateSelectedRowFromMainMenu(eventType: .keyDown))
        window.endSheet(sheet)
        outline.deselectAll(nil)
        XCTAssertFalse(outline.activateSelectedRowFromMainMenu(eventType: .keyDown))
        XCTAssertEqual(activatedRows, [1])
    }

    func testInlineRenamePreventsOutlineReturnAndSpaceInterception() throws {
        let (window, outline, _) = makeWindowWithOutline()
        var renamedRows: [Int] = []
        var activatedRows: [Int] = []
        var renaming = false
        outline.isEditingRowLabel = { renaming }
        outline.onRenameRow = { renamedRows.append($0) }
        outline.onActivateRow = { activatedRows.append($0) }
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)

        // Guarded via callback even if outline is first responder.
        XCTAssertTrue(window.makeFirstResponder(outline))
        renaming = true
        outline.keyDown(with: makeKeyEvent(characters: "\r", keyCode: 36))
        outline.keyDown(with: makeKeyEvent(characters: " ", keyCode: 49))
        outline.keyDown(with: makeKeyEvent(characters: "o", keyCode: 31, modifiers: [.command]))
        XCTAssertTrue(renamedRows.isEmpty)
        XCTAssertTrue(activatedRows.isEmpty)

        // Also guarded when a descendant text field's field editor is first responder.
        renaming = false
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSTableCellView)
        let label = try XCTUnwrap(cell.textField)
        label.isEditable = true
        label.isSelectable = true
        XCTAssertTrue(window.makeFirstResponder(label))
        outline.keyDown(with: makeKeyEvent(characters: "\r", keyCode: 36))
        outline.keyDown(with: makeKeyEvent(characters: " ", keyCode: 49))
        outline.keyDown(with: makeKeyEvent(characters: "o", keyCode: 31, modifiers: [.command]))
        XCTAssertTrue(renamedRows.isEmpty)
        XCTAssertTrue(activatedRows.isEmpty)
    }

    func testPureInteractionPolicyCoversKeysCommandClickAndContextTargets() {
        typealias Policy = ProjectNavigatorInteractionPolicy
        XCTAssertEqual(Policy.keyboardAction(characters: "\r", modifiers: [], isEditing: false), .rename)
        XCTAssertEqual(Policy.keyboardAction(characters: "\u{3}", modifiers: [], isEditing: false), .rename)
        XCTAssertEqual(Policy.keyboardAction(characters: "o", modifiers: .command, isEditing: false), .activate)
        XCTAssertEqual(Policy.keyboardAction(characters: "\u{F701}", modifiers: .command, isEditing: false), .activate)
        XCTAssertEqual(Policy.keyboardAction(characters: " ", modifiers: [], isEditing: false), .preview)
        XCTAssertNil(Policy.keyboardAction(characters: " ", modifiers: .shift, isEditing: false))
        XCTAssertNil(Policy.keyboardAction(characters: " ", modifiers: [], isEditing: true))
        XCTAssertEqual(Policy.keyboardAction(characters: "\u{7f}", modifiers: .command, isEditing: false), .moveToTrash)
        XCTAssertNil(Policy.keyboardAction(characters: "\r", modifiers: [], isEditing: true))
        XCTAssertNil(Policy.keyboardAction(characters: "o", modifiers: [.command, .shift], isEditing: false))
        XCTAssertNil(Policy.keyboardAction(characters: "o", modifiers: [], isEditing: false))

        XCTAssertTrue(Policy.shouldOpenFileInNewTab(
            modifiers: .command,
            isDirectory: false,
            isPlaceholder: false
        ))
        for modifiers in [Policy.Modifiers(), .option, [.command, .option], [.command, .control]] {
            XCTAssertFalse(Policy.shouldOpenFileInNewTab(
                modifiers: modifiers,
                isDirectory: false,
                isPlaceholder: false
            ))
        }
        XCTAssertFalse(Policy.shouldOpenFileInNewTab(
            modifiers: .command,
            isDirectory: true,
            isPlaceholder: false
        ))
        XCTAssertFalse(Policy.shouldOpenFileInNewTab(
            modifiers: .command,
            isDirectory: false,
            isPlaceholder: true
        ))

        XCTAssertFalse(Policy.canShowContextMenu(row: -1, isPlaceholder: false))
        XCTAssertFalse(Policy.canShowContextMenu(row: 0, isPlaceholder: true))
        XCTAssertTrue(Policy.canShowContextMenu(row: 0, isPlaceholder: false))
    }

    func testCommandBackspaceTrashesSelectedTreeRowOnlyWithTreeFocus() throws {
        let (window, outline, source) = makeWindowWithOutline()
        defer { withExtendedLifetime(source) {} }
        var rows: [Int] = []
        outline.onTrashRow = { rows.append($0) }
        let delete = makeKeyEvent(characters: "\u{7f}", keyCode: 51, modifiers: [.command])
        XCTAssertTrue(window.makeFirstResponder(outline))
        XCTAssertFalse(outline.performKeyEquivalent(with: delete))

        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertTrue(outline.performKeyEquivalent(with: delete))
        XCTAssertTrue(outline.performKeyEquivalent(with: makeKeyEvent(
            characters: "\u{7f}", keyCode: 51, modifiers: [.command], isRepeat: true)))
        XCTAssertFalse(outline.performKeyEquivalent(with: makeKeyEvent(
            characters: "\u{7f}", keyCode: 51, modifiers: [.shift, .command])))
        XCTAssertFalse(outline.performKeyEquivalent(with: makeKeyEvent(characters: "\u{7f}", keyCode: 51)))

        let filter = NSSearchField(frame: NSRect(x: 0, y: 0, width: 150, height: 30))
        window.contentView?.addSubview(filter)
        XCTAssertTrue(window.makeFirstResponder(filter))
        XCTAssertFalse(outline.performKeyEquivalent(with: delete))

        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSTableCellView)
        let rename = try XCTUnwrap(cell.textField)
        rename.isEditable = true
        XCTAssertTrue(window.makeFirstResponder(rename))
        XCTAssertFalse(outline.performKeyEquivalent(with: delete))
        XCTAssertEqual(rows, [1])
    }

    func testTrashHistoryRoutesFromTreeAndEmptyPageButLeavesTextEditingAlone() {
        let (window, outline, _) = makeWindowWithOutline()
        var canvas = DocumentCanvasState()
        XCTAssertTrue(window.makeFirstResponder(outline))
        XCTAssertTrue(outline.routesTrashHistory(inEmptyDocumentState: canvas.isEmpty))

        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        window.contentView?.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(outline.routesTrashHistory(inEmptyDocumentState: canvas.isEmpty))

        canvas.showEmptyPage()
        let button = NSButton(title: "New Document", target: nil, action: nil)
        window.contentView?.addSubview(button)
        XCTAssertTrue(window.makeFirstResponder(button))
        XCTAssertTrue(outline.routesTrashHistory(inEmptyDocumentState: canvas.isEmpty))

        let filter = NSSearchField(frame: NSRect(x: 0, y: 0, width: 150, height: 30))
        window.contentView?.addSubview(filter)
        XCTAssertTrue(window.makeFirstResponder(filter))
        XCTAssertFalse(outline.routesTrashHistory(inEmptyDocumentState: canvas.isEmpty))

        canvas.showDocument()
        XCTAssertTrue(window.makeFirstResponder(button))
        XCTAssertFalse(outline.routesTrashHistory(inEmptyDocumentState: canvas.isEmpty))
    }
}

private final class ClosureButtonTarget: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke() { handler() }
}

extension ProjectNavigatorKeyboardTests {
    func testContextDelegatePopulatesTheSameMenuForFilesAndFolders() throws {
        let (window, outline, source) = makeWindowWithOutline()
        let menu = NSMenu()
        menu.delegate = outline
        outline.menu = menu
        outline.canShowContextMenuAtRow = { source.items.indices.contains($0) }
        outline.contextMenuContent = { [weak outline] row in
            let folder = source.directories.contains(row)
            let url = URL(fileURLWithPath: "/tmp/" + source.items[row], isDirectory: folder)
            let context: ContextMenuContext = folder
                ? .sidebarFolder(url: url, isFavorite: false, canSetAsRoot: true)
                : .sidebarFile(url: url, hasExternalEditor: true)
            let resolved = ContextMenuResolution.resolve(context: context, blueprint: .sidebar(for: context.surface))
            let target = ProjectNavigatorContextMenuTarget(url: url, isDirectory: folder, row: row)
            let external = NSMenuItem(title: "External Editor", action: nil, keyEquivalent: "")
            return .init(builder: AppKitContextMenuBuilder(target: outline, actions: [:]),
                         resolved: resolved, target: target, overrides: [.openWithExternalEditor: external])
        }
        for row in [0, 1, 2, 0] {
            let rect = outline.rect(ofRow: row)
            let point = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let target = try XCTUnwrap(outline.menu(for: makeMenuEvent(at: point, window: window)))
            XCTAssertTrue(target === menu)
            target.delegate?.menuNeedsUpdate?(target)
            XCTAssertFalse(target.allowsContextMenuPlugIns)
            XCTAssertFalse(target.autoenablesItems)
            XCTAssertEqual(target.items.filter { !$0.isSeparatorItem }.count, row == 1 ? 8 : 12)
            XCTAssertTrue(target.items.allSatisfy { $0.menu === target })
            let first = try XCTUnwrap(target.items.first?.representedObject as? ProjectNavigatorContextMenuTarget)
            XCTAssertEqual(first.row, row)
            XCTAssertEqual(first.url.lastPathComponent, source.items[row])
            XCTAssertEqual(target.items.contains { $0.title == "External Editor" }, row != 1)
        }
    }

    func testClickFocusPrecedesNavigationAndSurvivesCommittedSelection() {
        let (window, outline, source) = makeWindowWithOutline()
        let editor = NSTextView(frame: .zero)
        window.contentView?.addSubview(editor)
        let current = URL(fileURLWithPath: "/tmp/Alpha.md")
        let other = URL(fileURLWithPath: "/tmp/Beta.md")
        var requests: [URL] = []
        var renamed: [Int] = []
        var trashed: [Int] = []
        outline.onRenameRow = { renamed.append($0) }
        outline.onTrashRow = { trashed.append($0) }
        outline.selectRowIndexes([0], byExtendingSelection: false)
        withExtendedLifetime(source) {
            for url in [current, other] {
                XCTAssertTrue(window.makeFirstResponder(editor))
                outline.activateFile(url, current: current) { requested in
                    XCTAssertTrue(window.firstResponder === outline)
                    XCTAssertEqual(outline.selectedRow, 0)
                    requests.append(requested)
                }
                XCTAssertTrue(window.firstResponder === outline)
                if url == other { outline.selectRowIndexes([2], byExtendingSelection: false) }
                XCTAssertTrue(window.firstResponder === outline)
                outline.keyDown(with: makeKeyEvent(characters: "\r", keyCode: 36))
                outline.keyDown(with: makeKeyEvent(characters: "\u{7f}", keyCode: 51, modifiers: .command))
            }
        }
        XCTAssertEqual(requests, [other])
        XCTAssertEqual(renamed, [0, 2])
        XCTAssertEqual(trashed, [0, 2])
    }

    private func renameCell(in outline: NavigatorOutlineView, source: StubDataSource) throws -> FileCellView {
        source.useFileCells = true
        outline.style = .sourceList
        outline.rowHeight = 24
        outline.reloadData()
        outline.selectRowIndexes([0], byExtendingSelection: false)
        outline.window?.layoutIfNeeded()
        return try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileCellView)
    }

    func testRenameFieldAppearanceSelectionAndRestoration() throws {
        let (window, outline, source) = makeWindowWithOutline()
        defer { withExtendedLifetime(source) {} }
        let cell = try renameCell(in: outline, source: source)
        let label = cell.label
        let url = URL(fileURLWithPath: "/tmp/文稿📄.v1.md")
        label.stringValue = url.lastPathComponent
        label.textColor = .controlAccentColor
        cell.beginRenaming(url, in: outline) { _, _ in }
        let editor = try XCTUnwrap(label.currentEditor() as? NSTextView)
        let layer = try XCTUnwrap(label.layer)
        for appearance in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            window.appearance = NSAppearance(named: appearance)
            cell.isLoading = appearance == .darkAqua
            window.layoutIfNeeded()
            XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: ("文稿📄.v1" as NSString).length))
            XCTAssertTrue(label.isEditable && label.isSelectable)
            XCTAssertFalse(label.isBezeled || label.isBordered)
            XCTAssertEqual(label.focusRingType, .none)
            XCTAssertTrue(editor.drawsBackground)
            XCTAssertEqual(editor.backgroundColor, .textBackgroundColor)
            let visible = editor.convert(editor.visibleRect, to: label)
            XCTAssertGreaterThanOrEqual(visible.minX, 2)
            XCTAssertLessThanOrEqual(visible.maxX, label.bounds.maxX - 2)
            XCTAssertGreaterThanOrEqual(visible.height, label.intrinsicContentSize.height - 0.5)
            XCTAssertEqual(label.textColor, .controlTextColor)
            XCTAssertEqual(layer.borderWidth, 1)
            XCTAssertEqual(layer.cornerRadius, 3)
            cell.effectiveAppearance.performAsCurrentDrawingAppearance {
                XCTAssertEqual(layer.backgroundColor, NSColor.textBackgroundColor.cgColor)
                XCTAssertEqual(layer.borderColor, NSColor.controlAccentColor.cgColor)
            }
            XCTAssertEqual(label.frame.midY, cell.bounds.midY, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(label.frame.height, label.intrinsicContentSize.height - 0.5)
            XCTAssertTrue(cell.bounds.insetBy(dx: 0, dy: 2).contains(label.frame))
        }
        window.makeFirstResponder(nil)
        window.layoutIfNeeded()
        XCTAssertFalse(label.isEditable || label.isSelectable || label.isBordered || label.isBezeled || label.drawsBackground)
        XCTAssertNil(label.delegate)
        XCTAssertEqual(label.textColor, .labelColor)
        XCTAssertEqual(label.focusRingType, .default)
        XCTAssertEqual(layer.borderWidth, 0)
        XCTAssertEqual(layer.cornerRadius, 0)
        XCTAssertNil(layer.backgroundColor)
        XCTAssertNil(layer.borderColor)
    }

    func testEscapeAndReturnRestoreTreeFocusButClickingAnotherFieldKeepsIt() throws {
        let (window, outline, source) = makeWindowWithOutline()
        defer { withExtendedLifetime(source) {} }
        let cell = try renameCell(in: outline, source: source)
        let url = URL(fileURLWithPath: "/tmp/Alpha.md")
        let filter = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        window.contentView?.addSubview(filter)
        var commits: [Bool] = []
        for command in [#selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertNewline(_:)), nil] {
            cell.label.stringValue = url.lastPathComponent
            cell.beginRenaming(url, in: outline) { _, commit in commits.append(commit) }
            let editor = try XCTUnwrap(cell.label.currentEditor() as? NSTextView)
            if let command {
                editor.doCommand(by: command)
                XCTAssertTrue(window.firstResponder === outline)
            } else {
                XCTAssertTrue(window.makeFirstResponder(filter))
                XCTAssertTrue(window.firstResponder === filter.currentEditor())
            }
            XCTAssertFalse(cell.label.isEditable)
        }
        XCTAssertEqual(commits, [false, true, true])
    }
}

extension ProjectNavigatorKeyboardTests {
    func testOnlyConfirmedNewFileRenamesOpenAPreview() throws {
        let (window, outline, source) = makeWindowWithOutline()
        defer { withExtendedLifetime(source) {} }
        let cell = try renameCell(in: outline, source: source)
        let original = URL(fileURLWithPath: "/tmp/Alpha.md")
        let renamed = URL(fileURLWithPath: "/tmp/Updated.md")
        for newFile in [false, true] {
            for cancel in [true, false] {
                let session = ProjectNavigatorRename(url: original, openOnCommit: newFile)
                var opened: [URL] = []
                var revealed: [URL] = []
                cell.label.stringValue = original.lastPathComponent
                cell.beginRenaming(original, in: outline) { _, commit in
                    session.finish(at: commit ? renamed : original, committed: commit,
                                   reveal: { revealed.append($0) }, onSelectFile: { opened.append($0) })
                }
                let editor = try XCTUnwrap(cell.label.currentEditor() as? NSTextView)
                editor.string = renamed.lastPathComponent
                editor.doCommand(by: cancel ? #selector(NSResponder.cancelOperation(_:)) : #selector(NSResponder.insertNewline(_:)))
                XCTAssertTrue(window.firstResponder === outline)
                if newFile && !cancel {
                    XCTAssertEqual(opened, [renamed])
                    XCTAssertTrue(revealed.isEmpty)
                } else {
                    XCTAssertTrue(opened.isEmpty)
                    XCTAssertEqual(revealed, [cancel ? original : renamed])
                }
            }
        }
    }

    func testPreviewKeysMoveAndDismissOnlyWhileActive() {
        let (window, outline, source) = makeWindowWithOutline()
        defer { withExtendedLifetime(source) {} }
        XCTAssertTrue(window.makeFirstResponder(outline))
        var active = true
        var steps: [Int] = []
        outline.onPreviewMove = { step in
            guard active else { return false }
            steps.append(step)
            return true
        }
        outline.dismissPreview = {
            defer { active = false }
            return active
        }
        outline.onActivateRow = { _ in XCTFail("Preview navigation opened a document") }
        let down = makeKeyEvent(characters: "\u{F701}", keyCode: 125)
        let up = makeKeyEvent(characters: "\u{F700}", keyCode: 126)
        XCTAssertTrue(outline.performKeyEquivalent(with: down))
        XCTAssertTrue(outline.performKeyEquivalent(with: up))
        XCTAssertTrue(outline.performKeyEquivalent(with: makeKeyEvent(characters: "\u{1b}", keyCode: 53)))
        XCTAssertFalse(active)
        XCTAssertEqual(steps, [1, -1])
        XCTAssertTrue(window.firstResponder === outline)
    }

    func testDraftPreviewIsReadOnlyAndCannotTakeFocus() throws {
        _ = NSApplication.shared
        let panel = NavigatorPreviewPanel()
        panel.displayFile(URL(fileURLWithPath: "/tmp/example.md"), draft: "未保存的修改")
        let scroll = try XCTUnwrap(panel.contentView as? NSScrollView)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertEqual(text.string, "未保存的修改")
        XCTAssertFalse(text.isEditable)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
    }

    func testSpacePreviewsSuccessiveFilesWithoutLeavingTheTree() {
        let (window, outline, source) = makeWindowWithOutline()
        defer { withExtendedLifetime(source) {} }
        let space = makeKeyEvent(characters: " ", keyCode: 49)
        var previews: [URL] = []
        outline.onActivateRow = { _ in XCTFail("Preview must not open documents") }
        outline.onPreviewRow = { row in
            previews.append(URL(fileURLWithPath: "/tmp/" + source.items[row]))
        }
        XCTAssertTrue(window.makeFirstResponder(outline))
        for row in [0, 2] {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            XCTAssertTrue(outline.performKeyEquivalent(with: space))
            XCTAssertTrue(window.firstResponder === outline)
            XCTAssertEqual(outline.selectedRow, row)
        }
        window.makeFirstResponder(nil)
        XCTAssertFalse(outline.performKeyEquivalent(with: space))
        XCTAssertEqual(previews.map(\.lastPathComponent), ["Alpha.md", "Beta.md"])
    }
}
