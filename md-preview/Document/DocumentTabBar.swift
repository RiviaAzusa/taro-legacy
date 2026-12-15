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
    var commitDrag: ((DocumentTab, Destination) -> Void)?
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
        plus.isBordered = false
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: NSLocalizedString("New Tab", comment: ""))
        plus.target = self
        plus.action = #selector(addTab)
        addSubview(plus)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func addTab() { create?() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        resetDrag()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        if let newWindow {
            center.addObserver(self, selector: #selector(windowDidResignKey(_:)),
                               name: NSWindow.didResignKeyNotification, object: newWindow)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        resetDrag()
    }

    func show(_ items: [Item], selected: DocumentTab, alwaysVisible: Bool) {
        resetDrag()
        isHidden = !alwaysVisible && items.count <= 1 && !items.contains { $0.id.isPinned }
        guard items != self.items || selected != self.selected else { return }
        let orderChanged = items.map(\.id) != self.items.map(\.id)
        revealSelection = selected != self.selected || orderChanged
        self.items = items
        self.selected = selected
        var old = Dictionary(uniqueKeysWithValues: buttons.map { ($0.item.id, $0) })
        buttons = items.map { item in
            let button = old.removeValue(forKey: item.id) ?? TabButton(item: item, selected: false, bar: self)
            button.item = item
            button.selected = item.id == selected
            button.setAccessibilityLabel(item.title)
            button.setAccessibilityValue(button.selected)
            if button.superview == nil { host(for: item.id).addSubview(button) }
            return button
        }
        old.values.forEach { $0.removeFromSuperview() }
        if #available(macOS 26.0, *), highlight == nil {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 14
            highlight = glass
        }
        highlight?.isHidden = !buttons.contains { $0.selected }
        updateTheme()
        needsLayout = true
    }

    enum Destination: Equatable {
        case pinned(index: Int), regular(index: Int)
    }

    private struct Drag {
        let button: TabButton
        let boundary: CGFloat
        let anchor: CGFloat
        var x: CGFloat
        var destination: Destination
        var settled = false
    }

    private var drag: Drag?
    private let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1)

    private func host(for id: DocumentTab) -> NSView {
        (id.isPinned ? pins : regular).documentView!
    }

    private func lift(_ view: NSView, into host: NSView, below sibling: NSView? = nil) {
        guard view.superview !== host else { return }
        let frame = view.convert(view.bounds, to: host)
        host.addSubview(view, positioned: sibling == nil ? .above : .below, relativeTo: sibling)
        view.frame = frame
    }

    func track(_ button: TabButton, x: CGFloat, start: CGFloat) {
        guard buttons.contains(button) else { return }
        if drag?.button !== button {
            resetDrag()
            layoutSubtreeIfNeeded()
            let frame = button.convert(button.bounds, to: self)
            let boundary = pins.frame.width == 0 ? 36 : pins.frame.maxX + 3
            drag = Drag(button: button, boundary: boundary, anchor: (start - frame.minX) / max(1, frame.width),
                        x: x, destination: .regular(index: 0))
            lift(button, into: self)
        }
        guard let boundary = drag?.boundary else { return }
        drag?.x = x
        drag?.settled = false
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settleDrag), object: nil)
        perform(#selector(settleDrag), with: nil, afterDelay: 0.15, inModes: [.common])
        button.previewPinned = button.item.canPin && x <= boundary
        button.needsDisplay = true
        autoscroll(button.previewPinned == true ? pins : regular, x: x)
        layoutSlots()
    }

    // Follow the pointer during motion, then center the preview in its reserved slot.
    @objc func settleDrag() {
        guard drag != nil else { return }
        drag?.settled = true
        layoutSlots()
    }

    private func autoscroll(_ scroll: NSScrollView, x: CGFloat) {
        let clip = scroll.contentView
        guard let document = scroll.documentView, document.frame.width > clip.bounds.width else { return }
        let delta: CGFloat
        if x < scroll.frame.minX + 16 { delta = -10 }
        else if x > scroll.frame.maxX - 16 { delta = 10 }
        else { return }
        let next = min(max(0, clip.bounds.minX + delta), document.frame.width - clip.bounds.width)
        clip.scroll(to: NSPoint(x: next, y: 0))
        scroll.reflectScrolledClipView(clip)
    }

    fileprivate func resetDrag() {
        guard let button = drag?.button else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settleDrag), object: nil)
        drag = nil
        button.resetGesture()
        button.previewPinned = nil
        let host = host(for: button.item.id)
        lift(button, into: host)
        if button.selected, let highlight { lift(highlight, into: host, below: button) }
        button.needsDisplay = true
        needsLayout = true
    }

    func finishDrag() {
        guard let drag else { return }
        resetDrag()
        let id = drag.button.item.id
        if let commitDrag {
            commitDrag(id, drag.destination)
        } else {
            let group = buttons.filter { $0.item.id.isPinned == id.isPinned }
            switch drag.destination {
            case .pinned(let i), .regular(let i):
                if group.indices.contains(i) { reorder(id, over: group[i].item.id) }
            }
        }
    }

    override func layout() {
        super.layout()
        layoutSlots()
    }

    private func layoutSlots() {
        var slots = buttons.filter { $0 !== drag?.button }
        let pinned = drag?.button.previewPinned == true
        let count = slots.prefix { $0.item.id.isPinned }.count + (pinned ? 1 : 0)
        let remaining = buttons.count - count
        let width = max(0, bounds.width - 48)
        let pinnedWidth = min(CGFloat(count) * 32, remaining == 0 ? width : max(32, width - 112))
        pins.frame = NSRect(x: 8, y: 0, width: pinnedWidth, height: 36)
        let start = pins.frame.maxX + (count > 0 && remaining > 0 ? 6 : 0)
        regular.frame = NSRect(x: start, y: 0, width: max(0, bounds.width - start - 40), height: 36)
        plus.frame = NSRect(x: bounds.width - 36, y: 4, width: 28, height: 28)
        let step = max(112, floor(regular.frame.width / CGFloat(max(1, remaining))))
        pins.documentView?.frame.size = NSSize(width: CGFloat(count) * 32, height: 36)
        regular.documentView?.frame.size = NSSize(width: CGFloat(remaining) * step, height: 36)
        var floatingFrame = NSRect.zero
        if let drag {
            let scroll = pinned ? pins : regular
            let stride = pinned ? 32 : step
            let width = stride - 4
            let origin = scroll.frame.minX - scroll.contentView.bounds.minX
            let x = max(scroll.frame.minX, min(drag.x - width * drag.anchor, bounds.width - 40 - width))
            floatingFrame = NSRect(x: x, y: 4, width: width, height: 28)
            let slot = Int(floor((floatingFrame.midX - origin) / stride))
            let index = min(max(0, slot), (pinned ? count : remaining) - 1)
            if drag.settled {
                let slotX = CGFloat(index) * stride
                scroll.documentView?.scrollToVisible(NSRect(x: slotX, y: 0, width: stride, height: 36))
                floatingFrame.origin.x = scroll.frame.minX + slotX - scroll.contentView.bounds.minX + 2
            }
            self.drag?.destination = pinned ? .pinned(index: index) : .regular(index: index)
            slots.insert(drag.button, at: pinned ? index : count + index)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = timing
            for (i, button) in slots.enumerated() {
                let stride: CGFloat = i < count ? 32 : step
                let x = CGFloat(i < count ? i : i - count) * stride
                let floating = button === drag?.button
                let frame = floating ? floatingFrame : NSRect(x: x + 2, y: 4, width: stride - 4, height: 28)
                position(button, at: frame, floating: floating)
                if button.selected, let highlight, let host = button.superview {
                    lift(highlight, into: host, below: button)
                    position(highlight, at: frame, floating: floating)
                }
                if button.selected && revealSelection && drag == nil { button.superview?.scrollToVisible(frame) }
            }
        }
        revealSelection = false
    }

    private func position(_ view: NSView, at frame: NSRect, floating: Bool) {
        guard view.frame != frame else { return }
        if window?.isVisible != true || view.frame.isEmpty {
            view.frame = frame
        } else if floating && drag?.settled == false {
            let width = view.layer?.presentation()?.bounds.width ?? view.frame.width
            let changed = view.frame.width != frame.width
            view.frame = frame
            if changed {
                let animation = CABasicAnimation(keyPath: "bounds.size.width")
                animation.fromValue = width
                animation.toValue = frame.width
                animation.duration = 0.22
                animation.timingFunction = timing
                view.layer?.add(animation, forKey: "morph")
            }
        } else {
            view.animator().frame = frame
        }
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
    var item: DocumentTabBar.Item
    var previewPinned: Bool?
    private weak var bar: DocumentTabBar?
    var selected: Bool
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

    fileprivate func resetGesture() {
        start = nil
        dragging = false
    }

    override func mouseDown(with event: NSEvent) {
        bar?.resetDrag()
        start = event.locationInWindow
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let bar, let start, dragging || abs(start.x - event.locationInWindow.x) > 3 else { return }
        dragging = true
        bar.track(self, x: bar.convert(event.locationInWindow, from: nil).x,
                  start: bar.convert(start, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        defer { resetGesture() }
        let point = convert(event.locationInWindow, from: nil)
        if dragging {
            bar?.finishDrag()
        } else if bounds.contains(point) {
            if hovering && !item.id.isPinned && point.x < 24 { bar?.perform?(item.id, .close) }
            else { bar?.select?(item.id) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14)
        if previewPinned != nil {
            let scheme: ThemeColorScheme = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
            let background = ThemeColorsSetting.current.color(.windowBackground, scheme)
                ?? ThemeColorsSetting.defaultColor(.windowBackground, scheme)
            background.withAlphaComponent(1).setFill()
            shape.fill()
            NSColor.labelColor.withAlphaComponent(0.14).setStroke()
            shape.stroke()
        } else if #unavailable(macOS 26.0), selected {
            let scheme: ThemeColorScheme = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
            DocumentTabBarTheme.capsuleTint(colors: .current, scheme: scheme).setFill()
            shape.fill()
            NSColor.labelColor.withAlphaComponent(0.08).setStroke()
            shape.stroke()
        }
        NSColor.labelColor.withAlphaComponent(hovering ? 0.12 : (selected ? 0 : 0.055)).setFill()
        shape.fill()
        let pinned = previewPinned ?? item.id.isPinned
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let text: String
        if pinned {
            let name: String
            if case .pinned(let path) = item.id { name = path } else { name = item.title }
            text = DocumentTab.badge(URL(fileURLWithPath: name))
        } else {
            text = item.title
        }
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
