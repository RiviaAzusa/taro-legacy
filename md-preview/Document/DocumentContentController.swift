import AppKit

/// Keep the split full-size when the bar is hidden. With tabs, the entire
/// split (including both side panes and editor overlays) starts below the row.
final class DocumentContentController: NSViewController {
    let split: MainSplitViewController
    private let slot = NSView()
    private var fullTop: NSLayoutConstraint!
    private var tabTop: NSLayoutConstraint!

    init(split: MainSplitViewController) {
        self.split = split
        super.init(nibName: nil, bundle: nil)
        addChild(split)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 720))
        let content = split.view
        for child in [content, slot] {
            view.addSubview(child)
            child.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        fullTop = content.topAnchor.constraint(equalTo: view.topAnchor)
        tabTop = content.topAnchor.constraint(equalTo: slot.bottomAnchor)
        slot.isHidden = true
        NSLayoutConstraint.activate([
            fullTop,
            slot.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            slot.heightAnchor.constraint(equalToConstant: 36),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func install(_ bar: DocumentTabBar) {
        if bar.superview !== slot {
            bar.removeFromSuperview()
            bar.frame = NSRect(x: 0, y: 0, width: slot.bounds.width, height: 36)
            slot.addSubview(bar)
        }
        guard slot.isHidden != bar.isHidden else { return }
        slot.isHidden = bar.isHidden
        if bar.isHidden {
            tabTop.isActive = false
            fullTop.isActive = true
        } else {
            fullTop.isActive = false
            tabTop.isActive = true
        }
    }
}
