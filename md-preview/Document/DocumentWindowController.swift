//
//  DocumentWindowController.swift
//  md-preview
//
//  Created by Fauzaan on 4/28/26.
//

import Cocoa
import UniformTypeIdentifiers


// `NSMenuItemValidation` is load-bearing, not tidiness. `validateMenuItem` is only
// reachable from AppKit through an @objc entry point, and `NSWindowController` has
// no such method to override, so without this conformance the implementation below
// is never called: no menu item ever gets its state, and the failure is silent.
final class DocumentWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSSharingServicePickerToolbarItemDelegate, NSSearchFieldDelegate, NSMenuDelegate, NSMenuItemValidation, NSToolbarItemValidation, NSPopoverDelegate {

    var fileSearchPalette: FileSearchPanelController?

    enum NavigationIntent {
        case normal
        case back
        case forward
    }

    enum EditedMarkdownSaveResult {
        case saved
        case reloaded(String)
        case cancelled
    }

    enum UnsavedEditResolution {
        case save
        case discard
        case cancel
    }

    struct HistoryEntry {
        let url: URL
        let scrollPosition: CGFloat
        let position: ReadingPosition?
        let bookmark: EditorBridgeEvent.Bookmark?
        let mode: EditorMode
    }

    var currentFileURL: URL? { reloadSession.fileURL }
    var currentMarkdown: String? { reloadSession.diskMarkdown }
    var liveDocumentSnapshot: EditorDocumentSnapshot? {
        mainSplit?.editorViewController.documentSnapshot
            ?? currentMarkdown.map { EditorDocumentSnapshot(markdown: $0, details: nil) }
    }
    var reloadSession = DocumentReloadSession()
    var backHistory: [HistoryEntry] = []
    var forwardHistory: [HistoryEntry] = []
    weak var navigationItem: NSToolbarItemGroup?
    var fileWatcher: FileWatcher?
    private let fullscreenToolbarTheme = FullscreenToolbarTheme()
    private var chromeAppearanceObservation: NSKeyValueObservation?
    weak var lastTabResponder: NSView?
    let sessionID = UUID()
    var tabs = DocumentTabGroup()
    var isInspectorToggleSelected = false
    weak var openActionsItem: NSMenuToolbarItem?
    weak var openWithItem: NSMenuToolbarItem?
    weak var openInLLMItem: NSMenuToolbarItem?
    weak var inspectorButton: NSButton?
    weak var alwaysOnTopButton: NSButton?
    weak var editorModeItem: NSToolbarItem?
    weak var editorModeButton: EditorModeButton?
    var shouldFocusEditor = false
    var editorChangeRevision = 0
    // Coalesces keystrokes into periodic inspector updates.
    var pendingInspectorRefresh: DispatchWorkItem?
    var pendingInspectorComputation: DispatchWorkItem?
    // Serial execution avoids concurrent full-document parses of rapid edits.
    let inspectorComputationQueue = DispatchQueue(label: "MarkdownPreview.inspectorComputation",
                                                  qos: .userInitiated)
    static let inspectorRefreshInterval: TimeInterval = 0.10
    var pendingNewDocument: PendingNewDocument?
    var isEditorCommitInFlight = false
    var isResolvingDocumentExit = false
    var pendingDocumentExitCompletions: [(Bool) -> Void] = []
    var pendingEditorCommitRequested = false
    var pendingCommitCompletions: [(EditorCommitOutcome) -> Void] = []
    /// The file read that may show the sidebar's loading spinner, the
    /// newest read's request ID, and the delayed work that shows it. See
    /// `scheduleFileLoadIndicator(for:)`.
    var fileLoadIndicatorURL: URL?
    var fileLoadIndicatorRequestID: UUID?
    var fileLoadIndicatorWork: DispatchWorkItem?
    var navigationRequestID: UUID?
    var autoSaveTimer: Timer?
    var autoSaveTimerID: UUID?
    var isPerformingAutomaticSave = false
    var autoSaveSession = AutoSaveSession()
    var saveFeedback = DocumentSaveFeedback() {
        didSet { updateWindowSubtitle() }
    }
    /// Drives the native titlebar subtitle while the editor contains changes
    /// that have not yet been written successfully.
    var hasUnsavedEditorChanges = false {
        didSet {
            guard oldValue != hasUnsavedEditorChanges else { return }
            if hasUnsavedEditorChanges {
                startAutoSaveTimerIfNeeded()
            } else {
                autoSaveSession = AutoSaveSession()
                if !isEditorCommitInFlight { stopAutoSaveTimer() }
            }
            documentWindow.isDocumentEdited = hasUnsavedEditorChanges
            tabs.refresh()
            updateWindowSubtitle()
        }
    }
    weak var editBar: NSView?
    weak var copyItem: NSToolbarItem?
    var copyFeedbackWork: DispatchWorkItem?
    /// The Themes & Settings popover while it is on screen.
    var themesPopover: NSPopover?
    var formattingPopover: NSPopover?
    /// Armed only while the themes popover is open.
    let themesPopoverEscapeMonitor = EscapeKeyMonitor()
    weak var searchField: NSSearchField?
    /// The Table of Contents / Project Navigator picker in the toolbar.
    var sidebarModeItem: NSToolbarItemGroup?
    /// The original position and spacer while sidebar-only items are removed.
    var collapsedSidebarModePlacement: SidebarToolbarItemOrder.Placement?
    var sidebarToolbarSyncInProgress = false
    var toolbarItemOrderPersistenceReady = false
    var toolbarPreferenceObservations: [NSKeyValueObservation] = []
    /// Timestamp of the last click handled by the sidebar mode picker.
    var sidebarToolbarHandledEventTimestamp: TimeInterval?
    var findBar: FindBar?
    /// Toolbar menus are filled when they open (`menuNeedsUpdate`), keyed
    /// by menu identity, so building them — app icons included — never
    /// shares the launch turn with the first frame.
    var deferredToolbarMenuBuilders: [ObjectIdentifier: () -> NSMenu] = [:]
    private(set) var isToolbarAttached = false
    /// Container for the find bar. Pinned as an overlay over the top of the
    /// web view below the formatting slot, so showing it never pushes the tab
    /// bar or reflows the document. Mounted on first search and toggled via
    /// isHidden.
    weak var findBarOverlay: NSView?
    var searchMode: SearchMode = .contains
    var pendingFindWork: DispatchWorkItem?
    /// The query of the last find, run or pending. The search field sends
    /// its action again when focus moves in or out of it, and a repeat of
    /// the same query would advance to the next match.
    var lastFindQuery = ""
    var appliedFind = DocumentFindQuery()
    static let findDebounceDelay: TimeInterval = 0.10

    var documentWindow: NSWindow {
        guard let window else {
            fatalError("DocumentWindowController accessed before its window was loaded")
        }
        return window
    }

    var markdownDocument: MarkdownDocument? {
        document as? MarkdownDocument
    }

    init() {
        let signpost = LaunchSignposts.begin("makeWindow")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Taro"
        window.animationBehavior = .default
        window.allowsToolTipsWhenApplicationIsInactive = false
        super.init(window: window)
        setupWindow()
        LaunchSignposts.end(signpost)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupWindow() {
        documentWindow.styleMask.insert(.fullSizeContentView)
        // Declared explicitly rather than left to AppKit's implicit default,
        // because Always on Top raises the window above the normal level and a
        // window that has not stated its full-screen capability is the first
        // thing AppKit stops offering Enter Full Screen to.
        documentWindow.collectionBehavior.insert(.fullScreenPrimary)
        applyAlwaysOnTopLevel(isFullScreen: false)
        documentWindow.delegate = self
        documentWindow.tabbingMode = .disallowed
        let split = MainSplitViewController()
        split.onSelectFile = { [weak self] url in
            self?.present(url: url, intent: .normal, focusEditor: false)
        }
        split.onSelectPendingDocument = { [weak self] id in
            self?.showPendingDocument(id)
        }
        split.editorViewController.onDeparture = { [weak self] in
            guard let self, let url = self.currentFileURL else { return }
            _ = self.commitNavigation(to: url, intent: .normal)
        }
        split.onOpenMarkdownLink = { [weak self] url, openInNewTab in
            if openInNewTab || self?.tabID.isPinned == true {
                self?.openInNewTab(url)
            } else if SettingsModel.shared.opensMarkdownLinksInNewWindows {
                self?.openInNewWindow(url)
            } else {
                self?.present(url: url)
            }
        }
        documentWindow.contentViewController = DocumentContentController(split: split)
        documentWindow.setContentSize(NSSize(width: 1100, height: 720))
        documentWindow.center()
        documentWindow.setFrameAutosaveName("MainWindow")
        applyChromeTheme(refreshBackground: true)
        observeWindowAppearance()
    }

    func prepareForTabSwitch() {
        chromeAppearanceObservation = nil
        fullscreenToolbarTheme.restore()
    }

    func observeWindowAppearance() {
        chromeAppearanceObservation = documentWindow.observe(\.effectiveAppearance) { [weak self] _, _ in
            // Let AppKit propagate inherited appearance to the other tabs first.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.chromeAppearanceObservation != nil else { return }
                self.applyChromeTheme()
            }
        }
    }

    /// The toolbar is attached by `display(markdown:fileURL:)`, after the
    /// document's render has been handed to WebKit, so the ~100 ms of item
    /// construction overlaps the web process starting up instead of
    /// preceding it. It also runs with `currentFileURL` set, so the Open
    /// item resolves its default app once instead of twice.
    func attachToolbarIfNeeded() {
        guard !isToolbarAttached else { return }
        isToolbarAttached = true
        LaunchSignposts.interval("attachToolbar") {
            // AppKit broadcasts item mutations between toolbars with a shared ID.
            // Collapse is per-window, so share saved preferences, not live items.
            let toolbar = NSToolbar(identifier: "MainToolbar-\(UUID().uuidString)")
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = true
            toolbar.autosavesConfiguration = false
            documentWindow.toolbar = toolbar
            if let saved = UserDefaults.standard.dictionary(forKey: "MainToolbar.configuration")
                ?? UserDefaults.standard.dictionary(forKey: "NSToolbar Configuration MainToolbar") {
                toolbar.setConfiguration(saved)
            }
            documentWindow.toolbarStyle = .automatic
            restoreToolbarItemOrder(toolbar)
            replaceZoomToolbarItemIfNeeded(in: toolbar)
            migrateLegacySidebarToolbarIfNeeded(in: toolbar)
            observeAndPersistToolbarPreferences(toolbar)
            // A sidebar hidden before the toolbar existed (untitled
            // documents) has not collapsed its toolbar items yet.
            syncSidebarToolbarState()
        }
    }

    /// Applies the user's theme colors to this window: the native window
    /// background plus the preview and editor pages. Also run at setup so
    /// new windows start themed.

    func applyThemeColorsSetting() {
        applyChromeTheme(refreshBackground: true)
        mainSplit?.applyThemeColors()
        // The bars paint the page backgrounds; a theme edit changes those
        // colors without an appearance flip, so force a redraw.
        editBar?.needsDisplay = true
        findBarOverlay?.needsDisplay = true
    }

    private func applyWindowBackgroundTheme(to window: NSWindow) {
        // The window background shows through the transparent titlebar and tab bar.
        window.backgroundColor = NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return ThemeColorsSetting.current.color(
                .windowBackground, isDark ? .dark : .light
            ) ?? ThemeColorsSetting.defaultColor(.windowBackground, isDark ? .dark : .light)
        }
    }

    private func applyChromeTheme(refreshBackground: Bool = false) {
        if refreshBackground { applyWindowBackgroundTheme(to: documentWindow) }
        DocumentTitlebarTheme.apply(to: documentWindow, colors: ThemeColorsSetting.current)
        if tabs.isSelected(self) { tabs.refresh() }
        (editBar as? EditAccessoryContainerView)?.updateFullscreenBackground()
        (findBarOverlay as? EditAccessoryContainerView)?.updateFullscreenBackground()
        updateFullscreenToolbarTheme()
    }

    private func updateFullscreenToolbarTheme() {
        guard documentWindow.styleMask.contains(.fullScreen) else {
            fullscreenToolbarTheme.restore()
            return
        }
        let scheme: ThemeColorScheme = documentWindow.effectiveAppearance
            .bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        fullscreenToolbarTheme.update(
            window: documentWindow,
            color: ThemeColorsSetting.current.color(.windowBackground, scheme)
        )
    }

    func windowDidUpdate(_ notification: Notification) {
        // AppKit can create or replace the detached toolbar after the full-screen
        // notification. Refresh at window updates, with no timer or global scan.
        updateFullscreenToolbarTheme()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        applyChromeTheme()
    }

    func windowDidBecomeMain(_ notification: Notification) {
        applyChromeTheme()
    }

    override func showWindow(_ sender: Any?) {
        focusTab()
    }

    private func attachToExistingTabGroupIfNeeded(preferredHost: NSWindow?, placement: DocumentOpenPlacements.Request?) {
        if documentWindow.isVisible { tabs.refresh(); return }
        if placement?.strategy == .newWindow { tabs.add(self); return }
        if let host = placement?.host ?? preferredHost,
           let owner = host.windowController as? DocumentWindowController,
           host.isVisible, host.attachedSheet == nil {
            owner.tabs.add(self)
            return
        }
        guard placement?.strategy != .newTab,
              let host = ([NSApp.mainWindow] + NSApp.orderedWindows).compactMap({ $0 }).first(where: {
                  $0 !== documentWindow && $0.isVisible && $0.attachedSheet == nil
                      && $0.windowController is DocumentWindowController
              }), let owner = host.windowController as? DocumentWindowController else {
            tabs.add(self)
            return
        }

        let systemPreference: TabOpeningPolicy.SystemPreference
        switch NSWindow.userTabbingPreference {
        case .always: systemPreference = .always
        case .inFullScreen: systemPreference = .inFullScreen
        case .manual: systemPreference = .manual
        @unknown default: systemPreference = .manual
        }

        guard TabOpeningPolicy.joinsExistingTabGroup(
            opensDocumentsInTabs: TabOpeningPolicy.isEnabled,
            systemPreference: systemPreference,
            hostIsFullScreen: host.styleMask.contains(.fullScreen)
        ) else { tabs.add(self); return }
        owner.tabs.add(self)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        tabs.closeCurrent()
        return false
    }

    override func newWindowForTab(_ sender: Any?) {
        newDocumentTab(sender)
    }

    func windowWillClose(_ notification: Notification) {
        tabs.remove(self)
        mainSplit?.editorViewController.persistScrollPosition()
        removePendingPlaceholder()
        pendingNewDocument = nil
        navigationRequestID = nil
        replaceReloadSession(with: DocumentReloadSession())
        cancelFileLoadIndicator()
        chromeAppearanceObservation = nil
        fullscreenToolbarTheme.restore()
        fileWatcher?.cancel()
        fileWatcher = nil
        themesPopoverEscapeMonitor.stop()
        stopAutoSaveTimer()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        applyAlwaysOnTopLevel(isFullScreen: true)
        // Keep fullSizeContentView so the reveal bar floats over the content.
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        // The toolbar now has a separate AppKit host window.
        applyChromeTheme()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        applyAlwaysOnTopLevel(isFullScreen: false)
        // Back to the themed chrome.
        applyChromeTheme()
    }

    func display(markdown: String, fileURL: URL?, tabHost: NSWindow? = nil,
                 placement: DocumentOpenPlacements.Request? = nil) {
        replaceReloadSession(with: DocumentReloadSession(fileURL: fileURL, diskMarkdown: markdown))
        if fileURL == nil {
            stopAutoSaveTimer()
        }
        if let pendingNewDocument {
            let placeholder = registerPendingPlaceholder(pendingNewDocument)
            documentWindow.title = placeholder.url.deletingPathExtension().lastPathComponent
        } else {
            documentWindow.title = MarkdownDocument.displayName(for: fileURL ?? markdownDocument?.folderURL)
        }
        updateWindowSubtitle()
        shouldFocusEditor = fileURL != nil || isPendingNewDocument
        connectEditor()
        LaunchSignposts.interval("loadEditorBeforeShow") {
            renderCurrentDocument(text: markdown, fileURL: fileURL)
        }
        if let workspace = pendingNewDocument?.workspaceRoot {
            mainSplit?.openFolder(workspace, selectedFileURL: nil, revealSidebar: false)
        }
        attachToolbarIfNeeded()
        attachToExistingTabGroupIfNeeded(preferredHost: tabHost, placement: placement)
        LaunchSignposts.interval("orderFront") {
            documentWindow.makeKeyAndOrderFront(nil)
        }
        // The rest of this run-loop turn (the document controller finishing
        // the open, applicationDidFinishLaunching on a Finder launch) would
        // otherwise hold the frame back by 150–250 ms.
        LaunchSignposts.interval("commitFirstFrame") {
            CATransaction.flush()
        }
        NSApp.activate()
        if let fileURL { startWatching(fileURL) }
        DispatchQueue.main.async { [weak self] in
            self?.finishFirstShow(fileURL: fileURL)
        }
    }

    /// Work that follows the first frame: nothing here changes what the
    /// frame already shows (the toolbar items were built with the file URL
    /// in hand), so it can take the next turn.
    private func finishFirstShow(fileURL: URL?) {
        LaunchSignposts.interval("postShow") {
            updateEditToolbarItem()
            if let fileURL {
                NSDocumentController.shared.noteNewRecentDocumentURL(fileURL)
            }
        }
    }

    func present(url: URL) {
        present(url: url, intent: .normal)
    }

    static func openController(for url: URL) -> DocumentWindowController? {
        let identity = FileSearchResults.resolvedIdentity(url)
        return NSDocumentController.shared.documents.flatMap(\.windowControllers)
            .compactMap { $0 as? DocumentWindowController }
            .first { $0.currentFileURL.map(FileSearchResults.resolvedIdentity) == identity }
    }

    func present(url: URL, intent: NavigationIntent, focusEditor: Bool = true, newlyCreated: Bool = false,
                 heading: Int? = nil) {
        navigationRequestID = nil
        cancelFileLoadIndicator()
        let destination = url
        let fragment = url.fragment?.removingPercentEncoding
        let url = Self.fileURLWithoutFragment(url)
        if url.isExistingDirectory {
            openFolder(url)
            return
        }
        func activateExisting() -> Bool {
            guard let target = Self.openController(for: url) else { return false }
            target.focusTab()
            if target === self, intent != .normal, let editor = mainSplit?.editorViewController,
               editor.hasLoadedDocument, !editor.isComposing,
               let entry = commitNavigation(to: url, intent: intent) {
                resetDocumentFind()
                editor.restoreNavigationScroll(to: .history(entry))
            }
            if let heading { target.mainSplit?.scrollToHeadingWhenReady(heading) }
            if let fragment { target.mainSplit?.scrollToAnchorWhenReady(fragment) }
            return true
        }
        func redirectPinnedNavigation() -> Bool {
            guard tabID.requiresNewTab(current: currentFileURL, target: url)
                    || PinnedTabsStore.shared.contains(url) else { return false }
            openDocumentWindow(for: destination, placement: .newTab, heading: heading)
            return true
        }
        guard !activateExisting(), !redirectPinnedNavigation(), mainSplit?.editorViewController.isComposing != true else { return }
        let requestID = scheduleFileLoadIndicator(for: url)
        navigationRequestID = requestID
        let generation = reloadSession.generation
        Task { [weak self] in
            let result = await Task.detached { Result { try MarkdownDocument.readMarkdown(from: url) } }.value
            guard let self, navigationRequestID == requestID else { return }
            cancelFileLoadIndicator()
            guard reloadSession.generation == generation, documentWindow.attachedSheet == nil,
                  !activateExisting(), !redirectPinnedNavigation(), mainSplit?.editorViewController.isComposing != true else { return }
            switch result {
            case .failure(let error):
                _ = await NSAlert(error: error).beginSheetModal(for: documentWindow)
            case .success(let markdown):
                requestEndEditing(forNavigation: true) { [weak self] success in
                    guard let self, success, self.navigationRequestID == requestID,
                          self.reloadSession.generation == generation, !activateExisting(), !redirectPinnedNavigation(),
                          self.mainSplit?.editorViewController.isComposing != true else { return }
                    self.navigationRequestID = nil
                    self.presentResolvedFile(url, intent: intent, fragment: fragment,
                                             loadedMarkdown: markdown, focusEditor: focusEditor, newlyCreated: newlyCreated,
                                             heading: heading)
                }
            }
        }
    }

    private func presentResolvedFile(_ url: URL, intent: NavigationIntent, fragment: String?,
                                     loadedMarkdown: String, focusEditor: Bool, newlyCreated: Bool, heading: Int?) {
        let split = mainSplit
        let restoredScrollPosition = commitNavigation(to: url, intent: intent)

        removePendingPlaceholder()
        pendingNewDocument = nil
        replaceReloadSession(with: DocumentReloadSession(fileURL: url))
        if newlyCreated, documentWindow.firstResponder is NavigatorOutlineView {
            documentWindow.makeFirstResponder(nil)
        }
        shouldFocusEditor = focusEditor
        // The new page has no highlights, so the same query searches again.
        resetDocumentFind()
        markdownDocument?.replaceFileURL(url)
        documentWindow.title = MarkdownDocument.displayName(for: url)
        split?.clearContent()
        focusTab()
        NSApp.activate()
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        refreshOpenWithItem()
        refreshOpenInLLMItem()
        refreshOpenActionsItem()
        updateEditToolbarItem()
        if let heading {
            split?.prepareToScrollAfterNavigation(to: .heading(heading))
        } else if let fragment {
            split?.prepareToScrollAfterNavigation(to: .anchor(fragment))
        } else if let restoredScrollPosition {
            split?.prepareToScrollAfterNavigation(to: .history(restoredScrollPosition))
        } else {
            split?.prepareToScrollAfterNavigation(to: nil)
        }
        applyLoadedMarkdown(loadedMarkdown, fileURL: url, newlyCreated: newlyCreated)
        startWatching(url)
    }

    private func commitNavigation(to url: URL, intent: NavigationIntent) -> HistoryEntry? {
        guard let currentFileURL, let editor = mainSplit?.editorViewController else { return nil }
        let departed = HistoryEntry(url: currentFileURL.standardizedFileURL, scrollPosition: editor.scrollPosition,
                                    position: editor.readingPosition, bookmark: editor.navigationBookmark,
                                    mode: editor.mode)
        defer { updateNavigationItem() }
        switch intent {
        case .normal:
            Self.appendHistory(departed, to: &backHistory)
            forwardHistory.removeAll()
            return nil
        case .back:
            guard let target = backHistory.last,
                  target.url == url.standardizedFileURL else { return nil }
            backHistory.removeLast()
            Self.appendHistory(departed, to: &forwardHistory)
            return target
        case .forward:
            guard let target = forwardHistory.last,
                  target.url == url.standardizedFileURL else { return nil }
            forwardHistory.removeLast()
            Self.appendHistory(departed, to: &backHistory)
            return target
        }
    }

    private static func appendHistory(_ entry: HistoryEntry, to history: inout [HistoryEntry]) {
        history.append(entry)
        if history.count > 100 { history.removeFirst() }
    }

    static func fileURLWithoutFragment(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.fragment != nil else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    func replaceReloadSession(with session: DocumentReloadSession) {
        let reloadCompletions = reloadSession.replace(with: session)
        // Invalidate the old commit before its callbacks can see the new session.
        let commitCompletions = pendingCommitCompletions
        pendingCommitCompletions.removeAll()
        pendingEditorCommitRequested = false
        isEditorCommitInFlight = false
        isPerformingAutomaticSave = false
        stopAutoSaveTimer()
        autoSaveSession = AutoSaveSession()
        saveFeedback.reset()
        commitCompletions.forEach { $0(.failed) }
        reloadCompletions.forEach { $0(false) }
    }

    func startWatching(_ url: URL) {
        tabs.refresh()
        let url = url.standardizedFileURL
        let generation = reloadSession.generation
        fileWatcher?.cancel()
        let watcher = FileWatcher(url: url) { [weak self] in
            guard let self, self.reloadSession.generation == generation, self.currentFileURL == url else { return }
            self.requestExternalRecheck()
        }
        let original = URL(fileURLWithPath: url.persistedPath)
        watcher.onRename = { [weak self] newURL in
            guard let self, self.reloadSession.generation == generation, self.currentFileURL == url else { return }
            self.handleRename(to: newURL, originalURL: original)
        }
        fileWatcher = watcher
        requestExternalRecheck()
    }

    /// The currently-open file moved (Finder rename, editor save-as, etc).
    /// Update the open URL and propagate it to the title, recent docs,
    /// Open With list, sidebar selection, and inspector — without
    /// re-rendering the WebView, since the markdown content didn't change.
    func handleRename(to newURL: URL, originalURL: URL? = nil) {
        guard let currentFileURL else { return }
        let newURL = newURL.standardizedFileURL
        mainSplit?.editorViewController.persistScrollPosition()
        ViewStateStore.shared.migrateDocument(from: originalURL ?? currentFileURL, to: newURL)
        reloadSession.move(to: newURL)
        PinnedTabsStore.shared.migrate(from: originalURL ?? currentFileURL, to: newURL)
        markdownDocument?.replaceFileURL(newURL)
        documentWindow.title = MarkdownDocument.displayName(for: newURL)
        updateWindowSubtitle()
        NSDocumentController.shared.noteNewRecentDocumentURL(newURL)
        refreshOpenWithItem()
        refreshOpenInLLMItem()
        refreshOpenActionsItem()
        mainSplit?.openFileURLDidChange(newURL)
        cancelFileLoadIndicator()
        if currentMarkdown == nil { loadFile(at: newURL, silentOnFailure: true) }
        startWatching(newURL)
    }

    private static var readingHistory = DefaultHandlerPrompt.ReadingHistory()

    func recordSuccessfulRead() {
        let defaults = UserDefaults.standard
        guard let url = currentFileURL, !defaults.bool(forKey: DefaultHandlerPrompt.didAskKey),
              !defaults.bool(forKey: DefaultHandlerPrompt.eligibleKey),
              Self.readingHistory.record(url) else { return }
        defaults.set(true, forKey: DefaultHandlerPrompt.eligibleKey)
    }

    /// The chrome-overlay container (formatting bar, find bar) floats over
    /// the web views, whose cursor tracking (I-beam over text, hand over
    /// links) otherwise fights the bar's buttons. The bar region always
    /// shows the plain arrow.
    ///
    /// Sequoia rows use the native titlebar material with unthemed controls.
    /// On macOS 26+, a formatting container can instead remain transparent
    /// around its native Liquid Glass groups.
    final class EditAccessoryContainerView: NSView {
        private let usesFloatingGlass: Bool
        private let usesOverlayBackdrop: Bool
        var widthChanged: ((CGFloat) -> Void)?

        weak var cursorContentView: NSView?

        private var cursorRegion: NSRect {
            guard usesFloatingGlass else { return bounds }
            guard let cursorContentView else { return .zero }
            return convert(cursorContentView.bounds, from: cursorContentView).intersection(bounds)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            guard usesFloatingGlass, let superview else { return hit }
            return cursorRegion.contains(convert(point, from: superview)) ? hit : nil
        }
        private var fullscreenBackdrop: NSVisualEffectView?
        private var fullscreenThemeFill: NSView?

        convenience init(floatingGlass: Bool = false, overlayBackdrop: Bool = false) {
            self.init(frame: .zero, floatingGlass: floatingGlass, overlayBackdrop: overlayBackdrop)
        }

        private init(frame frameRect: NSRect, floatingGlass: Bool, overlayBackdrop: Bool) {
            usesFloatingGlass = floatingGlass
            usesOverlayBackdrop = overlayBackdrop
            super.init(frame: frameRect)
            installBackdropIfNeeded()
        }

        /// Full screen on macOS 26 and later draws the toolbar on an opaque
        /// native strip instead of frosting the page, so the rows below it
        /// use the same solid theme color as the toolbar workaround. Without a
        /// custom background, retain the native titlebar material.
        ///
        /// Overlay containers (the find bar over the web view) also use this
        /// backdrop in windowed mode so scrolling content does not bleed through.
        func updateFullscreenBackground() {
            guard !usesFloatingGlass else { return }
            if usesOverlayBackdrop {
                applyThemeOrMaterialBackdrop(material: .headerView)
                return
            }
            guard #available(macOS 26.0, *) else { return }
            if window?.styleMask.contains(.fullScreen) == true {
                applyThemeOrMaterialBackdrop(material: .titlebar)
            } else {
                fullscreenBackdrop?.isHidden = true
                fullscreenThemeFill?.isHidden = true
            }
        }

        private func applyThemeOrMaterialBackdrop(material: NSVisualEffectView.Material) {
            let scheme: ThemeColorScheme = effectiveAppearance
                .bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
            if let color = ThemeColorsSetting.current.color(.windowBackground, scheme) {
                if fullscreenThemeFill == nil {
                    let fill = NSView(frame: bounds)
                    fill.wantsLayer = true
                    fill.autoresizingMask = [.width, .height]
                    addSubview(fill, positioned: .below, relativeTo: subviews.first)
                    fullscreenThemeFill = fill
                }
                fullscreenThemeFill?.layer?.backgroundColor = color.cgColor
                fullscreenThemeFill?.isHidden = false
                fullscreenBackdrop?.isHidden = true
                return
            }
            fullscreenThemeFill?.isHidden = true
            if fullscreenBackdrop == nil {
                let backdrop = NSVisualEffectView(frame: bounds)
                backdrop.material = material
                backdrop.blendingMode = .withinWindow
                backdrop.state = .followsWindowActiveState
                backdrop.autoresizingMask = [.width, .height]
                addSubview(backdrop, positioned: .below, relativeTo: subviews.first)
                fullscreenBackdrop = backdrop
            } else {
                fullscreenBackdrop?.material = material
            }
            fullscreenBackdrop?.isHidden = false
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateFullscreenBackground()
        }

        override init(frame frameRect: NSRect) {
            usesFloatingGlass = false
            usesOverlayBackdrop = false
            super.init(frame: frameRect)
            installBackdropIfNeeded()
        }

        required init?(coder: NSCoder) {
            usesFloatingGlass = false
            usesOverlayBackdrop = false
            super.init(coder: coder)
            installBackdropIfNeeded()
        }

        private func installBackdropIfNeeded() {
            if usesOverlayBackdrop {
                updateFullscreenBackground()
                return
            }
            if #unavailable(macOS 26.0), fullscreenBackdrop == nil {
                let backdrop = NSVisualEffectView(frame: bounds)
                backdrop.material = .titlebar
                backdrop.blendingMode = .withinWindow
                backdrop.state = .followsWindowActiveState
                backdrop.autoresizingMask = [.width, .height]
                addSubview(backdrop)
                fullscreenBackdrop = backdrop
            }
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            // Only the controls and their inter-group gaps own the cursor.
            // The remaining transparent row belongs to the document.
            addCursorRect(cursorRegion, cursor: .arrow)
        }

        // First install: the cursor rect is computed while the accessory
        // has no frame yet and nothing re-invalidates it, so the web view's
        // cursor wins between the buttons until the bar is reinstalled.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateFullscreenBackground()
            window?.invalidateCursorRects(for: self)
        }

        override func setFrameSize(_ newSize: NSSize) {
            let changed = frame.width != newSize.width
            super.setFrameSize(newSize)
            if changed { widthChanged?(newSize.width) }
            window?.invalidateCursorRects(for: self)
        }

        override func cursorUpdate(with event: NSEvent) {
            if cursorRegion.contains(convert(event.locationInWindow, from: nil)) {
                NSCursor.arrow.set()
            }
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            cursorUpdate(with: event)
        }

        override func mouseMoved(with event: NSEvent) {
            super.mouseMoved(with: event)
            cursorUpdate(with: event)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas where area.owner === self {
                removeTrackingArea(area)
            }
            addTrackingArea(NSTrackingArea(
                rect: cursorRegion,
                options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved,
                          .activeInKeyWindow, .enabledDuringMouseDrag],
                owner: self
            ))
        }
    }

}
