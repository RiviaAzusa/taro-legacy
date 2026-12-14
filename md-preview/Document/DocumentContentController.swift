import AppKit

final class DocumentContentController: NSViewController {
    let split: NSSplitViewController

    init(split: NSSplitViewController) {
        self.split = split
        super.init(nibName: nil, bundle: nil)
        addChild(split)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 720))
        split.view.frame = view.bounds
        split.view.autoresizingMask = [.width, .height]
        view.addSubview(split.view)
    }
}
