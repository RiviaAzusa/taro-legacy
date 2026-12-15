import PDFKit
import WebKit

struct PDFExportOptions: Equatable {
    var currentTheme = false
    var compact = false

    static func read(from defaults: UserDefaults = .standard) -> Self {
        Self(currentTheme: defaults.bool(forKey: "PDF.currentTheme"), compact: defaults.bool(forKey: "PDF.compact"))
    }

    func save(to defaults: UserDefaults = .standard) {
        for (key, value) in [("PDF.currentTheme", currentTheme), ("PDF.compact", compact)] {
            if value { defaults.set(true, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
    }
}

struct PDFLayout: Decodable {
    struct Heading: Decodable {
        let level: Int
        let text: String
        let top: CGFloat
    }

    let width: CGFloat
    let height: CGFloat
    let headings: [Heading]

    func addOutline(to document: PDFDocument, page: PDFPage) {
        let box = page.bounds(for: .mediaBox)
        let root = PDFOutline()
        var stack: [(level: Int, item: PDFOutline)] = []
        for heading in headings {
            let title = heading.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            while let last = stack.last, last.level >= heading.level { stack.removeLast() }
            let parent = stack.last?.item ?? root
            let item = PDFOutline()
            item.label = title
            let y = box.maxY - heading.top / height * box.height + 12
            let point = CGPoint(x: box.minX, y: max(box.minY, min(box.maxY, y)))
            item.destination = PDFDestination(page: page, at: point)
            parent.insertChild(item, at: parent.numberOfChildren)
            item.isOpen = true
            stack.append((heading.level, item))
        }
        if root.numberOfChildren > 0 { document.outlineRoot = root }
    }
}

@MainActor
enum PDFExporter {
    private final class ReadyHandler: NSObject, WKScriptMessageHandler {
        var ready = false

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if (message.body as? [String: Any])?["type"] as? String == "ready" { ready = true }
        }
    }

    static func render(markdown: String, title: String, sourceURL: URL?, options: PDFExportOptions,
                       scheme: ThemeColorScheme,
                       entry: URL? = Bundle.main.url(forResource: "index", withExtension: "html",
                                                     subdirectory: "EditorBundle")) async throws -> Data {
        guard let entry else { throw CocoaError(.fileNoSuchFile) }
        let assets = MarkdownAssetScheme()
        let folder = sourceURL?.deletingLastPathComponent()
        assets.setBaseURL(folder)
        let configuration = EditorWebConfiguration.make()
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.setURLSchemeHandler(assets, forURLScheme: MarkdownAssetScheme.scheme)
        let handler = ReadyHandler()
        configuration.userContentController.add(handler, name: "taroEditor")
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 820, height: 600), configuration: configuration)
        defer { web.stopLoading() }
        web.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        let deadline = ContinuousClock.now + .seconds(8)
        while !handler.ready {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(20))
        }

        let appearance = options.currentTheme ? scheme : .light
        let colors = options.currentTheme ? ThemeColorsSetting.current : ThemeColorsSetting()
        let paper = colors.color(.windowBackground, appearance)
            ?? ThemeColorsSetting.defaultColor(.windowBackground, appearance)
        let layoutCSS = ReaderLayoutSetting.current.editorCSS(font: .current, alignment: .current, fullWidth: false)
        let result = try await web.callAsyncJavaScript("""
            const root = document.documentElement;
            root.dataset.export = 'pdf';
            root.style.setProperty('--pdf-paper', paper);
            document.getElementById('mdp-theme-overrides').textContent = themeCSS;
            document.getElementById('mdp-reader-layout').textContent = layoutCSS;
            const editor = window.__taroEditor;
            editor.setTheme(scheme);
            editor.setZoom(scale);
            const state = editor.loadDocument({ markdown, baseUrl, docVersion: 1, mode: 'readonly', foldedHeadings: [] });
            if (state.mode !== 'readonly') throw new Error('Cannot render document');
            return JSON.stringify(await editor.preparePDF());
            """, arguments: [
                "paper": ThemeColorsSetting.hexString(from: paper) ?? "#ffffff",
                "themeCSS": options.currentTheme ? colors.editorOverrideCSS : "",
                "layoutCSS": layoutCSS, "scheme": appearance.rawValue, "scale": options.compact ? 0.9 : 1.0,
                "markdown": markdown, "baseUrl": folder.map(MarkdownAssetResolution.baseHref(forFolder:)) ?? ""
            ], in: nil, contentWorld: .page)
        guard let json = result as? String else { throw CocoaError(.fileReadCorruptFile) }
        let layout = try JSONDecoder().decode(PDFLayout.self, from: Data(json.utf8))
        let pdf = WKPDFConfiguration()
        web.frame = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
        pdf.rect = web.bounds
        web.layoutSubtreeIfNeeded()
        let data = try await web.pdf(configuration: pdf)
        guard let source = PDFDocument(data: data), source.pageCount == 1, let page = source.page(at: 0)
        else { throw CocoaError(.fileReadCorruptFile) }
        // A fresh catalog makes PDFKit serialize the new outline with the original vector page.
        let document = PDFDocument()
        document.insert(page, at: 0)
        layout.addOutline(to: document, page: page)
        var attributes = document.documentAttributes ?? [:]
        attributes[PDFDocumentAttribute.titleAttribute] = title
        document.documentAttributes = attributes
        guard let output = document.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return output
    }
}
