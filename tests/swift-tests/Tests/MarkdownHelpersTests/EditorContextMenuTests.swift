import AppKit
import XCTest
@testable import MarkdownHelpers

final class EditorContextMenuTests: XCTestCase {
    private func menu(_ mode: ContextMenuEditorMode, _ hit: ContextMenuHitTarget = .canvas,
                      selection: Bool = false, local: Bool = false) -> [[ContextMenuItemID]] {
        let context = ContextMenuContext(surface: .editorCanvas, fileURL: local ? URL(fileURLWithPath: "/tmp/a.md") : nil,
                                         editorMode: mode, hasSelection: selection, hitTarget: hit)
        return ContextMenuResolution.resolve(context: context, blueprint: .editor(
            context, localMarkdown: local, localImage: local, linked: local
        )).itemIDsBySection
    }

    @MainActor
    func testHeadingMenu() throws {
        let context = ContextMenuContext(surface: .editorCanvas, editorMode: .richText, hasSelection: true)
        let format = try XCTUnwrap(ContextMenuBlueprint.editor(context).sections.flatMap(\.items)
            .first { $0.id == .format }?.submenu)
        XCTAssertEqual(format.sections[1].items.map(\.id),
                       [.body, .heading1, .heading2, .heading3, .heading4, .heading5, .heading6, .blockQuote])

        let items = ContextMenuBlueprint.headingItems(current: 5)
        let menu = AppKitContextMenuBuilder.menu(.init(sections: [items]), in: context) { _ in }
        XCTAssertEqual(menu.items.map(\.state), [.off, .off, .off, .off, .off, .on, .off])
        XCTAssertEqual(items.compactMap { $0.id.editorCommand }, ["h0", "h1", "h2", "h3", "h4", "h5", "h6"])
    }

    func testTextAndCanvas() {
        XCTAssertEqual(menu(.richText), [[.paste, .pasteAsPlainText], [.insert], [.editMode]])
        XCTAssertEqual(menu(.richText, selection: true),
                       [[.cut, .copy, .copyAsPlainText, .paste], [.format, .addLink], [.findSelection]])
        XCTAssertEqual(menu(.richText, selection: true, local: true)[1], [.format, .editLink, .removeLink])
        XCTAssertEqual(menu(.readOnly, selection: true), [[.copy, .copyAsPlainText], [.findSelection]])
        XCTAssertEqual(menu(.readOnly, local: true), [[.editMode], [.openWithExternalEditor, .showInFinder, .copyPath]])
        XCTAssertEqual(menu(.markdownSource), [[.paste, .selectAll], [.editMode]])
        XCTAssertEqual(menu(.markdownSource, selection: true), [[.cut, .copy, .paste], [.findSelection]])
    }

    func testSpecialTargets() {
        XCTAssertEqual(menu(.richText, .link, local: true), [[.openLink, .openInNewTab], [.editLink, .copyLinkAddress, .removeLink]])
        XCTAssertEqual(menu(.richText, .image), [[.adjustImageSize, .copyImage, .copyImagePath], [.deleteImage]])
        XCTAssertEqual(menu(.richText, .codeBlock), [[.copyCode, .changeCodeLanguage, .toggleCodeWrapping], [.deleteCodeBlock]])
        XCTAssertEqual(menu(.richText, .mermaid), [[.copyMermaidAsImage, .copyMermaidSource, .editMermaid], [.deleteMermaid]])
        XCTAssertEqual(menu(.readOnly, .link), [[.openLink], [.copyLinkAddress]])
        XCTAssertEqual(menu(.readOnly, .image, local: true), [[.copyImage, .copyImagePath, .showInFinder]])
        XCTAssertEqual(menu(.readOnly, .codeBlock), [[.copyCode, .toggleCodeWrapping]])
        XCTAssertEqual(menu(.readOnly, .codeBlock, selection: true),
                       [[.copyAsPlainText, .findSelection], [.copyCode, .toggleCodeWrapping]])
        let context = ContextMenuContext(surface: .editorCanvas, editorMode: .richText, hitTarget: .link)
        XCTAssertEqual(ContextMenuResolution.resolve(context: context, blueprint: .editor(context, inTable: true))
            .itemIDsBySection.last, [.tableActions])
        XCTAssertEqual(menu(.readOnly, .mermaid, selection: true).first, [.copy])
        XCTAssertEqual(menu(.readOnly, .mermaid), [[.copyMermaidAsImage, .copyMermaidSource]])
    }

    func testWebKitWhitelist() {
        XCTAssertTrue(WebKitMenuItem.allowed("forwardContextMenuAction:", tag: 15, editable: true, selected: false))
        for tag in [13, 17, 18] {
            XCTAssertFalse(WebKitMenuItem.allowed("forwardContextMenuAction:", tag: tag, editable: true, selected: true))
        }
        for key in ["LookUp", "Translate"] {
            XCTAssertTrue(WebKitMenuItem.allowed("WKMenuItemIdentifier" + key, editable: false, selected: true))
            XCTAssertFalse(WebKitMenuItem.allowed("WKMenuItemIdentifier" + key, editable: true, selected: false))
        }
        XCTAssertTrue(WebKitMenuItem.allowed("WKMenuItemIdentifierSpellingGuess", editable: true, selected: false))
        XCTAssertFalse(WebKitMenuItem.allowed("WKMenuItemIdentifierSpellingGuess", editable: false, selected: true))
        for key in [nil, "WKMenuItemIdentifierSearchWeb", "WKMenuItemIdentifierShareMenu", "LookUp", "WKMenuItemIdentifierSpellingMenu"] {
            XCTAssertFalse(WebKitMenuItem.allowed(key, editable: true, selected: true))
        }
    }
}

extension EditorContextMenuTests {
    func testTableCommandsAndReadMode() {
        let table = menu(.richText, .table)
        XCTAssertEqual(table, [[.insertRowAbove, .insertRowBelow, .insertColumnLeft, .insertColumnRight],
                               [.deleteRow, .deleteColumn, .deleteTable], [.cut, .copy, .paste]])
        XCTAssertEqual(table.flatMap { $0 }.compactMap(\.editorCommand),
                       ["addRowBefore", "addRowAfter", "addColumnBefore", "addColumnAfter",
                        "deleteRow", "deleteColumn", "deleteTable"])
        XCTAssertEqual(menu(.readOnly, .table), [[.editMode]])
    }

    func testDocumentSurfaces() {
        func ids(_ surface: ContextMenuSurface, _ blueprint: ContextMenuBlueprint) -> [[ContextMenuItemID]] {
            ContextMenuResolution.resolve(context: ContextMenuContext(surface: surface), blueprint: blueprint).itemIDsBySection
        }
        XCTAssertEqual(ids(.outline, .outline), [[.copyHeading, .copyAnchorLink, .copySectionMarkdown]])
        XCTAssertEqual(ids(.fileSearch, .fileSearch), [[.openInNewTab, .openInNewWindow], [.showInFinder, .copyPath]])
        XCTAssertEqual(ids(.inspector, .inspectorPath), [[.copyPath, .showInFinder]])
        XCTAssertEqual(ids(.inspector, .inspectorValue), [[.copy]])
        let heading = EditorOutline.Heading(anchor: "标题-1", id: "heading-标题-2", level: 2, text: "标题", index: 1)
        XCTAssertEqual(heading.anchorLink.removingPercentEncoding, "#标题-1")
    }

    @MainActor
    func testMenuDispatchRetainsCapturedAction() {
        _ = NSApplication.shared
        var actions: [ContextMenuItemID] = []
        let menu = AppKitContextMenuBuilder.menu(.fileSearch, in: ContextMenuContext(surface: .fileSearch)) {
            actions.append($0)
        }
        XCTAssertFalse(menu.allowsContextMenuPlugIns)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(actions, [.openInNewWindow])
    }
}

@MainActor
final class EditorWebViewMenuTests: XCTestCase {
    func testRebuildKeepsNativeTargetsAndConsumesSnapshotOnce() throws {
        _ = NSApplication.shared
        let view = EditorWebView(frame: .zero, configuration: .init())
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let payload: [String: Any] = [
            "docVersion": 10, "mode": "readonly", "hit": "canvas", "selectionText": "sample",
            "bookmark": ["docVersion": 10, "mode": "readonly", "contentRevision": 1, "from": 1, "to": 7]
        ]
        let message = try XCTUnwrap(EditorBridgeEvent.decode(["type": "contextMenu", "payload": payload],
                                                             as: EditorBridgeEvent.self))
        XCTAssertTrue(message.applies(to: 10))
        XCTAssertFalse(message.applies(to: 11))
        view.snapshot = message.payload
        view.buildMenu = { menu, snapshot in
            XCTAssertEqual(snapshot.bookmark?.from, 1)
            menu.addItem(withTitle: "Copy", action: nil, keyEquivalent: "")
        }
        let menu = NSMenu()
        for suffix in ["LookUp", "Translate", "SearchWeb", "ShareMenu"] {
            let item = menu.addItem(withTitle: suffix, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + suffix)
        }
        let original = menu.items
        view.willOpenMenu(menu, with: event)
        XCTAssertFalse(menu.allowsContextMenuPlugIns)
        XCTAssertEqual(menu.items.map(\.title), ["LookUp", "Translate", "", "Copy"])
        XCTAssertTrue(menu.items.first === original.first)
        view.willOpenMenu(menu, with: event)
        XCTAssertTrue(menu.items.isEmpty)
    }
}

extension EditorContextMenuTests {
    func testDropTargetRequiresVersionedBookmark() throws {
        var payload: [String: Any] = ["x": 12.5, "y": 21, "height": 17]
        XCTAssertNil(EditorBridgeEvent.decode(payload, as: EditorBridgeEvent.DropTarget.self))
        payload["bookmark"] = ["docVersion": 42, "mode": "wysiwyg", "contentRevision": 5, "from": 7, "to": 7]
        let target = try XCTUnwrap(EditorBridgeEvent.decode(payload, as: EditorBridgeEvent.DropTarget.self))
        XCTAssertEqual(target.x, 12.5)
        XCTAssertEqual(target.bookmark.docVersion, 42)
        XCTAssertEqual(target.bookmark.contentRevision, 5)
        XCTAssertEqual(target.bookmark.from, 7)
    }
}
