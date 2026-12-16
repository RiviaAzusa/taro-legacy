import SwiftUI
import UniformTypeIdentifiers

extension DocumentWindowController {
    var canExportPDF: Bool {
        !exportingPDF && selected?.panes.editorViewController.canExportPDF == true
    }

    func makeExportPDFItem() -> NSToolbarItem {
        let label = L("Export as PDF…")
        let item = NSToolbarItem(itemIdentifier: .exportPDF)
        let image = NSImage(systemSymbolName: "arrow.down.doc", accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: self, action: #selector(exportPDF(_:)))
        button.setButtonType(.momentaryPushIn)
        button.isBordered = true
        button.toolTip = label
        button.isEnabled = canExportPDF
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.view = button
        item.target = self
        item.action = #selector(exportPDF(_:))
        return item
    }

    private var exportItem: NSToolbarItem? {
        window?.toolbar?.items.first { $0.itemIdentifier == .exportPDF }
    }

    func updateExportPDFItem() {
        exportItem?.isEnabled = canExportPDF
        (exportItem?.view as? NSButton)?.isEnabled = canExportPDF
    }

    @objc func exportPDF(_ sender: Any?) {
        if let popover = exportPopover, popover.isShown {
            popover.close()
            return
        }
        guard canExportPDF, documentWindow.attachedSheet == nil, let session = selected,
              let content = documentWindow.contentView else {
            NSSound.beep()
            return
        }
        let version = session.panes.editorViewController.docVersion
        let host = NSHostingController(rootView: PDFExportPopoverView { [weak self, weak session] options in
            self?.exportPopover?.close()
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session, self.selected === session,
                      session.panes.editorViewController.docVersion == version, self.canExportPDF else { return }
                self.choosePDFDestination(session, options: options)
            }
        })
        host.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = host
        popover.delegate = self
        exportPopover = popover
        if let toolbar = documentWindow.toolbar, toolbar.isVisible,
           let button = toolbar.visibleItems?.first(where: { $0.itemIdentifier == .exportPDF })?.view,
           button.window != nil, !button.isHiddenOrHasHiddenAncestor {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        } else {
            let y = content.isFlipped ? content.bounds.minY : content.bounds.maxY
            let anchor = NSRect(x: content.bounds.midX, y: y, width: 1, height: 1)
            popover.show(relativeTo: anchor, of: content, preferredEdge: .maxY)
        }
        exportEscapeMonitor.start { [weak popover] in
            guard let popover, popover.isShown else { return false }
            popover.close()
            return true
        }
    }

    private func choosePDFDestination(_ session: DocumentSession, options: PDFExportOptions) {
        let source = session.currentFileURL
        let title = source?.deletingPathExtension().lastPathComponent ?? documentWindow.title
        let editor = session.panes.editorViewController
        let version = editor.docVersion
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = source?.deletingLastPathComponent()
        panel.nameFieldStringValue = title + ".pdf"
        exportingPDF = true
        Task { @MainActor in
            defer { exportingPDF = false }
            guard await panel.beginSheetModal(for: documentWindow) == .OK, let destination = panel.url else { return }
            guard selected === session, editor.docVersion == version, session.currentFileURL == source,
                  editor.canExportPDF else { NSSound.beep(); return }
            let revision = session.editorChangeRevision
            let snapshot = await withCheckedContinuation { continuation in
                editor.fetchMarkdownSnapshot { continuation.resume(returning: $0) }
            }
            guard case .ready(let markdown) = snapshot, selected === session, editor.docVersion == version,
                  session.editorChangeRevision == revision,
                  session.currentFileURL == source, editor.canExportPDF else { NSSound.beep(); return }
            let dark = editor.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            do {
                let data = try await PDFExporter.render(markdown: markdown, title: title, sourceURL: source,
                                                       options: options, scheme: dark ? .dark : .light)
                try data.write(to: destination, options: .atomic)
            } catch {
                guard let window, window.isVisible else { return }
                let alert = NSAlert()
                alert.messageText = L("Could not export PDF")
                alert.informativeText = error.localizedDescription
                _ = await alert.beginSheetModal(for: window)
            }
        }
    }
}
