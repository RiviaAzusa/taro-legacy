import AppKit
import Foundation
import XCTest
@testable import MarkdownHelpers

final class EditorBridgeTests: XCTestCase {
    @MainActor
    func testCopyCodeEventWritesPlainTextToPasteboard() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let text = "  let 你好 = \"✓\"\n\n\tkeep trailing spaces  "
        let event = try decode(["type": "copyCode", "payload": ["docVersion": 69, "text": text]])
        XCTAssertEqual(event.type, .copyCode)
        XCTAssertTrue(event.applies(to: 69))
        XCTAssertFalse(event.applies(to: 70))
        pasteboard.setString("<b>old</b>", forType: .html)
        event.copyCode(to: pasteboard)
        XCTAssertNil(pasteboard.string(forType: .html))
        XCTAssertEqual(pasteboard.string(forType: .string), text)

        let missingText = try decode(["type": "copyCode", "payload": ["docVersion": 69]])
        missingText.copyCode(to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), text)
    }

    @MainActor
    func testCopyImageEventWritesPNGAndImageRepresentations() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.setColor(.red, atX: 0, y: 0)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let event = try decode(["type": "copyImage", "payload": ["docVersion": 69, "png": png.base64EncodedString()]])
        XCTAssertTrue(event.applies(to: 69))
        XCTAssertFalse(event.applies(to: 70))

        event.copyImage(to: pasteboard)
        XCTAssertEqual(pasteboard.data(forType: .png), png)
        XCTAssertNotNil(NSImage(pasteboard: pasteboard))
        XCTAssertNotNil(pasteboard.data(forType: .tiff))

        let invalid = try decode(["type": "copyImage", "payload": ["docVersion": 69, "png": "invalid"]])
        invalid.copyImage(to: pasteboard)
        XCTAssertEqual(pasteboard.data(forType: .png), png)
    }

    func testLoadPayloadUsesDocumentFolderAndRetainsMarkdownBytes() throws {
        let file = URL(fileURLWithPath: "/tmp/A Folder/文档.md")
        let markdown = "\u{FEFF}# Heading\r\n\r\n![A](images/photo.png)\r\n"
        let request = EditorBridgeDocument(markdown: markdown, fileURL: file, mode: .wysiwyg, docVersion: 7,
                                           showSourceLineNumbers: false)
        let arguments = request.arguments
        XCTAssertEqual(arguments["docVersion"] as? Int, 7)
        XCTAssertEqual(arguments["mode"] as? String, "wysiwyg")
        XCTAssertEqual(arguments["showSourceLineNumbers"] as? Bool, false)
        XCTAssertEqual(Array(try XCTUnwrap(arguments["markdown"] as? String).utf8), Array(markdown.utf8))
        let base = try XCTUnwrap(URL(string: XCTUnwrap(arguments["baseUrl"] as? String)))
        XCTAssertTrue(base.absoluteString.contains("A%20Folder/"))
        let asset = try XCTUnwrap(URL(string: "images/photo.png", relativeTo: base)?.absoluteURL)
        XCTAssertEqual(MarkdownAssetResolution.fileURL(for: asset)?.path, "/tmp/A Folder/images/photo.png")
    }

    func testFoldedHeadings() throws {
        let keys = ["L2:Title#1"]
        let request = EditorBridgeDocument(markdown: "", fileURL: nil, mode: .readonly, docVersion: 7,
                                           foldedHeadings: keys)
        XCTAssertEqual(request.arguments["foldedHeadings"] as? [String], keys)
        let event = try decode(["type": "foldedHeadingsChanged", "payload": ["docVersion": 7, "keys": keys]])
        XCTAssertEqual(event.payload.keys, keys)
        XCTAssertTrue(event.applies(to: 7))
        XCTAssertFalse(event.applies(to: 8))
    }

    func testCodeWrapPayloadsKeepExplicitBooleanValuesAndDocumentVersion() throws {
        let overrides = ["96c46a5a#0": false]
        let request = EditorBridgeDocument(markdown: "Code", fileURL: nil, mode: .readonly, docVersion: 7,
                                           defaultCodeWrap: true, codeWrapOverrides: overrides)
        XCTAssertEqual(request.arguments["defaultCodeWrap"] as? Bool, true)
        XCTAssertEqual(request.arguments["codeWrapOverrides"] as? [String: Bool], overrides)
        let event = try decode(["type": "codeWrapChanged", "payload": ["docVersion": 7, "overrides": overrides]])
        XCTAssertEqual(event.payload.overrides, overrides)
        XCTAssertTrue(event.applies(to: 7))
        XCTAssertFalse(event.applies(to: 8))
        XCTAssertNil(EditorBridgeEvent.decode(["scrollY": 32], as: EditorScrollUpdate.self))
        let scroll = EditorBridgeEvent.decode(["docVersion": 7, "scrollY": 42.5], as: EditorScrollUpdate.self)
        XCTAssertEqual(scroll?.docVersion, 7)
        XCTAssertEqual(scroll?.scrollY, 42.5)
    }

    func testReadyAndModeEventsAreVersioned() throws {
        let ready = try decode(["type": "ready", "payload": ["version": 1]])
        XCTAssertTrue(ready.applies(to: 22))
        XCTAssertFalse(try decode(["type": "ready", "payload": ["version": 2]]).applies(to: 22))
        for mode in EditorMode.allCases {
            let message = try decode(["type": "modeChanged", "payload": ["docVersion": 22, "mode": mode.rawValue]])
            XCTAssertEqual(message.payload.mode, mode)
            XCTAssertTrue(message.applies(to: 22))
            XCTAssertFalse(message.applies(to: 21))
        }
        XCTAssertNil(EditorBridgeEvent.decode(["type": "modeChanged", "payload": ["mode": "preview"]], as: EditorBridgeEvent.self))
    }

    func testHeadingTargetRequiresLiveRichTextDocument() throws {
        let event = try decode(["type": "headingClicked", "payload": [
            "docVersion": 8, "level": 4, "target": ["kind": "heading", "pos": 0, "docVersion": 8, "contentRevision": 3],
            "rect": ["x": 10, "y": 20, "width": 30, "height": 20]
        ]])
        XCTAssertEqual(event.payload.level, 4)
        let target = try XCTUnwrap(event.nodeTarget(for: .heading))
        XCTAssertTrue(target.canEditHeading(mode: .wysiwyg, version: 8, revision: 3, composing: false))
        XCTAssertFalse(target.canEditHeading(mode: .readonly, version: 8, revision: 3, composing: false))
        XCTAssertFalse(target.canEditHeading(mode: .wysiwyg, version: 9, revision: 3, composing: false))
        XCTAssertFalse(target.canEditHeading(mode: .wysiwyg, version: 8, revision: 4, composing: false))
        XCTAssertFalse(target.canEditHeading(mode: .wysiwyg, version: 8, revision: 3, composing: true))
    }

    func testLinkAnchorClipsSelectionAndCentersOffscreenFallback() {
        let bounds = NSRect(x: 0, y: 0, width: 600, height: 400)
        func anchor(_ y: Double, width: Double = 0) -> NSRect {
            EditorViewportRect.linkAnchor(.init(x: 20, y: y, width: width, height: 18), in: bounds, isFlipped: false)
        }
        XCTAssertEqual(anchor(30), NSRect(x: 20, y: 352, width: 1, height: 18))
        XCTAssertEqual(anchor(-5, width: 40), NSRect(x: 20, y: 387, width: 40, height: 13))
        XCTAssertEqual(anchor(500), NSRect(x: 300, y: 200, width: 1, height: 1))
    }

    func testActiveHeadingEventCarriesIndexAndDocumentVersion() throws {
        let event = try decode([
            "type": "activeHeadingChanged",
            "payload": ["docVersion": 22, "index": 3],
        ])
        XCTAssertEqual(event.payload.index, 3)
        XCTAssertTrue(event.applies(to: 22))
        XCTAssertFalse(event.applies(to: 21))
        XCTAssertFalse(try decode([
            "type": "activeHeadingChanged",
            "payload": ["index": 3],
        ]).applies(to: 22))
    }

    func testOutlineRoundsTripIntoNativeTreeInDocumentOrder() throws {
        let headings: [[String: Any]] = [
            ["id": "heading-child", "level": 2, "text": "Child", "index": 1],
            ["id": "heading-parent", "level": 1, "text": "Parent", "index": 0],
        ]
        let event = try decode(["type": "outlineChanged", "payload": ["docVersion": 22, "items": headings]])
        let outline = EditorOutline(docVersion: 22, items: try XCTUnwrap(event.payload.items))
        let root = try XCTUnwrap(outline.tree.first)
        XCTAssertEqual(root.title, "Parent")
        XCTAssertEqual(root.children.first?.id, 1)
        XCTAssertEqual(root.children.first?.title, "Child")
    }

    func testLinkRoutingUsesRelativeMarkdownOrHTTPDestinations() throws {
        let base = URL(fileURLWithPath: "/tmp/project", isDirectory: true)
        func target(_ href: String, resolved: String? = nil) -> MarkdownLinkTarget? {
            EditorBridgeEvent.linkTarget(href: href, resolvedHref: resolved ?? href, assetBase: base)
        }
        let relative = try XCTUnwrap(URL(string: "file:///tmp/notes/one.md#first"))
        XCTAssertEqual(target("../notes/one.md#first"), .markdownFile(relative))
        XCTAssertEqual(target("#first"), .fragment("first"))
        XCTAssertEqual(target("https://example.test"), .external(try XCTUnwrap(URL(string: "https://example.test"))))
        XCTAssertNil(target("file:///tmp/notes/one.md"))
        XCTAssertNil(target("md-asset:///tmp/notes/one.md"))
        XCTAssertNil(target("javascript:alert(1)"))
        XCTAssertNil(target("https://example.test", resolved: "file:///tmp/notes/one.md"))
    }

    func testImageSizeEventDecodesAuthoredSizeNaturalSizeAndAnchor() throws {
        let payload: [String: Any] = [
            "docVersion": 56, "target": ["docVersion": 56, "contentRevision": 3, "pos": 8, "kind": "image"], "width": 221, "naturalWidth": 1600,
            "rect": ["x": 10.5, "y": 20.25, "width": 331.5, "height": 210],
        ]
        let event = try decode(["type": "imageSizeClicked", "payload": payload])
        XCTAssertEqual(event.type, .imageSizeClicked)
        XCTAssertTrue(event.applies(to: 56))
        XCTAssertFalse(event.applies(to: 57))
        let target = try XCTUnwrap(event.nodeTarget(for: .image))
        XCTAssertEqual(target.pos, 8)
        XCTAssertEqual(target.arguments["contentRevision"] as? Int, 3)
        XCTAssertNil(event.nodeTarget(for: .codeBlock))
        let stale = try decode(["type": "imageSizeClicked", "payload": payload.merging(["docVersion": 57]) { _, value in value }])
        XCTAssertNil(stale.nodeTarget(for: .image))
        XCTAssertEqual(event.payload.width, 221)
        XCTAssertEqual(event.payload.naturalWidth, 1600)
        let anchor = try XCTUnwrap(event.payload.rect).appKitRect(viewHeight: 500)
        XCTAssertEqual(anchor, NSRect(x: 10.5, y: 269.75, width: 331.5, height: 210))

        let unsized = try decode(["type": "imageSizeClicked", "payload": payload.merging(["width": NSNull()]) { _, value in value }])
        XCTAssertNil(unsized.payload.width)
    }

    func testLinkAndCodeLanguageEventsDecodeInteractionPayloads() throws {
        let link = try decode([
            "type": "linkClicked",
            "payload": [
                "docVersion": 56,
                "href": "next.md#part",
                "resolvedHref": "file:///tmp/next.md#part",
                "openInNewTab": true,
            ],
        ])
        XCTAssertEqual(link.type, .linkClicked)
        XCTAssertEqual(link.payload.openInNewTab, true)
        XCTAssertTrue(link.applies(to: 56))
        XCTAssertFalse(link.applies(to: 55))

        let language = try decode([
            "type": "codeLanguageClicked",
            "payload": [
                "docVersion": 56,
                "target": ["docVersion": 56, "contentRevision": 0, "pos": 12, "kind": "codeBlock"],
                "language": "python",
                "rect": ["x": 20.0, "y": 30.0, "width": 48.0, "height": 20.0],
            ],
        ])
        XCTAssertEqual(language.type, .codeLanguageClicked)
        XCTAssertEqual(language.nodeTarget(for: .codeBlock)?.pos, 12)
        XCTAssertEqual(language.payload.language, "python")
        let viewport = try XCTUnwrap(language.payload.rect)
        XCTAssertEqual(viewport.appKitRect(viewHeight: 500), NSRect(x: 20, y: 450, width: 48, height: 20))
        XCTAssertEqual(viewport.appKitRect(viewHeight: 500, isFlipped: true), NSRect(x: 20, y: 30, width: 48, height: 20))
    }

    func testSaveConfirmationHasItsOwnEventKindAndCanCarryTheCurrentDraft() throws {
        let event = try decode([
            "type": "saveConfirmed",
            "payload": ["docVersion": 56, "dirty": true, "markdown": "Current draft"],
        ])
        XCTAssertEqual(event.type, .saveConfirmed)
        XCTAssertTrue(event.applies(to: 56))
        XCTAssertEqual(event.payload.dirty, true)
        XCTAssertEqual(event.payload.markdown, "Current draft")
    }

    func testMermaidEditEventDecodesSourceAndDocumentVersion() throws {
        let source = "graph LR\nA[\"Draft\"] --> B"
        let event = try decode([
            "type": "mermaidEditClicked",
            "payload": ["docVersion": 56, "target": ["docVersion": 56, "contentRevision": 7, "pos": 12, "kind": "mermaid"], "source": source],
        ])
        XCTAssertEqual(event.type, .mermaidEditClicked)
        XCTAssertEqual(event.nodeTarget(for: .mermaid)?.pos, 12)
        XCTAssertEqual(event.payload.source, source)
        XCTAssertNil(event.payload.rect)
        XCTAssertTrue(event.applies(to: 56))
        XCTAssertFalse(event.applies(to: 55))
    }

    func testSearchIndexUsesNativeOneBasedDisplay() throws {
        let results = try XCTUnwrap(EditorBridgeEvent.decode(["activeIndex": 2, "total": 5], as: FindResult.self))
        XCTAssertEqual(results.index, 3)
        XCTAssertEqual(results.total, 5)
        XCTAssertEqual(FindResult.none.index, 0)
    }

    func testThemeOverridesUseTheHostSelectedScheme() {
        var colors = ThemeColorsSetting()
        colors.setHex("#FAFAFA", .windowBackground, .light)
        colors.setHex("#171717", .windowBackground, .dark)
        colors.setHex("#A1B2C3", .textColor, .dark)
        colors.setHex("#FFF; } body { display:none", .linkColor, .dark)
        XCTAssertTrue(colors.editorOverrideCSS.contains(":root[data-mdp-color-scheme=\"light\"] { --mdp-page-bg: #FAFAFA; }"))
        XCTAssertTrue(colors.editorOverrideCSS.contains(":root[data-mdp-color-scheme=\"dark\"] { --text: #A1B2C3; --mdp-page-bg: #171717; }"))
        XCTAssertFalse(colors.editorOverrideCSS.contains("display"))
    }

    private func decode(_ object: [String: Any]) throws -> EditorBridgeEvent {
        try XCTUnwrap(EditorBridgeEvent.decode(object, as: EditorBridgeEvent.self))
    }
}
