import AppKit

final class DocumentTabBar: NSView {
    struct Item: Equatable {
        let id: DocumentTab
        let title: String
        let edited: Bool
        let canPin: Bool
    }

    enum Action: String {
        case pin = "Pin Tab", unpin = "Unpin Tab", close = "Close Tab"
        case others = "Close Other Tabs", right = "Close Tabs to the Right", detach = "Move Tab to New Window"
    }

    var select: ((DocumentTab) -> Void)?
    var move: ((DocumentTab, DocumentTab) -> Void)?
    var perform: ((DocumentTab, Action) -> Void)?
    var create: (() -> Void)?
    private(set) var buttons: [TabButton] = []
    private let pins = NSScrollView()
    private let regular = NSScrollView()
    private let divider = NSBox()
    private let plus = NSButton()
    private var items: [Item] = []
    private var selected: DocumentTab?
    private var revealSelection = false
    private var highlight: NSView?
    var canDetach = true

    func updateTheme() {
        if #available(macOS 26.0, *), let glass = highlight as? NSGlassEffectView {
            let scheme: ThemeColorScheme = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
            let colors = ThemeColorsSetting.current
            glass.tintColor = colors.hasWindowBackgroundOverride(for: scheme)
                ? DocumentTabBarTheme.capsuleTint(colors: colors, scheme: scheme) : nil
        }
        buttons.forEach { $0.needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTheme()
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 36))
        autoresizingMask = [.width]
        for scroll in [pins, regular] {
            scroll.drawsBackground = false
            scroll.documentView = NSView()
            scroll.horizontalScrollElasticity = .none
            addSubview(scroll)
        }
        divider.boxType = .separator
        addSubview(divider)
        plus.isBordered = false
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: NSLocalizedString("New Tab", comment: ""))
        plus.target = self
        plus.action = #selector(addTab)
        addSubview(plus)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func addTab() { create?() }

    func show(_ items: [Item], selected: DocumentTab, alwaysVisible: Bool) {
        isHidden = !alwaysVisible && items.count <= 1 && !items.contains { $0.id.isPinned }
        guard items != self.items || selected != self.selected else { return }
        revealSelection = selected != self.selected || items.map(\.id) != self.items.map(\.id)
        self.items = items
        self.selected = selected
        highlight?.removeFromSuperview()
        highlight = nil
        buttons.forEach { $0.removeFromSuperview() }
        buttons = items.map { item in
            let button = TabButton(item: item, selected: item.id == selected, bar: self)
            let host = (item.id.isPinned ? pins : regular).documentView
            if #available(macOS 26.0, *), item.id == selected {
                let glass = NSGlassEffectView()
                glass.cornerRadius = 14
                host?.addSubview(glass)
                highlight = glass
            }
            host?.addSubview(button)
            return button
        }
        updateTheme()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let count = buttons.prefix { $0.item.id.isPinned }.count
        let remaining = buttons.count - count
        let width = max(0, bounds.width - 48)
        let pinnedWidth = min(CGFloat(count) * 32, remaining == 0 ? width : max(32, width - 112))
        pins.frame = NSRect(x: 8, y: 0, width: pinnedWidth, height: 36)
        divider.isHidden = count == 0 || remaining == 0
        divider.frame = NSRect(x: pins.frame.maxX + 3, y: 9, width: 1, height: 18)
        let start = pins.frame.maxX + (divider.isHidden ? 0 : 10)
        regular.frame = NSRect(x: start, y: 0, width: max(0, bounds.width - start - 40), height: 36)
        plus.frame = NSRect(x: bounds.width - 36, y: 4, width: 28, height: 28)
        let step = max(112, floor(regular.frame.width / CGFloat(max(1, remaining))))
        pins.documentView?.frame.size = NSSize(width: CGFloat(count) * 32, height: 36)
        regular.documentView?.frame.size = NSSize(width: CGFloat(remaining) * step, height: 36)
        for (i, button) in buttons.enumerated() {
            let x = i < count ? CGFloat(i) * 32 : CGFloat(i - count) * step
            button.frame = NSRect(x: x + 2, y: 4, width: i < count ? 28 : step - 4, height: 28)
            if button.item.id == selected {
                highlight?.frame = button.frame
                if revealSelection { button.scrollToVisible(button.bounds) }
            }
        }
        revealSelection = false
    }

    func reorder(_ source: DocumentTab, over target: DocumentTab) {
        guard source != target, source.isPinned == target.isPinned else { return }
        move?(source, target)
    }

    func menu(for item: Item) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let actions: [Action] = item.id.isPinned ? [.unpin, .close] : [.pin, .close, .others, .right, .detach]
        let ids = items.map(\.id)
        for action in actions {
            if action == .close && !item.id.isPinned { menu.addItem(.separator()) }
            let entry = menu.addItem(withTitle: NSLocalizedString(action.rawValue, comment: ""),
                                     action: #selector(invoke(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = (item.id, action)
            switch action {
            case .pin: entry.isEnabled = item.canPin
            case .others, .right: entry.isEnabled = !item.id.others(in: ids, rightOnly: action == .right).isEmpty
            case .detach: entry.isEnabled = canDetach && ids.count > 1
            default: break
            }
        }
        return menu
    }

    @objc private func invoke(_ sender: NSMenuItem) {
        guard let (id, action) = sender.representedObject as? (DocumentTab, Action) else { return }
        perform?(id, action)
    }
}

final class TabButton: NSView {
    let item: DocumentTabBar.Item
    private weak var bar: DocumentTabBar?
    private let selected: Bool
    private var hovering = false { didSet { needsDisplay = true } }
    private var start: NSPoint?
    private var dragging = false

    init(item: DocumentTabBar.Item, selected: Bool, bar: DocumentTabBar) {
        self.item = item
        self.selected = selected
        self.bar = bar
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(item.title)
        setAccessibilityValue(selected)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func menu(for event: NSEvent) -> NSMenu? { bar?.menu(for: item) }
    override func accessibilityPerformPress() -> Bool { bar?.select?(item.id); return true }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = bar?.menu(for: item) else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.minY), in: self)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, abs(start.x - event.locationInWindow.x) > 3 else { return }
        dragging = true
        autoscroll(with: event)
        alphaValue = 0.55
    }

    override func mouseUp(with event: NSEvent) {
        defer { start = nil; alphaValue = 1 }
        let point = convert(event.locationInWindow, from: nil)
        if dragging {
            if let target = bar?.buttons.first(where: {
                $0.visibleRect.contains($0.convert(event.locationInWindow, from: nil))
            }) { bar?.reorder(item.id, over: target.item.id) }
        } else if bounds.contains(point) {
            if hovering && !item.id.isPinned && point.x < 24 { bar?.perform?(item.id, .close) }
            else { bar?.select?(item.id) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14)
        if #unavailable(macOS 26.0), selected {
            let scheme: ThemeColorScheme = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
            DocumentTabBarTheme.capsuleTint(colors: .current, scheme: scheme).setFill()
            shape.fill()
            NSColor.labelColor.withAlphaComponent(0.08).setStroke()
            shape.stroke()
        }
        NSColor.labelColor.withAlphaComponent(hovering ? 0.12 : (selected ? 0 : 0.055)).setFill()
        shape.fill()
        let pinned = item.id.isPinned
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let text: String
        if case .pinned(let path) = item.id { text = DocumentTab.badge(URL(fileURLWithPath: path)) }
        else { text = item.title }
        let font = NSFont.systemFont(ofSize: pinned ? 14 : 12, weight: selected ? .medium : .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style,
            .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor]
        let h = ceil(text.size(withAttributes: attributes).height)
        text.draw(in: bounds.insetBy(dx: pinned ? 0 : 24, dy: (bounds.height - h) / 2), withAttributes: attributes)
        if hovering && !pinned {
            NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
                .draw(in: NSRect(x: 9, y: 8, width: 12, height: 12))
        } else if item.edited {
            NSColor.secondaryLabelColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: pinned ? 20 : 12, y: pinned ? 4 : 11, width: 5, height: 5)).fill()
        }
    }
}

@MainActor
final class DocumentTabAccessory {
    private let accessory = NSTitlebarAccessoryViewController()
    let bar = DocumentTabBar()

    init() {
        accessory.layoutAttribute = .bottom
        accessory.view = bar
        accessory.fullScreenMinHeight = bar.frame.height
    }

    func install(in window: NSWindow) {
        if bar.isHidden {
            accessory.removeFromParent()
        } else if !window.titlebarAccessoryViewControllers.contains(accessory) {
            accessory.removeFromParent()
            window.addTitlebarAccessoryViewController(accessory)
        }
    }

    func remove() { accessory.removeFromParent() }
}
