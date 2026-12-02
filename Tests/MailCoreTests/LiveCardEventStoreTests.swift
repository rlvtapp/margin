import Foundation
import Testing
@testable import MailCore

@Suite struct LiveCardEventStoreTests {
    static func event(_ action: LiveCardEvent.Action, sequence: Int, messages: [String], references: [String] = ["40279357785594766"]) -> LiveCardEvent {
        LiveCardEvent(action: action, mailDate: Date(timeIntervalSince1970: 1_800_000_000.123), sequence: sequence,
                      target: "amazon order 402", conversations: ["c1"], messages: messages, references: references,
                      input: MCPValue(["status": "has dispatched your order", "items": [["name": "Album", "quantity": 1]]] as [String: Any]),
                      by: "Claude Code", run: "r1")
    }

    @Test func keepsEventsExactlyAndInOrder() {
        let store = LiveCardEventStore(url: nil)
        #expect(store.isEmpty)
        let first = Self.event(.edit, sequence: 0, messages: ["m1"]), second = Self.event(.edit, sequence: 1, messages: ["m2"])
        store.add([second, first])
        #expect(store.all() == [first, second])
        // Saving the same event again changes nothing.
        store.add([first])
        #expect(store.all().count == 2)
    }

    @Test func findsByOrderNumberAndMessage() {
        let store = LiveCardEventStore(url: nil)
        let event = Self.event(.edit, sequence: 0, messages: ["m1", "m2"])
        store.add([event])
        #expect(store.eventIDs(reference: "402-7935778-5594766") == [event.id])
        #expect(store.eventIDs(reference: "111").isEmpty)
        #expect(store.read(["m1", "m3"]) == ["m1"])
        #expect(store.allRead() == ["m1", "m2"])
    }

    @Test func replacedEventsStay() {
        let store = LiveCardEventStore(url: nil)
        let old = Self.event(.edit, sequence: 0, messages: ["m1"]), new = Self.event(.edit, sequence: 1, messages: ["m1"])
        store.add([old, new])
        store.markReplaced([old.id], by: new.id)
        let all = store.all()
        #expect(all.count == 2)
        #expect(all.first?.replacedBy == new.id)
    }

    /// A file on disk keeps them across opening it again.
    @Test func survivesReopening() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "live-cards-\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let event = Self.event(.put, sequence: 0, messages: ["m1"])
        LiveCardEventStore(url: url).add([event])
        #expect(LiveCardEventStore(url: url).all() == [event])
    }
}
