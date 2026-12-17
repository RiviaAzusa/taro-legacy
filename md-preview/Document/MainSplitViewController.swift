import AppKit

final class MainSplitViewController: NSSplitViewController, NSMenuItemValidation {
    static let didSeedKey = "MainSplitView.didSeedInitialState"
    private static let minimumSidebarWidth: CGFloat = 230

    private var sidebarCollapseObservation: NSKeyValueObservation?
    private var inspectorCollapseObservation: NSKeyValueObservation?
    let navigator = ProjectNavigatorView()
    private let sidebarHost = DocumentPaneHost()
    private let editorHost = DocumentPaneHost()
    private let inspectorHost = DocumentPaneHost()
    private weak var panes: DocumentPanes?
    private var editorViewController: EditorViewController? { panes?.editorViewController }

    override func viewDidLoad() {
        super.viewDidLoad()
        let sidebar = Self.makeSidebarItem(for: sidebarHost)
        let content = NSSplitViewItem(viewController: editorHost)
        content.minimumThickness = 420
        let inspector = NSSplitViewItem(inspectorWithViewController: inspectorHost)
        inspector.minimumThickness = 270
        inspector.maximumThickness = 500
        inspector.isCollapsed = true
        inspector.canCollapseFromWindowResize = false

        addSplitViewItem(sidebar)
        addSplitViewItem(content)
        addSplitViewItem(inspector)

        sidebarCollapseObservation = sidebar.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                (self?.view.window?.windowController as? DocumentWindowController)?.syncSidebarToolbarState()
            }
        }
        inspectorCollapseObservation = inspector.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                (self?.view.window?.windowController as? DocumentWindowController)?.refreshInspectorToggleItem()
                guard let self, self.isInspectorVisible else { return }
                self.panes?.onLiveMetadataNeedsRefresh?()
            }
        }
        splitView.autosaveName = "MainSplitView"
    }

    func show(_ next: DocumentPanes) {
        loadViewIfNeeded()
        guard panes !== next else { return }
        let sidebar = splitViewItems[0]
        let inspector = splitViewItems[2]
        let previousMode = panes?.sidebarMode
        let sidebarCollapsed = sidebar.isCollapsed && temporarilyHidden != .sidebar
        panes?.sidebarViewController.detachNavigator()
        panes?.inspectorCollapsed = inspector.isCollapsed && temporarilyHidden != .inspector
        panes?.prefersInspector = preferredPanel == .inspector
        panes?.split = nil
        panes = next
        next.split = self
        temporarilyHidden = nil
        preferredPanel = next.prefersInspector ? .inspector : .sidebar

        if let previousMode { next.setSidebarMode(previousMode) }
        next.sidebarViewController.attachNavigator(navigator)
        sidebarHost.show(next.sidebarViewController)
        editorHost.show(next.editorViewController)
        inspectorHost.show(next.inspectorViewController)
        if #available(macOS 26.1, *) {
            next.sidebarViewController.installNavigatorAccessories(on: sidebar)
        }
        sidebar.isCollapsed = previousMode == nil ? next.sidebarCollapsed : sidebarCollapsed
        inspector.isCollapsed = next.inspectorCollapsed
        reconcilePanels()
        normalizeSidebarWidthIfNeeded()
        if isInspectorVisible { next.onLiveMetadataNeedsRefresh?() }
    }

    var documentPageZoom: CGFloat { editorViewController?.pageZoom ?? 1 }

    @IBAction func zoomInDocument(_ sender: Any?) {
        persistZoom(TextSizeSetting.nextZoomStep(from: documentPageZoom, increasing: true))
    }

    @IBAction func zoomOutDocument(_ sender: Any?) {
        persistZoom(TextSizeSetting.nextZoomStep(from: documentPageZoom, increasing: false))
    }

    @IBAction func resetDocumentZoom(_ sender: Any?) {
        persistZoom(1)
    }

    /// A zoom from the menu or the toolbar popover is stored like a text
    /// size chosen in Settings, so the Reading pane is told about it while
    /// it is open rather than showing the size it had when it appeared.
    /// Silent adoption: this window already applied the zoom, and the other
    /// windows keep their own until the reader picks a size in Settings.
    private func persistZoom(_ factor: CGFloat) {
        editorViewController?.setZoom(factor, persist: true)
        SettingsModel.shared.adoptDocumentZoom()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(resetDocumentZoom(_:)) { return abs(documentPageZoom - 1) > 0.001 }
        return true
    }

    private enum Panel { case sidebar, inspector }
    private var preferredPanel = Panel.sidebar
    private var temporarilyHidden: Panel?

    override func viewDidLayout() {
        super.viewDidLayout()
        guard splitViewItems.count == 3 else { return }
        reconcilePanels()
    }

    private func reconcilePanels(showing panel: Panel? = nil) {
        let items = splitViewItems
        let required = items.reduce(2 * splitView.dividerThickness) { $0 + $1.minimumThickness }
        let narrow = splitView.bounds.width < required
        if let panel { preferredPanel = panel }
        let sidebar = panel == .sidebar || isSidebarVisible || temporarilyHidden == .sidebar
        let inspector = panel == .inspector || isInspectorVisible || temporarilyHidden == .inspector
        temporarilyHidden = narrow && sidebar && inspector
            ? (preferredPanel == .sidebar ? .inspector : .sidebar) : nil
        let hideLeft = !sidebar || temporarilyHidden == .sidebar
        let hideRight = !inspector || temporarilyHidden == .inspector
        if hideLeft && isSidebarVisible { items[0].isCollapsed = true }
        if hideRight && isInspectorVisible { items[2].isCollapsed = true }
        if !hideLeft && !isSidebarVisible { items[0].isCollapsed = false }
        if !hideRight && !isInspectorVisible { items[2].isCollapsed = false }
    }

    var isInspectorVisible: Bool {
        !(splitViewItems.last?.isCollapsed ?? true)
    }

    @discardableResult
    func toggleInspector() -> Bool {
        guard let inspector = splitViewItems.last else { return false }
        let shouldShow = inspector.isCollapsed
        if !shouldShow { inspector.isCollapsed = true }
        reconcilePanels(showing: shouldShow ? .inspector : nil)
        return shouldShow
    }

    var isSidebarVisible: Bool {
        !(splitViewItems.first?.isCollapsed ?? true)
    }

    /// Target of the system `.toggleSidebar` toolbar item. The themed layout
    /// uses a plain split view item, which the stock implementation ignores,
    /// so both layouts go through the app's own toggle and the toolbar's
    /// pane picker is kept in step.
    override func toggleSidebar(_ sender: Any?) {
        toggleSidebar()
        (view.window?.windowController as? DocumentWindowController)?.syncSidebarToolbarState()
    }

    @discardableResult
    func toggleSidebar() -> Bool {
        guard let sidebar = splitViewItems.first else { return false }
        let shouldShow = sidebar.isCollapsed
        SidebarVisibility.write(!shouldShow)
        if !shouldShow { sidebar.isCollapsed = true }
        reconcilePanels(showing: shouldShow ? .sidebar : nil)
        return shouldShow
    }

    func showSidebar() {
        guard let sidebar = splitViewItems.first, sidebar.isCollapsed else { return }
        reconcilePanels(showing: .sidebar)
        editorViewController?.refreshActiveHeading()
    }

    @available(macOS 26.1, *)
    static func makeSoftEdgeAccessory(for bar: NSView) -> NSSplitViewItemAccessoryViewController {
        let accessory = NSSplitViewItemAccessoryViewController()
        accessory.automaticallyAppliesContentInsets = false
        accessory.preferredScrollEdgeEffectStyle = .soft
        accessory.view = bar
        bar.setFrameSize(bar.fittingSize)
        return accessory
    }

    private static func makeSidebarItem(for viewController: DocumentPaneHost) -> NSSplitViewItem {
        let item = NSSplitViewItem(sidebarWithViewController: viewController)
        item.minimumThickness = minimumSidebarWidth
        item.maximumThickness = 400
        item.canCollapse = true
        item.canCollapseFromWindowResize = false
        item.allowsFullHeightLayout = true
        item.holdingPriority = NSLayoutConstraint.Priority(260)
        return item
    }

    /// Brings restored widths into the supported range, including narrow
    /// widths saved before the sidebar gained its pane picker.
    private func normalizeSidebarWidthIfNeeded() {
        guard let sidebar = splitViewItems.first, !sidebar.isCollapsed else { return }
        let width = sidebar.viewController.view.frame.width
        if width < sidebar.minimumThickness || width > sidebar.maximumThickness {
            splitView.setPosition(Self.minimumSidebarWidth, ofDividerAt: 0)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        defer {
            (view.window?.windowController as? DocumentWindowController)?.syncSidebarToolbarState()
        }

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.didSeedKey) {
            splitView.setPosition(Self.minimumSidebarWidth, ofDividerAt: 0)
            defaults.set(true, forKey: Self.didSeedKey)
        }
        normalizeSidebarWidthIfNeeded()
    }
}
