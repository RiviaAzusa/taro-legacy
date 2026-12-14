//
//  FormattingBarSlot.swift
//  md-preview
//
//  The reserved top row of the page, so the formatting bar's appearance
//  never moves the document.
//

import Cocoa

/// Geometry shared by the formatting bar and the slot that reserves its row.
enum FormattingBarMetrics {
    /// Height of one bar control; every glass group is exactly one control
    /// tall.
    static let controlHeight: CGFloat = 28
    /// Gap the floating glass groups keep above themselves.
    static let floatingTopInset: CGFloat = 8
    /// Height held at the top of the page in every editor mode. The bar is
    /// one control inside the floating inset, so reserving the same space in
    /// read and source modes keeps the page top exactly where editing put it.
    static let slotHeight: CGFloat = floatingTopInset + controlHeight
}

/// The chrome row that hosts the formatting bar.
///
/// The bar exists only while editing, but its row must stay reserved: the
/// chrome stack sizes the page top, so dropping the bar would pull the page
/// up by its height on every switch to read or source mode. The slot stays
/// mounted with a fixed height, and the page top never changes.
///
/// Empty, the slot draws nothing — no material, no separator, no hit area —
/// so the themed window background shows through and clicks over that strip
/// still reach the document.
final class FormattingBarSlot: NSView {
    private(set) var bar: NSView?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: FormattingBarMetrics.slotHeight).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Mounts the bar edge to edge in the reserved row, or clears the row
    /// when passed nil. The row keeps its height either way.
    func host(_ bar: NSView?) {
        guard self.bar !== bar else { return }
        self.bar?.removeFromSuperview()
        self.bar = bar
        guard let bar else { return }
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // An empty row is not chrome: leave the document underneath clickable.
        bar == nil ? nil : super.hitTest(point)
    }
}

@MainActor
enum EditorChromeLayout {
    static func install(in container: NSView, chrome: NSStackView, slot: FormattingBarSlot,
                        editor: NSView) {
        editor.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(editor)

        chrome.orientation = .vertical
        chrome.alignment = .width
        chrome.spacing = 0
        chrome.addArrangedSubview(slot)
        chrome.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(chrome)

        let chromeTop = chrome.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor)
        NSLayoutConstraint.activate([
            chromeTop,
            chrome.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            chrome.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            editor.topAnchor.constraint(equalTo: chrome.bottomAnchor),
            editor.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            editor.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}
