import Foundation

@MainActor
protocol TabCloseSession: AnyObject {
    var sessionID: UUID { get }
    var tabID: DocumentTab { get }
}

/// Window closure follows loaded sessions. Tab commands follow the original
/// visual IDs, which change when another window pins a document.
@MainActor
final class TabCloseSequence {
    enum Request {
        case window([UUID])
        case tabs([DocumentTab])
    }

    private var running = false

    func start<Session: TabCloseSession>(
        _ request: Request,
        members: @escaping () -> [Session],
        confirm: @escaping (Session, @escaping (Bool) -> Void) -> Void,
        close: @escaping (Session, Bool) -> Void
    ) {
        guard !running else { return }
        running = true
        let targets: [(id: UUID, tab: DocumentTab?)]
        switch request {
        case .window(let ids):
            targets = ids.map { ($0, nil) }
        case .tabs(let tabs):
            let initial = members()
            targets = tabs.compactMap { tab in
                initial.first { $0.tabID == tab }.map { ($0.sessionID, tab) }
            }
        }

        func advance(_ remaining: ArraySlice<(id: UUID, tab: DocumentTab?)>) {
            var pending = remaining
            while let target = pending.popFirst() {
                func resolve() -> Session? {
                    members().first { $0.sessionID == target.id && (target.tab == nil || $0.tabID == target.tab) }
                }
                guard let owner = resolve() else { continue }
                confirm(owner) { success in
                    guard success else { self.running = false; return }
                    if let current = resolve() { close(current, target.tab?.isPinned == true) }
                    advance(pending)
                }
                return
            }
            running = false
        }
        advance(targets[...])
    }
}
