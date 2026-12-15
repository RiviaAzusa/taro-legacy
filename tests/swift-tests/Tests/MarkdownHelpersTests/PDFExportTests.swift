import PDFKit
import WebKit
import XCTest
@testable import MarkdownHelpers

@MainActor
final class PDFExportTests: XCTestCase {
    private var entry: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../editor/dist/index.html").standardizedFileURL
    }

    func testOptionsAndToolbarMigration() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let options = PDFExportOptions(currentTheme: true, compact: true)
        options.save(to: defaults)
        XCTAssertEqual(PDFExportOptions.read(from: defaults), options)
        PDFExportOptions().save(to: defaults)
        XCTAssertNil(defaults.object(forKey: "PDF.currentTheme"))
        XCTAssertNil(defaults.object(forKey: "PDF.compact"))

        XCTAssertEqual(PDFToolbar.actions.map(\.rawValue), ["ExportPDF", "Share"])
        let key = "MainToolbar.expandedItemIdentifiers"
        defaults.set(["Inspector", "Share", "Search"], forKey: key)
        XCTAssertEqual(PDFToolbar.restoredOrder(defaults: defaults), ["Inspector", "ExportPDF", "Share", "Search"])
        XCTAssertEqual(defaults.stringArray(forKey: key), ["Inspector", "ExportPDF", "Share", "Search"])
        defaults.set(["Inspector", "Share"], forKey: key)
        XCTAssertEqual(PDFToolbar.restoredOrder(defaults: defaults), ["Inspector", "Share"])
        defaults.removePersistentDomain(forName: name)
        defaults.set(["Search"], forKey: key)
        XCTAssertEqual(PDFToolbar.restoredOrder(defaults: defaults), ["Search", "ExportPDF"])
    }

    func testOutlineCoordinatesAndSkippedLevels() throws {
        let document = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 600, height: 900), for: .mediaBox)
        document.insert(page, at: 0)
        let layout = PDFLayout(width: 1200, height: 1800, headings: [
            .init(level: 1, text: " First ", top: 0),
            .init(level: 4, text: "Fourth", top: 450),
            .init(level: 2, text: "  ", top: 600),
            .init(level: 6, text: "Sixth", top: 900),
            .init(level: 1, text: "Last", top: 1900),
        ])
        layout.addOutline(to: document, page: page)
        let root = try XCTUnwrap(document.outlineRoot)
        let first = try XCTUnwrap(root.child(at: 0))
        XCTAssertEqual(first.label, "First")
        XCTAssertEqual(first.numberOfChildren, 1)
        XCTAssertEqual(first.destination?.point.y, 900)
        let fourth = try XCTUnwrap(first.child(at: 0))
        XCTAssertEqual(fourth.destination?.point.y, 687)
        XCTAssertEqual(fourth.child(at: 0)?.destination?.point.y, 462)
        XCTAssertEqual(root.child(at: 1)?.destination?.point.y, 0)
    }

    func testRelativeImageAndMinimumPageHeight() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="1400">
          <rect width="200" height="1400" fill="green"/>
        </svg>
        """
        try Data(svg.utf8).write(to: directory.appending(path: "tall.svg"))
        let file = directory.appending(path: "Draft.md")
        let long = try await PDFExporter.render(markdown: "![Local](tall.svg)", title: "Tall", sourceURL: file,
                                                options: .init(), scheme: .light, entry: entry)
        let page = try XCTUnwrap(PDFDocument(data: long)?.page(at: 0))
        XCTAssertGreaterThan(page.bounds(for: .mediaBox).height, 1400)
        let short = try await PDFExporter.render(markdown: "Brief", title: "Brief", sourceURL: nil,
                                                 options: .init(), scheme: .dark, entry: entry)
        let box = try XCTUnwrap(PDFDocument(data: short)?.page(at: 0)?.bounds(for: .mediaBox))
        XCTAssertEqual(box.height, ceil(box.width * 841.89 / 595.28))
    }

    func testSinglePage() async throws {
        _ = NSApplication.shared
        let columns = (1...16).map { "Col" + String($0) }.joined(separator: "|")
        let separator = Array(repeating: "---", count: 16).joined(separator: "|")
        let markdown = """
        # Plan

        Folded body

        ## Workflow

        ```mermaid
        graph LR
            A[需求提出] --> B[需求评审]
            B --> C[方案设计]
            C --> D[开发实现]
            D --> E[测试验收]
            E --> F{验收是否通过}
            F -- 否 --> G[修复问题]
            G --> E
            F -- 是 --> H[发布上线]
            H --> I[复盘总结]
        ```

        ### Table

        |\(columns)|
        |\(separator)|
        |\(columns)|

        ## Code

        ```
        \(String(repeating: "abcdefgh", count: 800))
        LastLine
        ```

        # Conclusion
        """
        let live = WKWebView(frame: CGRect(x: 0, y: 0, width: 820, height: 600),
                             configuration: EditorWebConfiguration.make())
        live.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        let deadline = ContinuousClock.now + .seconds(8)
        while live.isLoading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let result = try await live.callAsyncJavaScript("""
            const editor = window.__taroEditor;
            editor.loadDocument({ markdown, docVersion: 3, mode: 'wysiwyg', foldedHeadings: ['L1:Plan#0'] });
            if (!document.querySelector('.taro-heading-folded-content')) throw new Error('Missing fold');
            return editor.getMarkdown();
            """, arguments: ["markdown": markdown], in: nil, contentWorld: .page)
        let snapshot = try XCTUnwrap(result as? String)
        let data = try await PDFExporter.render(markdown: snapshot, title: "Review", sourceURL: nil,
                                                options: .init(compact: true), scheme: .dark, entry: entry)
        let keys = try await live.evaluateJavaScript("window.__taroEditor.getFoldedHeadings()")
        XCTAssertEqual(keys as? [String], ["L1:Plan#0"])
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pdf.pageCount, 1)
        XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Review")
        let page = try XCTUnwrap(pdf.page(at: 0))
        let height = page.bounds(for: .mediaBox).height
        XCTAssertGreaterThan(height, 1160)
        let text = try XCTUnwrap(page.string)
        for word in ["Folded body", "复盘总结", "Col16", "LastLine", "Conclusion"] {
            XCTAssertTrue(text.contains(word), word)
        }
        let lastColumn = try XCTUnwrap(pdf.findString("Col16", withOptions: []).first)
        XCTAssertLessThanOrEqual(lastColumn.bounds(for: page).maxX, page.bounds(for: .mediaBox).maxX - 36)
        let root = try XCTUnwrap(pdf.outlineRoot)
        XCTAssertEqual(root.numberOfChildren, 2)
        let first = try XCTUnwrap(root.child(at: 0))
        XCTAssertEqual(first.numberOfChildren, 2)
        let workflow = try XCTUnwrap(first.child(at: 0))
        let items = [first, workflow, try XCTUnwrap(workflow.child(at: 0)),
                     try XCTUnwrap(first.child(at: 1)), try XCTUnwrap(root.child(at: 1))]
        XCTAssertEqual(items.compactMap(\.label), ["Plan", "Workflow", "Table", "Code", "Conclusion"])
        var previous = height
        for item in items {
            let y = try XCTUnwrap(item.destination?.point.y)
            let label = try XCTUnwrap(item.label)
            let match = try XCTUnwrap(pdf.findString(label, withOptions: []).first)
            let textTop = match.bounds(for: page).maxY
            XCTAssertEqual(y - 12, textTop, accuracy: 10, label)
            XCTAssertLessThan(y, previous)
            XCTAssertGreaterThan(y, 0)
            previous = y
        }
    }
}
