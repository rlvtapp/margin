import Foundation
import Testing
@testable import MailCore

/// A shop's order and the carrier's mail about its parcel are one card, joined by tracking
/// number as the events are applied, whichever mail was read first.
@Suite struct LiveCardParcelTests {
    static let order = "W1234567890"
    static let parcel = "00340434161094042557"
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let hour: TimeInterval = 3600

    /// Apple's mail: the order with its items, estimated for a day.
    static func apple(_ key: String = "apple order \(order)", day: String = "2026-12-05", tracking: [String] = [], reference: String = order,
                      at offset: TimeInterval, conversation: String = "c-apple", status: String = "has confirmed your order",
                      current: Int = 0) throws -> LiveCardEvent {
        var arguments: [String: Any] = [
            "key": key, "title": "iPad & Pencil", "general_title": "Apple delivery", "start": day, "reference": reference, "kind": "delivery",
            "watch_senders": ["apple.com"],
            "items": [["name": "iPad Air", "price": "€699"], ["name": "Apple Pencil", "price": "€149"]],
            "blocks": [
                ["type": "header", "title": "Apple", "status": status, "subtitle": "Order \(reference)"],
                ["type": "progress", "steps": ["Ordered", "Shipped", "Delivered"], "current": current],
                ["type": "list", "rows": [["label": "iPad Air", "value": "€699"], ["label": "Apple Pencil", "value": "€149"]]],
                ["type": "total", "label": "Total", "value": "€848"],
            ] as [Any],
        ]
        if !tracking.isEmpty { arguments["tracking_numbers"] = tracking }
        return try put(arguments, sender: "orders@apple.com", conversation: conversation, at: offset)
    }

    /// DHL's mail: when the parcel comes, and little else.
    static func dhl(start: String = "2026-12-06T10:00:00+01:00", end: String = "2026-12-06T12:00:00+01:00",
                    tracking: String = parcel, at offset: TimeInterval, conversation: String = "c-dhl",
                    status: String = "is delivering your parcel", current: Int = 2, finished: Bool = false) throws -> LiveCardEvent {
        let link = "https://www.dhl.de/track?piececode=\(tracking)"
        let arguments: [String: Any] = [
            "key": "dhl parcel \(tracking)", "title": "Parcel", "start": start, "end": end, "kind": "delivery",
            "tracking_numbers": [tracking], "watch_senders": ["dhl.de"], "finished": finished,
            "blocks": [
                ["type": "header", "title": "Apple", "status": status, "subtitle": "DHL \(tracking)"],
                ["type": "progress", "steps": ["Announced", "In transit", "Out for delivery", "Delivered"], "current": current],
                ["type": "link", "label": "Track parcel", "url": link],
            ] as [Any],
        ]
        return try put(arguments, sender: "noreply@dhl.de", conversation: conversation, at: offset, source: link)
    }

    static func put(_ arguments: [String: Any], sender: String, conversation: String, at offset: TimeInterval,
                    source: String = "") throws -> LiveCardEvent {
        let input = MCPValue(arguments)
        let date = t0.addingTimeInterval(offset)
        let card = try LiveCardInput.card(input.parcelFields, sourceText: source, conversations: [conversation], senders: [sender],
                                          accountID: nil, asOf: date).card
        return LiveCardEvent(action: .put, mailDate: date, sequence: Int(offset), conversations: [conversation],
                             messages: ["m-\(conversation)-\(Int(offset))"], references: card.allReferences, input: input,
                             card: card, run: "r\(Int(offset))")
    }

    static func rows(_ card: LiveCard) -> [String] {
        card.blocks.flatMap { block -> [String] in if case .list(_, let rows) = block { rows.map(\.label) } else { [] } }
    }

    /// Apple says it shipped (with the tracking number), then DHL gives a time on another day:
    /// one card, on DHL's time, still Apple's items, title and logo.
    @Test func theCarriersMailMovesTheShopsCard() throws {
        let events = [try Self.apple(tracking: [Self.parcel], at: 0, status: "has shipped your order", current: 1),
                      try Self.dhl(at: 24 * Self.hour)]
        let cards = LiveCardLedger.project(events)
        #expect(cards.count == 1)
        let card = try #require(cards.first)
        #expect(card.title == "iPad & Pencil")
        #expect(card.logoDomain == "apple.com")
        #expect(Self.rows(card) == ["iPad Air", "Apple Pencil"])
        #expect(card.items?.count == 2 && card.total == "€848")
        #expect(card.start == LiveCardInput.date("2026-12-06T10:00:00+01:00"))
        #expect(!card.isAllDay)
        #expect(card.blocks.contains(.header(title: "Apple", status: "is delivering your parcel", subtitle: "Order \(Self.order)")))
        // DHL's "out for delivery" (2 of 4) on Apple's three steps: shipped, not back to ordered.
        #expect(card.blocks.contains(.progress(steps: ["Ordered", "Shipped", "Delivered"], current: 1)))
        #expect(card.blocks.contains { if case .link(let label, _) = $0 { label == "Track parcel" } else { false } })
        #expect(card.has(reference: Self.order) && card.has(reference: Self.parcel))
        // The carrier's domain isn't watched: its other parcels aren't this card's.
        #expect(card.watchSenders == ["apple.com"])
        #expect(Set(card.conversations) == ["c-apple", "c-dhl"])
    }

    /// DHL's mail read first and Apple's found later: the same card, whichever came in first.
    @Test func theShopsMailFoundLaterHydratesTheCarriersCard() throws {
        let apple = try Self.apple(tracking: [Self.parcel], at: 0, status: "has shipped your order", current: 1)
        let dhl = try Self.dhl(at: 24 * Self.hour)
        let readLate = LiveCardLedger.project([dhl, apple])
        let readInOrder = LiveCardLedger.project([apple, dhl])
        #expect(readLate == readInOrder)
        #expect(readLate.count == 1)
    }

    /// The carrier's card is on first; the shop's dispatch mail comes after, naming the parcel:
    /// the shop's card takes over, keeping the carrier's window on that day.
    @Test func aNewerShopMailJoinsTheCarriersCard() throws {
        let dhl = try Self.dhl(at: 0)
        let shipped = try Self.apple(day: "2026-12-06", tracking: [Self.parcel], at: Self.hour, status: "has shipped your order", current: 1)
        let card = try #require(LiveCardLedger.project([dhl, shipped]).first)
        #expect(LiveCardLedger.project([dhl, shipped]).count == 1)
        #expect(card.title == "iPad & Pencil" && Self.rows(card) == ["iPad Air", "Apple Pencil"])
        #expect(card.logoDomain == "apple.com")
        // Apple only knows the day; DHL's window on it stays.
        #expect(card.start == LiveCardInput.date("2026-12-06T10:00:00+01:00") && !card.isAllDay)
        #expect(card.blocks.contains { if case .link(let label, _) = $0 { label == "Track parcel" } else { false } })
    }

    /// Apple's order card has no tracking number yet; a DHL card is on beside it. The dispatch
    /// mail (an edit adding the number, or a put with both numbers) makes them one.
    @Test func theDispatchMailBridgesTwoCards() throws {
        let ordered = try Self.apple(day: "2026-12-07", at: 0)
        let dhl = try Self.dhl(at: Self.hour)
        #expect(LiveCardLedger.project([ordered, dhl]).count == 2)

        let edit = LiveCardEvent(action: .edit, mailDate: Self.t0.addingTimeInterval(2 * Self.hour), sequence: 9,
                                 target: "apple order \(Self.order)", conversations: ["c-ship"], messages: ["m-ship"],
                                 references: [LiveCard.normalized(Self.order)],
                                 input: MCPValue(["tracking_numbers": [Self.parcel], "status": "has shipped your order"] as [String: Any]),
                                 run: "r-ship")
        let edited = LiveCardLedger.project([ordered, dhl, edit])
        #expect(edited.count == 1)
        #expect(edited.first.map(Self.rows) == ["iPad Air", "Apple Pencil"])
        #expect(edited.first?.start == LiveCardInput.date("2026-12-06T10:00:00+01:00"))

        let shipped = try Self.apple(day: "2026-12-07", tracking: [Self.parcel], at: 2 * Self.hour, conversation: "c-ship",
                                     status: "has shipped your order", current: 1)
        let put = LiveCardLedger.project([ordered, dhl, shipped])
        #expect(put.count == 1)
        #expect(put.first?.title == "iPad & Pencil")
    }

    /// One order sent as two parcels on two days stays two cards; each carrier mail finds its own.
    @Test func twoParcelsOfOneOrderStayApart() throws {
        let first = try Self.apple("apple order \(Self.order) sat", day: "2026-12-05", tracking: ["JJD0001234567890"], at: 0)
        let second = try Self.apple("apple order \(Self.order) wed", day: "2026-12-09", tracking: ["JJD0009876543210"], at: Self.hour,
                                    conversation: "c-apple-2")
        let dhl = try Self.dhl(start: "2026-12-10T09:00:00+01:00", end: "2026-12-10T11:00:00+01:00", tracking: "JJD0009876543210",
                               at: 2 * Self.hour)
        let cards = LiveCardLedger.project([first, second, dhl])
        #expect(cards.count == 2)
        let moved = try #require(cards.first { $0.key.hasSuffix("wed") })
        #expect(moved.start == LiveCardInput.date("2026-12-10T09:00:00+01:00"))
        let kept = try #require(cards.first { $0.key.hasSuffix("sat") })
        #expect(Calendar.current.isDate(kept.start, inSameDayAs: LiveCardInput.date("2026-12-05")!))
    }

    /// Newer mail moving it to another day wins over an older window, a status alone doesn't.
    @Test func theNewerTimeWinsNotJustTheNewerMail() throws {
        let shipped = try Self.apple(tracking: [Self.parcel], at: 0, status: "has shipped your order", current: 1)
        let dhl = try Self.dhl(at: 24 * Self.hour)
        let status = LiveCardEvent(action: .edit, mailDate: Self.t0.addingTimeInterval(30 * Self.hour), sequence: 30,
                                   target: "apple order \(Self.order)", conversations: ["c-status"], messages: ["m-status"],
                                   references: [LiveCard.normalized(Self.order)],
                                   input: MCPValue(["status": "is on its way"] as [String: Any]), run: "r-status")
        let stays = try #require(LiveCardLedger.project([shipped, dhl, status]).first)
        #expect(stays.start == LiveCardInput.date("2026-12-06T10:00:00+01:00"))

        let moved = LiveCardEvent(action: .edit, mailDate: Self.t0.addingTimeInterval(48 * Self.hour), sequence: 48,
                                  target: "apple order \(Self.order)", conversations: ["c-delay"], messages: ["m-delay"],
                                  references: [LiveCard.normalized(Self.order)],
                                  input: MCPValue(["start": "2026-12-08"] as [String: Any]), run: "r-delay")
        let cards = LiveCardLedger.project([shipped, dhl, moved])
        #expect(cards.count == 1)
        let card = try #require(cards.first)
        #expect(Calendar.current.isDate(card.start, inSameDayAs: LiveCardInput.date("2026-12-08")!))
        #expect(card.isAllDay)
    }

    /// One mail giving the same number to an order's cards on two days: two arrivals, not one.
    @Test func oneMailsNumberOnTwoDaysStaysTwoCards() throws {
        let saturday = try Self.apple("apple order \(Self.order) sat", day: "2026-12-05", tracking: [Self.parcel], at: 0)
        var wednesday = try Self.apple("apple order \(Self.order) wed", day: "2026-12-09", tracking: [Self.parcel], at: 0)
        wednesday.sequence = 1
        wednesday.messages = ["m-c-apple-0-wed"]
        #expect(LiveCardLedger.project([saturday, wednesday]).count == 2)
    }

    /// A carrier's put never marks the shop's reading of other mail as replaced.
    @Test func aCarriersReadingDoesntReplaceTheShops() throws {
        let apple = try Self.apple(tracking: [Self.parcel], at: 0)
        let events = LiveCardLedger.adding(try Self.dhl(at: Self.hour), to: [apple])
        #expect(events.allSatisfy { $0.replacedBy == nil })
    }

    /// Delivered by DHL: the card is finished, its progress at the end.
    @Test func deliveredByTheCarrierFinishesTheCard() throws {
        let events = [try Self.apple(tracking: [Self.parcel], at: 0, status: "has shipped your order", current: 1),
                      try Self.dhl(at: 24 * Self.hour, status: "has delivered your parcel", current: 3, finished: true)]
        let card = try #require(LiveCardLedger.project(events).first)
        #expect(card.isFinished)
        #expect(card.blocks.contains(.progress(steps: ["Ordered", "Shipped", "Delivered"], current: 2)))
    }

    /// Carrier mail naming the card's parcel reaches it on the device, labelled or not, without
    /// watching the carrier: no list of carriers is needed.
    @Test func carrierMailNamingTheParcelIsWatched() throws {
        let card = try #require(try Self.apple(tracking: [Self.parcel], at: 0).card)
        let later = Self.t0.addingTimeInterval(Self.hour)
        #expect(card.watches(from: "noreply@dhl.de", subject: "Ihre DHL Sendung 00340434161094042557 kommt heute", snippet: "", date: later))
        #expect(card.watches(from: "noreply@dhl.de", subject: "Your parcel", snippet: "Tracking number: 0034 0434 1610 9404 2557", date: later))
        #expect(!card.watches(from: "noreply@dhl.de", subject: "Ihre DHL Sendung 00340434169999999999 kommt heute", snippet: "", date: later))
        // Found by the number too, as the assistant looks it up.
        #expect([card].matching(LiveCardQuery(reference: "0034 0434 1610 9404 2557")).count == 1)
    }

    @Test func editsAddTrackingNumbers() throws {
        let card = try #require(try Self.apple(at: 0).card)
        let edited = try LiveCardEdit.apply(MCPValue(["tracking_numbers": [Self.parcel, "x"]] as [String: Any]).parcelFields, to: card)
        #expect(edited.card.tracking == [Self.parcel])
        #expect(edited.done == ["tracking number"])
        // The same number again is nothing to change.
        #expect(throws: LiveCardInput.Problem.self) {
            try LiveCardEdit.apply(MCPValue(["tracking_numbers": [Self.parcel]] as [String: Any]).parcelFields, to: edited.card)
        }
    }

    /// A carrier's card for an Apple parcel is found by "apple": its header names the shop.
    @Test func aCarriersCardIsFoundByTheShop() throws {
        let card = try #require(try Self.dhl(at: 0).card)
        #expect([card].matching(LiveCardQuery(company: "apple", kind: .delivery)).count == 1)
    }

    // MARK: A carrier's mail linking to the Amazon order

    static let amazonOrder = "402-2179800-4849941"
    /// Amazon's "Track package" link, as it sits in Amazon's own redirect.
    static let amazonTrack = "https://www.amazon.nl/gp/r.html?C=VPULNWVUGM5T&K=6GSL72ETXRUN&R=33RL9YTI09ML5&T=C&U=https%3A%2F%2Fwww.amazon.nl%2Fprogress-tracker%2Fpackage%3F_encoding%3DUTF8%26orderId%3D402-2179800-4849941%26packageIndex%3D0%26shipmentId%3DTG5DjPgt2%26vt%3DNOTIFICATIONS&H=PYWR4OD5Y0PJCSAMGI8UDHGALDIA"

    /// Amazon's own card: all day on Friday, the items and the order number.
    static func amazon(at offset: TimeInterval) throws -> LiveCardEvent {
        try put([
            "key": "amazon order 402-2179800 fri 4 dec", "title": "Headband", "start": "2026-12-04", "reference": amazonOrder,
            "kind": "delivery", "watch_senders": ["amazon.nl"], "items": [["name": "Headband", "price": "€12"]],
            "blocks": [
                ["type": "header", "title": "Amazon", "status": "Arriving today", "subtitle": "Order \(amazonOrder)"],
                ["type": "list", "rows": [["label": "Headband", "value": "€12"]]],
            ] as [Any],
        ], sender: "verzending-volgen@amazon.nl", conversation: "c-amazon", at: offset)
    }

    /// Dragonfly's card: a window that evening and its own tracking code, no order number given.
    static func dragonfly(source: String, at offset: TimeInterval) throws -> LiveCardEvent {
        try put([
            "key": "dragonfly AMZNL000012345678", "title": "Parcel", "start": "2026-12-04T17:10:00+01:00",
            "end": "2026-12-04T21:10:00+01:00", "kind": "delivery", "tracking_numbers": ["AMZNL000012345678"],
            "blocks": [["type": "header", "title": "Amazon", "status": "Bezorgt vandaag", "subtitle": "Dragonfly"]] as [Any],
        ], sender: "noreply@notifications.nl.dragonflyinternational.com", conversation: "c-dragonfly", at: offset, source: source)
    }

    @Test func amazonOrdersAreReadFromWrappedLinks() {
        let html = #"<a href="\#(Self.amazonTrack.replacingOccurrences(of: "&", with: "&amp;"))">Volg je pakket</a>"#
        #expect(LiveCard.amazonOrders(in: html) == [Self.amazonOrder])
        // Wrapped once more by a carrier's click tracker.
        let tracked = "https://notifications.nl.dragonflyinternational.com/CL0/"
            + Self.amazonTrack.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + "/1/abc=258"
        #expect(LiveCard.amazonOrders(in: tracked) == [Self.amazonOrder])
        #expect(LiveCard.amazonOrders(in: "Bestelling #\(Self.amazonOrder) is onderweg") == [Self.amazonOrder])
        #expect(LiveCard.amazonOrders(in: "Trackingcode # AMZNL000012345678").isEmpty)
    }

    /// Dragonfly's mail links to the Amazon order: its card gets the number, and the calendar
    /// shows one card on that day, Amazon's items in Dragonfly's window, whichever came first.
    @Test func aCarriersLinkToTheAmazonOrderJoinsTheCards() throws {
        let dragonfly = try Self.dragonfly(source: #"<a href="\#(Self.amazonTrack)">Bekijk je bestelling</a>"#, at: Self.hour)
        #expect(dragonfly.card?.has(reference: Self.amazonOrder) == true)
        let amazon = try Self.amazon(at: 0)
        let cards = LiveCardLedger.project([amazon, dragonfly])
        #expect(cards.count == 1)
        let card = try #require(cards.first)
        #expect(card.title == "Headband" && card.logoDomain == "amazon.nl")
        #expect(card.start == LiveCardInput.date("2026-12-04T17:10:00+01:00") && !card.isAllDay)
        #expect(card.has(reference: "AMZNL000012345678"))
        #expect(LiveCardLedger.project([dragonfly, amazon]).count == 1)
    }

    /// Mail naming two Amazon orders doesn't say which one the parcel is: no number is added.
    /// Only the day's guess joins it to the one Amazon order that day, and says it's a guess.
    @Test func twoAmazonOrdersInOneMailAddNothing() throws {
        let dragonfly = try Self.dragonfly(source: "402-2179800-4849941 and 403-2649913-4180313", at: 0)
        #expect(dragonfly.card?.references == nil)
        let cards = LiveCardLedger.project([try Self.amazon(at: 0), dragonfly])
        #expect(cards.count == 1)
        #expect(cards.first?.guessedParcels == ["AMZNL000012345678"])
    }

    /// Hide My Email relays ("auto-confirm_at_amazon_nl_...@icloud.com") unwrap to the shop's
    /// real domain both when saving `watch_senders` and when matching follow-up mail.
    @Test func hideMyEmailKeepsWatchingAmazonFollowUps() throws {
        let relayed = "auto_confirm_at_amazon_nl_abc123_def456@icloud.com"
        let card = try LiveCardInput.card([
            "key": .string("amazon order 402-2179800"), "title": .string("Headband"), "start": .string("2026-12-08"),
            "watch_senders": .array([.string("amazon.nl")]),
            "blocks": .array([.object(["type": .string("header"), "title": .string("Amazon")])]),
        ], sourceText: "", conversations: ["c-amazon"], senders: [relayed], accountID: nil, asOf: Self.t0).card
        #expect(card.watchSenders == ["amazon.nl"])
        let followUp = "shipping_update_at_amazon_nl_xyz999_111222@icloud.com"
        #expect(card.watches(from: followUp, subject: "Out for delivery today", snippet: "Arriving by 10 pm",
                             date: Self.t0.addingTimeInterval(Self.hour)))
    }

    // MARK: The day's only order and parcel

    /// Neither mail names the other's number, but that day has only the one order from Apple
    /// and the one parcel DHL brings from Apple: shown as one, marked as a guess.
    @Test func theDaysOnlyOrderAndParcelAreJoinedByGuess() throws {
        let cards = LiveCardLedger.project([try Self.apple(day: "2026-12-06", at: 0), try Self.dhl(at: Self.hour)])
        #expect(cards.count == 1)
        let card = try #require(cards.first)
        // Apple's items, then DHL's parcel under DHL.
        #expect(card.title == "iPad & Pencil" && Self.rows(card) == ["iPad Air", "Apple Pencil", Self.parcel])
        #expect(card.blocks.contains(.list(title: "DHL", rows: [LiveRow(label: Self.parcel)])))
        #expect(card.logoDomain == "apple.com")
        #expect(card.start == LiveCardInput.date("2026-12-06T10:00:00+01:00"))
        #expect(card.guessedParcels == [Self.parcel])
        // Joined by a number both name: not a guess.
        let sure = LiveCardLedger.project([try Self.apple(day: "2026-12-06", tracking: [Self.parcel], at: 0), try Self.dhl(at: Self.hour)])
        #expect(sure.count == 1 && sure.first?.guessedParcels == nil)
    }

    /// Two orders, or two parcels, from the shop that day: which is which can't be told.
    @Test func twoOrdersOrTwoParcelsOnTheDayAreNotGuessed() throws {
        let order = try Self.apple(day: "2026-12-06", at: 0)
        let other = try Self.apple("apple order W9999999999", day: "2026-12-06", reference: "W9999999999", at: 1, conversation: "c-apple-2")
        let parcel = try Self.dhl(at: Self.hour)
        let second = try Self.dhl(tracking: "JJD0009876543210", at: 2 * Self.hour, conversation: "c-dhl-2")
        for events in [[order, other, parcel], [order, parcel, second]] {
            let cards = LiveCardLedger.project(events)
            #expect(cards.count == 3)
            #expect(cards.allSatisfy { $0.guessedParcels == nil })
        }
        // Another day's parcel doesn't count.
        let monday = try Self.dhl(start: "2026-12-07T10:00:00+01:00", end: "2026-12-07T12:00:00+01:00", tracking: "JJD0009876543210",
                                  at: 2 * Self.hour, conversation: "c-dhl-2")
        #expect(LiveCardLedger.project([order, parcel, monday]).count == 2)
    }

    static func joinEvent(_ card: LiveCard, _ input: [String: MCPValue], at offset: TimeInterval) -> LiveCardEvent {
        LiveCardEvent(action: .edit, mailDate: t0.addingTimeInterval(offset), sequence: Int(offset), target: card.key,
                      conversations: [], messages: [], references: card.allReferences, input: .object(input), by: LiveCardEvent.byYou)
    }

    /// The person says the guess is wrong: two cards again, and newer mail doesn't join them;
    /// joined again, one card.
    @Test func aGuessedJoinCanBeUndoneAndRedone() throws {
        let events = [try Self.apple(day: "2026-12-06", at: 0), try Self.dhl(at: Self.hour)]
        let joined = try #require(LiveCardLedger.project(events).first)
        let apart = Self.joinEvent(joined, LiveCardApart(joined).input, at: 2 * Self.hour)
        let later = try Self.dhl(at: 3 * Self.hour, conversation: "c-dhl-later", status: "is nearly there")
        let split = LiveCardLedger.project(events + [apart, later])
        #expect(split.count == 2)
        #expect(split.allSatisfy { $0.guessedParcels == nil })
        #expect(split.contains { $0.title == "iPad & Pencil" } && split.contains { $0.key == "dhl parcel \(Self.parcel)" })

        var undone = apart
        undone.replacedBy = "again"
        let again = Self.joinEvent(joined, ["apart": .bool(false)], at: 4 * Self.hour)
        let rejoined = LiveCardLedger.project(events + [undone, later, again])
        #expect(rejoined.count == 1)
        #expect(rejoined.first?.guessedParcels == [Self.parcel])
    }

    /// Taking the guessed card off takes its parcel too; marking it done marks both.
    @Test func aGuessedCardIsRemovedAndMarkedWhole() throws {
        let events = [try Self.apple(day: "2026-12-06", at: 0), try Self.dhl(at: Self.hour)]
        let joined = try #require(LiveCardLedger.project(events).first)
        let removed = LiveCardEvent(action: .remove, mailDate: Self.t0.addingTimeInterval(2 * Self.hour), sequence: 7200, target: joined.key,
                                    conversations: [], messages: [], references: joined.allReferences,
                                    input: .object(["key": .string(joined.key)]), by: LiveCardEvent.byYou)
        #expect(LiveCardLedger.project(events + [removed]).isEmpty)

        let done = Self.joinEvent(joined, ["key": .string(joined.key), "finished": .bool(true)], at: 2 * Self.hour)
        let apart = Self.joinEvent(joined, LiveCardApart(joined).input, at: 3 * Self.hour)
        let split = LiveCardLedger.project(events + [done, apart])
        #expect(split.count == 2 && split.allSatisfy(\.isFinished))
    }
}

private extension MCPValue {
    var parcelFields: [String: MCPValue] { if case .object(let values) = self { values } else { [:] } }
}
