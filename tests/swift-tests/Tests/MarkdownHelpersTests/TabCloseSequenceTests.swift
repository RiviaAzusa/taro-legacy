import XCTest
@testable import MarkdownHelpers

@MainActor
final class TabCloseSequenceTests: XCTestCase {
    private final class Session: TabCloseSession {
        let sessionID = UUID()
        var pinned = false
        var tabID: DocumentTab { pinned ? .pinned(sessionID.uuidString) : .regular(sessionID) }
    }

    func testWindowClosesAllLoadedSessionsAndPreservesPins() {
        for pinCount in 0...3 {
            let owners = [Session(), Session(), Session()]
            owners.prefix(pinCount).forEach { $0.pinned = true }
            var closed: [UUID] = []
            TabCloseSequence().start(.window(owners.map(\.sessionID)), members: { owners },
                                     confirm: { _, answer in answer(true) }) { owner, unpin in
                XCTAssertFalse(unpin)
                closed.append(owner.sessionID)
            }
            XCTAssertEqual(closed, owners.map(\.sessionID))
        }
    }

    func testWindowWaitsForEachAnswerAndStopsAtCancellation() {
        let owners = [Session(), Session(), Session()]
        var answer: ((Bool) -> Void)?
        var asked: [UUID] = []
        var closed: [UUID] = []
        TabCloseSequence().start(.window(owners.map(\.sessionID)), members: { owners },
                                 confirm: { owner, reply in
            asked.append(owner.sessionID)
            answer = reply
        }, close: { owner, _ in closed.append(owner.sessionID) })
        XCTAssertEqual(asked, [owners[0].sessionID])
        answer?(true)
        XCTAssertEqual(asked, owners.prefix(2).map(\.sessionID))
        answer?(false)
        XCTAssertEqual(closed, [owners[0].sessionID])
        XCTAssertEqual(asked.count, 2)
        answer = nil
    }

    func testBatchRechecksPinnedAndMovedSessionsAfterEachAnswer() {
        for rightOnly in [false, true] {
            let kept = Session(), waiting = Session(), pinned = Session(), moved = Session(), last = Session()
            var members = [kept, waiting, pinned, moved, last]
            let ids = kept.tabID.others(in: members.map(\.tabID), rightOnly: rightOnly)
            var answer: ((Bool) -> Void)?
            var asked: [UUID] = []
            var closed: [UUID] = []
            TabCloseSequence().start(.tabs(ids), members: { members }, confirm: { owner, reply in
                asked.append(owner.sessionID)
                answer = reply
            }, close: { owner, _ in closed.append(owner.sessionID) })
            pinned.pinned = true
            members.removeAll { $0 === moved }
            answer?(true)
            XCTAssertEqual(asked, [waiting.sessionID, last.sessionID])
            last.pinned = true
            answer?(true)
            XCTAssertEqual(closed, [waiting.sessionID])
            answer = nil
        }
    }

    func testExplicitPinnedCloseUnpinsOnlyAfterConfirmation() {
        let owner = Session()
        owner.pinned = true
        var removed = false
        for approve in [false, true] {
            TabCloseSequence().start(.tabs([owner.tabID]), members: { [owner] },
                                     confirm: { _, answer in answer(approve) }) { _, unpin in
                removed = unpin
            }
            XCTAssertEqual(removed, approve)
        }
    }
}
