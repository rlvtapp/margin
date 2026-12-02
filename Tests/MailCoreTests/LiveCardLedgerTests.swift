import Foundation
import Testing
@testable import MailCore

@Suite struct LiveCardLedgerTests {
    static let order = "402-7935778-5594766"
    static let day: TimeInterval = 86_400
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func put(at offset: TimeInterval, sequence: Int, messages: [String] = ["m1"], run: String? = "r1") throws -> LiveCardEvent {
        let arguments: [String: Any] = [
            "key": "amazon order \(order)", "title": "Photo albums", "start": "2026-12-07", "reference": order,
            "items": [["name": "goldbuch 27723 Photo Album with C…", "quantity": 1, "price": "€18.20"],
                      ["name": "Japanese label sheets", "quantity": 1, "price": "€11.99"]],
            "blocks": [
                ["type": "header", "title": "Amazon", "status": "has confirmed your order", "subtitle": "Order \(order)"],
                ["type": "progress", "steps": ["Ordered", "Dispatched", "Delivered"], "current": 0],
                ["type": "list", "rows": [["label": "goldbuch 27723 Photo Album with C…", "value": "€18.20"],
                                          ["label": "Japanese label sheets", "value": "€11.99"]]],
                ["type": "total", "label": "Total", "value": "€30.19"],
            ] as [Any],
        ]
        let input = MCPValue(arguments)
        let card = try LiveCardInput.card(input.fieldsForTest, sourceText: "", conversations: ["c1"], senders: ["x@amazon.nl"],
                                          accountID: nil, asOf: t0.addingTimeInterval(offset)).card
        return LiveCardEvent(action: .put, mailDate: t0.addingTimeInterval(offset), sequence: sequence, conversations: ["c1"],
                             messages: messages, references: card.allReferences, input: input, card: card, run: run)
    }

    static func edit(_ arguments: [String: Any], at offset: TimeInterval, sequence: Int, messages: [String]) -> LiveCardEvent {
        LiveCardEvent(action: .edit, mailDate: t0.addingTimeInterval(offset), sequence: sequence, target: "amazon order \(order)",
                      conversations: ["c\(sequence)"], messages: messages, references: [LiveCard.normalized(order)],
                      input: MCPValue(arguments), run: "r\(sequence)")
    }

    /// A cancellation found after the dispatch mail, but sent before it, still lands in its place:
    /// the card shows dispatched, without the album, whichever was read first.
    @Test func replaysInTheOrderTheMailWasSent() throws {
        let put = try Self.put(at: 0, sequence: 0)
        let cancel = Self.edit(["remove_items": ["goldbuch photo album"], "total": "€11.99", "status": "has cancelled an item"],
                               at: 3600, sequence: 2, messages: ["m-cancel"])
        let dispatch = Self.edit(["status": "has dispatched your order", "progress": 1], at: 7200, sequence: 1, messages: ["m-dispatch"])
        let readInOrder = LiveCardLedger.project([put, cancel, dispatch])
        let readLate = LiveCardLedger.project([put, dispatch, cancel])
        #expect(readInOrder == readLate)
        let card = try #require(readLate.first)
        #expect(card.blocks.contains(.header(title: "Amazon", status: "has dispatched your order", subtitle: "Order \(Self.order)")))
        #expect(card.total == "€11.99")
        // The data keeps the album, marked cancelled; the rows don't show it.
        #expect(card.items?.first?.state == "cancelled")
        #expect(card.items?.last?.state == nil)
        let rows = card.blocks.flatMap { block -> [String] in if case .list(_, let rows) = block { rows.map(\.label) } else { [] } }
        #expect(rows == ["Japanese label sheets"])
    }

    /// Reading a mail again replaces what was made of it, and keeps the old reading.
    @Test func readingAgainReplacesButKeeps() throws {
        let first = try Self.put(at: 0, sequence: 0, messages: ["m1"], run: "r1")
        let again = try Self.put(at: 0, sequence: 1, messages: ["m1"], run: "r2")
        let events = LiveCardLedger.adding(again, to: [first])
        #expect(events.count == 2)
        #expect(events[0].replacedBy == again.id)
        #expect(LiveCardLedger.ordered(events).map(\.id) == [again.id])
        #expect(LiveCardLedger.project(events).count == 1)
    }

    /// Two changes from one mail in one run both count.
    @Test func oneRunsChangesDontReplaceEachOther() {
        let status = Self.edit(["status": "has dispatched your order"], at: 10, sequence: 1, messages: ["m2"])
        var items = Self.edit(["remove_items": ["japanese"]], at: 10, sequence: 1, messages: ["m2"])
        items.sequence = 2
        let events = LiveCardLedger.adding(items, to: [status])
        #expect(events.allSatisfy { $0.replacedBy == nil })
    }

    /// A shop's updates share a thread: a later run's edit from more of it doesn't undo an
    /// earlier run's edit from less. Both count.
    @Test func editsFromLaterMailInTheSameThreadBothCount() throws {
        let put = try Self.put(at: 0, sequence: 0)
        let cancel = Self.edit(["remove_items": ["photo album"], "total": "€11.99"], at: 100, sequence: 1, messages: ["m1", "m2"])
        var delivered = Self.edit(["finished": true, "status": "has delivered your order"], at: 200, sequence: 2, messages: ["m1", "m2", "m3"])
        delivered.run = "other run"
        let events = LiveCardLedger.adding(delivered, to: [put, cancel])
        #expect(events.allSatisfy { $0.replacedBy == nil })
        let card = try #require(LiveCardLedger.project(events).first)
        #expect(card.isFinished && card.total == "€11.99")
    }

    /// An AI app's changes (no run) never replace each other.
    @Test func changesWithoutARunAreAllKept() {
        var first = Self.edit(["status": "a"], at: 10, sequence: 1, messages: ["m2"])
        var second = Self.edit(["total": "€1"], at: 10, sequence: 2, messages: ["m2"])
        (first.run, second.run) = (nil, nil)
        #expect(LiveCardLedger.adding(second, to: [first]).allSatisfy { $0.replacedBy == nil })
    }

    /// Made again from the same mail, the card keeps its id, so an open card stays open.
    @Test func aRemadeCardKeepsItsID() throws {
        let first = try Self.put(at: 0, sequence: 0, messages: ["m1"], run: "r1")
        let again = try Self.put(at: 0, sequence: 1, messages: ["m1"], run: "r2")
        #expect(first.card?.id != again.card?.id)
        let events = LiveCardLedger.adding(again, to: [first])
        #expect(LiveCardLedger.project(events).first?.id == first.card?.id)
    }

    /// A replay applies what still fits: an item already gone doesn't stop the new status.
    @Test func aReplayAppliesWhatFits() throws {
        let put = try Self.put(at: 0, sequence: 0)
        let edit = Self.edit(["remove_items": ["toaster"], "status": "has dispatched your order"], at: 100, sequence: 1, messages: ["m2"])
        let card = try #require(LiveCardLedger.project([put, edit]).first)
        #expect(card.blocks.contains(.header(title: "Amazon", status: "has dispatched your order", subtitle: "Order \(Self.order)")))
        #expect(throws: LiveCardInput.Problem.self) {
            try LiveCardEdit.apply(edit.input.fieldsForTest, to: try #require(put.card))
        }
    }

    /// An order over several days, from before there were events, comes back as it was.
    @Test func olderMultiDayCardsBecomeEventsUnchanged() throws {
        var cards: [LiveCard] = []
        for (number, day) in ["2026-12-07", "2026-12-09"].enumerated() {
            let input = MCPValue(["key": "amazon order \(Self.order) part \(number)", "title": "Part \(number)", "start": day,
                                  "watch_words": [Self.order],
                                  "blocks": [["type": "header", "title": "Amazon", "subtitle": "Order \(Self.order)"]] as [Any]] as [String: Any])
            cards.append(try LiveCardInput.card(input.fieldsForTest, sourceText: "", conversations: ["c1"], accountID: nil,
                                                asOf: Self.t0.addingTimeInterval(Double(number) * 60)).card)
        }
        let collapsed = LiveCardInput.collapsed(cards).sorted { $0.start < $1.start }
        #expect(collapsed.count == 2)
        #expect(LiveCardLedger.project(LiveCardLedger.events(from: cards)) == collapsed)
    }

    /// One event a newer version wrote doesn't stop the rest from loading.
    @Test func anUnknownEventDoesntSinkTheRest() throws {
        let event = try Self.put(at: 0, sequence: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var json = try #require(try JSONSerialization.jsonObject(with: encoder.encode([event])) as? [Any])
        json.append(["action": "split", "id": "x"])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let loaded = try decoder.decode([LossyLiveCardEvent].self, from: JSONSerialization.data(withJSONObject: json))
        #expect(loaded.compactMap(\.event?.id) == [event.id])
        #expect(loaded.count == 2)
    }

    @Test func historyFollowsAnOrder() throws {
        let events = [try Self.put(at: 0, sequence: 0),
                      Self.edit(["status": "has dispatched your order"], at: 100, sequence: 1, messages: ["m2"])]
        #expect(LiveCardLedger.history(of: Self.order, in: events).count == 2)
        #expect(LiveCardLedger.history(of: "111-1111111-1111111", in: events).isEmpty)
    }

    /// Cards from before there were events come back the same from their events.
    @Test func olderCardsBecomeEvents() throws {
        let card = try #require(try Self.put(at: 0, sequence: 0).card)
        #expect(LiveCardLedger.project(LiveCardLedger.events(from: [card])) == [card])
    }

    @Test func modelInputIsKeptExactly() throws {
        let event = try Self.put(at: 0, sequence: 0)
        let data = try JSONEncoder().encode([event])
        let back = try JSONDecoder().decode([LiveCardEvent].self, from: data)
        #expect(back == [event])
        #expect(back[0].input.fieldsForTest["items"] == event.input.fieldsForTest["items"])
    }
}

private extension MCPValue {
    var fieldsForTest: [String: MCPValue] { if case .object(let values) = self { values } else { [:] } }
}
