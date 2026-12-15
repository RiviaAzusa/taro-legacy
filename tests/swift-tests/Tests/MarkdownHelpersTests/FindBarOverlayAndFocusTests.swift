import AppKit
import XCTest
@testable import MarkdownHelpers

@MainActor
final class FindBarOverlayAndFocusTests: XCTestCase {
    func testNarrowFindBarSeparatesModeAndNavigation() throws {
        let bar = FindBar(frame: NSRect(x: 0, y: 0, width: 420, height: FindBar.preferredHeight))
        bar.update(matchCount: 12345, currentIndex: 1234)
        bar.layoutSubtreeIfNeeded()
        let stacks = bar.subviews.compactMap { $0 as? NSStackView }
        let menu = try XCTUnwrap(stacks.first?.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertFalse(menu.isHidden)
        XCTAssertLessThanOrEqual(stacks[0].frame.maxX + 8, stacks[1].frame.minX)
        bar.setFrameSize(NSSize(width: 650, height: FindBar.preferredHeight))
        XCTAssertTrue(menu.isHidden)
    }

    private struct EditorHost {
        let container: NSView
        let webView: NSView
        let emptyStatePage: NSView
    }

    private func makeEditorHost() -> EditorHost {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        let webView = NSView()
        EditorOverlayLayout.installCanvas(webView, in: container)
        let emptyStatePage = NSView()
        emptyStatePage.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(emptyStatePage, positioned: .above, relativeTo: webView)
        NSLayoutConstraint.activate([
            emptyStatePage.topAnchor.constraint(equalTo: webView.topAnchor),
            emptyStatePage.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            emptyStatePage.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            emptyStatePage.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        return EditorHost(
            container: container,
            webView: webView,
            emptyStatePage: emptyStatePage
        )
    }

    func testFindSearchCommandMapping() {
        XCTAssertEqual(
            FindSearchCommand.forSelector(#selector(NSResponder.insertNewline(_:)), modifierFlags: []),
            .step(backwards: false)
        )
        XCTAssertEqual(
            FindSearchCommand.forSelector(#selector(NSResponder.insertNewline(_:)), modifierFlags: [.shift]),
            .step(backwards: true)
        )
        XCTAssertEqual(
            FindSearchCommand.forSelector(#selector(NSResponder.cancelOperation(_:)), modifierFlags: []),
            .dismiss
        )
        XCTAssertNil(
            FindSearchCommand.forSelector(#selector(NSResponder.moveDown(_:)), modifierFlags: [])
        )
    }

    func testFallbackSearchFieldCanBecomeFirstResponder() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: FindBar.preferredHeight),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let bar = FindBar(frame: window.contentView!.bounds)
        window.contentView = bar
        XCTAssertTrue(bar.searchField.isHidden)
        bar.searchField.isHidden = false
        bar.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(bar.searchField))
        XCTAssertTrue(FindSearchCommand.isResponderInFindChrome(
            window.firstResponder, searchField: bar.searchField, overlay: bar))
    }

    func testFindBarCancelOperationInvokesOnCancel() {
        let bar = FindBar(frame: NSRect(x: 0, y: 0, width: 600, height: FindBar.preferredHeight))
        var dismissed = false
        bar.onCancel = { dismissed = true }

        bar.cancelOperation(nil)

        XCTAssertTrue(dismissed)
    }

    func testDismissingFindChromeClearsSearchFocusAndRestoresEditorFocus() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        window.contentView = content

        let searchField = NSSearchField(frame: NSRect(x: 16, y: 420, width: 240, height: 24))
        let findOverlay = NSView(frame: NSRect(x: 0, y: 380, width: 640, height: FindBar.preferredHeight))
        let findBar = FindBar(frame: findOverlay.bounds)
        findOverlay.addSubview(findBar)
        let editorView = FocusableEditorStub(frame: NSRect(x: 0, y: 0, width: 640, height: 380))
        content.addSubview(editorView)
        content.addSubview(findOverlay)
        content.addSubview(searchField)

        XCTAssertTrue(window.makeFirstResponder(searchField))
        let fieldEditor = try XCTUnwrap(searchField.currentEditor())
        XCTAssertTrue(FindSearchCommand.isResponderInFindChrome(
            window.firstResponder,
            searchField: searchField,
            overlay: findOverlay
        ))

        let delegate = SearchEscapeDelegate {
            searchField.stringValue = ""
            if FindSearchCommand.isResponderInFindChrome(
                window.firstResponder,
                searchField: searchField,
                overlay: findOverlay
            ) {
                window.makeFirstResponder(nil)
            }
            window.makeFirstResponder(editorView)
        }
        searchField.delegate = delegate

        XCTAssertTrue(delegate.control(
            searchField,
            textView: fieldEditor as! NSTextView,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        ))
        XCTAssertIdentical(window.firstResponder, editorView)
        XCTAssertFalse(FindSearchCommand.isResponderInFindChrome(
            window.firstResponder,
            searchField: searchField,
            overlay: findOverlay
        ))

        // Read-only mode: focus leaves find chrome to window rather than staying in searchField.
        XCTAssertTrue(window.makeFirstResponder(searchField))
        if FindSearchCommand.isResponderInFindChrome(
            window.firstResponder,
            searchField: searchField,
            overlay: findOverlay
        ) {
            window.makeFirstResponder(nil)
        }
        XCTAssertFalse(FindSearchCommand.isResponderInFindChrome(
            window.firstResponder,
            searchField: searchField,
            overlay: findOverlay
        ))
    }

    func testPinFindOverlayDoesNotMoveWebView() {
        let host = makeEditorHost()
        let baselineWebFrame = host.webView.frame

        let overlay = NSView()
        let findBar = FindBar(frame: NSRect(x: 0, y: 0, width: 600, height: FindBar.preferredHeight))
        findBar.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(findBar)
        NSLayoutConstraint.activate([
            findBar.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            findBar.topAnchor.constraint(equalTo: overlay.topAnchor),
            findBar.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
            findBar.heightAnchor.constraint(equalToConstant: FindBar.preferredHeight),
        ])
        overlay.isHidden = true

        EditorOverlayLayout.pinFindOverlay(
            overlay,
            in: host.container,
            above: host.emptyStatePage,
            topAnchorView: host.webView
        )
        host.container.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.webView.frame, baselineWebFrame)

        // Show overlay: webView must not move or shrink.
        overlay.isHidden = false
        host.container.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.webView.frame, baselineWebFrame)
        XCTAssertEqual(overlay.frame.height, FindBar.preferredHeight, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.width, host.webView.frame.width, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.maxY, host.webView.frame.maxY, accuracy: 0.5)

        // Z-order: overlay must sit above both webView and emptyStatePage.
        let subviews = host.container.subviews
        let webIndex = subviews.firstIndex(where: { $0 === host.webView })!
        let emptyIndex = subviews.firstIndex(where: { $0 === host.emptyStatePage })!
        let overlayIndex = subviews.firstIndex(where: { $0 === overlay })!
        XCTAssertGreaterThan(overlayIndex, webIndex)
        XCTAssertGreaterThan(overlayIndex, emptyIndex)

        // Hide overlay: webView stays fixed.
        overlay.isHidden = true
        host.container.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.webView.frame, baselineWebFrame)
    }
}

private final class FocusableEditorStub: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private final class SearchEscapeDelegate: NSObject, NSSearchFieldDelegate {
    let onDismiss: () -> Void
    init(onDismiss: @escaping () -> Void) { self.onDismiss = onDismiss }

    func control(_ control: NSControl,
                 textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        guard let command = FindSearchCommand.forSelector(commandSelector, modifierFlags: []) else {
            return false
        }
        if case .dismiss = command {
            onDismiss()
        }
        return true
    }
}
