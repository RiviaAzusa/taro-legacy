//
//  EditorOverlayLayout.swift
//  md-preview
//
//  Positions floating chrome overlays (such as the find bar) over the
//  document canvas without altering the web view's constraints or frame.
//

import Cocoa

@MainActor
enum EditorOverlayLayout {
    static func installCanvas(_ canvas: NSView, in container: NSView) {
        canvas.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    /// Pins `overlay` along the top edge of `topAnchorView` above
    /// `referenceView` in `container`'s z-order. Toggling `overlay.isHidden`
    /// never resizes or shifts `topAnchorView`.
    static func pinFindOverlay(
        _ overlay: NSView,
        in container: NSView,
        above referenceView: NSView,
        topAnchorView: NSView
    ) {
        overlay.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(overlay, positioned: .above, relativeTo: referenceView)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: topAnchorView.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: topAnchorView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: topAnchorView.trailingAnchor),
        ])
    }
}
