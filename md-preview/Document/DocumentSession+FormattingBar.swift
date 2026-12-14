//
//  DocumentSession+FormattingBar.swift
//  md-preview
//
//  The formatting accessory bar shown while editing.
//

import Cocoa
import SwiftUI

extension DocumentSession {
    // MARK: Formatting bar

    /// Common Markdown actions shown while editing. macOS 26+ gets Xcode's
    /// top-right floating glass groups; older systems retain the full-width
    /// Preview-style accessory row. Both live in the content host rather
    /// than the titlebar, so toggling edit mode cannot move the native tab
    /// bar.
    func showEditAccessory() {
        guard editBar == nil else { return }

        if #available(macOS 26.0, *) {
            showLiquidGlassEditAccessory()
            return
        }

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        func formatButton(_ symbol: String, _ command: String, _ tip: String) -> NSButton {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(symbolConfig) ?? NSImage()
            let button = NSButton(image: image, target: self, action: #selector(formatCommand(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(command)
            // Preview-style: small bare icons, bezel only under the pointer.
            button.bezelStyle = .accessoryBar
            button.controlSize = .small
            button.showsBorderOnlyWhileMouseInside = true
            button.toolTip = tip
            // The accessory-bar bezel pads the icon generously; a fixed
            // width tightens the leading/trailing space around the glyph.
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
            return button
        }

        // Plain button with a composed icon+chevron face: unlike a pull-down,
        // the chevron stays visible when the hover-only bezel is hidden.
        let headingTitle = NSLocalizedString("Heading", comment: "Formatting toolbar heading button")
        let headingIcon = NSImage(systemSymbolName: "textformat.size",
                                  accessibilityDescription: headingTitle)?
            .withSymbolConfiguration(symbolConfig) ?? NSImage()
        let headingChevron = NSImage(systemSymbolName: "chevron.down",
                                     accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .semibold)) ?? NSImage()
        let headingFace = composedImage(headingIcon, chevron: headingChevron, gap: 4, isTemplate: true)
        let headings = NSButton(image: headingFace, target: self,
                                action: #selector(showHeadingMenu(_:)))
        headings.bezelStyle = .accessoryBar
        headings.controlSize = .small
        headings.showsBorderOnlyWhileMouseInside = true
        headings.toolTip = headingTitle
        headings.translatesAutoresizingMaskIntoConstraints = false
        headings.widthAnchor.constraint(equalToConstant: 44).isActive = true

        let sourceModeTitle = NSLocalizedString("Show Markdown Source", comment: "Formatting toolbar tooltip")
        let views: [NSView] = [
            headings,
            separatorView(),
            formatButton("bold", "bold", NSLocalizedString("Bold", comment: "Formatting toolbar tooltip")),
            formatButton("italic", "italic", NSLocalizedString("Italic", comment: "Formatting toolbar tooltip")),
            formatButton("strikethrough", "strikethrough", NSLocalizedString("Strikethrough", comment: "Formatting toolbar tooltip")),
            separatorView(),
            formatButton("list.bullet", "bulletList", NSLocalizedString("Bulleted List", comment: "Formatting toolbar tooltip")),
            formatButton("list.number", "orderedList", NSLocalizedString("Numbered List", comment: "Formatting toolbar tooltip")),
            formatButton("checklist", "taskList", NSLocalizedString("Task List", comment: "Formatting toolbar tooltip")),
            formatButton("text.quote", "quote", NSLocalizedString("Block Quote", comment: "Formatting toolbar tooltip")),
            separatorView(),
            formatButton("chevron.left.forwardslash.chevron.right", "code", NSLocalizedString("Inline Code", comment: "Formatting toolbar tooltip")),
            formatButton("link", "link", NSLocalizedString("Link", comment: "Formatting toolbar tooltip")),
            separatorView(),
            moreFormattingButton(),
            sourceModeButton(formatButton(Self.sourceModeSymbol, Self.sourceModeButtonID, sourceModeTitle)),
        ]
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 2
        // Buttons stay tight (2px); the group dividers get room to breathe.
        for (index, view) in views.enumerated() where view is NSBox {
            if index > 0 { stack.setCustomSpacing(8, after: views[index - 1]) }
            stack.setCustomSpacing(8, after: view)
        }
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 12, bottom: 11, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Older systems use the native titlebar material behind the row.
        let container = EditAccessoryContainerView()
        // One row reserved in every mode: see FormattingBarSlot.
        container.heightAnchor.constraint(equalToConstant: FormattingBarMetrics.slotHeight).isActive = true
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),
        ])
        if #unavailable(macOS 27.0) {
            let hairline = NSBox()
            hairline.boxType = .separator
            hairline.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(hairline)
            NSLayoutConstraint.activate([
                hairline.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                hairline.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                hairline.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        }

        panes.installFormattingBar(container)
        editBar = container
        updateSourceModeButton()
    }

    /// Xcode's Markdown canvas uses compact, independently shaped glass
    /// groups floating over the document instead of a full-width formatting
    /// row. Keep the established accessory-bar treatment on older systems,
    /// where Liquid Glass is unavailable.
    @available(macOS 26.0, *)
    private func showLiquidGlassEditAccessory() {
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.textColor]))
        let chevronConfig = NSImage.SymbolConfiguration(pointSize: 8, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.textColor]))

        func iconButton(_ symbol: String,
                        command: String,
                        tip: String,
                        width: CGFloat = 36) -> NSButton {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(symbolConfig) ?? NSImage()
            let button = NSButton(image: image, target: self, action: #selector(formatCommand(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(command)
            configureGlassButton(button, tip: tip, width: width)
            button.setButtonType(["bold", "italic", "strikethrough"].contains(command)
                ? .momentaryPushIn : .pushOnPushOff)
            return button
        }

        func menuButton(title: String? = nil,
                        symbol: String? = nil,
                        tip: String,
                        action: Selector,
                        width: CGFloat) -> NSButton {
            let button = NSButton(title: title ?? "", target: self, action: action)
            if #available(macOS 27.0, *), title != nil {
                button.cell = CenteredFormattingButtonCell(textCell: title ?? "")
                button.target = self
                button.action = action
            }
            let primaryImage = symbol.flatMap {
                NSImage(systemSymbolName: $0, accessibilityDescription: tip)?
                    .withSymbolConfiguration(symbolConfig)
            }
            let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(chevronConfig) ?? NSImage()
            if let primaryImage {
                button.image = composedImage(primaryImage, chevron: chevron, gap: 5)
                button.imagePosition = .imageOnly
            } else {
                button.image = chevron
                button.imagePosition = .imageTrailing
                button.font = .systemFont(ofSize: 13, weight: .medium)
            }
            configureGlassButton(button, tip: tip, width: width)
            return button
        }

        let bodyTitle = NSLocalizedString("Body", comment: "Formatting toolbar body style button")
        let headings = menuButton(title: bodyTitle,
                                  tip: NSLocalizedString("Text Style", comment: "Formatting toolbar heading button"),
                                  action: #selector(showHeadingMenu(_:)),
                                  width: 70)
        headings.identifier = NSUserInterfaceItemIdentifier("heading")

        let emphasis = glassButtonGroup([
            iconButton("bold", command: "bold",
                       tip: NSLocalizedString("Bold", comment: "Formatting toolbar tooltip")),
            iconButton("italic", command: "italic",
                       tip: NSLocalizedString("Italic", comment: "Formatting toolbar tooltip")),
            iconButton("strikethrough", command: "strikethrough",
                       tip: NSLocalizedString("Strikethrough", comment: "Formatting toolbar tooltip")),
        ])
        let link = glassButtonGroup([
            iconButton("link", command: "link",
                       tip: NSLocalizedString("Link", comment: "Formatting toolbar tooltip"),
                       width: 28),
        ])
        let lists = menuButton(symbol: "list.bullet",
                               tip: NSLocalizedString("Lists", comment: "Formatting toolbar list menu"),
                               action: #selector(showListMenu(_:)),
                               width: 54)
        let add = menuButton(symbol: "plus",
                             tip: NSLocalizedString("More Formatting", comment: "Formatting toolbar more menu"),
                             action: #selector(showMoreFormattingMenu(_:)),
                             width: 52)

        let source = sourceModeButton(iconButton(
            Self.sourceModeSymbol, command: Self.sourceModeButtonID,
            tip: NSLocalizedString("Show Markdown Source", comment: "Formatting toolbar tooltip")))

        let groupStack = NSStackView(views: [
            glassButtonGroup([headings]),
            emphasis,
            link,
            glassButtonGroup([lists]),
            glassButtonGroup([add]),
            glassButtonGroup([source]),
        ])
        groupStack.orientation = .horizontal
        groupStack.alignment = .centerY
        groupStack.spacing = 8
        groupStack.translatesAutoresizingMaskIntoConstraints = false
        groupStack.setHuggingPriority(.required, for: .horizontal)
        groupStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        // The container batches the real glass descendants below; unlike an
        // NSGlassEffectView it does not render a surface of its own.
        let groups = NSGlassEffectContainerView()
        groups.spacing = 4
        groups.contentView = groupStack
        groups.translatesAutoresizingMaskIntoConstraints = false
        groups.setContentHuggingPriority(.required, for: .horizontal)
        groups.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            groupStack.leadingAnchor.constraint(equalTo: groups.leadingAnchor),
            groupStack.trailingAnchor.constraint(equalTo: groups.trailingAnchor),
            groupStack.topAnchor.constraint(equalTo: groups.topAnchor),
            groupStack.bottomAnchor.constraint(equalTo: groups.bottomAnchor),
        ])

        let container = EditAccessoryContainerView(floatingGlass: true)
        container.addSubview(groups)
        container.widthChanged = { [weak self, weak headings, weak link, weak groupStack] width in
            guard let self, let headings else { return }
            link?.isHidden = width < 450
            groupStack?.spacing = width < 480 ? 4 : 8
            self.updateHeadingButton(headings, level: self.panes.editorViewController.formatting?.heading ?? 0,
                                     width: width)
        }
        container.cursorContentView = groups
        // macOS 27 supplies the native header edge; only macOS 26 needs this.
        if #unavailable(macOS 27.0) {
            let headerSeparator = NSBox()
            headerSeparator.boxType = .separator
            headerSeparator.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(headerSeparator)
            NSLayoutConstraint.activate([
                headerSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                headerSeparator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                headerSeparator.topAnchor.constraint(equalTo: container.topAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            // Float at the editor's trailing edge, independent of the page's
            // text gutter or centered reading column.
            groups.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 12),
            groups.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            groups.topAnchor.constraint(equalTo: container.topAnchor, constant: FormattingBarMetrics.floatingTopInset),
            groups.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            // One row reserved in every mode: see FormattingBarSlot.
            container.heightAnchor.constraint(equalToConstant: FormattingBarMetrics.slotHeight),
        ])

        panes.installFormattingBar(container)
        editBar = container
        updateSourceModeButton()
    }

    /// Turns a bar button into the switch between the formatted style and
    /// the Markdown source. It shows the app-wide setting, so every window's
    /// button follows a change.
    private func sourceModeButton(_ button: NSButton) -> NSButton {
        button.action = #selector(toggleSourceModeFromBar(_:))
        button.setButtonType(.pushOnPushOff)
        return button
    }

    private static let sourceModeButtonID = "sourceMode"
    private static let sourceModeSymbol = "doc.plaintext"

    @objc private func toggleSourceModeFromBar(_ sender: NSButton) {
        toggleEditorSourceMode()
    }

    func updateSourceModeButton() {
        guard let editBar else { return }
        func update(_ view: NSView) {
            if let button = view as? NSButton, button.identifier?.rawValue == Self.sourceModeButtonID {
                showActive(editorMode == .source, on: button, symbol: Self.sourceModeSymbol)
                return
            }
            view.subviews.forEach(update)
        }
        update(editBar)
    }

    /// The bar's "on" look for a symbol button.
    private func showActive(_ active: Bool, on button: NSButton, symbol: String) {
        guard #available(macOS 26.0, *) else {
            button.state = active ? .on : .off
            return
        }
        // The state tints only the glyph. Keeping the native button off
        // avoids its filled selected bezel.
        button.state = .off
        // The native state stays off, so say the real one to assistive apps.
        button.setAccessibilityValue(NSNumber(value: active))
        button.contentTintColor = active ? .systemBlue : .textColor
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [active ? .systemBlue : .textColor]))
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: button.toolTip)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = false
        button.image = image
    }

    @available(macOS 26.0, *)
    private func glassButtonGroup(_ views: [NSView]) -> NSGlassEffectView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        // One surface per group keeps B/I/S in a single capsule. On systems
        // with interactive glass, the material itself follows the pointer.
        let glass = FormattingGlassView()
        glass.style = .regular
        glass.cornerRadius = 14
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = true
        }
        glass.contentView = stack
        glass.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.topAnchor),
            stack.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
            glass.heightAnchor.constraint(equalToConstant: FormattingBarMetrics.controlHeight),
        ])
        glass.setContentHuggingPriority(.required, for: .horizontal)
        return glass
    }

    @available(macOS 26.0, *)
    private func configureGlassButton(_ button: NSButton, tip: String, width: CGFloat) {
        // Use a capsule for the native per-button feedback on macOS 26.
        // Interactive glass owns the hover on newer systems, so don't draw
        // a second bezel over its pointer-following highlight.
        button.bezelStyle = .accessoryBarAction
        button.borderShape = .capsule
        button.controlSize = .regular
        button.showsBorderOnlyWhileMouseInside = true
        // Accessory controls otherwise inherit a muted foreground. Keep the
        // formatting glyphs prominent while adapting to light/dark appearance.
        button.contentTintColor = .textColor
        button.tintProminence = .none
        if #available(macOS 27.0, *) {
            button.isBordered = false
            button.showsBorderOnlyWhileMouseInside = false
        }
        button.toolTip = tip
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: width).isActive = true
        button.heightAnchor.constraint(equalToConstant: FormattingBarMetrics.controlHeight).isActive = true
    }

    private func composedImage(_ image: NSImage,
                               chevron: NSImage,
                               gap: CGFloat,
                               isTemplate: Bool = false) -> NSImage {
        let size = NSSize(width: image.size.width + gap + chevron.size.width,
                          height: max(image.size.height, chevron.size.height))
        let face = NSImage(size: size, flipped: false) { _ in
            image.draw(at: NSPoint(x: 0, y: (size.height - image.size.height) / 2),
                       from: .zero, operation: .sourceOver, fraction: 1)
            chevron.draw(at: NSPoint(x: image.size.width + gap,
                                     y: (size.height - chevron.size.height) / 2),
                         from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        face.isTemplate = isTemplate
        return face
    }

    private func separatorView() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return line
    }

    private func hideEditAccessory() {
        formattingPopover?.close()
        formattingPopover = nil
        guard editBar != nil else { return }
        // The row itself stays: its height is what keeps the page from
        // jumping between modes.
        panes.removeFormattingBar()
        editBar = nil
    }

    /// Leaves edit-mode chrome as one operation: drops the formatting bar
    /// and refreshes the toolbar pencil state.
    func dismissEditChrome() {
        hideEditAccessory()
        activeHost?.updateEditToolbarItem()
    }

    @objc private func formatCommand(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue else { return }
        if command == "link" {
            showLinkEditor()
            return
        }
        formatMarkdown(command)
    }

    func showLinkEditor(at location: [String: Any]? = nil) {
        func linkButton(in view: NSView) -> NSView? {
            if view.identifier?.rawValue == "link" { return view }
            return view.subviews.lazy.compactMap { linkButton(in: $0) }.first
        }
        let editor = panes.editorViewController
        guard documentWindow.attachedSheet == nil else { return }
        let sender = editBar.flatMap(linkButton) ?? editor.view
        formattingPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        formattingPopover = popover
        editor.fetchLinkSelection(at: location) { [weak self, weak sender, weak editor] selection in
            guard let self, let sender, let editor, let selection, sender.window != nil,
                  self.canFormatMarkdown, self.formattingPopover === popover else { return }
            let host = NSHostingController(rootView: LinkFormatPopover(text: selection.text, url: selection.href ?? "",
                file: self.currentFileURL, root: self.projectRootURL, headings: { [weak editor] target in
                    await editor?.linkHeadings(in: target) ?? []
                }, cancel: { [weak self, weak editor] in
                    self?.formattingPopover?.close()
                    self?.formattingPopover = nil
                    editor?.focusEditor()
                }, save: { [weak self, weak editor] text, url in
                    self?.formattingPopover?.close()
                    self?.formattingPopover = nil
                    editor?.insertLink(text: text, url: url, at: selection)
                }))
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        }
    }

    @objc private func showHeadingMenu(_ sender: NSButton) {
        if #available(macOS 26.0, *) {
            showHeadingPopover(sender)
            return
        }
        let menu = NSMenu()
        let normalText = NSMenuItem(title: NSLocalizedString("Normal Text", comment: "Formatting toolbar heading menu"),
                                    action: #selector(headingCommand(_:)),
                                    keyEquivalent: "")
        normalText.target = self
        normalText.tag = 0
        menu.addItem(normalText)
        menu.addItem(.separator())
        for level in 1...6 {
            let item = NSMenuItem(title: String(
                format: NSLocalizedString("Heading %d", comment: "Formatting toolbar heading menu level"),
                level
            ),
                                  action: #selector(headingCommand(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = level
            menu.addItem(item)
        }
        popUp(menu, from: sender)
    }

    @objc private func showListMenu(_ sender: NSButton) {
        if #available(macOS 26.0, *) {
            showListPopover(sender)
            return
        }
        let menu = NSMenu()
        let commands = [
            (NSLocalizedString("Bulleted List", comment: "Formatting toolbar tooltip"), "list.bullet", "bulletList"),
            (NSLocalizedString("Numbered List", comment: "Formatting toolbar tooltip"), "list.number", "orderedList"),
            (NSLocalizedString("Task List", comment: "Formatting toolbar tooltip"), "checklist", "taskList"),
        ]
        for (title, symbol, command) in commands {
            addFormattingItem(to: menu, title: title, symbol: symbol, command: command)
        }
        popUp(menu, from: sender)
    }

    @available(macOS 26.0, *)
    private func showListPopover(_ sender: NSButton) {
        formattingPopover?.close()
        guard sender.window != nil else { return }
        let editor = panes.editorViewController
        let popover = NSPopover()
        popover.behavior = .transient
        formattingPopover = popover
        let selectedStyle = editor.formatting?.listStyle ?? .none
        let host = NSHostingController(rootView: ListFormatPopover(selectedStyle: selectedStyle) { [weak self, weak editor] style in
            self?.formattingPopover?.close()
            self?.formattingPopover = nil
            if style != selectedStyle { editor?.exec(style.rawValue) }
        })
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @available(macOS 26.0, *)
    private func showHeadingPopover(_ sender: NSButton) {
        if let formattingPopover, formattingPopover.isShown {
            formattingPopover.close()
            self.formattingPopover = nil
            return
        }
        let editor = panes.editorViewController
        let popover = NSPopover()
        popover.behavior = .transient
        formattingPopover = popover
        let level = editor.formatting?.heading ?? 0
        do {
            guard sender.window != nil else { return }
            self.updateHeadingButton(sender, level: level)
            self.editBar?.layoutSubtreeIfNeeded()
            let selectedLevel = level
            let host = NSHostingController(rootView: HeadingFormatPopover(selectedLevel: level) { [weak self, weak sender] level in
                self?.formattingPopover?.close()
                self?.formattingPopover = nil
                guard level != selectedLevel else { return }
                if let sender { self?.updateHeadingButton(sender, level: level) }
                self?.formatMarkdown("h\(level)")
            })
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        }
    }

    func updateFormattingSelection(heading: Int, commands: Set<String>) {
        guard canFormatMarkdown, let editBar else { return }
        func update(_ view: NSView) {
            if let button = view as? NSButton, let id = button.identifier?.rawValue {
                if id == "heading" {
                    updateHeadingButton(button, level: heading)
                } else if ["bold", "italic", "strikethrough"].contains(id) {
                    showActive(commands.contains(id), on: button, symbol: id)
                } else if ["link", "code", "bulletList", "orderedList", "taskList", "quote"].contains(id) {
                    button.state = commands.contains(id) ? .on : .off
                }
            }
            view.subviews.forEach(update)
        }
        update(editBar)
    }

    private func updateHeadingButton(_ button: NSButton, level: Int, width: CGFloat? = nil) {
        button.title = level == 0
            ? NSLocalizedString("Body", comment: "Formatting toolbar body style")
            : String(format: NSLocalizedString("Heading %d", comment: "Formatting toolbar heading"), level)
        if level > 0, (width ?? editBar?.bounds.width ?? 0) < 480 {
            button.title = "H\(level)"
        }
        let padding: CGFloat
        if #available(macOS 27.0, *) {
            padding = 16
        } else {
            padding = 12
        }
        button.constraints.first {
            $0.firstAttribute == .width && $0.secondItem == nil
        }?.constant = max(70, ceil(button.intrinsicContentSize.width) + padding)
    }

    private func moreFormattingButton() -> NSButton {
        let title = NSLocalizedString("More Formatting", comment: "Formatting toolbar button")
        let image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: title) ?? NSImage()
        let button = NSButton(image: image, target: self, action: #selector(showMoreFormattingMenu(_:)))
        button.bezelStyle = .accessoryBar
        button.toolTip = title
        return button
    }

    @objc private func showMoreFormattingMenu(_ sender: NSButton) {
        let menu = NSMenu()
        if #available(macOS 26.0, *), let bar = editBar, bar.bounds.width < 450 {
            addFormattingItem(to: menu, title: NSLocalizedString("Link", comment: "Formatting menu"),
                              symbol: "link", command: "link")
        }
        let commands = [
            ("Block Quote", "text.quote", "quote"), ("Inline Code", "chevron.left.forwardslash.chevron.right", "code"),
            ("Code Block", "curlybraces.square", "codeBlock"), ("Horizontal Rule", "minus", "horizontalRule"),
            ("Insert Table", "tablecells", "insertTable"),
        ]
        for (title, symbol, command) in commands {
            addFormattingItem(to: menu, title: NSLocalizedString(title, comment: "Formatting menu"), symbol: symbol, command: command)
        }
        popUp(menu, from: sender)
    }

    private func addFormattingItem(to menu: NSMenu,
                                   title: String,
                                   symbol: String,
                                   command: String) {
        let item = NSMenuItem(title: title,
                              action: #selector(formatMenuCommand(_:)),
                              keyEquivalent: "")
        item.target = self
        item.representedObject = command
        item.state = panes.editorViewController.formatting?.commands.contains(command) == true ? .on : .off
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        menu.addItem(item)
    }

    private func popUp(_ menu: NSMenu, from sender: NSButton) {
        menu.popUp(positioning: nil,
                   at: NSPoint(x: 0, y: sender.bounds.maxY + 4),
                   in: sender)
    }

    @objc private func formatMenuCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        if command == "link" { showLinkEditor() }
        else { formatMarkdown(command) }
    }

    @objc private func headingCommand(_ sender: NSMenuItem) {
        formatMarkdown("h\(sender.tag)")
    }

}

extension DocumentWindowController {
    /// File > Save (⌘S): save pending edits in either mode without switching modes.
    /// Intercepts the responder chain ahead of MarkdownDocument, whose
    /// NSDocument save machinery stays disabled.
    @IBAction func saveDocument(_ sender: Any?) {
        guard canChangeEditorMode || selected?.hasPendingEditorChanges == true else {
            NSSound.beep()
            return
        }
        selected?.commitEdits()
    }
}

private struct ListFormatPopover: View {
    let selectedStyle: EditorListStyle
    let select: (EditorListStyle) -> Void
    @State private var hoveredStyle: EditorListStyle?

    var body: some View {
        VStack(spacing: 2) {
            Text("List").font(.system(size: 11)).foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(EditorListStyle.allCases, id: \.self) { row in
                Button { select(row) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .medium))
                            .opacity(selectedStyle == row ? 1 : 0)
                            .frame(width: 14)
                        Image(systemName: row.symbol).foregroundStyle(.secondary).frame(width: 16)
                        Text(row.title)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                    .background(hoveredStyle == row ? Color.primary.opacity(0.08) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .accessibilityValue(selectedStyle == row ? Text("Selected") : Text(""))
                .onHover { hoveredStyle = $0 ? row : nil }
            }
        }
        .padding(8)
        .frame(width: 200)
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

private struct HeadingFormatPopover: View {
    let selectedLevel: Int
    let select: (Int) -> Void
    @State private var hoveredLevel: Int?

    var body: some View {
        VStack(spacing: 2) {
            Text("Format")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(0...6, id: \.self) { level in
                Button { select(level) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .medium))
                            .opacity(selectedLevel == level ? 1 : 0)
                            .frame(width: 14)
                        Text(level == 0 ? NSLocalizedString("Body", comment: "Formatting style")
                             : String(format: NSLocalizedString("Heading %d", comment: "Formatting style"), level))
                            .font(.system(size: [13, 22, 20, 17, 15, 13, 12][level],
                                          weight: level == 0 ? .regular : .bold))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .frame(height: level == 1 ? 32 : 26)
                    .contentShape(Rectangle())
                    .background(hoveredLevel == level ? Color.primary.opacity(0.08) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .accessibilityValue(selectedLevel == level ? Text("Selected") : Text(""))
                .onHover { hoveredLevel = $0 ? level : nil }
            }
        }
        .padding(8)
        .frame(width: 200)
    }
}

/// Center the label and chevron as one face, independently of AppKit's
/// borderless trailing-image baseline. The entire capsule remains clickable.
@available(macOS 27.0, *)
private final class CenteredFormattingButtonCell: NSButtonCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let label = NSAttributedString(string: title, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: isEnabled ? NSColor.textColor : NSColor.disabledControlTextColor,
        ])
        let labelSize = label.size()
        let imageSize = image?.size ?? .zero
        let gap: CGFloat = 5
        let contentWidth = labelSize.width + gap + imageSize.width
        let leadingX = cellFrame.midX - contentWidth / 2
        label.draw(at: NSPoint(x: leadingX, y: cellFrame.midY - labelSize.height / 2))
        image?.draw(in: NSRect(x: leadingX + labelSize.width + gap,
                              y: cellFrame.midY - imageSize.height / 2,
                              width: imageSize.width, height: imageSize.height),
                    from: .zero, operation: .sourceOver,
                    fraction: isEnabled ? 1 : 0.5, respectFlipped: true, hints: nil)
    }
}

/// Cursor ownership belongs to the visible glass surface. Tracking a cached
/// child frame from the full-width host misses changes made by Auto Layout.
@available(macOS 26.0, *)
private final class FormattingGlassView: NSGlassEffectView {
    private var pointerTrackingArea: NSTrackingArea?

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea {
            removeTrackingArea(pointerTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved,
                      .activeInKeyWindow, .inVisibleRect, .enabledDuringMouseDrag],
            owner: self
        )
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        super.cursorUpdate(with: event)
        NSCursor.arrow.set()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        NSCursor.arrow.set()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        NSCursor.arrow.set()
    }
}
