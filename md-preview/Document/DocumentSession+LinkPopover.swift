import Cocoa
import SwiftUI

extension DocumentSession {
    func showLinkEditor(at location: [String: Any]? = nil) {
        let editor = panes.editorViewController
        guard documentWindow.attachedSheet == nil else { return }
        linkPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        linkPopover = popover
        editor.fetchLinkSelection(at: location) { [weak self, weak editor] selection in
            guard let self, let editor, let selection, editor.view.window != nil,
                  self.canFormatMarkdown, self.linkPopover === popover else { return }
            let host = NSHostingController(rootView: LinkFormatPopover(text: selection.text, url: selection.href ?? "",
                file: self.currentFileURL, root: self.projectRootURL, headings: { [weak editor] target in
                    await editor?.linkHeadings(in: target) ?? []
                }, cancel: { [weak self, weak editor] in
                    self?.linkPopover?.close()
                    self?.linkPopover = nil
                    editor?.focusEditor()
                }, save: { [weak self, weak editor] text, url in
                    self?.linkPopover?.close()
                    self?.linkPopover = nil
                    editor?.insertLink(text: text, url: url, at: selection)
                }))
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            editor.showLinkPopover(popover, at: selection.rect)
        }
    }
}

private struct LinkFormatPopover: View {
    @State var text: String
    @State var url: String
    let file: URL?
    let root: URL?
    let headings: (URL) async -> [EditorOutline.Heading]
    @State private var matches: [URL] = []
    @State private var chosen: URL?
    @State private var sections: [EditorOutline.Heading] = []
    private enum Field { case text, address }
    @FocusState private var focused: Field?
    let cancel: () -> Void
    let save: (String, String) -> Void

    private var destination: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { EditorViewController.validLink(destination) }

    var body: some View {
        VStack(spacing: 10) {
            Text("Link").font(.system(size: 11)).foregroundStyle(.secondary)
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Text:").foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                    TextField("Display text (optional)", text: $text)
                        .focused($focused, equals: .text)
                        .accessibilityLabel("Display text")
                }
                GridRow {
                    Text("URL:").foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                    TextField("https://example.com", text: $url).accessibilityLabel("URL")
                        .focused($focused, equals: .address)
                }
            }
            .textFieldStyle(.plain)
            if let file {
                ForEach(matches, id: \.self) { target in
                    if let path = MarkdownAssetResolution.markdownPath(for: target, from: file) {
                        Button {
                            chosen = target
                            url = path
                            if text.isEmpty { text = target.deletingPathExtension().lastPathComponent }
                        } label: {
                            Text(verbatim: path.removingPercentEncoding ?? path)
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let chosen, !sections.isEmpty, let path = MarkdownAssetResolution.markdownPath(for: chosen, from: file) {
                    Menu(NSLocalizedString("Choose Heading", comment: "Local link target")) {
                        ForEach(sections, id: \.index) { heading in
                            Button { url = path + heading.anchorLink } label: { Text(verbatim: heading.text) }
                        }
                    }
                }
            }
            if !destination.isEmpty && !canSave {
                Text(NSLocalizedString("Enter an HTTP(S) URL, relative path or heading anchor.", comment: "Invalid link"))
                    .foregroundStyle(.red)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") { save(text, destination) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .font(.system(size: 13))
        .padding(16)
        .frame(width: 320)
        .onAppear { focused = text.isEmpty ? .text : .address }
        .task(id: chosen) {
            sections = []
            guard let chosen else { return }
            matches = []
            let result = await headings(chosen)
            if !Task.isCancelled { sections = result }
        }
        .task(id: destination) {
            matches = []
            guard let file else { return }
            if let chosen, let path = MarkdownAssetResolution.markdownPath(for: chosen, from: file),
               destination == path || destination.hasPrefix(path + "#") { return }
            chosen = nil
            guard !destination.isEmpty, !destination.contains(":"), !destination.contains("#") else { return }
            let query = destination.removingPercentEncoding ?? destination
            let snapshot = await ProjectFileIndex.shared.snapshot(for: root ?? file.deletingLastPathComponent())
            let search = Task { @concurrent in
                Array(snapshot.candidates.indices.lazy.compactMap { index -> URL? in
                    guard let target = snapshot.url(at: index),
                          let path = MarkdownAssetResolution.relativePath(from: file, to: target),
                          path.localizedCaseInsensitiveContains(query) else { return nil }
                    return target
                }.prefix(5))
            }
            let result = await search.value
            if !Task.isCancelled { matches = result }
        }
    }
}
