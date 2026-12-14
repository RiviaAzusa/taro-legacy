//
//  DocumentSession+Find.swift
//  md-preview
//
//  The search toolbar item and the find bar.
//

import Cocoa

extension DocumentWindowController {
    func makeSearchItem() -> NSToolbarItem {
        let item = NSSearchToolbarItem(itemIdentifier: .search)
        let searchInDocument = NSLocalizedString(
            "Search in Document",
            comment: "Toolbar search field tooltip and placeholder"
        )
        item.label = NSLocalizedString("Search", comment: "Toolbar search item label")
        item.toolTip = searchInDocument
        item.preferredWidthForSearchField = 320
        item.searchField.placeholderString = searchInDocument
        item.searchField.sendsSearchStringImmediately = true
        searchField = item.searchField
        bindSearchField()
        return item
    }

    func bindSearchField() {
        searchField?.target = selected
        searchField?.action = #selector(DocumentSession.searchFieldDidChange(_:))
        searchField?.delegate = selected
        searchField?.stringValue = selected?.toolbarQuery ?? ""
    }
}

extension DocumentSession {
    private var searchField: NSSearchField? { activeHost?.searchField }

    @objc fileprivate func searchFieldDidChange(_ sender: NSSearchField) {
        // Coalesce per-keystroke finds — running the full DOM rewrite + JS
        // round-trip on every char is the dominant stall source on big docs.
        // Empty queries (e.g. user cleared the field) bypass the debounce so
        // the highlight teardown happens immediately.
        let query = sender.stringValue
        guard query != lastFindQuery else { return }
        lastFindQuery = query
        pendingFindWork?.cancel()
        if query.isEmpty {
            pendingFindWork = nil
            runFind(query: query)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.runFind(query: query, recordQuery: true)
        }
        pendingFindWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.findDebounceDelay, execute: work
        )
    }

    private var activeSearchField: NSSearchField? {
        if let field = findBar?.searchField, !field.isHidden { return field }
        return searchField
    }

    func findSelection(_ text: String) {
        focusToolbarSearch()
        activeSearchField?.stringValue = text
        runFind(query: text, recordQuery: true)
    }

    func refreshDocumentFind() {
        if !lastFindQuery.isEmpty { runFind(query: lastFindQuery) }
    }

    func resetDocumentFind() {
        toolbarQuery = ""
        searchField?.stringValue = ""
        findBar?.searchField.isHidden = true
        runFind(query: "")
    }

    private func runFind(query: String, step: Bool = false, backwards: Bool = false, recordQuery: Bool = false) {
        pendingFindWork?.cancel()
        pendingFindWork = nil
        lastFindQuery = query
        let editor = panes.editorViewController
        if step && query == appliedFind.text && appliedFind.mode == searchMode {
            editor.moveFind(backwards: backwards)
            return
        }
        appliedFind.set(query, mode: searchMode, recordingTo: recordQuery ? NSPasteboard(name: .find) : nil)
        if query.isEmpty {
            if findBar?.searchField.isHidden == false { findBar?.update(matchCount: 0, currentIndex: 0) }
            else { setFindBarVisible(false) }
        }
        editor.find(query, beginsWith: searchMode == .beginsWith, queryID: appliedFind.id)
    }

    func control(_ control: NSControl,
                 textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        guard control === activeSearchField,
              let command = FindSearchCommand.forSelector(
                commandSelector,
                modifierFlags: NSEvent.modifierFlags
              ) else {
            return false
        }
        switch command {
        case .step(let backwards):
            findFromToolbar(backwards: backwards)
        case .dismiss:
            dismissFindBar(cancel: true)
        }
        return true
    }

    func updateDocumentFind(queryID: Int, result: FindResult) {
        guard queryID == appliedFind.id, !appliedFind.text.isEmpty,
              appliedFind.text == lastFindQuery else { return }
        installFindBar()
        findBar?.update(matchCount: result.total, currentIndex: result.index)
        setFindBarVisible(true)
    }

    private func setFindBarVisible(_ visible: Bool) {
        guard let overlay = findBarOverlay, overlay.isHidden == visible else { return }
        overlay.isHidden = !visible
        // The editor pads its page below every visible overlay.
    }

    /// A content overlay like the formatting bar, not a titlebar accessory:
    /// AppKit pins the native tab bar below every accessory, so an
    /// accessory find bar sat above the tabs and shoved them down on every
    /// appearance. The overlay never reflows the layout — see
    /// DocumentSession.editBar.
    /// Built on the first search, not at window setup: the bar is hidden
    /// until then and cost ~20 ms on the launch path.
    func installFindBar() {
        guard findBar == nil else { return }
        let bar = FindBar(
            frame: NSRect(x: 0, y: 0, width: 600, height: FindBar.preferredHeight)
        )
        bar.onPrevious = { [weak self] in self?.findFromToolbar(backwards: true) }
        bar.onNext = { [weak self] in self?.findFromToolbar(backwards: false) }
        bar.searchField.placeholderString = NSLocalizedString("Search in Document", comment: "")
        bar.searchField.sendsSearchStringImmediately = true
        bar.searchField.target = self
        bar.searchField.action = #selector(searchFieldDidChange(_:))
        bar.searchField.delegate = self
        bar.onCancel = { [weak self] in self?.dismissFindBar(cancel: true) }
        bar.onDone = { [weak self] in self?.dismissFindBar() }
        bar.onModeChanged = { [weak self] mode in self?.searchModeDidChange(mode) }
        self.findBar = bar

        let container = EditAccessoryContainerView(overlayBackdrop: true)
        // The find bar floats over the top of the web view below the
        // formatting slot, using its own backdrop and bottom hairline.
        bar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: FindBar.preferredHeight),
        ])
        let hairline = NSBox()
        hairline.boxType = .separator
        hairline.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hairline)
        NSLayoutConstraint.activate([
            hairline.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.isHidden = true
        panes.installFindOverlay(container)
        findBarOverlay = container
    }

    private func dismissFindBar(cancel: Bool = false) {
        pendingFindWork?.cancel()
        pendingFindWork = nil
        if !cancel && lastFindQuery != appliedFind.text {
            runFind(query: lastFindQuery, recordQuery: true)
        }
        if FindSearchCommand.isResponderInFindChrome(
            documentWindow.firstResponder,
            searchField: activeSearchField,
            overlay: findBarOverlay
        ) {
            documentWindow.makeFirstResponder(nil)
        }
        searchField?.stringValue = activeSearchField?.stringValue ?? ""
        lastFindQuery = ""
        appliedFind.set("", mode: searchMode, recordingTo: nil)
        findBar?.searchField.isHidden = true
        setFindBarVisible(false)
        panes.editorViewController.finishFind(cancel: cancel)
        if !isShowingEmptyState {
            panes.editorViewController.focusEditor()
        }
    }

    func handleFindAction(_ sender: Any?) {
        let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? 1
        switch tag {
        case NSTextFinder.Action.nextMatch.rawValue:
            findFromToolbar(backwards: false)
        case NSTextFinder.Action.previousMatch.rawValue:
            findFromToolbar(backwards: true)
        default:
            focusToolbarSearch()
        }
    }

    private func findFromToolbar(backwards: Bool) {
        let value = activeSearchField?.stringValue ?? ""
        let query = value.isEmpty ? NSPasteboard(name: .find).string(forType: .string)
            ?? "" : value
        guard !query.isEmpty else {
            focusToolbarSearch()
            return
        }
        activeSearchField?.stringValue = query
        runFind(query: query, step: true, backwards: backwards)
    }

    private func searchModeDidChange(_ mode: SearchMode) {
        guard mode != searchMode else { return }
        searchMode = mode
        guard findBarOverlay?.isHidden == false,
              let query = activeSearchField?.stringValue, !query.isEmpty else { return }
        runFind(query: query)
    }

    private func focusToolbarSearch() {
        let fallback = searchField?.window !== documentWindow || searchField?.isHiddenOrHasHiddenAncestor == true
        if fallback {
            installFindBar()
            setFindBarVisible(true)
        }
        findBar?.searchField.isHidden = !fallback
        guard let searchField = activeSearchField else { return }
        if !lastFindQuery.isEmpty { searchField.stringValue = lastFindQuery }
        documentWindow.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }
}

extension DocumentWindowController {
    @IBAction func performFindPanelAction(_ sender: Any?) {
        selected?.handleFindAction(sender)
    }

    @IBAction override func performTextFinderAction(_ sender: Any?) {
        selected?.handleFindAction(sender)
    }

}
