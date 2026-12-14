//
//  AppDelegate.swift
//  md-preview
//

import Cocoa

private extension AppearanceMode {
    var title: String {
        switch self {
        case .automatic: return NSLocalizedString("Automatic", comment: "Appearance mode")
        case .light: return NSLocalizedString("Light", comment: "Appearance mode")
        case .dark: return NSLocalizedString("Dark", comment: "Appearance mode")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .automatic: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation, SettingsModelObserver {

    /// The pictures of the menu items that the app adds, until they are
    /// set (`setSymbolImage`).
    private var pendingMenuItemSymbols: [(item: NSMenuItem, symbol: String, configuration: NSImage.SymbolConfiguration?)] = []
    private var didLoadMenuItemSymbols = false
    private var menuTrackingObserver: NSObjectProtocol?

    private let shortcutMenuBindings = ShortcutMenuBindings(store: .shared)
    private var settingsWindowController: SettingsWindowController?

    private weak var sidebarToggleMenuItem: NSMenuItem?
    private weak var outlineMenuItem: NSMenuItem?
    private weak var filesMenuItem: NSMenuItem?
    private var themePresetMenuItems: [(preset: ThemePreset, item: NSMenuItem)] = []
    private weak var automaticAppearanceMenuItem: NSMenuItem?
    private weak var lightAppearanceMenuItem: NSMenuItem?
    private weak var darkAppearanceMenuItem: NSMenuItem?
    private weak var normalContentWidthMenuItem: NSMenuItem?
    private weak var fullContentWidthMenuItem: NSMenuItem?
    private weak var autoSaveMenu: NSMenu?
    private var isDocumentPromptScheduled = false
    private var documentPromptScheduleGeneration = 0
    private var didReceiveOpenURLsDuringLaunch = false
    /// True once `applicationDidFinishLaunching` has run. Window code reads
    /// it to tell a document opened by the launch itself from one created
    /// afterwards, such as a window AppKit restores.
    private(set) var hasFinishedLaunching = false
    private var pendingOpenURLCount = 0
    private var isTerminationSaveInProgress = false
    private let relauncher = AppRelauncher()

    func applicationWillFinishLaunching(_ notification: Notification) {
        LaunchSignposts.event("willFinishLaunching")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(favoriteFoldersDidChange),
                                               name: FavoriteFolders.didChangeNotification, object: nil)
        // Read this synchronously: currentAppleEvent is only meaningful while
        // AppKit is dispatching the launch event, not in the deferred prompt.
        let launchedAsLoginItem = LaunchReason.isLoginItemLaunch(NSAppleEventManager.shared().currentAppleEvent)
        let signpost = LaunchSignposts.begin("didFinishLaunching")
        defer { LaunchSignposts.end(signpost) }
        // The store reads every persisted preference once; the menus, Settings
        // window and popover then edit that one copy.
        let model = SettingsModel.shared
        model.observer = self
        // A fixed-appearance theme outranks the stored appearance.
        let appearanceMode = model.appliedPreset.requiredAppearance ?? model.appearance
        if appearanceMode != model.appearance { model.setAppearance(appearanceMode) }
        applyAppearanceMode(appearanceMode, refreshEditorAppearance: false)
        installStaticMenuShortcuts()
        installAppearanceMenuItems()
        installContentWidthMenuItems()
        installThemesMenuItems()
        installViewPaneMenuItems()
        installEditorModeMenu()
        installEditorHistoryMenuActions()
        installEditorPasteMenuAction()
        installFormatMenu()
        installAutoSaveMenuItems()
        installSearchForDocumentMenuItem()
        installShareMenuItem()
        installGoMenu()
        installSelectTabMenuItems()
        installSettingsMenuItem()
        NSApp.windowsMenu?.delegate = self
        installViewMenuItemIcons()
        hasFinishedLaunching = true
        if !didReceiveOpenURLsDuringLaunch && !launchedAsLoginItem {
            scheduleDocumentPrompt(requiresNoDocuments: true)
        }
        // Leave the menu images until after the first frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            self?.finishDeferredLaunch()
        }
    }

    private func finishDeferredLaunch() {
        // Another instance may have saved a preference while this one was
        // launching; adopting it repaints through the same commit path.
        SettingsModel.shared.refreshFromExternalChanges()
        loadMenuItemSymbols()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard hasFinishedLaunching else { return }
        // A second instance writes the same defaults keys. The store adopts
        // whatever changed in one snapshot and repaints once.
        SettingsModel.shared.refreshFromExternalChanges()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        scheduleDocumentPrompt(requiresNoDocuments: true)
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            scheduleDocumentPrompt(requiresNoDocuments: true)
            return false
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if !hasFinishedLaunching {
            didReceiveOpenURLsDuringLaunch = true
        }
        cancelScheduledDocumentPrompt()

        var malformedSchemeURLs: [URL] = []
        for incoming in urls {
            guard let url = ExternalOpenScheme.resolvedURL(opening: incoming) else {
                malformedSchemeURLs.append(incoming)
                continue
            }

            if url.isExistingDirectory {
                openFolder(url)
                continue
            }

            openDocument(at: url)
        }

        if !malformedSchemeURLs.isEmpty {
            presentUnsupportedSchemeURLAlert(malformedSchemeURLs)
            scheduleDocumentPromptIfIdle()
        }
    }

    private func openDocument(at url: URL) {
        pendingOpenURLCount += 1
        NSDocumentController.shared.openDocument(withContentsOf: url,
                                                 display: true) { [weak self] document, _, error in
            if let error {
                NSAlert(error: error).runModal()
            }
            guard let self else { return }
            self.showWindowIfNeeded(for: document)
            self.pendingOpenURLCount -= 1
            if error != nil {
                self.scheduleDocumentPromptIfIdle()
            }
        }
    }

    /// Re-offers the open panel once every open in the batch has failed —
    /// without it the app would sit windowless after a bad link or a
    /// vanished file.
    private func scheduleDocumentPromptIfIdle() {
        guard pendingOpenURLCount == 0 else { return }
        scheduleDocumentPrompt(requiresNoDocuments: true)
    }

    /// A malformed taro:// link tells the reader what shape the app
    /// expects instead of failing silently — the link usually comes from a
    /// hand-written web page, so the author is the one looking at the alert.
    private func presentUnsupportedSchemeURLAlert(_ urls: [URL]) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Cannot open link",
                                              comment: "URL scheme error")
        alert.informativeText = String(
            format: NSLocalizedString(
                "“%@” is not a link Taro understands. Use taro://file/ followed by the absolute path of the file, for example taro://file/Users/me/notes/README.md.",
                comment: "URL scheme error"
            ),
            urls.map(\.absoluteString).joined(separator: "\n")
        )
        alert.runModal()
    }

    /// `openDocument(withContentsOf:display:)` returns an existing document
    /// unchanged. If its window was closed earlier (while the app kept
    /// running), the document has no window controllers and `display: true`
    /// does not create a window for it, so the file appears not to open.
    /// Make and show a window in that case.
    private func showWindowIfNeeded(for document: NSDocument?) {
        guard let document, document.windowControllers.isEmpty else { return }
        document.makeWindowControllers()
        document.showWindows()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        relauncher.terminationIsStarting()
        if isTerminationSaveInProgress {
            return .terminateLater
        }

        let controllers = NSDocumentController.shared.documents
            .flatMap(\.windowControllers)
            .compactMap { $0 as? DocumentWindowController }
            .filter { $0.canChangeEditorMode || $0.hasPendingEditorChanges }
        guard !controllers.isEmpty else { return .terminateNow }

        isTerminationSaveInProgress = true
        func commit(_ remaining: ArraySlice<DocumentWindowController>) {
            guard let controller = remaining.first else {
                self.isTerminationSaveInProgress = false
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            guard controller.window != nil else { commit(remaining.dropFirst()); return }
            if controller.hasPendingEditorChanges { controller.focusTab() }
            controller.commitPendingEditsForTermination { success in
                if success { commit(remaining.dropFirst()) }
                else {
                    self.isTerminationSaveInProgress = false
                    sender.reply(toApplicationShouldTerminate: false)
                }
            }
        }
        commit(controllers[...])
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        documentWindowControllers.forEach { $0.mainSplit?.editorViewController.persistScrollPosition() }
        ViewStateStore.shared.flushSync()
        relauncher.launchNewInstanceIfRequested()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    private func installStaticMenuShortcuts() {
        for descriptor in ShortcutRegistry.commands + ShortcutRegistry.system {
            guard let action = descriptor.xibAction else { continue }
            guard let item = NSApp.mainMenu?.firstItem(where: {
                $0.action == NSSelectorFromString(action) && $0.tag == descriptor.xibTag
            }) else {
                assertionFailure("Missing MainMenu item for \(action) (tag \(descriptor.xibTag))")
                continue
            }
            shortcutMenuBindings.attach(item, to: descriptor.id)
            if item.action == #selector(NSWindow.performClose(_:)) {
                item.target = self
                item.action = #selector(closeFromMenu(_:))
            }
        }
    }

    @objc private func closeFromMenu(_ sender: NSMenuItem) {
        if let controller = NSApp.keyWindow?.windowController as? DocumentWindowController {
            controller.tabs.closeCurrent()
        } else {
            NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: nil, from: sender)
        }
    }

    // MARK: - Settings

    /// Places Settings after the About group in the application menu.
    private func installSettingsMenuItem() {
        // The app menu is always the first top-level item; its title is the
        // localized app name, so it can't be matched the way the others are.
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              appMenu.items.first(where: {
                  $0.action == #selector(showSettingsWindow(_:))
              }) == nil else { return }

        let item = NSMenuItem(title: L("Settings…"),
                              action: #selector(showSettingsWindow(_:)),
                              keyEquivalent: "")
        shortcutMenuBindings.attach(item, to: "settings")
        item.target = self
        let aboutIndex = appMenu.items.firstIndex {
            $0.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:))
        }
        let separatorIndex = aboutIndex.flatMap { about in
            appMenu.items[(about + 1)...].firstIndex(where: \.isSeparatorItem)
        }
        appMenu.insertItem(item, at: separatorIndex.map { $0 + 1 } ?? 0)
    }

    @objc func showSettingsWindow(_ sender: Any?) {
        finishDeferredLaunch()
        SettingsModel.shared.refreshFromExternalChanges()
        OpenTargetsModel.shared.reload()
        let controller = settingsWindowController ?? SettingsWindowController()
        settingsWindowController = controller
        controller.show()
    }

    /// Offers to restart now, so a new language shows up right away rather
    /// than on the next manual launch. Deferred a turn: a modal opened inside
    /// a SwiftUI binding setter would re-enter the view update that set it.
    func offerRelaunchForLanguageChange() {
        DispatchQueue.main.async { [weak self] in
            self?.presentLanguageRelaunchAlert()
        }
    }

    /// Shown in the language the process loaded, since the new one is not
    /// loaded yet. Later keeps the saved choice for the next manual launch,
    /// which the picker's footer still describes.
    private func presentLanguageRelaunchAlert() {
        let alert = NSAlert()
        alert.messageText = L("Restart Taro to change the language?")
        alert.informativeText = L("The new language applies to menus, settings, and document controls after the app restarts.")
        alert.addButton(withTitle: L("Restart Now"))
        alert.addButton(withTitle: L("Later"))

        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.relauncher.relaunch()
        }
        if let window = settingsWindowController?.window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    private var documentWindowControllers: [DocumentWindowController] {
        NSDocumentController.shared.documents
            .flatMap(\.windowControllers)
            .compactMap { $0 as? DocumentWindowController }
    }

    @objc private func favoriteFoldersDidChange() {
        SettingsModel.shared.refreshFavoriteOpeningModes()
    }

    /// The window side of one settings commit. The store has already persisted
    /// the new values; this only repaints what each kind of change reaches.
    func settingsDidCommit(_ change: SettingsChange, from model: SettingsModel) {
        switch change {
        case .appLanguage:
            guard AppLanguageSetting.relaunchChangesLanguage(
                selection: model.appLanguage,
                loadedLanguage: AppLanguageSetting.loadedLanguage()
            ) else { return }
            offerRelaunchForLanguageChange()
        case .appearance:
            applyAppearanceMode(model.appearance, refreshEditorAppearance: true)
        case .readingLook:
            // A theme is one reading look: repaint chrome and canvas from the
            // values already in the model, once for the whole change.
            applyAppearanceMode(model.appearance, refreshEditorAppearance: true)
            syncThemesMenuState()
        case .themeColors:
            applyThemeColorsSetting()
        case .documentFont, .textAlignment, .readerLayout, .sourceLineNumbers:
            refreshDocumentEditorAppearance()
        case .codeWrap:
            documentWindowControllers.forEach {
                $0.mainSplit?.editorViewController.setDefaultCodeWrap(model.wrapsCodeBlocksByDefault)
            }
        case .contentWidth:
            syncContentWidthMenuState()
            refreshDocumentEditorAppearance()
        case .textSize:
            documentWindowControllers.forEach { $0.applyTextSizeSetting() }
        case .alwaysOnTop:
            documentWindowControllers.forEach { $0.applyAlwaysOnTopSetting() }
            settingsWindowController?.applyWindowLevel()
        case .autoSaveInterval:
            documentWindowControllers.forEach { $0.applyAutoSaveIntervalSetting() }
            syncAutoSaveMenuState()
        case .opensDocumentsInTabs, .opensMarkdownLinksInNewWindows, .openingMode:
            break
        case .externalReload(let change):
            syncAppearanceMenuState()
            syncContentWidthMenuState()
            syncThemesMenuState()
            syncAutoSaveMenuState()
            if change.readingLook {
                // Chrome, palette and canvas all come from one look.
                applyAppearanceMode(model.appearance, refreshEditorAppearance: true)
            } else if change.contentWidth {
                refreshDocumentEditorAppearance()
            }
            if change.codeWrap {
                documentWindowControllers.forEach {
                    $0.mainSplit?.editorViewController.setDefaultCodeWrap(model.wrapsCodeBlocksByDefault)
                }
            }
            if change.autoSaveInterval {
                documentWindowControllers.forEach { $0.applyAutoSaveIntervalSetting() }
            }
            if change.textSize {
                documentWindowControllers.forEach { $0.applyTextSizeSetting() }
            }
            if change.alwaysOnTop {
                documentWindowControllers.forEach { $0.applyAlwaysOnTopSetting() }
                settingsWindowController?.applyWindowLevel()
            }
            // A language another instance saved applies on relaunch; its
            // restart offer belongs to the instance that changed it.
        }
    }

    /// Pushes theme colors chosen in Settings into every open document
    /// window — native backgrounds plus the loaded preview/editor pages.
    /// Cheap enough to run on every color-well tick.
    func applyThemeColorsSetting() {
        NSApp.windows
            .compactMap { $0.windowController as? DocumentWindowController }
            .forEach { $0.applyThemeColorsSetting() }
    }

    func refreshOpenTargetsInOpenDocuments() {
        documentWindowControllers.forEach { $0.refreshOpenTargets() }
    }

    @IBAction func openDocument(_ sender: Any?) {
        let navigator = (NSApp.keyWindow?.windowController as? DocumentWindowController)?.mainSplit
        if navigator?.activateMainMenuOpen(eventType: NSApp.currentEvent?.type) == true { return }
        NSDocumentController.shared.openDocument(sender)
    }

    private var recentFilesPalette: FileSearchPanelController?

    @objc func searchForDocument(_ sender: Any?) {
        if let controller = activeDocumentWindowController {
            controller.searchForDocument(sender)
            return
        }
        if let palette = recentFilesPalette {
            palette.view.window?.makeKeyAndOrderFront(nil)
            return
        }
        let palette = FileSearchPanelController(projectRoot: nil)
        palette.onOpen = { url, _, heading in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
                if let heading, let controller = document?.windowControllers.first as? DocumentWindowController {
                    controller.mainSplit?.scrollToHeadingWhenReady(heading)
                }
                if let error { NSApp.presentError(error) }
            }
        }
        palette.onRequestOpenFolder = { NSDocumentController.shared.openDocument(nil) }
        palette.onDismiss = { [weak self] in self?.recentFilesPalette = nil }
        recentFilesPalette = palette
        palette.present(relativeTo: NSApp.mainWindow)
    }

    @IBAction func performFindPanelAction(_ sender: Any?) {
        activeDocumentWindowController?.handleFindAction(sender)
    }

    @IBAction func performTextFinderAction(_ sender: Any?) {
        activeDocumentWindowController?.handleFindAction(sender)
    }

    @objc private func toggleSidebarFromMenu(_ sender: Any?) {
        activeDocumentWindowController?.toggleSidebarFromMenu(sender)
        syncSidebarViewMenuState()
    }

    @objc private func selectOutlineMode(_ sender: Any?) {
        activeDocumentWindowController?.selectOutlineMode(sender)
        syncSidebarViewMenuState()
    }

    @objc private func selectFilesMode(_ sender: Any?) {
        activeDocumentWindowController?.selectFilesMode(sender)
        syncSidebarViewMenuState()
    }

    @objc private func selectThemePresetFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let preset = ThemePreset.builtIn.first(where: { $0.id == id }) else { return }
        // The same path as the toolbar's theme gallery, so the highlighted
        // card there and the check mark here always name one theme.
        SettingsModel.shared.applyThemePreset(preset)
    }

    @objc private func selectAppearanceMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let mode = AppearanceMode(rawValue: rawValue) else { return }
        SettingsModel.shared.setAppearance(mode)
    }

    @objc private func selectContentWidthSetting(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let setting = ContentWidthSetting(rawValue: rawValue) else { return }
        SettingsModel.shared.setContentWidth(setting)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        syncSidebarViewMenuState()
        syncAppearanceMenuState()
        syncContentWidthMenuState()
        syncThemesMenuState()
        switch menuItem.action {
        case #selector(toggleSidebarFromMenu(_:)),
             #selector(selectOutlineMode(_:)),
             #selector(selectFilesMode(_:)),
             #selector(performFindPanelAction(_:)),
             #selector(performTextFinderAction(_:)):
            return activeDocumentWindowController != nil
        case #selector(selectAppearanceMode(_:)):
            return ThemePreset.applied().requiredAppearance == nil
        case #selector(selectContentWidthSetting(_:)):
            return true
        case #selector(selectAutoSaveIntervalFromMenu(_:)):
            menuItem.state = autoSaveMenuState(for: menuItem, current: AutoSaveSetting.currentMinutes)
            return true
        case #selector(selectEditorModeFromMenu(_:)):
            menuItem.state = (menuItem.representedObject as? String) == activeDocumentWindowController?.editorMode.rawValue ? .on : .off
            return activeDocumentWindowController?.canChangeEditorMode == true
        case #selector(toggleEditorSourceModeFromMenu(_:)):
            return activeDocumentWindowController?.canChangeEditorMode == true
        case #selector(editHistoryFromMenu(_:)):
            let redo = menuItem.representedObject as? String == "redo"
            let navigator = trashHistoryNavigator
            if navigator?.canPerformTrashHistory(redo ? .redo : .undo) == true {
                menuItem.title = redo
                    ? NSLocalizedString("Redo Move to Trash", comment: "Edit menu item")
                    : NSLocalizedString("Undo Move to Trash", comment: "Edit menu item")
                return true
            }
            menuItem.title = redo ? NSLocalizedString("Redo", comment: "Edit menu item")
                : NSLocalizedString("Undo", comment: "Edit menu item")
            if navigator != nil { return false }
            if editorForHistory != nil { return true }
            return NSApp.target(forAction: fallbackHistoryAction(for: menuItem), to: nil, from: menuItem) != nil
        case #selector(pasteFromMenu(_:)):
            if let editor = focusedDocumentEditor { return editor.hasLoadedDocument && editor.mode != .readonly }
            return NSApp.target(forAction: NSSelectorFromString("paste:"), to: nil, from: menuItem) != nil
        case #selector(pasteAsPlainTextFromMenu(_:)):
            if let editor = focusedDocumentEditor { return editor.hasLoadedDocument && editor.mode != .readonly }
            return NSApp.target(forAction: NSSelectorFromString("pasteAsPlainText:"), to: nil, from: menuItem) != nil
        case #selector(formatMarkdownFromMenu(_:)):
            return activeDocumentWindowController?.canFormatMarkdown ?? false
        case #selector(selectTabFromMenu(_:)):
            return tabForShortcut(menuItem.tag) != nil
        case #selector(closeFromMenu(_:)):
            return NSApp.keyWindow?.styleMask.contains(.closable) == true
        case #selector(pinTab(_:)):
            menuItem.title = L(activeDocumentWindowController?.tabID.isPinned == true ? "Unpin Tab" : "Pin Tab")
            return activeDocumentWindowController?.currentFileURL != nil
        case #selector(toggleDocumentTabs(_:)):
            let tabs = activeDocumentWindowController?.tabs
            let visible = tabs.map { !$0.canToggle || $0.alwaysVisible } ?? false
            menuItem.title = L(visible ? "Hide Tab Bar" : "Show Tab Bar")
            return activeDocumentWindowController?.tabs.canToggle == true
        case #selector(cycleDocumentTabs(_:)):
            return (activeDocumentWindowController?.tabs.tabs.count ?? 0) > 1
        default:
            return true
        }
    }

    var activeDocumentWindowController: DocumentWindowController? {
        if let controller = NSApp.keyWindow?.windowController as? DocumentWindowController {
            return controller
        }
        if let controller = NSApp.mainWindow?.windowController as? DocumentWindowController {
            return controller
        }
        return NSDocumentController.shared.documents
            .flatMap(\.windowControllers)
            .compactMap { $0 as? DocumentWindowController }
            .first { $0.tabs.isSelected($0) }
    }

    private func scheduleDocumentPrompt(requiresNoDocuments: Bool = false) {
        guard !isOpenPanelVisible,
              !isDocumentPromptScheduled else { return }

        isDocumentPromptScheduled = true
        documentPromptScheduleGeneration += 1
        let scheduleGeneration = documentPromptScheduleGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.documentPromptScheduleGeneration == scheduleGeneration else { return }
            self.isDocumentPromptScheduled = false
            guard !requiresNoDocuments || NSDocumentController.shared.documents.isEmpty else { return }
            // A reader with a favorite folder gets that folder back, with the
            // file they read last in it, not a file chooser, when the app
            // has no window to show.
            if requiresNoDocuments, let folder = FavoriteFolders.folderForEmptyApp {
                self.reopen(folder)
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            NSDocumentController.shared.openDocument(nil)
        }
    }

    /// Shows `folder` with the last file the reader opened in it. A file
    /// that does not open leaves the folder alone in the window, with no
    /// alert: the reader did not ask for that file. A document the reader
    /// opened in the meantime keeps its own folder.
    private func reopen(_ folder: URL) {
        guard let file = FavoriteFolders.lastOpenedFile(in: folder) else {
            return openFolder(folder)
        }
        NSDocumentController.shared.openDocument(withContentsOf: file,
                                                 display: true) { [weak self] document, _, _ in
            guard let self else { return }
            guard let document else {
                if NSDocumentController.shared.documents.isEmpty { self.openFolder(folder) }
                return
            }
            self.showWindowIfNeeded(for: document)
        }
    }

    private func cancelScheduledDocumentPrompt() {
        NSApp.windows
            .compactMap { $0 as? NSOpenPanel }
            .forEach { $0.cancel(nil) }
        guard isDocumentPromptScheduled else { return }
        documentPromptScheduleGeneration += 1
        isDocumentPromptScheduled = false
    }

    /// AppKit opens a file for a print request itself, not through
    /// `application(_:open:)`, so the launch would show the file chooser
    /// on top of the document that is about to print.
    func documentOpenDidStart() {
        if !hasFinishedLaunching {
            didReceiveOpenURLsDuringLaunch = true
        } else if isDocumentPromptScheduled {
            documentPromptScheduleGeneration += 1
            isDocumentPromptScheduled = false
        }
    }

    func openFolder(_ url: URL) {
        if let controller = activeDocumentWindowController {
            controller.openFolder(url)
            return
        }

        guard let documents = NSDocumentController.shared as? MarkdownDocumentController else { return }
        do {
            try documents.openFolderWindow(url)
        } catch {
            NSApp.presentError(error)
        }
    }

    private var isOpenPanelVisible: Bool {
        NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible }
    }

    private func installAutoSaveMenuItems() {
        guard let fileMenu = topLevelSubmenu(matching: Self.fileMenuTitles),
              autoSaveMenu == nil else { return }

        let title = L("Automatic saving")
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        for minutes in AutoSaveSetting.menuValues {
            let choice = NSMenuItem(title: AutoSaveSetting.title(for: minutes),
                                    action: #selector(selectAutoSaveIntervalFromMenu(_:)),
                                    keyEquivalent: "")
            choice.target = self
            choice.tag = minutes
            menu.addItem(choice)
        }
        item.submenu = menu
        let index = fileMenu.items.lastIndex(where: \.isSeparatorItem) ?? fileMenu.numberOfItems
        fileMenu.insertItem(.separator(), at: index)
        fileMenu.insertItem(item, at: index + 1)
        autoSaveMenu = menu
        syncAutoSaveMenuState()
    }

    @objc private func selectAutoSaveIntervalFromMenu(_ sender: NSMenuItem) {
        SettingsModel.shared.setAutoSaveInterval(minutes: sender.tag)
    }

    private func syncAutoSaveMenuState() {
        let current = AutoSaveSetting.currentMinutes
        autoSaveMenu?.items.forEach { $0.state = autoSaveMenuState(for: $0, current: current) }
    }

    private func autoSaveMenuState(for item: NSMenuItem, current: Int) -> NSControl.StateValue {
        item.tag == current ? .on : .off
    }

    private func installSelectTabMenuItems() {
        guard let windowMenu = NSApp.windowsMenu ?? topLevelSubmenu(matching: Self.windowMenuTitles),
              !windowMenu.items.contains(where: {
                  $0.action == #selector(selectTabFromMenu(_:))
              }) else { return }

        let pin = windowMenu.addItem(withTitle: L("Pin Tab"), action: #selector(pinTab(_:)), keyEquivalent: "")
        pin.target = self
        shortcutMenuBindings.attach(pin, to: "pinTab")
        windowMenu.addItem(withTitle: L("Show Tab Bar"), action: #selector(toggleDocumentTabs(_:)), keyEquivalent: "").target = self
        for direction in [-1, 1] {
            let item = windowMenu.addItem(withTitle: L(direction == 1 ? "Show Next Tab" : "Show Previous Tab"),
                                          action: #selector(cycleDocumentTabs(_:)), keyEquivalent: "\t")
            item.target = self
            item.tag = direction
            item.keyEquivalentModifierMask = direction == 1 ? [.control] : [.control, .shift]
        }
        // Hidden, as in Safari: ⌘1–⌘8 select that tab and ⌘9 the last one.
        for number in 1...9 {
            let item = NSMenuItem(title: L(ShortcutRegistry.byID["tab.\(number)"]?.titleKey ?? ""),
                                  action: #selector(selectTabFromMenu(_:)),
                                  keyEquivalent: "")
            shortcutMenuBindings.attach(item, to: "tab.\(number)")
            item.tag = number
            item.target = self
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
            windowMenu.addItem(item)
        }
    }

    @objc private func selectTabFromMenu(_ sender: NSMenuItem) {
        if let id = tabForShortcut(sender.tag) { activeDocumentWindowController?.tabs.select(id) }
    }

    private func tabForShortcut(_ number: Int) -> DocumentTab? {
        guard let order = activeDocumentWindowController?.tabs.tabs, order.count > 1 else { return nil }
        if number == 9 { return order.last }
        return order.indices.contains(number - 1) ? order[number - 1] : nil
    }

    @objc private func pinTab(_ sender: Any?) {
        if let url = activeDocumentWindowController?.currentFileURL { PinnedTabsStore.shared.toggle(url) }
    }

    @objc private func toggleDocumentTabs(_ sender: Any?) {
        activeDocumentWindowController?.tabs.alwaysVisible.toggle()
    }

    @objc private func cycleDocumentTabs(_ sender: NSMenuItem) {
        activeDocumentWindowController?.tabs.cycle(sender.tag)
    }

    private func installSearchForDocumentMenuItem() {
        guard let fileMenu = topLevelSubmenu(matching: Self.fileMenuTitles),
              fileMenu.items.first(where: {
                  $0.action == #selector(DocumentWindowController.searchForDocument(_:))
              }) == nil else { return }

        // The key document window's controller handles the search through
        // the responder chain when there is a project to search.
        let item = NSMenuItem(title: L("Search for Document…"),
                              action: #selector(DocumentWindowController.searchForDocument(_:)),
                              keyEquivalent: "")
        shortcutMenuBindings.attach(item, to: "searchDocument")
        let openIndex = fileMenu.items
            .firstIndex { $0.action == #selector(openDocument(_:)) }
        fileMenu.insertItem(item, at: openIndex.map { $0 + 1 } ?? 0)
    }

    private func installShareMenuItem() {
        guard let fileMenu = topLevelSubmenu(matching: Self.fileMenuTitles) else { return }
        let item = NSDocumentController.shared.standardShareMenuItem()
        fileMenu.addItem(item)
        setSymbolImage("square.and.arrow.up", on: item)
    }

    private func installGoMenu() {
        guard let mainMenu = NSApp.mainMenu,
              topLevelMenuItem(matching: Self.goMenuTitles) == nil else { return }

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)

        func makeItem(_ titleKey: String,
                      action: Selector,
                      shortcut: String,
                      symbol: String) -> NSMenuItem {
            let title = L(titleKey)
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            shortcutMenuBindings.attach(item, to: shortcut)
            setSymbolImage(symbol, on: item, configuration: symbolConfig)
            return item
        }

        let goTitle = L("Go")
        let menu = NSMenu(title: goTitle)

        menu.addItem(makeItem("Back", action: #selector(DocumentWindowController.navigateBack(_:)),
                              shortcut: "back", symbol: "chevron.backward"))
        menu.addItem(makeItem("Forward", action: #selector(DocumentWindowController.navigateForward(_:)),
                              shortcut: "forward", symbol: "chevron.forward"))
        menu.addItem(.separator())
        menu.addItem(makeItem("Previous Heading",
                              action: #selector(EditorViewController.mdScrollPreviousHeading(_:)),
                              shortcut: "previousHeading",
                              symbol: "arrow.up.document"))
        menu.addItem(makeItem("Next Heading",
                              action: #selector(EditorViewController.mdScrollNextHeading(_:)),
                              shortcut: "nextHeading",
                              symbol: "arrow.down.document"))

        let goItem = NSMenuItem(title: goTitle, action: nil, keyEquivalent: "")
        goItem.submenu = menu

        let insertIndex = mainMenu.items.firstIndex(where: {
            Self.windowMenuTitles.contains($0.title)
        }) ?? mainMenu.items.count
        mainMenu.insertItem(goItem, at: insertIndex)
    }

    private func installViewMenuItemIcons() {
        guard let viewMenu = topLevelSubmenu(matching: Self.viewMenuTitles) else { return }
        let icons: [(titles: Set<String>, symbol: String)] = [
            (Self.actualSizeMenuTitles, "magnifyingglass"),
            (Self.xibTitles("mdp-zi-itm", "Zoom In"), "plus.magnifyingglass"),
            (Self.xibTitles("mdp-zo-itm", "Zoom Out"), "minus.magnifyingglass"),
            (Self.xibTitles("mdp-aot-itm", "Always on Top"), "pin")
        ]
        for (titles, symbol) in icons {
            guard let item = viewMenu.items.first(where: { titles.contains($0.title) }) else { continue }
            setSymbolImage(symbol, on: item)
        }
    }

    /// Gives a menu item its picture. During the launch the picture waits
    /// until the first frame is out (`loadMenuItemSymbols`): no menu is
    /// open in that frame, and the pictures of the menus were a read of
    /// about 5.6 MB of the system's symbol file, about 40 ms of a launch
    /// with nothing in the disk cache.
    private func setSymbolImage(_ symbol: String, on item: NSMenuItem,
                                configuration: NSImage.SymbolConfiguration? = nil) {
        guard didLoadMenuItemSymbols else {
            pendingMenuItemSymbols.append((item, symbol, configuration))
            // A menu that opens before the wait is over has its pictures.
            if menuTrackingObserver == nil {
                menuTrackingObserver = NotificationCenter.default.addObserver(
                    forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.loadMenuItemSymbols() }
                }
            }
            return
        }
        var image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.title)
        if let configuration {
            image = image?.withSymbolConfiguration(configuration)
        }
        guard let image else { return }
        image.isTemplate = true
        item.image = image
    }

    /// Sets the pictures that waited for the first frame. Idempotent.
    private func loadMenuItemSymbols() {
        guard !didLoadMenuItemSymbols else { return }
        didLoadMenuItemSymbols = true
        if let menuTrackingObserver {
            NotificationCenter.default.removeObserver(menuTrackingObserver)
            self.menuTrackingObserver = nil
        }
        let pending = pendingMenuItemSymbols
        pendingMenuItemSymbols = []
        for entry in pending {
            setSymbolImage(entry.symbol, on: entry.item, configuration: entry.configuration)
        }
    }

    private func installAppearanceMenuItems() {
        guard let viewMenu = topLevelSubmenu(matching: Self.viewMenuTitles),
              viewMenu.items.first(where: {
                  Self.appearanceMenuTitles.contains($0.title)
              }) == nil else { return }

        let appearanceTitle = L("Appearance")
        let appearanceItem = NSMenuItem(title: appearanceTitle, action: nil, keyEquivalent: "")
        setSymbolImage("circle.lefthalf.filled", on: appearanceItem)

        let submenu = NSMenu(title: appearanceTitle)
        for mode in AppearanceMode.allCases {
            let item = NSMenuItem(title: mode.title,
                                  action: #selector(selectAppearanceMode(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            shortcutMenuBindings.attach(item, to: "appearance.\(mode.rawValue)")
            submenu.addItem(item)

            switch mode {
            case .automatic:
                automaticAppearanceMenuItem = item
            case .light:
                lightAppearanceMenuItem = item
            case .dark:
                darkAppearanceMenuItem = item
            }
        }
        appearanceItem.submenu = submenu
        viewMenu.insertItem(appearanceItem, at: 0)
        viewMenu.insertItem(.separator(), at: 1)
        syncAppearanceMenuState()
    }

    private func installContentWidthMenuItems() {
        guard let viewMenu = topLevelSubmenu(matching: Self.viewMenuTitles),
              viewMenu.items.first(where: {
                  Self.contentWidthMenuTitles.contains($0.title)
              }) == nil else { return }

        let widthTitle = L("Content Width")
        let widthItem = NSMenuItem(title: widthTitle, action: nil, keyEquivalent: "")
        setSymbolImage("arrow.left.and.right.text.vertical", on: widthItem)

        let submenu = NSMenu(title: widthTitle)
        for setting in ContentWidthSetting.allCases {
            let item = NSMenuItem(title: setting.title,
                                  action: #selector(selectContentWidthSetting(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = setting.rawValue
            shortcutMenuBindings.attach(item, to: "width.\(setting.rawValue)")
            submenu.addItem(item)

            switch setting {
            case .normal:
                normalContentWidthMenuItem = item
            case .fullWidth:
                fullContentWidthMenuItem = item
            }
        }
        widthItem.submenu = submenu
        let insertIndex = viewMenu.items
            .firstIndex(where: { Self.appearanceMenuTitles.contains($0.title) })
            .map { $0 + 1 } ?? 0
        viewMenu.insertItem(widthItem, at: insertIndex)
        syncContentWidthMenuState()
    }

    private func applyAppearanceMode(_ mode: AppearanceMode, refreshEditorAppearance: Bool) {
        let appearance = mode.appearance
        NSApp.appearance = appearance
        for window in NSApp.windows {
            window.appearance = appearance
        }
        syncAppearanceMenuState()
        if refreshEditorAppearance {
            refreshDocumentEditorAppearance()
        }
        // Themed chrome (titlebar treatment, sidebar accents) is resolved
        // per scheme; an appearance switch must re-apply it immediately.
        applyThemeColorsSetting()
    }

    private func syncAppearanceMenuState() {
        let mode = AppearanceMode.current
        automaticAppearanceMenuItem?.state = mode == .automatic ? .on : .off
        lightAppearanceMenuItem?.state = mode == .light ? .on : .off
        darkAppearanceMenuItem?.state = mode == .dark ? .on : .off
    }

    private func syncContentWidthMenuState() {
        let setting = ContentWidthSetting.current
        normalContentWidthMenuItem?.state = setting == .normal ? .on : .off
        fullContentWidthMenuItem?.state = setting == .fullWidth ? .on : .off
    }

    private func refreshDocumentEditorAppearance() {
        documentWindowControllers.forEach { $0.applyEditorAppearance() }
    }

    /// The built-in presets, in gallery order, applied through the same
    /// `SettingsModel` path the toolbar's gallery uses.
    private func installThemesMenuItems() {
        guard let viewMenu = topLevelSubmenu(matching: Self.viewMenuTitles),
              viewMenu.items.first(where: {
                  Self.themesMenuTitles.contains($0.title)
              }) == nil else { return }

        let themesTitle = L("Themes")
        let themesItem = NSMenuItem(title: themesTitle, action: nil, keyEquivalent: "")
        setSymbolImage("paintpalette", on: themesItem)

        let submenu = NSMenu(title: themesTitle)
        themePresetMenuItems = ThemePreset.builtIn.map { preset in
            let item = NSMenuItem(title: preset.localizedName,
                                  action: #selector(selectThemePresetFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id
            submenu.addItem(item)
            return (preset, item)
        }
        themesItem.submenu = submenu
        let insertIndex = viewMenu.items
            .firstIndex(where: { Self.contentWidthMenuTitles.contains($0.title) })
            .map { $0 + 1 } ?? 0
        viewMenu.insertItem(themesItem, at: insertIndex)
        syncThemesMenuState()
    }

    private func syncThemesMenuState() {
        let applied = ThemePreset.applied()
        for entry in themePresetMenuItems {
            entry.item.state = entry.preset == applied ? .on : .off
        }
    }

    private func installViewPaneMenuItems() {
        guard let viewMenu = topLevelSubmenu(matching: Self.viewMenuTitles) else { return }
        guard viewMenu.items.first(where: { $0.action == #selector(toggleSidebarFromMenu(_:)) }) == nil else {
            return
        }

        // The xib's Show Sidebar item is replaced below by one that names the
        // state the click switches to.
        if let existing = viewMenu.items.first(where: {
            Self.showSidebarMenuTitles.contains($0.title)
        }) {
            viewMenu.removeItem(existing)
        }

        let insertIndex = (viewMenu.items.firstIndex(where: { $0.isSeparatorItem }) ?? -1) + 1

        let toggle = makeViewMenuItem(title: ViewMenuToggle.sidebar.title(isVisible: false),
                                      symbol: ViewMenuToggle.sidebar.symbolName,
                                      shortcut: "sidebar",
                                      action: #selector(toggleSidebarFromMenu(_:)))
        viewMenu.insertItem(toggle, at: insertIndex)
        sidebarToggleMenuItem = toggle

        let outline = makeViewMenuItem(title: L("Table of Contents"),
                                       symbol: "list.bullet.indent",
                                       shortcut: "outline",
                                       action: #selector(selectOutlineMode(_:)))
        viewMenu.insertItem(outline, at: insertIndex + 1)
        outlineMenuItem = outline

        let files = makeViewMenuItem(title: L("Project Navigator"),
                                     symbol: "folder",
                                     shortcut: "navigator",
                                     action: #selector(selectFilesMode(_:)))
        viewMenu.insertItem(files, at: insertIndex + 2)
        filesMenuItem = files

        // No target: the item travels the responder chain like Always on Top,
        // so it disables itself when no document window can take it and the
        // document window titles it — see `DocumentWindowController`.
        let inspector = makeViewMenuItem(title: ViewMenuToggle.inspector.title(isVisible: false),
                                         symbol: ViewMenuToggle.inspector.symbolName,
                                         shortcut: "inspector",
                                         action: #selector(DocumentWindowController.toggleInspector(_:)))
        inspector.target = nil
        viewMenu.insertItem(inspector, at: insertIndex + 3)

        viewMenu.insertItem(.separator(), at: insertIndex + 4)
    }

    private func installEditorModeMenu() {
        guard let viewMenu = topLevelSubmenu(matching: Self.viewMenuTitles) else { return }
        let root = NSMenuItem(title: L("Editing Mode"), action: nil, keyEquivalent: "")
        let modes = NSMenu()
        for mode in EditorMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectEditorModeFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            shortcutMenuBindings.attach(item, to: "mode.\(mode.rawValue)")
            modes.addItem(item)
        }
        root.submenu = modes
        let index = viewMenu.items.firstIndex { Self.actualSizeMenuTitles.contains($0.title) } ?? viewMenu.numberOfItems
        viewMenu.insertItem(root, at: index)

        let source = NSMenuItem(title: L("Toggle Markdown Source"),
                                action: #selector(toggleEditorSourceModeFromMenu(_:)), keyEquivalent: "")
        source.target = self
        shortcutMenuBindings.attach(source, to: "toggleSource")
        viewMenu.insertItem(source, at: index + 1)
        viewMenu.insertItem(.separator(), at: index + 2)
    }

    @objc private func selectEditorModeFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = EditorMode(rawValue: raw) else { return }
        // Every mode switch lands on the mode that was clicked; the check mark
        // next to the current mode is the whole feedback.
        activeDocumentWindowController?.setEditorMode(mode)
    }

    @objc private func toggleEditorSourceModeFromMenu(_ sender: Any?) {
        activeDocumentWindowController?.toggleEditorSourceMode()
    }

    private var focusedDocumentEditor: EditorViewController? {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil,
              let controller = window.windowController as? DocumentWindowController,
              let editor = controller.mainSplit?.editorViewController,
              editor.ownsFirstResponder else { return nil }
        return editor
    }

    private var editorForHistory: EditorViewController? {
        guard let editor = focusedDocumentEditor, editor.hasLoadedDocument, editor.mode == .wysiwyg else { return nil }
        return editor
    }

    private var trashHistoryNavigator: ProjectNavigatorView? {
        (NSApp.keyWindow?.windowController as? DocumentWindowController)?.mainSplit?.trashHistoryNavigator
    }

    private func installEditorPasteMenuAction() {
        for (selector, action) in [("paste:", #selector(pasteFromMenu(_:))),
                                   ("pasteAsPlainText:", #selector(pasteAsPlainTextFromMenu(_:)))] {
            guard let item = NSApp.mainMenu?.firstItem(where: { $0.action == NSSelectorFromString(selector) }) else { continue }
            item.action = action
            item.target = self
        }
    }

    @objc private func pasteFromMenu(_ sender: NSMenuItem) {
        if focusedDocumentEditor?.pasteImages(from: .general) == true { return }
        NSApp.sendAction(NSSelectorFromString("paste:"), to: nil, from: sender)
    }

    @objc private func pasteAsPlainTextFromMenu(_ sender: NSMenuItem) {
        if focusedDocumentEditor?.pastePlainText(from: .general) == true { return }
        NSApp.sendAction(NSSelectorFromString("pasteAsPlainText:"), to: nil, from: sender)
    }

    private func installEditorHistoryMenuActions() {
        for (selector, command) in [("undo:", "undo"), ("redo:", "redo")] {
            guard let item = NSApp.mainMenu?.firstItem(where: { $0.action == NSSelectorFromString(selector) }) else { continue }
            item.action = #selector(editHistoryFromMenu(_:))
            item.target = self
            item.representedObject = command
        }
    }

    private func fallbackHistoryAction(for item: NSMenuItem) -> Selector {
        NSSelectorFromString((item.representedObject as? String ?? "undo") + ":")
    }

    @objc private func editHistoryFromMenu(_ sender: NSMenuItem) {
        if let navigator = trashHistoryNavigator {
            navigator.performTrashHistory(sender.representedObject as? String == "redo" ? .redo : .undo)
        } else if let editor = editorForHistory, let command = sender.representedObject as? String {
            editor.exec(command)
        } else {
            NSApp.sendAction(fallbackHistoryAction(for: sender), to: nil, from: sender)
        }
    }

    private func installFormatMenu() {
        guard let mainMenu = NSApp.mainMenu,
              topLevelMenuItem(matching: Self.formatMenuTitles) == nil else { return }

        let menu = shortcutMenuBindings.makeFormatMenu(action: #selector(formatMarkdownFromMenu(_:)), target: self)
        let rootItem = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        rootItem.submenu = menu
        let insertIndex = mainMenu.items.firstIndex(where: {
            Self.viewMenuTitles.contains($0.title)
        }) ?? mainMenu.items.count
        mainMenu.insertItem(rootItem, at: insertIndex)
    }

    @objc private func formatMarkdownFromMenu(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        activeDocumentWindowController?.formatMarkdown(command)
    }

    private func makeViewMenuItem(title: String,
                                  symbol: String,
                                  shortcut: String,
                                  action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        shortcutMenuBindings.attach(item, to: shortcut)
        item.target = self
        setSymbolImage(symbol, on: item)
        return item
    }

    private func syncSidebarViewMenuState() {
        // A check mark would read as "hidden" next to a title that already
        // says which way the click goes, so the title does the whole job.
        sidebarToggleMenuItem?.state = .off
        guard let state = activeDocumentWindowController?.sidebarMenuState else {
            sidebarToggleMenuItem?.title = ViewMenuToggle.sidebar.title(isVisible: false)
            outlineMenuItem?.state = .off
            filesMenuItem?.state = .off
            return
        }
        sidebarToggleMenuItem?.title = ViewMenuToggle.sidebar.title(isVisible: state.sidebarVisible)
        outlineMenuItem?.state = (state.sidebarVisible && state.mode == .outline) ? .on : .off
        filesMenuItem?.state = (state.sidebarVisible && state.mode == .files) ? .on : .off
    }

    private func L(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    private func topLevelMenuItem(matching titles: Set<String>) -> NSMenuItem? {
        NSApp.mainMenu?.items.first { titles.contains($0.title) }
    }

    private func topLevelSubmenu(matching titles: Set<String>) -> NSMenu? {
        topLevelMenuItem(matching: titles)?.submenu
    }

    // Menus and items are found by title: the English one, and the one in
    // the running language, read from the tables that name the menu, so a
    // new translation needs no entry here.
    private static let fileMenuTitles = xibTitles("dMs-cI-mzQ", "File")
    private static let viewMenuTitles = xibTitles("H8h-7b-M4v", "View")
    private static let windowMenuTitles = xibTitles("aUF-d1-5bR", "Window")
    private static let showSidebarMenuTitles = xibTitles("kIP-vf-haE", "Show Sidebar")
    private static let actualSizeMenuTitles = xibTitles("mdp-zr-itm", "Actual Size")
    private static let formatMenuTitles = codeTitles("Format")
    private static let goMenuTitles = codeTitles("Go")
    private static let appearanceMenuTitles = codeTitles("Appearance")
    private static let contentWidthMenuTitles = codeTitles("Content Width")
    private static let themesMenuTitles = codeTitles("Themes")

    /// Titles of an item this file builds with `L(_:)`.
    private static func codeTitles(_ english: String) -> Set<String> {
        [english, NSLocalizedString(english, comment: "")]
    }

    /// Titles of a `MainMenu.xib` item, by its object id.
    private static func xibTitles(_ id: String, _ english: String) -> Set<String> {
        [english, Bundle.main.localizedString(forKey: "\(id).title", value: english, table: "MainMenu")]
    }
}


extension AppDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === NSApp.windowsMenu else { return }
        let entries = menu.items.compactMap { item -> (NSMenuItem, URL)? in
            guard let window = item.target as? NSWindow,
                  let controller = window.windowController as? DocumentWindowController,
                  let url = controller.currentFileURL else { return nil }
            return (item, url)
        }
        for (item, url) in entries {
            let duplicates = entries.filter { $0.1.lastPathComponent == url.lastPathComponent }
            guard duplicates.count > 1 else {
                item.title = url.lastPathComponent
                continue
            }
            let parents = url.deletingLastPathComponent().pathComponents.filter { $0 != "/" }
            var count = 1
            while count < parents.count {
                let suffix = parents.suffix(count).joined(separator: "/")
                let ambiguous = duplicates.contains { other in
                    other.1 != url && other.1.deletingLastPathComponent().pathComponents
                        .suffix(count).joined(separator: "/") == suffix
                }
                if !ambiguous { break }
                count += 1
            }
            item.title = "\(url.lastPathComponent) (\(parents.suffix(count).joined(separator: "/")))"
        }
    }
}

private extension NSMenu {
    /// The first item that matches, in this menu or in a submenu.
    func firstItem(where matches: (NSMenuItem) -> Bool) -> NSMenuItem? {
        for item in items {
            if matches(item) { return item }
            if let found = item.submenu?.firstItem(where: matches) { return found }
        }
        return nil
    }
}
