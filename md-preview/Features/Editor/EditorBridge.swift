import AppKit
import CoreGraphics
import Foundation

nonisolated enum EditorMarkdownSnapshot {
    case ready(String)
    case composing
    case unavailable
}

nonisolated struct EditorDocumentSnapshot: Sendable {
    let markdown: String
    let details: EditorDocumentDetails?
}

nonisolated struct EditorDocumentDetails: Decodable, Sendable {
    let contentRevision: Int
    let frontmatter: EditorFrontmatter?
}

nonisolated struct EditorFrontmatter: Decodable, Equatable, Sendable {
    struct Entry: Decodable, Equatable, Identifiable, Sendable {
        let key: String
        let value: String?
        let values: [String]?
        let isEmpty: Bool?

        var id: String { key }
    }

    let entries: [Entry]
    let error: String?
}

nonisolated struct EditorDocumentContent {
    var diskMarkdown: String?
    var draftMarkdown: String?
    var details: EditorDocumentDetails?

    var snapshot: EditorDocumentSnapshot? {
        guard let markdown = draftMarkdown ?? diskMarkdown else { return nil }
        return EditorDocumentSnapshot(markdown: markdown, details: details)
    }

    mutating func acceptEdit(_ payload: EditorBridgeEvent.Payload) -> Bool {
        guard let dirty = payload.dirty, let next = payload.details,
              next.contentRevision > (details?.contentRevision ?? -1),
              !dirty || payload.markdown != nil else { return false }
        draftMarkdown = dirty ? payload.markdown : nil
        details = next
        return true
    }

    mutating func markSaved(_ markdown: String) {
        let live = draftMarkdown ?? diskMarkdown
        diskMarkdown = markdown
        draftMarkdown = live?.utf8.elementsEqual(markdown.utf8) == false ? live : nil
    }
}

nonisolated enum EditorMode: String, CaseIterable, Decodable {
    case wysiwyg, readonly, source

    var title: String {
        switch self {
        case .wysiwyg: NSLocalizedString("Rich Text", comment: "Markdown editing mode")
        case .readonly: NSLocalizedString("Read Mode", comment: "Markdown editing mode")
        case .source: NSLocalizedString("Markdown Source", comment: "Markdown editing mode")
        }
    }

    var symbol: String {
        switch self {
        case .wysiwyg: "highlighter"
        case .readonly: "book"
        case .source: "doc.plaintext"
        }
    }
}

nonisolated struct EditorBridgeDocument {
    let markdown: String
    let draftMarkdown: String?
    let baseUrl: String?
    let mode: EditorMode.RawValue
    let docVersion: Int
    let showSourceLineNumbers: Bool
    let defaultCodeWrap: Bool
    let foldedHeadings: [String]?
    let codeWrapOverrides: [String: Bool]?

    init(markdown: String, draftMarkdown: String? = nil, fileURL: URL?, mode: EditorMode, docVersion: Int,
         showSourceLineNumbers: Bool = true, defaultCodeWrap: Bool = false,
         codeWrapOverrides: [String: Bool]? = nil, foldedHeadings: [String]? = nil) {
        self.markdown = markdown
        self.draftMarkdown = draftMarkdown
        baseUrl = fileURL.map { MarkdownAssetResolution.baseHref(forFolder: $0.deletingLastPathComponent()) }
        self.mode = mode.rawValue
        self.docVersion = docVersion
        self.showSourceLineNumbers = showSourceLineNumbers
        self.defaultCodeWrap = defaultCodeWrap
        self.foldedHeadings = foldedHeadings
        self.codeWrapOverrides = codeWrapOverrides
    }

    var arguments: [String: Any] {
        var values: [String: Any] = ["markdown": markdown, "mode": mode, "docVersion": docVersion,
                                     "showSourceLineNumbers": showSourceLineNumbers]
        values["baseUrl"] = baseUrl
        values["draftMarkdown"] = draftMarkdown
        values["defaultCodeWrap"] = defaultCodeWrap
        values["foldedHeadings"] = foldedHeadings
        values["codeWrapOverrides"] = codeWrapOverrides
        return values
    }
}

nonisolated struct EditorOutline: Decodable {
    struct Heading: Decodable {
        let anchor: String?
        let id: String
        let level: Int
        let text: String
        let index: Int
    }

    let docVersion: Int
    let items: [Heading]

    var tree: [TOCItem] {
        let headings = items.sorted { $0.index < $1.index }.map {
            MarkdownTOC.RawHeading(level: $0.level, title: $0.text, sourceLine: 0)
        }
        return MarkdownTOC.buildTree(headings)
    }
}

nonisolated struct EditorViewportRect: Decodable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    static func linkAnchor(_ rect: Self?, in bounds: NSRect, isFlipped: Bool) -> NSRect {
        if let rect, rect.height > 0, rect.width >= 0 {
            var anchor = rect.appKitRect(viewHeight: bounds.height, isFlipped: isFlipped)
            anchor.size.width = max(1, anchor.width)
            if anchor.intersects(bounds) { return anchor.intersection(bounds) }
        }
        return NSRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
    }

    /// Web DOM rectangles use a top-left origin and already include CSS zoom.
    func appKitRect(viewHeight: CGFloat, isFlipped: Bool = false) -> NSRect {
        let appKitY = isFlipped ? y : viewHeight - y - height
        return NSRect(x: x, y: appKitY, width: width, height: height)
    }
}

nonisolated struct EditorNodeTarget: Decodable {
    enum Kind: String, Decodable {
        case codeBlock, image, mermaid, heading
    }

    let docVersion: Int
    let contentRevision: Int
    let pos: Int
    let kind: Kind

    func canEditHeading(mode: EditorMode, version: Int, revision: Int?, composing: Bool) -> Bool {
        kind == .heading && mode == .wysiwyg && docVersion == version && contentRevision == revision && !composing
    }

    var arguments: [String: Any] {
        ["docVersion": docVersion, "contentRevision": contentRevision, "pos": pos, "kind": kind.rawValue]
    }
}

nonisolated struct ReadingPosition: Codable, Equatable, Sendable {
    let path: String
    let paragraph: Int
    let fraction: Double
    let progress: Double

    var arguments: [String: Any] {
        ["path": path, "paragraph": paragraph, "fraction": fraction, "progress": progress]
    }
}

nonisolated struct EditorScrollUpdate: Decodable {
    let docVersion: Int
    let scrollY: Double
    let position: ReadingPosition?
    let departure: EditorBridgeEvent.Bookmark?
}

nonisolated struct EditorBridgeEvent: Decodable {
    enum Kind: String, Decodable {
        case contextMenu, ready, dirtyChanged, contentChanged, saveConfirmed, findResultChanged, compositionChanged, selectionChanged, outlineChanged, activeHeadingChanged, modeChanged, linkClicked, headingClicked, codeLanguageClicked, imageSizeClicked, mermaidEditClicked, codeWrapChanged, foldedHeadingsChanged, copyCode, copyImage, contentError
    }

    struct DropTarget: Decodable {
        let bookmark: Bookmark
        let x: CGFloat
        let y: CGFloat
        let height: CGFloat
    }

    struct Bookmark: Decodable {
        let docVersion: Int
        let contentRevision: Int
        let mode: EditorMode
        let from: Int
        let to: Int

        var arguments: [String: Any] {
            ["docVersion": docVersion, "contentRevision": contentRevision, "mode": mode.rawValue,
             "from": from, "to": to]
        }
    }

    struct Payload: Decodable {
        let bookmark: Bookmark?
        let cellBookmark: Bookmark?
        let localMarkdown: Bool?
        let localImage: Bool?
        let hit: ContextMenuHitTarget?
        let src: String?
        let keys: [String]?
        let wrapping: Bool?
        let version: Int?
        let docVersion: Int?
        let dirty: Bool?
        let markdown: String?
        let details: EditorDocumentDetails?
        let queryId: Int?
        let activeIndex: Int?
        let total: Int?
        let isComposing: Bool?
        let mode: EditorMode?
        let selectionText: String?
        let items: [EditorOutline.Heading]?
        let index: Int?
        let href: String?
        let resolvedHref: String?
        let openInNewTab: Bool?
        let target: EditorNodeTarget?
        let level: Int?
        let language: String?
        let source: String?
        let rect: EditorViewportRect?
        let width: Int?
        let naturalWidth: Int?
        let text: String?
        let png: String?
        let overrides: [String: Bool]?
        let message: String?
    }

    let type: Kind
    let payload: Payload

    func applies(to docVersion: Int) -> Bool {
        type == .ready ? payload.version == 1 : payload.docVersion == docVersion
    }

    var findUpdate: (queryID: Int, result: FindResult)? {
        guard type == .findResultChanged, let queryID = payload.queryId,
              let total = payload.total, let activeIndex = payload.activeIndex,
              (total == 0 && activeIndex == -1) || (activeIndex >= 0 && activeIndex < total) else { return nil }
        return (queryID, FindResult(activeIndex: activeIndex, total: total))
    }

    func nodeTarget(for kind: EditorNodeTarget.Kind) -> EditorNodeTarget? {
        guard let target = payload.target, target.kind == kind, target.docVersion == payload.docVersion,
              target.pos >= 0, target.contentRevision >= 0 else { return nil }
        return target
    }

    @MainActor
    func copyCode(to pasteboard: NSPasteboard) {
        guard type == .copyCode, let text = payload.text else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @MainActor
    func copyImage(to pasteboard: NSPasteboard) {
        guard type == .copyImage, let png = payload.png,
              let data = Data(base64Encoded: png),
              data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let image = NSImage(data: data), let tiff = image.tiffRepresentation else { return }
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        item.setData(tiff, forType: .tiff)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    static func linkTarget(href: String, resolvedHref: String?, assetBase: URL?) -> MarkdownLinkTarget? {
        guard let authored = MarkdownLinkTarget.url(forHref: href, assetBase: assetBase),
              let target = MarkdownLinkTarget.resolve(authored, assetBase: assetBase) else { return nil }
        switch target {
        case .fragment:
            return target
        case .markdownFile:
            return URL(string: href)?.scheme == nil ? target : nil
        case .external(let url):
            guard let resolvedHref, let resolved = URL(string: resolvedHref),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  resolved.scheme?.lowercased() == scheme, resolved.host != nil else { return nil }
            return .external(resolved)
        case .file:
            return nil
        }
    }

    static func decode<Value: Decodable>(_ value: Any?, as type: Value.Type) -> Value? {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

nonisolated struct FindResult: Decodable {
    let activeIndex: Int
    let total: Int

    var index: Int { activeIndex + 1 }
    static let none = FindResult(activeIndex: -1, total: 0)
}

nonisolated enum SearchMode {
    case contains, beginsWith
}

@MainActor
struct DocumentFindQuery {
    private(set) var id = 0
    private(set) var text = ""
    private(set) var mode: SearchMode = .contains

    mutating func set(_ text: String, mode: SearchMode, recordingTo pasteboard: NSPasteboard? = nil) {
        id += 1
        self.text = text
        self.mode = mode
        if !text.isEmpty, let pasteboard {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }
}
