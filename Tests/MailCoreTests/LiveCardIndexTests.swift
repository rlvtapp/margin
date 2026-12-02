import Foundation
import Testing
@testable import MailCore

@Suite struct LiveCardIndexTests {
    static func card(key: String, day: String, reference: String? = nil, subtitle: String? = nil,
                     items: [String] = ["Photo album", "Japanese label sheets"]) throws -> LiveCard {
        var arguments: [String: Any] = [
            "key": key, "title": "Amazon delivery", "start": day, "kind": "delivery",
            "watch_senders": ["amazon.nl"],
            "blocks": [
                ["type": "header", "title": "Amazon", "status": "has confirmed your order", "subtitle": subtitle ?? ""],
                ["type": "progress", "steps": ["Ordered", "Dispatched", "Out for delivery", "Delivered"], "current": 0],
                ["type": "list", "rows": items.map { ["label": $0, "value": "€9.99"] }],
                ["type": "total", "label": "Total", "value": "€19.98"],
            ] as [Any],
        ]
        if let reference { arguments["reference"] = reference }
        return try LiveCardInput.card(MCPValue(arguments).fields, sourceText: "", conversations: ["t-\(key)"],
                                      senders: ["order-update@amazon.nl"], accountID: nil, asOf: Date(timeIntervalSince1970: 1_000)).card
    }

    @Test func findsOrderNumbersInText() {
        #expect(LiveCard.references(in: "Order # 402-7935778-5594766") == ["40279357785594766"])
        #expect(LiveCard.references(in: "Je bestelnummer: 12345678 is onderweg") == ["12345678"])
        #expect(LiveCard.references(in: "Booking code ABC12D, PNR X7Y8Z9").contains("abc12d"))
        // Words after "order" that aren't numbers, and plain amounts, aren't references.
        #expect(LiveCard.references(in: "Your order confirmation for €18.20").isEmpty)
    }

    @Test func olderCardsAreFoundByTheNumberInTheirHeader() throws {
        let card = try Self.card(key: "amazon japanese sheets", day: "2026-12-07", subtitle: "Order 406-1784934-2534727")
        #expect(card.references == nil)
        #expect(card.has(reference: "406-1784934-2534727"))
        #expect([card].matching(LiveCardQuery(reference: "4061784934 2534727")).count == 1)
        #expect([card].matching(LiveCardQuery(company: "amazon", kind: .delivery)).count == 1)
        #expect([card].matching(LiveCardQuery(kind: .flight)).isEmpty)
    }

    /// The same order made twice under other keys on one day is one card.
    @Test func theSameOrderOnTheSameDayIsOneCard() throws {
        let one = try Self.card(key: "amazon japanese label sheets", day: "2026-12-07", subtitle: "Order 406-1784934-2534727")
        let two = try Self.card(key: "amazon.nl japanese sheets", day: "2026-12-07", reference: "406-1784934-2534727")
        #expect(LiveCardInput.merge(two, into: [one]).cards.count == 1)
        let otherDay = try Self.card(key: "amazon order part 2", day: "2026-12-09", reference: "406-1784934-2534727")
        #expect(LiveCardInput.merge(otherDay, into: [one]).cards.count == 2)
    }

    /// A shop's mail about another order leaves a card alone, even from a watched sender.
    @Test func mailNamingAnotherOrderIsNotAboutThisCard() throws {
        let card = try Self.card(key: "amazon a", day: "2026-12-07", reference: "406-1784934-2534727")
        let later = Date(timeIntervalSince1970: 2_000)
        #expect(!card.watches(from: "x@amazon.nl", subject: "Item cancelled", snippet: "Order # 402-7935778-5594766", date: later))
        #expect(card.watches(from: "x@amazon.nl", subject: "Item cancelled", snippet: "Order # 406-1784934-2534727", date: later))
        // No number in it: the sender still counts.
        #expect(card.watches(from: "x@amazon.nl", subject: "Your package was dispatched", snippet: "", date: later))
        // A dispatch mail with only a tracking number, which no card has: the sender decides.
        let known: Set<String> = [LiveCard.normalized("406-1784934-2534727"), LiveCard.normalized("402-7935778-5594766")]
        #expect(card.watches(from: "shipment-tracking@amazon.nl", subject: "Dispatched: 'Tsukinko stamp'",
                             snippet: "Tracking ID: TBA312345678901", date: later, known: known))
        // Another card's order number: not this card.
        #expect(!card.watches(from: "x@amazon.nl", subject: "Dispatched", snippet: "Order # 402-7935778-5594766", date: later, known: known))
    }

    @Test func editsTakeOffCancelledItemsAndMoveOn() throws {
        let card = try Self.card(key: "amazon a", day: "2026-12-07", reference: "402-7935778-5594766")
        let edited = try LiveCardEdit.apply(MCPValue([
            "remove_items": ["goldbuch photo album"], "total": "€9.99", "progress": 1, "status": "has dispatched your order",
        ] as [String: Any]).fields, to: card).card
        let labels = edited.blocks.flatMap { block -> [String] in if case .list(_, let rows) = block { rows.map(\.label) } else { [] } }
        #expect(labels == ["Japanese label sheets"])
        #expect(edited.blocks.contains(.total(label: "Total", value: "€9.99")))
        #expect(edited.blocks.contains(.progress(steps: ["Ordered", "Dispatched", "Out for delivery", "Delivered"], current: 1)))
        #expect(edited.blocks.contains(.header(title: "Amazon", status: "has dispatched your order", subtitle: nil)))
        #expect(throws: LiveCardInput.Problem.self) {
            try LiveCardEdit.apply(MCPValue(["remove_items": ["toaster"]] as [String: Any]).fields, to: card)
        }
    }
}

private extension MCPValue {
    var fields: [String: MCPValue] { if case .object(let values) = self { values } else { [:] } }
}
