import Foundation
import Testing
@testable import MailCore

/// Amazon packs several orders into one box; its shipping mail lists every item in it but
/// names only some of the orders. The box shows as one card.
@Suite struct LiveCardBoxTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let charger = "406-5986540-1881928", labels = "406-8894559-4720355", stamps = "406-1784934-2534727"
    static let other = "406-9373754-1577154"

    /// The plain text Amazon sends: bullets, the track link with the shipment.
    static let mail = """
        Your package is out for delivery!
        Arriving today between 6 pm–10 pm
        Order #
        \(labels)
        Track package
        https://www.amazon.nl/progress-tracker/package?orderId=\(charger)&packageIndex=0&shipmentId=T3Fq3V3K2&ref_=x

        * UGREEN USB C Charger 65W, 3-Port Compact Charger, PPS Fast Charger (White)
          Quantity: 1


        * GLOBLELAND 4 Sheets Japanese Label Postmark Clear Stamps for Cards Making
          Quantity: 1


        * GLOBLELAND 4 Sheets Japanese Transparent Stamps for DIY Scrapbooking Mount Fuji
          Quantity: 1
        """

    /// The same, as a plain text made from the HTML: no bullets, the link only in the HTML.
    static let madeFromHTML = """
        Order # \u{202B}\(labels)

        Track package

        UGREEN USB C Charger 65W, 3-Po...

        Quantity: 1

        GLOBLELAND 4 Sheets Japanese Labe...

        Quantity: 1

        GLOBLELAND 4 Sheets Japanese Tran...

        Quantity: 1
        """
    static let html = #"<a href="https://www.amazon.nl/progress-tracker/package?orderId=\#(charger)&amp;shipmentId=T3Fq3V3K2">Track package</a>"#

    static func order(_ number: String, item: String, day: String = "2026-12-07", at offset: TimeInterval, current: Int = 1,
                      status: String = "has dispatched your order") throws -> LiveCardEvent {
        let arguments: [String: Any] = [
            "key": "amazon.nl order \(number)", "title": item, "general_title": "Amazon delivery", "start": day,
            "reference": number, "kind": "delivery", "watch_senders": ["amazon.nl"],
            "items": [["name": item, "price": "€10"]],
            "blocks": [
                ["type": "header", "title": "Amazon", "status": status, "subtitle": "Order \(number)"],
                ["type": "progress", "steps": ["Ordered", "Dispatched", "Out for delivery", "Delivered"], "current": current],
                ["type": "list", "rows": [["label": item, "value": "€10"]]],
                ["type": "total", "label": "Total", "value": "€10"],
                ["type": "link", "label": "Track package", "url": "https://www.amazon.nl/progress-tracker/package?orderId=\(number)"],
                ["type": "link", "label": "View or edit order", "url": "https://www.amazon.nl/your-orders/order-details?orderID=\(number)"],
            ] as [Any],
        ]
        return try put(arguments, sender: "verzending-volgen@amazon.nl", conversation: "c-\(number)", at: offset)
    }

    static func dhl(_ tracking: String = "JJD000090254000068217334", at offset: TimeInterval) throws -> LiveCardEvent {
        try put([
            "key": "dhl parcel \(tracking)", "title": "Amazon-bezorging", "start": "2026-12-07T17:25:00+01:00",
            "end": "2026-12-07T20:00:00+01:00", "kind": "delivery", "tracking_numbers": [tracking],
            "blocks": [["type": "header", "title": "Amazon", "status": "wordt bezorgd door DHL"],
                       ["type": "facts", "rows": [["label": "Gewicht", "value": "1.5 kg"]]],
                       ["type": "link", "label": "Volg je pakket", "url": "https://my.dhlecommerce.nl/go-track-trace?tc=\(tracking)"],
                       ["type": "link", "label": "Wijzig je bezorgafspraak", "url": "https://my.dhlecommerce.nl/change?tc=\(tracking)"]] as [Any],
        ], sender: "noreply@dhlecommerce.nl", conversation: "c-\(tracking)", at: offset)
    }

    static func put(_ arguments: [String: Any], sender: String, conversation: String, at offset: TimeInterval) throws -> LiveCardEvent {
        let input = MCPValue(arguments)
        let date = t0.addingTimeInterval(offset)
        guard case .object(let fields) = input else { throw CancellationError() }
        // The links as if found in the mail.
        let source = (arguments["blocks"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["url"] as? String }.joined(separator: "\n")
        let card = try LiveCardInput.card(fields, sourceText: source, conversations: [conversation], senders: [sender],
                                          accountID: nil, asOf: date).card
        return LiveCardEvent(action: .put, mailDate: date, sequence: Int(offset), conversations: [conversation],
                             messages: ["m-\(conversation)-\(Int(offset))"], references: card.allReferences, input: input,
                             card: card, run: "r\(Int(offset))")
    }

    static func boxEvent(_ members: [LiveCard], at offset: TimeInterval) -> LiveCardEvent {
        let orders = LiveCardBox.orders(of: members)
        return LiveCardEvent(action: .edit, mailDate: t0.addingTimeInterval(offset), sequence: Int(offset), target: members[0].key,
                             conversations: ["c-box"], messages: ["m-box"], references: orders,
                             input: .object(["box": .array(orders.map(MCPValue.string)), "shipment": .string("T3Fq3V3K2")]),
                             by: LiveCardEvent.byMargin, run: "box")
    }

    /// Three orders out for delivery in one box, each with its own card; one other order.
    static func orders() throws -> [LiveCardEvent] {
        [try order(charger, item: "UGREEN USB C Charger 65W, 3-Port", at: 0),
         try order(labels, item: "GLOBLELAND 4 Sheets Japanese Labe...", at: 1),
         try order(stamps, item: "GLOBLELAND 4 Sheets Japanese Tran...", at: 2),
         try order(other, item: "goldbuch 27723 Photo Album", at: 3)]
    }

    @Test func readsTheBoxFromEitherText() throws {
        let box = try #require(LiveCardBox.read(text: Self.mail))
        #expect(box.shipment == "T3Fq3V3K2")
        #expect(box.items.count == 3 && box.items[0].hasPrefix("UGREEN"))
        #expect(box.orders == [LiveCard.normalized(Self.charger), LiveCard.normalized(Self.labels)])
        let fromHTML = try #require(LiveCardBox.read(text: Self.madeFromHTML, html: Self.html))
        #expect(fromHTML.items == ["UGREEN USB C Charger 65W, 3-Po...", "GLOBLELAND 4 Sheets Japanese Labe...", "GLOBLELAND 4 Sheets Japanese Tran..."])
        // Without a shipment (an order confirmation), it isn't a box.
        #expect(LiveCardBox.read(text: Self.madeFromHTML) == nil)
    }

    @Test func nearTwinsAreNotTheSameItem() {
        #expect(LiveCardBox.isSameItem("GLOBLELAND 4 Sheets Japanese Labe...", "GLOBLELAND 4 Sheets Japanese Label Postmark Clear Stamps"))
        #expect(!LiveCardBox.isSameItem("GLOBLELAND 4 Sheets Japanese Labe...", "GLOBLELAND 4 Sheets Japanese Transparent Stamps"))
        #expect(LiveCardBox.isSameItem("6 Pcs Acrylic Block for Silicone ...", "6 Pcs Acrylic Block for Silicone Stamps"))
        #expect(!LiveCardBox.isSameItem("Pen", "Pencil case"))
    }

    /// Found by its items: the order the mail doesn't name is in it, the other order isn't.
    @Test func findsTheBoxsCardsByTheirItems() throws {
        let cards = LiveCardLedger.project(try Self.orders())
        let box = try #require(LiveCardBox.read(text: Self.mail))
        let members = try #require(box.members(in: cards))
        #expect(Set(members.map(\.title)) == ["UGREEN USB C Charger 65W, 3-Port", "GLOBLELAND 4 Sheets Japanese Labe...", "GLOBLELAND 4 Sheets Japanese Tran..."])
        // A card for something else that day isn't in it.
        var events = try Self.orders()
        events[2] = try Self.order(Self.stamps, item: "goldbuch 27723 Photo Album", at: 2)
        #expect(box.members(in: LiveCardLedger.project(events)).map { Set($0.map(\.title)) }
            == ["UGREEN USB C Charger 65W, 3-Port", "GLOBLELAND 4 Sheets Japanese Labe..."])
        // Not when it isn't clear: a card holding something from the box and something not in it.
        let mixed = try Self.put([
            "key": "amazon.nl order \(Self.stamps)", "title": "Stamps & album", "start": "2026-12-07", "reference": Self.stamps,
            "items": [["name": "GLOBLELAND 4 Sheets Japanese Tran..."], ["name": "goldbuch 27723 Photo Album"]],
            "blocks": [["type": "header", "title": "Amazon"]] as [Any],
        ], sender: "verzending-volgen@amazon.nl", conversation: "c-mixed", at: 2)
        events[2] = mixed
        #expect(box.members(in: LiveCardLedger.project(events)) == nil)
    }

    /// One card for the box: every item, the furthest status, no single order's total.
    @Test func theBoxShowsAsOneCard() throws {
        var events = try Self.orders()
        // Only one of them read as out for delivery.
        events[1] = try Self.order(Self.labels, item: "GLOBLELAND 4 Sheets Japanese Labe...", at: 1, current: 2, status: "is out for delivery")
        let members = try #require(LiveCardBox.read(text: Self.mail)?.members(in: LiveCardLedger.project(events)))
        let cards = LiveCardLedger.project(events + [Self.boxEvent(members, at: 10)])
        #expect(cards.count == 2)
        let box = try #require(cards.first { $0.items?.count == 3 })
        #expect(box.title == "UGREEN USB C Charger 65W, 3-Port +2")
        #expect(box.blocks.contains(.progress(steps: ["Ordered", "Dispatched", "Out for delivery", "Delivered"], current: 2)))
        #expect(box.blocks.contains(.header(title: "Amazon", status: "is out for delivery", subtitle: nil)))
        #expect(!box.blocks.contains { if case .total = $0 { true } else { false } } && box.total == nil)
        #expect([Self.charger, Self.labels, Self.stamps].allSatisfy(box.has(reference:)))
    }

    /// With the orders in one box, that day has one box and one DHL parcel: joined by guess.
    @Test func aBoxCountsAsOneForTheGuess() throws {
        var events = try Self.orders()
        events.removeLast()
        let dhl = try Self.dhl(at: 5)
        #expect(LiveCardLedger.project(events + [dhl]).count == 4)
        let members = try #require(LiveCardBox.read(text: Self.mail)?.members(in: LiveCardLedger.project(events)))
        let cards = LiveCardLedger.project(events + [dhl, Self.boxEvent(members, at: 10)])
        #expect(cards.count == 1)
        #expect(cards.first?.guessedParcels == ["JJD000090254000068217334"])
        #expect(cards.first?.items?.count == 3)
    }

    /// Two orders (boxes) and two DHL parcels from Amazon that day: both are on DHL's van, which
    /// is which unknown, so one card, Amazon's, in DHL's window; taken apart, four again.
    @Test func asManyBoxesAsParcelsShowAsOne() throws {
        let events = [try Self.order(Self.charger, item: "UGREEN USB C Charger 65W, 3-Port", at: 0),
                      try Self.order(Self.other, item: "goldbuch 27723 Photo Album", at: 1),
                      try Self.dhl(at: 5), try Self.dhl("JJD000090254000068298546", at: 6)]
        let cards = LiveCardLedger.project(events)
        #expect(cards.count == 1)
        let card = try #require(cards.first)
        #expect(card.logoDomain == "amazon.nl")
        #expect(card.title == "UGREEN USB C Charger 65W, 3-Port +1")
        #expect(card.items?.count == 2 && !card.isAllDay)
        #expect(Set(card.guessedParcels ?? []) == ["JJD000090254000068217334", "JJD000090254000068298546"])
        // DHL's window, not Amazon's wider one; DHL's parcels listed; links once each, a few.
        #expect(card.start == LiveCardInput.date("2026-12-07T17:25:00+01:00"))
        let parcels = card.blocks.compactMap { block -> [String]? in if case .list("DHL", let rows) = block { rows.map(\.label) } else { nil } }
        #expect(parcels == [["JJD000090254000068217334", "JJD000090254000068298546"]])
        // Each package's items on their own, before the carrier's list.
        let packages = card.blocks.compactMap { block -> [String]? in
            if case .list(let title, let rows) = block, title != "DHL" { rows.map(\.label) } else { nil }
        }
        #expect(packages == [["UGREEN USB C Charger 65W, 3-Port"], ["goldbuch 27723 Photo Album"]])
        #expect(card.blocks.compactMap { block -> String? in if case .list(let title, _) = block { title } else { nil } }
                    == ["Package 1", "Package 2", "DHL"])
        #expect(LiveCardInput.itemRow(LiveRow(label: "x", detail: "Qty: 1")).detail == nil)
        #expect(LiveCardInput.itemRow(LiveRow(label: "x", detail: "Aantal: 2")).detail == "Aantal: 2")
        let links = card.blocks.compactMap { block -> String? in if case .link(let label, _) = block { label } else { nil } }
        #expect(links == ["Volg je pakket", "Track package"])
        // A box alone keeps only the shop's first.
        let box = try #require(LiveCardLedger.project(Array(events.prefix(2))).first { _ in true })
        #expect(box.blocks.filter { if case .link = $0 { true } else { false } }.count <= 2)
        let apart = LiveCardEvent(action: .edit, mailDate: Self.t0.addingTimeInterval(20), sequence: 20, target: card.key, conversations: [],
                                  messages: [], references: card.allReferences, input: .object(LiveCardApart(card).input), by: LiveCardEvent.byYou)
        #expect(LiveCardLedger.project(events + [apart]).count == 4)
        // Two orders and one parcel: the other may come another way.
        #expect(LiveCardLedger.project(Array(events.prefix(3))).count == 3)
    }

    /// Two parcels from two carriers aren't one window: nothing is joined.
    @Test func twoCarriersAreNotJoined() throws {
        var postnl = try Self.dhl("3SABCD1234567", at: 6)
        postnl.card?.logoDomain = "postnl.nl"
        let events = [try Self.order(Self.charger, item: "UGREEN USB C Charger 65W, 3-Port", at: 0),
                      try Self.order(Self.other, item: "goldbuch 27723 Photo Album", at: 1), try Self.dhl(at: 5), postnl]
        #expect(LiveCardLedger.project(events).count == 4)
    }

    /// A box of more orders than a card usually keeps numbers for still has every one.
    @Test func aBigBoxKeepsEveryOrderNumber() throws {
        let numbers = (1...7).map { "406-000000\($0)-1234567" }
        let events = try numbers.enumerated().map { try Self.order($1, item: "Sticker sheet number \($0)", at: TimeInterval($0)) }
        let orders = numbers.map(LiveCard.normalized)
        let box = LiveCardEvent(action: .edit, mailDate: Self.t0.addingTimeInterval(10), sequence: 10, target: "amazon.nl order \(numbers[0])",
                                conversations: [], messages: [], references: orders,
                                input: .object(["box": .array(orders.map(MCPValue.string))]), by: LiveCardEvent.byMargin, run: "box")
        let card = try #require(LiveCardLedger.project(events + [box]).first)
        #expect(LiveCardLedger.project(events + [box]).count == 1)
        #expect(numbers.allSatisfy(card.has(reference:)))
    }

    /// The box's event never takes the place of the assistant's reading of the same mail.
    @Test func theBoxDoesntReplaceTheAssistantsReading() throws {
        let edit = LiveCardEvent(action: .edit, mailDate: Self.t0, sequence: 1, target: "amazon.nl order \(Self.labels)",
                                 conversations: ["c-box"], messages: ["m-box"], references: [], input: .object(["progress": .number(2)]), run: "assistant")
        let box = LiveCardEvent(action: .edit, mailDate: Self.t0, sequence: 2, target: "amazon.nl order \(Self.labels)",
                                conversations: ["c-box"], messages: [], references: [],
                                input: .object(["box": .array([.string("a1234567"), .string("b1234567")]), "box_mail": .string("m-box")]),
                                by: LiveCardEvent.byMargin, run: "box")
        #expect(LiveCardLedger.adding(box, to: [edit]).allSatisfy { $0.replacedBy == nil })
    }

    /// Taking the box's card off, or marking it delivered, does it to every order in it.
    @Test func theBoxIsRemovedAndMarkedWhole() throws {
        let events = try Self.orders()
        let members = try #require(LiveCardBox.read(text: Self.mail)?.members(in: LiveCardLedger.project(events)))
        let boxed = events + [Self.boxEvent(members, at: 10)]
        let box = try #require(LiveCardLedger.project(boxed).first { $0.items?.count == 3 })
        let byYou = { (action: LiveCardEvent.Action, input: [String: MCPValue]) in
            LiveCardEvent(action: action, mailDate: Self.t0.addingTimeInterval(20), sequence: 20, target: box.key, conversations: [],
                          messages: [], references: box.allReferences, input: .object(input), by: LiveCardEvent.byYou)
        }
        let removed = LiveCardLedger.project(boxed + [byYou(.remove, ["key": .string(box.key)])])
        #expect(removed.map(\.title) == ["goldbuch 27723 Photo Album"])
        let done = LiveCardLedger.project(LiveCardLedger.ordered(boxed + [byYou(.edit, ["key": .string(box.key), "finished": .bool(true)])])
            .filter { $0.boxOrders == nil })
        #expect(done.filter(\.isFinished).count == 3)
    }
}
