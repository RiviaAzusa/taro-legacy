//
//  DocumentWindowController+OpenTargets.swift
//  md-preview
//
//  The Open, Open-in-LLM, and Open-With toolbar items and their menus.
//

import Cocoa

extension DocumentWindowController {
    // MARK: - Deferred toolbar menus

    /// A menu whose items are built when it is about to open. The Open
    /// items' menus carry an icon per installed app, which AppKit loads
    /// from disk; none of that is visible until the menu drops down.
    func deferredMenu(replacing previous: NSMenu?, _ build: @escaping () -> NSMenu) -> NSMenu {
        if let previous {
            deferredToolbarMenuBuilders[ObjectIdentifier(previous)] = nil
        }
        let menu = NSMenu()
        menu.delegate = self
        deferredToolbarMenuBuilders[ObjectIdentifier(menu)] = build
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let build = deferredToolbarMenuBuilders[ObjectIdentifier(menu)] else { return }
        let built = build()
        let items = built.items
        built.removeAllItems()
        menu.items = items
    }

    // MARK: - Open

    /// Re-resolves the default hand-off app after Settings changes it.
    func refreshOpenTargets() {
        refreshOpenWithItem()
        refreshOpenInLLMItem()
        refreshOpenActionsItem()
    }

    func makeOpenActionsItem() -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: .openActions)
        let open = NSLocalizedString("Open", comment: "Open toolbar item label")
        item.label = open
        item.paletteLabel = open
        item.toolTip = NSLocalizedString("Open document in another app", comment: "Open toolbar item tooltip")
        item.target = self
        item.action = #selector(openActionsPrimaryAction(_:))
        item.showsIndicator = true
        openActionsItem = item
        refreshOpenActionsItem()
        return item
    }

    func refreshOpenActionsItem() {
        let editors = currentEditorCandidates()
        let defaultEditor = resolveDefaultEditor(among: editors)
        let llmApps = llmCandidates()
        let defaultLLM = resolveDefaultLLM(among: llmApps)
        let defaultAction = resolveDefaultOpenAction(editors: editors,
                                                     defaultEditor: defaultEditor,
                                                     llmApps: llmApps,
                                                     defaultLLM: defaultLLM)

        let primaryTitle = openActionsTitle(for: defaultAction)

        openActionsItem?.label = NSLocalizedString("Open", comment: "Open toolbar item label")
        openActionsItem?.image = openActionsImage(for: defaultAction)
        openActionsItem?.toolTip = primaryTitle ?? NSLocalizedString(
            "Open document in another app",
            comment: "Open toolbar item tooltip"
        )
        openActionsItem?.menu = deferredMenu(replacing: openActionsItem?.menu) { [weak self] in
            self?.buildOpenActionsMenu(editorCandidates: editors,
                                       llmCandidates: llmApps,
                                       defaultAction: defaultAction) ?? NSMenu()
        }
    }

    private func openActionsTitle(for selection: OpenActionSelection?) -> String? {
        switch selection {
        case .editor(let editor):
            return localizedOpenIn(displayName(for: editor.url))
        case .llm(let candidate):
            return localizedOpenIn(candidate.target.title)
        case nil:
            return nil
        }
    }

    func localizedOpenIn(_ applicationName: String) -> String {
        String(
            format: NSLocalizedString("Open in %@", comment: "Open toolbar item for a named application"),
            applicationName
        )
    }

    private func openActionsImage(for selection: OpenActionSelection?) -> NSImage {
        switch selection {
        case .editor(let editor):
            let editorURL = editor.url
            return openWithImage(for: editorURL)
        case .llm(let candidate):
            return openInLLMImage(for: candidate)
        case nil:
            return openWithImage(for: nil)
        }
    }

    private func resolveDefaultOpenAction(editors: [EditorCandidate],
                                          defaultEditor: EditorCandidate?,
                                          llmApps: [LLMCandidate],
                                          defaultLLM: LLMCandidate?) -> OpenActionSelection? {
        OpenTargetCatalog.resolveDefaultOpenAction(editors: editors,
                                                   defaultEditor: defaultEditor,
                                                   llmApps: llmApps,
                                                   defaultLLM: defaultLLM)
    }

    private func buildOpenActionsMenu(editorCandidates: [EditorCandidate],
                                      llmCandidates: [LLMCandidate],
                                      defaultAction: OpenActionSelection?) -> NSMenu {
        let menu = NSMenu()

        guard currentFileURL != nil || isPendingNewDocument else {
            menu.addItem(disabledItem(NSLocalizedString("No document open", comment: "Open menu empty state")))
            return menu
        }
        if editorCandidates.isEmpty && llmCandidates.isEmpty {
            menu.addItem(disabledItem(NSLocalizedString("No apps available", comment: "Open menu empty state")))
            return menu
        }

        if !llmCandidates.isEmpty {
            menu.addItem(disabledItem(NSLocalizedString("AI Apps", comment: "Open menu section header")))
            addLLMItems(llmCandidates, selection: defaultAction, to: menu)
        }
        if !editorCandidates.isEmpty {
            if !llmCandidates.isEmpty { menu.addItem(.separator()) }
            menu.addItem(disabledItem(NSLocalizedString("Editors", comment: "Open menu section header")))
            addEditorItems(editorCandidates, selection: defaultAction, to: menu)
        }
        return menu
    }

    private func addLLMItems(_ candidates: [LLMCandidate], selection: OpenActionSelection?, to menu: NSMenu) {
        for candidate in candidates {
            let selected: Bool
            if case .llm(let defaultCandidate) = selection {
                selected = candidate.target.id == defaultCandidate.target.id
            } else {
                selected = false
            }
            menu.addItem(openTargetItem(title: candidate.target.title, appURL: candidate.appURL,
                                        action: #selector(pickLLMTarget(_:)), value: candidate.target.id,
                                        selected: selected))
        }
    }

    private func addEditorItems(_ candidates: [EditorCandidate], selection: OpenActionSelection?, to menu: NSMenu) {
        for candidate in candidates {
            let selected: Bool
            if case .editor(let defaultCandidate) = selection {
                selected = sameEditor(candidate, defaultCandidate)
            } else {
                selected = false
            }
            menu.addItem(openTargetItem(title: displayName(for: candidate.url), appURL: candidate.url,
                                        action: #selector(pickEditor(_:)), value: candidate,
                                        selected: selected))
        }
    }

    private func openTargetItem(title: String, appURL: URL, action: Selector,
                                value: Any, selected: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        item.image = OpenTargetCatalog.icon(for: appURL, size: 16)
        item.state = selected ? .on : .off
        return item
    }

    @objc private func openActionsPrimaryAction(_ sender: Any?) {
        let editors = currentEditorCandidates()
        let defaultEditor = resolveDefaultEditor(among: editors)
        let llmApps = llmCandidates()
        let defaultLLM = resolveDefaultLLM(among: llmApps)
        guard let defaultAction = resolveDefaultOpenAction(editors: editors,
                                                           defaultEditor: defaultEditor,
                                                           llmApps: llmApps,
                                                           defaultLLM: defaultLLM) else {
            NSSound.beep()
            return
        }

        switch defaultAction {
        case .editor(let editor):
            launchCurrentDocument(with: editor.url)
        case .llm(let target):
            openInLLM(target)
        }
    }

    // MARK: - Open in LLM

    private static let llmDeepLinkCharacterLimit = 12_000
    private static let claudeColdLaunchDeepLinkDelay: TimeInterval = 1.25
    private static let chatGPTColdLaunchFileOpenDelay: TimeInterval = 1.25

    var hasLLMTargetsAvailable: Bool {
        !llmCandidates().isEmpty
    }

    func makeOpenInLLMItem() -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: .openInLLM)
        let openInLLM = NSLocalizedString("Open in LLM", comment: "Open in LLM toolbar item label")
        item.label = openInLLM
        item.paletteLabel = openInLLM
        item.toolTip = NSLocalizedString("Open document in an LLM app", comment: "Open in LLM toolbar item tooltip")
        item.target = self
        item.action = #selector(openInLLMPrimaryAction(_:))
        item.showsIndicator = true
        openInLLMItem = item
        refreshOpenInLLMItem()
        return item
    }

    func refreshOpenInLLMItem() {
        let candidates = llmCandidates()
        guard !candidates.isEmpty else {
            removeOpenInLLMToolbarItem()
            return
        }
        let resolvedDefault = resolveDefaultLLM(among: candidates)
        let openInTitle = resolvedDefault.map { localizedOpenIn($0.target.title) }
        openInLLMItem?.label = openInTitle ?? NSLocalizedString("Open in LLM", comment: "Open in LLM toolbar item label")
        openInLLMItem?.image = openInLLMImage(for: resolvedDefault)
        openInLLMItem?.toolTip = openInTitle ?? NSLocalizedString(
            "Open document in an LLM app",
            comment: "Open in LLM toolbar item tooltip"
        )
        openInLLMItem?.menu = deferredMenu(replacing: openInLLMItem?.menu) { [weak self] in
            self?.buildOpenInLLMMenu(candidates: candidates,
                                     defaultTarget: resolvedDefault) ?? NSMenu()
        }
    }

    private func removeOpenInLLMToolbarItem() {
        guard let toolbar = documentWindow.toolbar,
              let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .openInLLM }) else {
            return
        }
        toolbar.removeItem(at: index)
    }

    func openInLLMImage(for candidate: LLMCandidate?) -> NSImage {
        if let appURL = candidate?.appURL {
            return OpenTargetCatalog.icon(for: appURL, size: 20)
        }
        return NSImage(systemSymbolName: "bubble.left",
                       accessibilityDescription: NSLocalizedString("Open in LLM", comment: "Open in LLM toolbar image")) ?? NSImage()
    }

    func llmCandidates() -> [LLMCandidate] {
        OpenTargetCatalog.llmCandidates()
    }

    func resolveDefaultLLM(among candidates: [LLMCandidate]) -> LLMCandidate? {
        OpenTargetCatalog.resolveDefaultLLM(among: candidates)
    }

    private func buildOpenInLLMMenu(candidates: [LLMCandidate],
                                    defaultTarget: LLMCandidate?) -> NSMenu {
        let menu = NSMenu()

        guard currentFileURL != nil || isPendingNewDocument else {
            menu.addItem(disabledItem(NSLocalizedString("No document open", comment: "Open menu empty state")))
            return menu
        }
        guard !candidates.isEmpty else {
            menu.addItem(disabledItem(NSLocalizedString("No LLM apps available", comment: "Open menu empty state")))
            return menu
        }

        menu.addItem(disabledItem(NSLocalizedString("Open in LLM…", comment: "Open in LLM menu header")))
        addLLMItems(candidates, selection: defaultTarget.map { .llm($0) }, to: menu)
        return menu
    }

    @objc private func openInLLMPrimaryAction(_ sender: Any?) {
        let candidates = llmCandidates()
        guard let target = resolveDefaultLLM(among: candidates) else {
            NSSound.beep()
            return
        }
        openInLLM(target)
    }

    /// Opens the document in the chosen app for this one hand-off. The
    /// default the toolbar's primary button uses is changed in Settings only.
    @objc private func pickLLMTarget(_ sender: NSMenuItem) {
        guard let targetID = sender.representedObject as? String,
              let candidate = llmCandidates().first(where: { $0.target.id == targetID }) else { return }
        openInLLM(candidate)
    }

    private func openInLLM(_ candidate: LLMCandidate) {
        selected?.prepareHandoff(embeddingMarkdown: candidate.target.handoff == .claudeCodeDesktop) { [weak self] url, body in
            self?.sendToLLM(candidate, fileURL: url, markdown: body)
        }
    }

    private func sendToLLM(_ candidate: LLMCandidate, fileURL: URL, markdown: String?) {
        let folderURL = fileURL.deletingLastPathComponent()

        switch candidate.target.handoff {
        case .codexDesktop:
            let prompt = llmPathPrompt(for: fileURL)
            if let url = codexDeepLink(prompt: prompt, folderURL: folderURL) {
                openLink(url, candidate: candidate)
            } else {
                copyPromptAndOpen(candidate: candidate, prompt: prompt)
            }
        case .claudeCodeDesktop:
            guard let markdown else { return }
            let prompt = llmEmbeddedMarkdownPrompt(for: fileURL, markdown: markdown)
            if prompt.count <= Self.llmDeepLinkCharacterLimit,
               let url = claudeCodeDeepLink(prompt: prompt, folderURL: folderURL) {
                openDeepLink(url, afterLaunchingIfNeeded: candidate, delay: Self.claudeColdLaunchDeepLinkDelay)
            } else {
                copyPromptAndOpen(candidate: candidate, prompt: prompt)
            }
        case .chatGPTDocumentOpen:
            openDocumentInChatGPT(fileURL, candidate: candidate)
        default:
            let prompt = llmPathPrompt(for: fileURL)
            copyPromptAndOpen(candidate: candidate, prompt: prompt)
        }
    }

    private func openLink(_ url: URL, candidate: LLMCandidate) {
        if !NSWorkspace.shared.open(url) { showOpenFailure(candidate.appURL) }
    }

    private func openDeepLink(_ url: URL, afterLaunchingIfNeeded candidate: LLMCandidate, delay: TimeInterval) {
        guard !isRunning(candidate) else {
            openLink(url, candidate: candidate)
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: candidate.appURL,
            configuration: configuration
        ) { [weak self] _, error in
            if let error {
                self?.showOpenFailure(candidate.appURL, error: error)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                self?.openLink(url, candidate: candidate)
            }
        }
    }

    private func openDocumentInChatGPT(_ fileURL: URL, candidate: LLMCandidate) {
        if isRunning(candidate) {
            launch(fileURL, with: candidate.appURL)
            return
        }

        let delay = Self.chatGPTColdLaunchFileOpenDelay
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: candidate.appURL,
            configuration: configuration
        ) { [weak self] _, error in
            if let error {
                self?.showOpenFailure(candidate.appURL, error: error)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                self?.launch(fileURL, with: candidate.appURL)
            }
        }
    }

    private func isRunning(_ candidate: LLMCandidate) -> Bool {
        candidate.target.bundleIDs.contains { bundleID in
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        }
    }

    private func copyPromptAndOpen(candidate: LLMCandidate, prompt: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(prompt, forType: .string) else {
            showHandoffError(NSLocalizedString("Could not copy the prompt.", comment: "Clipboard handoff failure"))
            return
        }
        showPromptCopied()

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: candidate.appURL,
            configuration: configuration
        ) { [weak self] _, error in
            if let error { self?.showOpenFailure(candidate.appURL, error: error) }
        }
    }

    private func codexDeepLink(prompt: String, folderURL: URL) -> URL? {
        var components = URLComponents()
        components.scheme = "codex"
        components.host = "new"
        components.queryItems = [
            URLQueryItem(name: "prompt", value: prompt),
            URLQueryItem(name: "path", value: folderURL.path)
        ]
        return components.url
    }

    private func claudeCodeDeepLink(prompt: String, folderURL: URL) -> URL? {
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "code"
        components.path = "/new"
        components.queryItems = [
            URLQueryItem(name: "q", value: prompt),
            URLQueryItem(name: "folder", value: folderURL.path)
        ]
        return components.url
    }

    private func llmPathPrompt(for fileURL: URL) -> String {
        """
        Open this Markdown file and use it as the working context:
        \(fileURL.path)
        """
    }

    private func llmEmbeddedMarkdownPrompt(for fileURL: URL, markdown: String) -> String {
        return """
        Use this Markdown document as the working context.

        The local path is included only as a reference. Do not rely on opening it to read the document contents.

        File name: \(fileURL.lastPathComponent)
        Local path: \(fileURL.path)

        Markdown content:
        ````markdown
        \(markdown)
        ````
        """
    }

    // MARK: - Open With

    func makeOpenWithItem() -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: .openWith)
        let openWith = NSLocalizedString("Open With", comment: "Open With toolbar item label")
        item.label = openWith
        item.paletteLabel = openWith
        item.toolTip = NSLocalizedString("Open in another editor", comment: "Open With toolbar item tooltip")
        item.target = self
        item.action = #selector(openWithPrimaryAction(_:))
        item.showsIndicator = true
        openWithItem = item
        refreshOpenWithItem()
        return item
    }

    func refreshOpenWithItem() {
        let candidates = currentEditorCandidates()
        let resolvedDefault = resolveDefaultEditor(among: candidates)
        let openInTitle = resolvedDefault.map { localizedOpenIn(displayName(for: $0.url)) }
        openWithItem?.label = openInTitle ?? NSLocalizedString("Open With", comment: "Open With toolbar item label")
        openWithItem?.image = openWithImage(for: resolvedDefault?.url)
        openWithItem?.toolTip = openInTitle ?? NSLocalizedString(
            "Open in another editor",
            comment: "Open With toolbar item tooltip"
        )
        openWithItem?.menu = deferredMenu(replacing: openWithItem?.menu) { [weak self] in
            self?.buildOpenWithMenu(candidates: candidates,
                                    defaultEditor: resolvedDefault) ?? NSMenu()
        }
    }

    func openWithImage(for url: URL?) -> NSImage {
        if let url {
            return OpenTargetCatalog.icon(for: url, size: 20)
        }
        return NSImage(systemSymbolName: "highlighter",
                       accessibilityDescription: NSLocalizedString("Open With", comment: "Open With toolbar image")) ?? NSImage()
    }

    @objc private func openWithPrimaryAction(_ sender: Any?) {
        let candidates = currentEditorCandidates()
        if let editor = resolveDefaultEditor(among: candidates) {
            launchCurrentDocument(with: editor.url)
        }
    }

    private func currentEditorCandidates() -> [EditorCandidate] {
        if let currentFileURL { return editorCandidates(for: currentFileURL) }
        return isPendingNewDocument ? OpenTargetCatalog.markdownEditorCandidates() : []
    }

    func editorCandidates(for fileURL: URL) -> [EditorCandidate] {
        OpenTargetCatalog.editorCandidates(for: fileURL)
    }

    func resolveDefaultEditor(among candidates: [EditorCandidate]) -> EditorCandidate? {
        OpenTargetCatalog.resolveDefaultEditor(among: candidates)
    }

    private func buildOpenWithMenu(candidates: [EditorCandidate],
                                   defaultEditor: EditorCandidate?) -> NSMenu {
        let menu = NSMenu()

        guard currentFileURL != nil || isPendingNewDocument else {
            menu.addItem(disabledItem(NSLocalizedString("No document open", comment: "Open menu empty state")))
            return menu
        }
        guard !candidates.isEmpty else {
            menu.addItem(disabledItem(NSLocalizedString("No editors available", comment: "Open menu empty state")))
            return menu
        }

        menu.addItem(disabledItem(NSLocalizedString("Open with…", comment: "Open With menu header")))
        addEditorItems(candidates, selection: defaultEditor.map { .editor($0) }, to: menu)
        return menu
    }

    func displayName(for appURL: URL) -> String {
        OpenTargetCatalog.displayName(for: appURL)
    }

    func sameEditor(_ lhs: EditorCandidate, _ rhs: EditorCandidate) -> Bool {
        OpenTargetCatalog.sameEditor(lhs, rhs)
    }

    func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// Opens the document in the chosen editor for this one hand-off. The
    /// default the toolbar's primary button uses is changed in Settings only.
    @objc private func pickEditor(_ sender: NSMenuItem) {
        guard let candidate = sender.representedObject as? EditorCandidate else { return }
        launchCurrentDocument(with: candidate.url)
    }

    func launchCurrentDocument(with appURL: URL) {
        selected?.prepareHandoff { [weak self] url, _ in self?.launch(url, with: appURL) }
    }

    func launch(_ fileURL: URL, with appURL: URL) {
        NSWorkspace.shared.open(
            [fileURL],
            withApplicationAt: appURL,
            configuration: NSWorkspace.OpenConfiguration()
        ) { [weak self] _, error in
            if let error { self?.showOpenFailure(appURL, error: error) }
        }
    }
}
