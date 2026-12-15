import Cocoa
import os
import WebKit

final class EditorViewController: NSViewController, WKNavigationDelegate, NSMenuItemValidation {
    private let assetScheme = MarkdownAssetScheme()
    private let logger = Logger(subsystem: "dev.azusa.taro", category: "editor")
    private var webView: WKWebView!
    private var entryURL: URL?
    private var bundleNavigation: WKNavigation?
    private var pageGeneration = 0
    private var didRetryBundleLoad = false
    private var processRestartBudget = EditorProcessRestartBudget()
    private var needsDocumentLoad = false
    private var documentContent = EditorDocumentContent()
    var documentSnapshot: EditorDocumentSnapshot? { documentContent.snapshot }
    var pendingImageDestination: (() -> URL?)?
    private var sourceURL: URL?
    private var viewStateFileURL: URL?
    private var assetBase: URL?
    private var bridgeReady = false
    private var pendingReloadVersion: Int?
    private var queuedReloadEvents: [EditorBridgeEvent] = []
    private var revision = 0
    private var loadingOverlay: DocumentLoadingOverlayView?
    private var codeLanguagePopover: CodeLanguagePopoverController?
    private var imageSizePopover: ImageSizePopoverController?
    private var mermaidEditorSheet: MermaidEditorSheetController?
    private weak var findOverlay: NSView?
    private var loadError: NSTextField?
    private var imagePasteInProgress = false
    private var pasteHint: NSTextField?

    private var lastIssuedDocVersion = 0
    private(set) var docVersion = 0
    private(set) var hasLoadedDocument = false
    var canExportPDF: Bool {
        hasLoadedDocument && !canvas.isEmpty && !isComposing && pendingReloadVersion == nil
    }
    var recoveryCopy: EditorRecoveryCopy? {
        EditorRecoveryCopy(lastReceivedDraft: documentContent.draftMarkdown, isEditorLoaded: hasLoadedDocument,
                           recoveryFailed: loadError != nil)
    }
    /// Whether the page area shows the empty page instead of a document.
    private(set) var canvas = DocumentCanvasState()
    private var emptyStatePage: EmptyDocumentStateView?
    private(set) var isComposing = false
    private var compositionRevision = 0
    private(set) var mode = EditorMode.wysiwyg
    private(set) var sourceEntryMode = EditorMode.wysiwyg
    private(set) var headings: [EditorOutline.Heading] = []
    private(set) var activeHeadingIndex = -1
    private(set) var pageZoom = TextSizeSetting.currentZoom
    private(set) var scrollPosition: CGFloat = 0
    private(set) var readingPosition: ReadingPosition?
    private(set) var navigationBookmark: EditorBridgeEvent.Bookmark?
    var onDeparture: (() -> Void)?
    private var isRestoringScroll = false

    var onDocumentDetailsChange: (() -> Void)?
    var onFindResultChange: ((Int, FindResult) -> Void)?
    var onContentChange: ((Bool) -> Void)?
    var onDirtyChange: ((Bool) -> Void)?
    var onCompositionChange: ((Bool) -> Void)?
    var onSelectionChange: ((String) -> Void)?
    var onOutlineChange: ((EditorOutline) -> Void)?
    var onActiveHeadingChange: ((Int) -> Void)?
    var onModeChange: (() -> Void)?
    var onLoad: (() -> Void)?
    var onOpenMarkdownLink: ((URL, Bool) -> Void)?

    override func loadView() {
        let container = EditorSurfaceView()
        container.appearanceChanged = { [weak self] in self?.applyAppearance() }
        container.pasteImageShortcut = { [weak self] in
            guard let self, self.ownsFirstResponder, self.view.window?.attachedSheet == nil else { return false }
            return self.pasteImages(from: .general)
        }
        view = container

        let config = EditorWebConfiguration.make()
        config.setURLSchemeHandler(assetScheme, forURLScheme: MarkdownAssetScheme.scheme)
        let messages = EditorMessageHandler(owner: self)
        config.userContentController.add(messages, name: "taroEditor")
        config.userContentController.add(messages, name: "taroScroll")
        let canvasView = EditorWebView(frame: .zero, configuration: config)
        canvasView.registerForDraggedTypes(canvasView.registeredDraggedTypes + [.fileURL])
        canvasView.canDrop = { [weak self] in
            guard let self else { return false }
            return self.hasLoadedDocument && self.mode != .readonly && self.sourceURL != nil &&
                !self.isComposing && self.pendingReloadVersion == nil && !self.imagePasteInProgress
        }
        canvasView.locateDrop = { [weak self] point, completion in
            guard let self else { return }
            let version = self.docVersion
            let revision = self.revision
            self.call("return window.__taroEditor.dropTarget(x, y)", ["x": point.x, "y": point.y]) { [weak self] result in
                guard self?.docVersion == version, self?.revision == revision else { completion(nil); return }
                completion(EditorBridgeEvent.decode(result, as: EditorBridgeEvent.DropTarget.self))
            }
        }
        canvasView.insertDrop = { [weak self] drop, bookmark in
            guard let self, let file = self.sourceURL, self.pendingReloadVersion == nil,
                  bookmark.docVersion == self.docVersion, bookmark.mode == self.mode,
                  bookmark.contentRevision == self.documentContent.details?.contentRevision else { return }
            switch drop {
            case .images(let items):
                _ = self.insertImages(items, at: bookmark.arguments)
            case .link(let target):
                guard let href = MarkdownAssetResolution.markdownPath(for: target, from: file) else { return }
                let action = ["type": "insertLink", "href": href, "text": target.deletingPathExtension().lastPathComponent]
                self.call("return window.__taroEditor.applyAtBookmark(bookmark, action)",
                          ["bookmark": bookmark.arguments, "action": action])
            }
        }
        canvasView.buildMenu = { [weak self] menu, snapshot in
            self?.buildContextMenu(menu, snapshot: snapshot)
        }
        webView = canvasView
        container.editorView = webView
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        EditorOverlayLayout.installCanvas(webView, in: container)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        applyAppearance()
        refreshActiveHeading()
    }

    func installFindOverlay(_ overlay: NSView) {
        loadViewIfNeeded()
        if findOverlay === overlay { return }
        findOverlay?.removeFromSuperview()
        findOverlay = overlay
        EditorOverlayLayout.pinFindOverlay(
            overlay,
            in: view,
            above: emptyStatePage ?? webView,
            topAnchorView: webView
        )
    }

    func load(markdown: String, fileURL: URL?, mode: EditorMode) {
        persistScrollPosition()
        loadViewIfNeeded()
        hideEmptyStatePage()
        if documentContent.diskMarkdown == nil || sourceURL?.standardizedFileURL != fileURL?.standardizedFileURL {
            processRestartBudget = EditorProcessRestartBudget()
        }
        loadError?.removeFromSuperview()
        loadError = nil
        documentContent.diskMarkdown = markdown
        documentContent.draftMarkdown = nil
        setAssetBase(fileURL)
        sourceEntryMode = .wysiwyg
        self.mode = mode
        let saved = viewStateFileURL.flatMap { ViewStateStore.shared.document(for: $0) }
        scrollPosition = saved?.scrollY ?? 0
        readingPosition = saved?.position
        navigationBookmark = nil
        if !bridgeReady && bundleNavigation == nil { didRetryBundleLoad = false }
        queueDocumentLoad()
    }

    private func queueDocumentLoad() {
        invalidateDocument()
        needsDocumentLoad = documentContent.diskMarkdown != nil
        guard !processRestartBudget.isExhausted else { showLoadError(); return }
        if bridgeReady { loadPendingDocument() }
        else if bundleNavigation == nil { bootstrapBundle() }
    }

    private func issueDocVersion() -> Int {
        lastIssuedDocVersion += 1
        return lastIssuedDocVersion
    }

    private func invalidateDocument() {
        codeLanguagePopover?.close()
        codeLanguagePopover = nil
        imageSizePopover?.close()
        imageSizePopover = nil
        docVersion = issueDocVersion()
        documentContent.details = nil
        mermaidEditorSheet?.cancel(nil)
        pendingReloadVersion = nil
        queuedReloadEvents.removeAll()
        hasLoadedDocument = false
        isRestoringScroll = true
        isComposing = false
        headings = []
        activeHeadingIndex = -1
        onActiveHeadingChange?(-1)
        webView?.isHidden = true
        onModeChange?()
    }

    private func bootstrapBundle() {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "EditorBundle") else {
            showLoadError()
            return
        }
        entryURL = url
        bundleNavigation = webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    private func loadPendingDocument() {
        guard needsDocumentLoad, let markdown = documentContent.diskMarkdown else { return }
        needsDocumentLoad = false
        let savedView = viewStateFileURL.flatMap { ViewStateStore.shared.document(for: $0) }
        let request = EditorBridgeDocument(markdown: markdown, draftMarkdown: documentContent.draftMarkdown, fileURL: sourceURL,
                                           mode: mode, docVersion: docVersion,
                                           showSourceLineNumbers: SourceLineNumberSetting.current,
                                           defaultCodeWrap: SettingsModel.shared.wrapsCodeBlocksByDefault,
                                           codeWrapOverrides: savedView?.codeWrapOverrides,
                                           foldedHeadings: savedView?.foldedHeadings)
        applyAppearance()
        call("""
        const editor = window.__taroEditor;
        return { ...editor.loadDocument(request), details: editor.getDocumentDetails() };
        """, ["request": request.arguments]) { [weak self] result in
            guard let self, self.docVersion == request.docVersion else { return }
            guard let state = EditorBridgeEvent.decode(result, as: LoadedState.self),
                  state.docVersion == request.docVersion else {
                self.recoverBundle()
                return
            }
            self.didRetryBundleLoad = false
            self.hasLoadedDocument = true
            self.loadError?.removeFromSuperview()
            self.loadError = nil
            self.webView.isHidden = false
            if request.defaultCodeWrap != SettingsModel.shared.wrapsCodeBlocksByDefault {
                self.setDefaultCodeWrap(SettingsModel.shared.wrapsCodeBlocksByDefault)
            }
            if self.documentContent.details == nil {
                self.documentContent.details = state.details
                self.onDocumentDetailsChange?()
                self.onDirtyChange?(state.dirty)
            }
            self.applyMode(state.mode)
            self.onLoad?()
        }
    }

    func clearDocument() {
        persistScrollPosition()
        hideEmptyStatePage()
        loadError?.removeFromSuperview()
        loadError = nil
        documentContent.diskMarkdown = nil
        documentContent.draftMarkdown = nil
        needsDocumentLoad = false
        scrollPosition = 0
        setAssetBase(nil)
        invalidateDocument()
    }

    /// Shows the empty page in place of the document: the window keeps its
    /// folder but has nothing open. Any later `load` replaces it.
    func showEmptyStatePage(onNewDocument: @escaping () -> Void, onOpenDocument: @escaping () -> Void) {
        loadViewIfNeeded()
        let page: EmptyDocumentStateView
        if let emptyStatePage {
            page = emptyStatePage
        } else {
            page = EmptyDocumentStateView()
            page.translatesAutoresizingMaskIntoConstraints = false
            if let findOverlay {
                view.addSubview(page, positioned: .below, relativeTo: findOverlay)
            } else {
                view.addSubview(page, positioned: .above, relativeTo: webView)
            }
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: webView.topAnchor),
                page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                page.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            emptyStatePage = page
        }
        page.onNewDocument = onNewDocument
        page.onOpenDocument = onOpenDocument
        page.applyTheme()
        canvas.showEmptyPage()
        page.isHidden = false
    }

    func hideEmptyStatePage() {
        canvas.showDocument()
        emptyStatePage?.isHidden = true
    }

    func setLoading(_ loading: Bool) {
        if loading, loadingOverlay == nil, !hasLoadedDocument {
            let overlay = DocumentLoadingOverlayView()
            view.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                overlay.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
            loadingOverlay = overlay
        } else if !loading {
            loadingOverlay?.removeFromSuperview()
            loadingOverlay = nil
        }
    }

    private func showLoadError() {
        guard loadError == nil else { return }
        let label = NSTextField(labelWithString: NSLocalizedString("The Markdown editor could not load.", comment: "Editor load error"))
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        loadError = label
    }

    func setMode(_ mode: EditorMode) {
        guard hasLoadedDocument else { return }
        call("return window.__taroEditor.setMode(mode)", ["mode": mode.rawValue]) { [weak self] result in
            guard let self, let state = EditorBridgeEvent.decode(result, as: LoadedState.self),
                  state.docVersion == self.docVersion else { return }
            self.applyMode(state.mode)
            if state.mode != .readonly { self.focusEditor() }
        }
    }

    private func applyMode(_ mode: EditorMode) {
        if mode == .source && self.mode != .source { sourceEntryMode = self.mode }
        self.mode = mode
        if mode != .wysiwyg {
            codeLanguagePopover?.close()
            codeLanguagePopover = nil
            imageSizePopover?.close()
            imageSizePopover = nil
            mermaidEditorSheet?.cancel(nil)
        }
        onModeChange?()
    }

    var ownsFirstResponder: Bool {
        isViewLoaded && (view as? EditorSurfaceView)?.ownsEditorFocus == true
    }

    func returnFromSidebar() {
        guard hasLoadedDocument else { return }
        if mode == .readonly { view.window?.makeFirstResponder(webView) }
        else { focusEditor() }
    }

    func focusEditor() {
        guard hasLoadedDocument, !canvas.isEmpty, mode != .readonly else { return }
        view.window?.makeFirstResponder(webView)
        call("document.querySelector('#source:not([hidden]), #editor:not([hidden]) .tiptap')?.focus({ preventScroll: true })")
    }

    func fetchMarkdown(_ completion: @escaping (String?) -> Void) {
        fetchMarkdownSnapshot { snapshot in
            if case .ready(let markdown) = snapshot { completion(markdown) }
            else { completion(nil) }
        }
    }

    func fetchMarkdownSnapshot(_ completion: @escaping (EditorMarkdownSnapshot) -> Void) {
        guard hasLoadedDocument else { completion(.unavailable); return }
        let version = docVersion
        call("""
        const editor = window.__taroEditor;
        const state = editor.getState();
        if (state.docVersion !== version) return null;
        if (state.isComposing) return { composing: true };
        return { markdown: JSON.stringify(editor.getMarkdown()) };
        """, ["version": version]) { [weak self] result in
            guard self?.docVersion == version, let payload = result as? [String: Any] else {
                completion(.unavailable)
                return
            }
            if payload["composing"] as? Bool == true {
                completion(.composing)
                return
            }
            // Keep leading U+FEFF within a JSON string during the Foundation bridge.
            guard let json = payload["markdown"] as? String,
                  let markdown = try? JSONDecoder().decode(String.self, from: Data(json.utf8)) else {
                completion(.unavailable)
                return
            }
            completion(.ready(markdown))
        }
    }

    func fetchDirty(_ completion: @escaping (Bool?) -> Void) {
        let version = docVersion
        call("""
        const state = window.__taroEditor.getState();
        return state.docVersion !== version || state.isComposing ? null : state.dirty;
        """, ["version": version]) { [weak self] result in
            completion(self?.docVersion == version ? result as? Bool : nil)
        }
    }

    func markSaved(_ markdown: String, completion: @escaping (Bool) -> Void) {
        documentContent.markSaved(markdown)
        guard hasLoadedDocument else {
            if bridgeReady { queueDocumentLoad() }
            onDirtyChange?(documentContent.draftMarkdown != nil)
            completion(true)
            return
        }
        let version = docVersion
        call("return window.__taroEditor.markSaved(markdown, docVersion)", ["markdown": markdown, "docVersion": version]) { [weak self] result in
            completion(self?.docVersion == version && result as? Bool == true)
        }
    }

    func reloadDocument(markdown: String, completion: @escaping (EditorReloadResult) -> Void) {
        guard hasLoadedDocument, pendingReloadVersion == nil else { completion(.notReady); return }
        let expected = docVersion
        let next = issueDocVersion()
        let compositionRevision = compositionRevision
        pendingReloadVersion = next
        call("""
        const editor = window.__taroEditor;
        if (!editor) return { applied: false, reason: 'not-ready' };
        const result = editor.applyExternalReload(request);
        const source = document.getElementById('source');
        return result.applied
            ? { ...result, state: { ...editor.getState(), details: editor.getDocumentDetails() },
                outline: editor.getOutline(), scrollY: source.hidden ? window.scrollY : source.scrollTop }
            : result;
        """, ["request": ["markdown": markdown, "expectedDocVersion": expected, "docVersion": next]]) { [weak self] result in
            guard let self, self.docVersion == expected, self.pendingReloadVersion == next else {
                completion(.versionMismatch)
                return
            }
            self.pendingReloadVersion = nil
            defer { self.setDefaultCodeWrap(SettingsModel.shared.wrapsCodeBlocksByDefault) }
            let queuedEvents = self.queuedReloadEvents
            self.queuedReloadEvents.removeAll()
            guard let reload = EditorBridgeEvent.decode(result, as: ReloadReply.self) else {
                completion(.notReady)
                return
            }
            guard reload.applied else {
                let reason = reload.reason ?? .notReady
                if reason == .composing, self.compositionRevision == compositionRevision { self.isComposing = true }
                completion(reason)
                return
            }
            guard let state = reload.state, let outline = reload.outline, state.docVersion == next else {
                completion(.versionMismatch)
                return
            }
            self.docVersion = next
            if let y = reload.scrollY { self.scrollPosition = y }
            self.imageSizePopover?.close()
            self.activeHeadingIndex = -1
            self.onActiveHeadingChange?(-1)
            self.documentContent.diskMarkdown = markdown
            self.documentContent.draftMarkdown = nil
            self.documentContent.details = state.details
            self.onDocumentDetailsChange?()
            self.acceptOutline(outline)
            self.onSelectionChange?(state.selectionText)
            self.applyMode(state.mode)
            queuedEvents.forEach(self.receiveEvent)
            completion(.applied)
        }
    }

    private struct LoadedState: Decodable {
        let docVersion: Int
        let mode: EditorMode
        let dirty: Bool
        let selectionText: String
        let details: EditorDocumentDetails?
    }

    private struct ReloadReply: Decodable {
        let applied: Bool
        let reason: EditorReloadResult?
        let state: LoadedState?
        let outline: EditorOutline?
        let scrollY: Double?
    }

    private func setAssetBase(_ fileURL: URL?) {
        sourceURL = fileURL
        viewStateFileURL = fileURL.map { URL(fileURLWithPath: $0.persistedPath) }
        assetBase = fileURL?.deletingLastPathComponent()
        assetScheme.setBaseURL(assetBase)
    }

    func sourceFileURLDidChange(_ fileURL: URL) {
        setAssetBase(fileURL)
        if let assetBase, bridgeReady {
            call("window.__taroEditor.setAssetBaseUrl(base)", ["base": MarkdownAssetResolution.baseHref(forFolder: assetBase)])
        }
    }

    func setDefaultCodeWrap(_ enabled: Bool) {
        guard hasLoadedDocument, pendingReloadVersion == nil else { return }
        call("""
        const editor = window.__taroEditor;
        if (editor.getState().docVersion === version) editor.setDefaultCodeWrap(enabled);
        """, ["enabled": enabled, "version": docVersion])
    }

    func applyAppearance() {
        guard isViewLoaded else { return }
        let scheme: ThemeColorScheme = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        let colors = ThemeColorsSetting.current
        webView?.underPageBackgroundColor = colors.color(.windowBackground, scheme)
            ?? ThemeColorsSetting.defaultColor(.windowBackground, scheme)
        emptyStatePage?.applyTheme()
        guard bridgeReady else { return }
        let layout = ReaderLayoutSetting.current.editorCSS(font: .current, alignment: .current, fullWidth: ContentWidthSetting.current == .fullWidth)
        call("""
        document.getElementById('mdp-theme-overrides').textContent = themeCSS;
        document.getElementById('mdp-reader-layout').textContent = layoutCSS;
        window.__taroEditor.setTheme(scheme);
        window.__taroEditor.setZoom(zoom);
        window.__taroEditor.setLanguage(language);
        window.__taroEditor.setSourceLineNumbers(showSourceLineNumbers);
        """, ["themeCSS": colors.editorOverrideCSS, "layoutCSS": layout, "scheme": scheme.rawValue,
              "zoom": Double(pageZoom), "language": AppLanguageSetting.loadedLanguage(),
              "showSourceLineNumbers": SourceLineNumberSetting.current])
    }

    func setZoom(_ factor: CGFloat, persist: Bool) {
        pageZoom = factor
        if persist { TextSizeSetting.storeZoom(factor) }
        applyAppearance()
    }

    func find(_ query: String, beginsWith: Bool, queryID: Int) {
        runFind("editor.find(query, { beginsWith }, queryID)",
                arguments: ["query": query, "beginsWith": beginsWith, "queryID": queryID])
    }

    func finishFind(cancel: Bool) {
        runFind("editor.clearFind(cancel)", arguments: ["cancel": cancel])
    }

    func moveFind(backwards: Bool) {
        runFind(backwards ? "editor.findPrev()" : "editor.findNext()")
    }

    private func runFind(_ command: String, arguments: [String: Any] = [:]) {
        guard hasLoadedDocument else { return }
        call("""
        const editor = window.__taroEditor;
        if (editor.getState().docVersion === version) \(command);
        """, arguments.merging(["version": docVersion]) { _, version in version })
    }

    func exec(_ nativeCommand: String) {
        guard hasLoadedDocument, mode == .wysiwyg else { return }
        let (command, payload) = EditorCommandMapping.translate(nativeCommand)
        call("return window.__taroEditor.execCommand(command, payload)", ["command": command, "payload": payload]) { [weak self] _ in
            self?.focusEditor()
        }
    }

    struct LinkSelection {
        let bookmark: [String: Any]
        let text: String
        let href: String?
        let rect: EditorViewportRect?
        let revision: Int
    }

    func fetchLinkSelection(at location: [String: Any]?, _ completion: @escaping (LinkSelection?) -> Void) {
        let revision = revision
        let version = docVersion
        call("""
        const editor = window.__taroEditor;
        return editor.captureLinkSelection(location ?? undefined);
        """, ["location": (location as Any?) ?? NSNull()]) { [weak self] value in
            guard let self, self.docVersion == version, self.revision == revision,
                  let result = value as? [String: Any], let bookmark = result["bookmark"] as? [String: Any],
                  let text = result["text"] as? String else { completion(nil); return }
            completion(LinkSelection(bookmark: bookmark, text: text, href: result["href"] as? String,
                                     rect: EditorBridgeEvent.decode(result["rect"], as: EditorViewportRect.self),
                                     revision: revision))
        }
    }

    func showLinkPopover(_ popover: NSPopover, at rect: EditorViewportRect?) {
        let anchor = EditorViewportRect.linkAnchor(rect, in: webView.bounds, isFlipped: webView.isFlipped)
        popover.show(relativeTo: anchor, of: webView, preferredEdge: .maxY)
    }

    func linkHeadings(in file: URL) async -> [EditorOutline.Heading] {
        let version = docVersion
        let revision = revision
        let read = Task { @concurrent in try? String(contentsOf: file, encoding: .utf8) }
        guard let markdown = await read.value, !Task.isCancelled, self.docVersion == version,
              self.revision == revision else { return [] }
        return await withCheckedContinuation { continuation in
            call("return window.__taroEditor.linkHeadings(markdown)", ["markdown": markdown]) { [weak self] result in
                guard self?.docVersion == version, self?.revision == revision else {
                    continuation.resume(returning: [])
                    return
                }
                continuation.resume(returning: EditorBridgeEvent.decode(result, as: [EditorOutline.Heading].self) ?? [])
            }
        }
    }

    static func validLink(_ url: String) -> Bool {
        guard !url.contains(where: \.isNewline),
              let address = MarkdownLinkTarget.url(forHref: url, assetBase: nil) else { return false }
        switch address.scheme?.lowercased() {
        case "http", "https": return address.host?.isEmpty == false
        case MarkdownAssetResolution.scheme: return address.host?.isEmpty != false
        default: return false
        }
    }

    func insertLink(text: String, url: String, at selection: LinkSelection) {
        guard mode == .wysiwyg, revision == selection.revision, Self.validLink(url) else {
            NSSound.beep()
            return
        }
        var action = ["type": "insertLink", "href": url]
        if !text.isEmpty && text != selection.text { action["text"] = text }
        call("return window.__taroEditor.applyAtBookmark(bookmark, action)", ["bookmark": selection.bookmark, "action": action]) { value in
            if value as? Bool != true { NSSound.beep() }
        }
    }

    func pastePlainText(from pasteboard: NSPasteboard) -> Bool {
        guard hasLoadedDocument, mode == .wysiwyg else { return false }
        guard !isComposing, pendingReloadVersion == nil,
              let text = pasteboard.string(forType: .string), !text.isEmpty else {
            NSSound.beep()
            return true
        }
        call("return window.__taroEditor.pastePlainText(text, version)",
             ["text": text, "version": docVersion]) { value in
            if value as? Bool != true { NSSound.beep() }
        }
        return true
    }

    func pasteImages(from pasteboard: NSPasteboard, at location: [String: Any]? = nil) -> Bool {
        guard hasLoadedDocument, mode != .readonly,
              let items = PasteboardImageImporter.items(from: pasteboard) else { return false }
        return insertImages(items, at: location)
    }

    private func insertImages(_ items: [PasteboardImageImporter.Item], at location: [String: Any]?) -> Bool {
        guard let file = sourceURL ?? pendingImageDestination?() else {
            showPasteHint(NSLocalizedString("Save this document before pasting images.", comment: "Image paste requires a file"))
            return true
        }
        guard !imagePasteInProgress, !isComposing, pendingReloadVersion == nil else { return true }

        imagePasteInProgress = true
        let version = docVersion
        let revision = revision
        let mode = mode
        let folder = file.deletingLastPathComponent()
        let stillCurrent = { [weak self] in
            guard let self else { return false }
            return self.hasLoadedDocument && self.docVersion == version && self.revision == revision &&
                self.mode == mode && (self.sourceURL ?? self.pendingImageDestination?()) == file && !self.isComposing && self.pendingReloadVersion == nil
        }
        call("return savedBookmark ?? window.__taroEditor.captureSelectionBookmark()", ["savedBookmark": (location as Any?) ?? NSNull()]) { [weak self] value in
            guard let self else { return }
            guard stillCurrent(), let bookmark = value as? [String: Any],
                  bookmark["docVersion"] as? Int == version, bookmark["mode"] as? String == mode.rawValue else {
                self.imagePasteInProgress = false
                return
            }
            let images: [PastedImage]
            do {
                images = try items.map { try $0.image() }
            } catch {
                self.imagePasteInProgress = false
                self.showPasteHint(NSLocalizedString("The clipboard image could not be read.", comment: "Image paste read error"))
                return
            }
            FolderWriteAccess.withAccess(to: folder, presenting: self.view.window, {
                guard stillCurrent() else { throw CocoaError(.userCancelled) }
                return try AttachmentStoragePolicy.pastedImages.save(images, for: file)
            }, then: { urls in
                let paths = urls.compactMap { MarkdownAssetResolution.markdownPath(for: $0, from: file) }
                guard stillCurrent(), paths.count == urls.count, let first = paths.first else {
                    self.removeAttachments(urls, of: file)
                    self.imagePasteInProgress = false
                    return
                }
                let action: [String: Any] = ["type": "insertImage", "src": first, "alt": "",
                                             "additionalSources": Array(paths.dropFirst())]
                self.call("return window.__taroEditor.applyAtBookmark(bookmark, action)",
                          ["bookmark": bookmark, "action": action]) { result in
                    self.imagePasteInProgress = false
                    // A missing reply can also mean the insertion ran before the WebView reloaded.
                    if result as? Bool == false { self.removeAttachments(urls, of: file) }
                }
            }, cancel: { self.imagePasteInProgress = false })
        }
        return true
    }

    /// Deletes images that were saved but never inserted. Both this and the
    /// save happen inside a scoped access: for a folder reachable only through
    /// a bookmark, a delete after the release would fail silently.
    private func removeAttachments(_ urls: [URL], of file: URL) {
        FolderWriteAccess.withScopedAccess(to: file.deletingLastPathComponent()) {
            AttachmentStoragePolicy.remove(urls)
        }
    }

    func showPasteHint(_ message: String) {
        pasteHint?.removeFromSuperview()
        let label = NSTextField(labelWithString: message)
        label.backgroundColor = .windowBackgroundColor
        label.drawsBackground = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
        ])
        pasteHint = label
        NSAccessibility.post(element: view, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak label] in
            guard let label, self?.pasteHint === label else { return }
            label.removeFromSuperview()
            self?.pasteHint = nil
        }
    }

    func headingMenuTarget(at index: Int) -> HeadingMenuTarget? {
        guard let heading = headings.first(where: { $0.index == index }),
              let revision = documentContent.details?.contentRevision else { return nil }
        let version = docVersion
        return HeadingMenuTarget(heading: heading) { [weak self] in
            guard let self, self.hasLoadedDocument, self.docVersion == version,
                  self.documentContent.details?.contentRevision == revision else { return }
            self.call("""
            const editor = window.__taroEditor;
            if (editor.getState().docVersion !== version ||
                editor.getDocumentDetails().contentRevision !== revision ||
                editor.getOutline().items[index]?.id !== headingID) return null;
            return editor.getSectionMarkdown(index);
            """, ["version": version, "revision": revision, "index": index, "headingID": heading.id]) { [weak self] result in
                guard let self, self.docVersion == version, self.documentContent.details?.contentRevision == revision,
                      let section = result as? String else { return }
                ContextMenuPasteboard.copyText(section)
            }
        }
    }

    func locateProperty(_ key: String?, version: Int, revision: Int) {
        guard hasLoadedDocument, docVersion == version, !isComposing, pendingReloadVersion == nil,
              documentContent.details?.contentRevision == revision else { return }
        call("return window.__taroEditor.locateProperty(key, version, revision)",
             ["key": key as Any? ?? NSNull(), "version": version, "revision": revision]) { [weak self] result in
            guard let self, result as? Bool == true, self.docVersion == version,
                  self.documentContent.details?.contentRevision == revision else { return }
            self.view.window?.makeFirstResponder(self.webView)
        }
    }

    func scrollToHeading(_ index: Int) {
        call("return window.__taroEditor.scrollToHeading(index)", ["index": index])
    }

    func refreshActiveHeading() {
        guard hasLoadedDocument else { return }
        let version = docVersion
        call("""
        const editor = window.__taroEditor;
        return editor.getState().docVersion === version ? editor.getActiveHeading() : null;
        """, ["version": version]) { [weak self] result in
            guard let self, self.docVersion == version,
                  let index = result as? Int, index >= -1 else { return }
            self.activeHeadingIndex = index
            self.onActiveHeadingChange?(index)
        }
    }

    func scrollToAnchor(_ fragment: String) {
        if fragment.isEmpty {
            onDeparture?()
            restoreNavigationScroll(to: .position(0))
        } else {
            call("""
            const editor = window.__taroEditor;
            if (editor.getState().docVersion !== version) return;
            const index = editor.headingIndex(fragment);
            if (index >= 0) editor.scrollToHeading(index);
            """, ["version": docVersion, "fragment": fragment])
        }
    }

    func restoreNavigationScroll(to target: NavigationScrollTarget?) {
        var top = scrollPosition
        var position = readingPosition
        var bookmark: EditorBridgeEvent.Bookmark?
        var targetMode = mode
        var anchor = ""
        switch target {
        case .heading(let index):
            scrollToHeading(index)
            return
        case .anchor(let fragment):
            position = nil
            if fragment.isEmpty { top = 0 }
            else { anchor = fragment }
        case .position(let pixels):
            position = nil
            top = pixels
        case .history(let entry):
            position = entry.position
            top = entry.scrollPosition
            targetMode = entry.mode
            bookmark = entry.bookmark
        case nil:
            break
        }

        let version = docVersion
        let revision = documentContent.details?.contentRevision ?? -1
        isRestoringScroll = true
        readingPosition = position
        call("""
        const editor = window.__taroEditor;
        if (editor.getState().docVersion !== version || editor.getState().isComposing ||
            (revision >= 0 && editor.getDocumentDetails().contentRevision !== revision)) return null;
        if (editor.getState().mode !== targetMode) editor.setMode(targetMode);
        const index = anchor ? editor.headingIndex(anchor) : -1;
        if (index >= 0 && editor.scrollToHeading(index, 'instant')) {
            const source = document.getElementById('source');
            return source.hidden ? window.scrollY : source.scrollTop;
        }
        return editor.restoreReadingPosition(position, top, bookmark);
        """, ["version": version, "revision": revision, "top": Double(top), "anchor": anchor,
              "position": position?.arguments as Any? ?? NSNull(), "targetMode": targetMode.rawValue,
              "bookmark": bookmark?.arguments as Any? ?? NSNull()]) { [weak self] result in
            guard let self, self.docVersion == version else { return }
            self.isRestoringScroll = false
            if let y = result as? Double { self.scrollPosition = y }
        }
    }

    func persistScrollPosition() {
        guard hasLoadedDocument, !isRestoringScroll, let file = viewStateFileURL else { return }
        ViewStateStore.shared.updateDocument(for: file) {
            $0.scrollY = Double(scrollPosition)
            $0.position = readingPosition
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(mdScrollPreviousHeading(_:)), #selector(mdScrollNextHeading(_:)):
            let binding = ShortcutBinding(menuItem.keyEquivalent, menuItem.keyEquivalentModifierMask)
            return mode == .readonly || !binding.isParagraphMovement
        default:
            return true
        }
    }

    @objc func mdScrollPreviousHeading(_ sender: Any?) { moveHeading(backwards: true) }
    @objc func mdScrollNextHeading(_ sender: Any?) { moveHeading(backwards: false) }

    private func moveHeading(backwards: Bool) {
        call("return window.__taroEditor.moveHeading(backwards)", ["backwards": backwards])
    }

    private func acceptOutline(_ outline: EditorOutline) {
        headings = outline.items
        onOutlineChange?(outline)
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === webView else { return }
        if message.name == "taroScroll" {
            if hasLoadedDocument, !isRestoringScroll,
               let update = EditorBridgeEvent.decode(message.body, as: EditorScrollUpdate.self),
               update.docVersion == docVersion, update.scrollY.isFinite {
                readingPosition = update.position
                if let departure = update.departure {
                    navigationBookmark = departure
                    scrollPosition = max(0, update.scrollY)
                    onDeparture?()
                    return
                }
                scrollPosition = max(0, update.scrollY)
                persistScrollPosition()
            }
            return
        }
        guard let event = EditorBridgeEvent.decode(message.body, as: EditorBridgeEvent.self) else { return }
        if let pendingReloadVersion, event.payload.docVersion == pendingReloadVersion {
            queuedReloadEvents.append(event)
        } else {
            receiveEvent(event)
        }
    }

    private func receiveEvent(_ event: EditorBridgeEvent) {
        guard event.applies(to: docVersion) else { return }
        let payload = event.payload
        switch event.type {
        case .contextMenu:
            (webView as? EditorWebView)?.snapshot = payload
        case .ready:
            guard !bridgeReady, !processRestartBudget.isExhausted else { return }
            bridgeReady = true
            loadPendingDocument()
        case .dirtyChanged:
            if let dirty = payload.dirty { onDirtyChange?(dirty) }
        case .contentChanged:
            guard let dirty = payload.dirty, documentContent.acceptEdit(payload) else { return }
            revision += 1
            onContentChange?(dirty)
        case .saveConfirmed:
            guard let dirty = payload.dirty else { return }
            documentContent.draftMarkdown = dirty ? payload.markdown : nil
        case .findResultChanged:
            if let update = event.findUpdate { onFindResultChange?(update.queryID, update.result) }
        case .compositionChanged:
            guard let isComposing = payload.isComposing else { return }
            compositionRevision += 1
            self.isComposing = isComposing
            onCompositionChange?(isComposing)
        case .selectionChanged:
            navigationBookmark = payload.bookmark
            onSelectionChange?(payload.selectionText ?? "")
        case .outlineChanged:
            guard let items = payload.items else { return }
            acceptOutline(EditorOutline(docVersion: docVersion, items: items))
        case .activeHeadingChanged:
            guard let index = payload.index, index >= -1 else { return }
            activeHeadingIndex = index
            onActiveHeadingChange?(index)
        case .modeChanged:
            if let details = payload.details, details.contentRevision >= (documentContent.details?.contentRevision ?? -1) {
                documentContent.details = details
                onDocumentDetailsChange?()
            }
            if let mode = payload.mode { applyMode(mode) }
        case .linkClicked:
            if let href = payload.href {
                openLink(href, resolvedHref: payload.resolvedHref, openInNewTab: payload.openInNewTab ?? false)
            }
        case .headingClicked:
            guard let target = event.nodeTarget(for: .heading), let level = payload.level,
                  let rect = payload.rect, canEditHeading(target) else { return }
            let context = ContextMenuContext(surface: .editorCanvas, editorMode: .richText)
            let items = ContextMenuBlueprint.headingItems(current: level)
            let menu = AppKitContextMenuBuilder.menu(.init(sections: [items]), in: context) { [weak self] id in
                guard let self, self.canEditHeading(target),
                      let level = ContextMenuItemID.headings.firstIndex(of: id) else { return }
                self.apply(at: target, values: ["level": level])
            }
            let anchor = rect.appKitRect(viewHeight: webView.bounds.height, isFlipped: webView.isFlipped)
            menu.popUp(positioning: nil, at: NSPoint(x: anchor.maxX, y: anchor.midY), in: webView)
            focusEditor()
        case .codeLanguageClicked:
            guard mode == .wysiwyg, let target = event.nodeTarget(for: .codeBlock), let language = payload.language,
                  let rect = payload.rect else { return }
            showCodeLanguagePopover(target: target, language: language, viewportRect: rect)
        case .imageSizeClicked:
            guard mode == .wysiwyg, let target = event.nodeTarget(for: .image), let rect = payload.rect,
                  let naturalWidth = payload.naturalWidth else { return }
            showImageSizePopover(target: target, width: payload.width, naturalWidth: naturalWidth, viewportRect: rect)
        case .mermaidEditClicked:
            guard mode == .wysiwyg, let target = event.nodeTarget(for: .mermaid), let source = payload.source else { return }
            showMermaidEditor(target: target, source: source)
        case .foldedHeadingsChanged:
            guard let file = viewStateFileURL, let keys = payload.keys else { return }
            ViewStateStore.shared.updateDocument(for: file) { $0.foldedHeadings = keys }
        case .codeWrapChanged:
            guard let file = viewStateFileURL, let overrides = payload.overrides else { return }
            ViewStateStore.shared.updateDocument(for: file) { $0.codeWrapOverrides = overrides }
        case .copyCode:
            guard mode != .source else { return }
            event.copyCode(to: .general)
        case .copyImage:
            guard mode != .source else { return }
            event.copyImage(to: .general)
        case .contentError:
            logger.error("TipTap returned to source mode: \(payload.message ?? "Unknown error", privacy: .private)")
        }
    }

    private func canEditHeading(_ target: EditorNodeTarget) -> Bool {
        hasLoadedDocument && pendingReloadVersion == nil && webView.window != nil &&
            target.canEditHeading(mode: mode, version: docVersion, revision: documentContent.details?.contentRevision,
                                  composing: isComposing)
    }

    private func showCodeLanguagePopover(target: EditorNodeTarget, language: String, viewportRect: EditorViewportRect) {
        codeLanguagePopover?.close()
        codeLanguagePopover = nil
        let picker = CodeLanguagePopoverController()
        let anchor = viewportRect.appKitRect(viewHeight: webView.bounds.height, isFlipped: webView.isFlipped)
        picker.onSelect = { [weak self] language in
            self?.apply(at: target, values: ["language": language])
        }
        picker.onClose = { [weak self, weak picker] in
            guard let self else { return }
            if self.codeLanguagePopover === picker { self.codeLanguagePopover = nil }
            self.focusEditor()
        }
        codeLanguagePopover = picker
        picker.show(relativeTo: anchor, of: webView, language: language)
    }

    private func apply(at target: EditorNodeTarget, values: [String: Any]) {
        guard hasLoadedDocument, mode == .wysiwyg, docVersion == target.docVersion,
              pendingReloadVersion == nil else { return }
        var action = values
        action["kind"] = target.kind.rawValue
        call("return window.__taroEditor.applyAtNodeTarget(target, action)",
             ["target": target.arguments, "action": action]) { [weak self] result in
            guard self?.docVersion == target.docVersion else { return }
            if result as? Bool != true { NSSound.beep() }
        }
    }

    private func showImageSizePopover(target: EditorNodeTarget, width: Int?, naturalWidth: Int, viewportRect: EditorViewportRect) {
        guard hasLoadedDocument, webView.window != nil, pendingReloadVersion == nil else { return }
        codeLanguagePopover?.close()
        imageSizePopover?.close()
        let picker = ImageSizePopoverController(width: width, naturalWidth: naturalWidth)
        let anchor = viewportRect.appKitRect(viewHeight: webView.bounds.height, isFlipped: webView.isFlipped)
        picker.onApply = { [weak self] width in
            self?.apply(at: target, values: ["width": width.map { $0 as Any } ?? NSNull()])
        }
        picker.onClose = { [weak self, weak picker] in
            guard let self, self.imageSizePopover === picker else { return }
            self.imageSizePopover = nil
            self.focusEditor()
        }
        imageSizePopover = picker
        picker.show(relativeTo: anchor, of: webView)
    }

    private func showMermaidEditor(target: EditorNodeTarget, source: String) {
        guard hasLoadedDocument, mermaidEditorSheet == nil,
              let parent = view.window, parent.attachedSheet == nil else { return }
        codeLanguagePopover?.close()
        let sheet = MermaidEditorSheetController(source: source)
        sheet.onClose = { [weak self] updatedSource in
            guard let self else { return }
            self.mermaidEditorSheet = nil
            guard self.hasLoadedDocument, self.mode == .wysiwyg else { return }
            self.focusEditor()
            guard let updatedSource else { return }
            self.apply(at: target, values: ["source": updatedSource])
        }
        mermaidEditorSheet = sheet
        sheet.show(for: parent)
    }

    private func openLink(_ href: String, resolvedHref: String?, openInNewTab: Bool) {
        guard let target = EditorBridgeEvent.linkTarget(href: href, resolvedHref: resolvedHref, assetBase: assetBase) else { return }
        switch target {
        case .fragment(let fragment): scrollToAnchor(fragment)
        case .markdownFile(let url): onOpenMarkdownLink?(url, openInNewTab)
        case .external(let url): NSWorkspace.shared.open(url)
        case .file: break
        }
    }

    private func call(_ script: String, _ arguments: [String: Any] = [:], completion: ((Any?) -> Void)? = nil) {
        guard bridgeReady else { completion?(nil); return }
        let pageGeneration = pageGeneration
        webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
            guard self?.pageGeneration == pageGeneration else { completion?(nil); return }
            switch result {
            case .success(let value): completion?(value)
            case .failure(let error):
                self?.logger.error("Editor bridge call failed: \(error.localizedDescription, privacy: .private)")
                completion?(nil)
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.targetFrame?.isMainFrame == true && action.request.url == entryURL ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        recoverFailedNavigation(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        recoverFailedNavigation(navigation, error: error)
    }

    private func recoverFailedNavigation(_ navigation: WKNavigation?, error: Error) {
        guard let navigation, navigation === bundleNavigation else { return }
        logger.error("Failed to load editor bundle: \(error.localizedDescription, privacy: .private)")
        recoverBundle()
    }

    private func recoverBundle(afterProcessTermination: Bool = false) {
        pageGeneration += 1
        bridgeReady = false
        bundleNavigation = nil
        invalidateDocument()
        needsDocumentLoad = documentContent.diskMarkdown != nil
        guard needsDocumentLoad else { return }
        guard !processRestartBudget.isExhausted else { showLoadError(); return }
        if afterProcessTermination {
            guard processRestartBudget.allowRestart() else { showLoadError(); return }
        } else {
            guard !didRetryBundleLoad else { showLoadError(); return }
            didRetryBundleLoad = true
        }
        bootstrapBundle()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        recoverBundle(afterProcessTermination: true)
    }
}

private final class EditorMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: EditorViewController?

    init(owner: EditorViewController) { self.owner = owner }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}

extension EditorViewController {
    private func buildContextMenu(_ menu: NSMenu, snapshot: EditorBridgeEvent.Payload) {
        guard let window = view.window?.windowController as? DocumentWindowController,
              let bookmark = snapshot.bookmark, bookmark.docVersion == docVersion,
              bookmark.mode == mode, hasLoadedDocument, pendingReloadVersion == nil else { return }
        let file = sourceURL
        let image = snapshot.src.flatMap { MarkdownLinkTarget.url(forHref: $0, assetBase: assetBase) }
        let local = snapshot.localImage == true ? image.flatMap(MarkdownAssetResolution.fileURL(for:)) : nil
        let link = snapshot.href.flatMap {
            EditorBridgeEvent.linkTarget(href: $0, resolvedHref: snapshot.resolvedHref, assetBase: assetBase)
        }
        let localMarkdown: Bool
        if case .markdownFile = link { localMarkdown = snapshot.localMarkdown == true } else { localMarkdown = false }
        let selected = snapshot.selectionText?.isEmpty == false
        let external = !selected && snapshot.hit == .canvas ? file.flatMap { window.contextMenuEditorItems(for: $0).first } : nil
        let context = ContextMenuContext(surface: .editorCanvas, fileURL: file, hasExternalEditor: external?.isEnabled == true,
                                         editorMode: mode == .source ? .markdownSource : mode == .readonly ? .readOnly : .richText,
                                         hasSelection: selected, hitTarget: snapshot.hit, docVersion: docVersion)
        let blueprint = ContextMenuBlueprint.editor(context, localMarkdown: localMarkdown, localImage: local != nil,
                                                    linked: snapshot.href != nil, inTable: snapshot.cellBookmark != nil,
                                                    wrapping: snapshot.wrapping == true)
        let revision = revision
        let built = AppKitContextMenuBuilder.menu(blueprint, in: context, override: { id in
            if id == .openWithExternalEditor { return external }
            guard id == .editMode else { return nil }
            let item = NSMenuItem(title: NSLocalizedString("Editing Mode", comment: "Context menu"), action: nil, keyEquivalent: "")
            item.submenu = EditorModeMenu.make(current: self.mode, isEnabled: window.canChangeEditorMode,
                                               target: window, action: #selector(window.selectEditorMode(_:)))
            return item
        }) { [weak self, weak window] id in
            guard let self, let window, self.docVersion == bookmark.docVersion, self.mode == bookmark.mode,
                  self.revision == revision, self.pendingReloadVersion == nil, self.hasLoadedDocument else { return }
            switch id {
            case .openLink, .openInNewTab:
                self.openLink(snapshot.href ?? "", resolvedHref: snapshot.resolvedHref, openInNewTab: id == .openInNewTab)
            case .copyLinkAddress: ContextMenuPasteboard.copyText(snapshot.href ?? "")
            case .copyImagePath: ContextMenuPasteboard.copyText(local?.path ?? snapshot.src ?? "")
            case .copyImage:
                if let image, let resource = MarkdownAssetResolution.servableFile(for: image),
                   let bitmap = NSImage(contentsOf: resource.url) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([bitmap])
                } else {
                    self.nodeAction("copyImage", snapshot.target)
                }
            case .copyPath:
                if let file { ContextMenuPasteboard.copyPath(of: file) }
            case .showInFinder:
                if let url = local ?? file { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            case .copyMermaidSource, .copyCode: ContextMenuPasteboard.copyText(snapshot.text ?? "")
            case .copyMermaidAsImage: self.nodeAction("copyDiagram", snapshot.target)
            case .toggleCodeWrapping: self.nodeAction("wrap", snapshot.target)
            case .deleteImage, .deleteCodeBlock, .deleteMermaid: self.nodeAction("delete", snapshot.target)
            case .adjustImageSize, .changeCodeLanguage, .editMermaid: self.nodeAction("edit", snapshot.target)
            case .findSelection: window.selected?.findSelection(snapshot.selectionText ?? "")
            case .addLink, .editLink, .insertLink:
                window.selected?.showLinkEditor(at: bookmark.arguments)
            case .copyAsPlainText: ContextMenuPasteboard.copyText(snapshot.selectionText ?? "")
            case .copy where snapshot.hit == .mermaid: ContextMenuPasteboard.copyText(snapshot.selectionText ?? "")
            case .copy, .cut:
                guard let text = snapshot.markdown, !text.isEmpty else { return }
                ContextMenuPasteboard.copyText(text)
                if id == .cut { self.applyMenuAction(["type": "cut"], snapshot.cellBookmark ?? bookmark) }
            case .paste, .pasteAsPlainText:
                let board = NSPasteboard.general
                if id == .paste && self.pasteImages(from: board, at: bookmark.arguments) { return }
                let text = board.string(forType: .string) ?? ""
                let html = id == .paste && self.mode == .wysiwyg ? board.string(forType: .html) ?? "" : ""
                guard !text.isEmpty || !html.isEmpty else { return }
                self.applyMenuAction(["type": "paste", "text": text, "html": html, "literal": id == .pasteAsPlainText], bookmark)
            case .selectAll: self.applyMenuAction(["type": "selectAll"], bookmark)
            default:
                guard let command = id.editorCommand else { return }
                let (name, payload) = EditorCommandMapping.translate(command)
                self.applyMenuAction(["type": "command", "command": name, "payload": payload], bookmark)
            }
        }
        let items = built.items
        built.removeAllItems()
        for item in items { menu.addItem(item) }
    }

    private func applyMenuAction(_ action: [String: Any], _ bookmark: EditorBridgeEvent.Bookmark) {
        call("return window.__taroEditor.applyAtBookmark(bookmark, action)",
             ["bookmark": bookmark.arguments, "action": action])
    }

    private func nodeAction(_ action: String, _ target: EditorNodeTarget?) {
        guard let target, target.docVersion == docVersion else { return }
        call("return window.__taroEditor.performNodeAction(target, action)",
             ["target": target.arguments, "action": action])
    }
}
