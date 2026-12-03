import Foundation
import Testing
@testable import MailCore

@Suite struct LiveCardsTests {
    static let mail = """
    Albert Heijn packed your order 4821. Delivery 18:00–20:00.
    Track it: <a href="https://www.ah.nl/bezorging/volg?order=4821&amp;t=abc">Track</a>
    """

    static func arguments(key: String = "Albert Heijn order 4821", start: String = "2026-11-30T18:00:00+01:00",
                          current: Int = 1, url: String = "https://www.ah.nl/bezorging/volg?order=4821&t=abc") -> [String: MCPValue] {
        MCPValue([
            "key": key, "title": "AH delivery", "symbol": "shippingbox", "start": start, "end": "2026-11-30T20:00:00+01:00",
            "watch_senders": ["noreply@AH.nl"], "watch_words": ["4821", "ah"],
            "blocks": [
                ["type": "header", "title": "Albert Heijn packed your order", "subtitle": "Delivery 18:00–20:00"],
                ["type": "progress", "steps": ["Ordered", "Packed", "Shipped", "Delivered"], "current": current],
                ["type": "list", "rows": [["label": "AH Broccoli", "value": "€2.69"], ["label": "Spa citroen", "value": "€2.18", "detail": "Qty: 2"]]],
                ["type": "facts", "rows": [["label": "Window", "value": "18–20"], ["label": "No value"]]],
                ["type": "total", "label": "Total", "value": "€123.95"],
                ["type": "link", "label": "Track", "url": url],
                ["type": "hologram", "title": "from the future"],
            ] as [Any],
        ] as [String: Any]).objectValue
    }

    @Test func buildsACardFromBlocks() throws {
        let made = try LiveCardInput.card(Self.arguments(), sourceText: Self.mail, conversations: ["t1"], senders: ["bezorging@mail.ah.nl"],
                                          accountID: nil, asOf: Date())
        let card = made.card
        #expect(made.dropped.isEmpty)
        #expect(!card.isAllDay)
        #expect(card.end.timeIntervalSince(card.start) == 7200)
        #expect(card.watchSenders == ["ah.nl"])
        // Words too short to mean anything aren't watched.
        #expect(card.watchWords == ["4821"])
        #expect(card.blocks.count == 6)
        guard case .facts(let facts) = card.blocks[3] else { Issue.record("facts"); return }
        #expect(facts.count == 1)
        guard case .link(_, let url) = card.blocks[5] else { Issue.record("link"); return }
        #expect(url.host() == "www.ah.nl")
    }

    /// A link the mail doesn't contain never reaches the card.
    @Test func dropsLinksNotInTheMail() throws {
        let made = try LiveCardInput.card(Self.arguments(url: "https://evil.example/login"), sourceText: Self.mail,
                                          conversations: ["t1"], accountID: nil, asOf: Date())
        #expect(made.dropped == ["https://evil.example/login"])
        #expect(!made.card.blocks.contains { if case .link = $0 { true } else { false } })
    }

    @Test func aDateAloneIsAllDay() throws {
        let made = try LiveCardInput.card(Self.arguments(start: "2026-12-02").merging(["end": .null]) { $1 },
                                          sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date())
        #expect(made.card.isAllDay)
    }

    /// A whole day whose card shows a delivery window sits in that window on the calendar.
    @Test func aWindowOnTheCardSetsItsTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        var arguments = Self.arguments(start: "2026-12-07").merging(["end": .null]) { $1 }
        arguments["blocks"] = MCPValue([["type": "facts", "rows": [["label": "Day", "value": "Monday"], ["label": "Window", "value": "6 pm - 10 pm"]]]] as [Any])
        let card = try LiveCardInput.card(arguments, sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date(), calendar: calendar).card
        #expect(!card.isAllDay)
        #expect(calendar.component(.hour, from: card.start) == 18)
        #expect(calendar.component(.hour, from: card.end) == 22)
        #expect(calendar.component(.day, from: card.start) == 7)
    }

    /// Cards made before this was read move into their window on the device.
    @Test func anOlderAllDayCardMovesIntoItsWindow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        var card = try LiveCardInput.card(Self.arguments(start: "2026-12-07").merging(["end": .null]) { $1 },
                                          sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date(), calendar: calendar).card
        #expect(card.isAllDay)
        card.blocks.append(.facts([LiveRow(label: "Window", value: "18:00 - 22:00", detail: nil)]))
        let moved = card.placeInWindow(calendar: calendar)
        #expect(moved)
        #expect(!card.isAllDay && calendar.component(.hour, from: card.start) == 18)
        let movedAgain = card.placeInWindow(calendar: calendar)
        #expect(!movedAgain)
    }

    @Test func readsTimeWindows() {
        #expect(LiveCardInput.timeWindow(in: "6 pm - 10 pm")! == (18 * 60, 22 * 60))
        #expect(LiveCardInput.timeWindow(in: "between 18:00 and 22:00") == nil)
        #expect(LiveCardInput.timeWindow(in: "18:00–22:00")! == (18 * 60, 22 * 60))
        #expect(LiveCardInput.timeWindow(in: "6–10pm")! == (18 * 60, 22 * 60))
        #expect(LiveCardInput.timeWindow(in: "11 am - 2 pm")! == (11 * 60, 14 * 60))
        #expect(LiveCardInput.timeWindow(in: "11-2 pm")! == (11 * 60, 14 * 60))
        #expect(LiveCardInput.timeWindow(in: "7.30 - 9.30")! == (7 * 60 + 30, 9 * 60 + 30))
        // Not times.
        #expect(LiveCardInput.timeWindow(in: "406-1784934-2534727") == nil)
        #expect(LiveCardInput.timeWindow(in: "2-3 days") == nil)
        #expect(LiveCardInput.timeWindow(in: "18–20") == nil)
    }

    /// Newer mail moves the card on and keeps its id; older mail can't take it back.
    @Test func mergesByKeyAndKeepsTheNewest() throws {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        let packed = try LiveCardInput.card(Self.arguments(), sourceText: Self.mail, conversations: ["t1"], accountID: nil, asOf: early).card
        let shipped = try LiveCardInput.card(Self.arguments(key: "albert-heijn ORDER 4821", start: "2026-11-30T19:00:00+01:00", current: 2),
                                             sourceText: Self.mail, conversations: ["t2"], accountID: nil, asOf: late).card
        let first = LiveCardInput.merge(packed, into: [])
        let second = LiveCardInput.merge(shipped, into: first.cards)
        #expect(second.cards.count == 1)
        #expect(second.kept.id == packed.id)
        #expect(second.kept.conversations == ["t1", "t2"])
        #expect(second.kept.start == shipped.start)
        let stale = LiveCardInput.merge(packed, into: second.cards)
        #expect(stale.isStale)
        #expect(stale.cards[0].start == shipped.start)
    }

    /// Models word keys differently from one mail to the next; the order number holds it together.
    @Test func theSameOrderNumberIsTheSameCard() throws {
        let first = try LiveCardInput.card(Self.arguments(key: "amazon order 403-9326804-1752363").merging(["watch_words": .array([.string("403-9326804-1752363")])]) { $1 },
                                           sourceText: Self.mail, conversations: ["t1"], accountID: nil, asOf: Date(timeIntervalSince1970: 1_000)).card
        let second = try LiveCardInput.card(Self.arguments(key: "amazon.nl order 403-9326804-1752363").merging(["watch_words": .array([.string("403 9326804 1752363"), .string("amazon")])]) { $1 },
                                            sourceText: Self.mail, conversations: ["t1"], accountID: nil, asOf: Date(timeIntervalSince1970: 2_000)).card
        let merged = LiveCardInput.merge(second, into: [first])
        #expect(merged.cards.count == 1 && merged.kept.key == "amazon order 403-9326804-1752363")
        #expect(LiveCardInput.collapsed([first, second]).count == 1)
        // Doubles from the same mail: the fuller card stays, whichever came second.
        var thin = first
        thin.key = "amazon.nl order 403-9326804-1752363"
        thin.blocks = Array(first.blocks.prefix(1))
        #expect(LiveCardInput.collapsed([first, thin]).first?.blocks.count == first.blocks.count)
        #expect(LiveCardInput.collapsed([thin, first]).first?.blocks.count == first.blocks.count)
        // A plain shared word isn't enough.
        var other = second
        other.key = "bol order 77"
        other.watchWords = ["amazon"]
        #expect(LiveCardInput.merge(other, into: [first]).cards.count == 2)
    }

    @Test func watchesItsSenderAndWords() throws {
        let card = try LiveCardInput.card(Self.arguments(), sourceText: Self.mail, conversations: ["t1"], senders: ["noreply@ah.nl"],
                                          accountID: nil, asOf: Date(timeIntervalSince1970: 1_000)).card
        let later = Date(timeIntervalSince1970: 2_000)
        #expect(card.watches(from: "bezorging@mail.ah.nl", subject: "On its way", snippet: "", date: later))
        #expect(card.watches(from: "shop@example.com", subject: "Order 4821 delivered", snippet: "", date: later))
        #expect(!card.watches(from: "shop@example.com", subject: "Your newsletter", snippet: "", date: later))
        #expect(!card.watches(from: "bezorging@ah.nl", subject: "Old", snippet: "", date: Date(timeIntervalSince1970: 500)))
    }

    /// Only domains the mail came from can be watched: not a whole mail provider.
    @Test func watchesOnlyTheSendersOwnDomain() throws {
        var arguments = Self.arguments()
        arguments["watch_senders"] = .array([.string("gmail.com"), .string("ah.nl")])
        let card = try LiveCardInput.card(arguments, sourceText: "", conversations: ["t1"], senders: ["Shop <noreply@ah.nl>".split(separator: "<").last.map { String($0.dropLast()) } ?? ""],
                                          accountID: nil, asOf: Date()).card
        #expect(card.watchSenders == ["ah.nl"])
    }

    /// The logo comes from who sent the mail, at the company's own domain, never free mail.
    @Test func takesTheCompanyFromTheSenders() throws {
        #expect(LiveCard.companyDomain(of: "bezorging@mail.ah.nl") == "ah.nl")
        #expect(LiveCard.companyDomain(of: "orders@shop.co.uk") == "shop.co.uk")
        #expect(LiveCard.companyDomain(of: "someone@gmail.com") == nil)
        // Hide My Email: iCloud names the real sender in the local part.
        #expect(LiveCard.unrelayed("your_order_NL_at_orders_apple_com_6fmvzxcsh95467_a0554f49@icloud.com") == "your_order_NL@orders.apple.com")
        #expect(LiveCard.companyDomain(of: "news_at_mail_bol_com_abc123_9f8e7d6c@icloud.com") == "bol.com")
        #expect(LiveCard.companyDomain(of: "jane@icloud.com") == nil)
        #expect(LiveCard.company(of: ["a@gmail.com", "x@news.bol.com", "y@ah.nl", "z@mail.ah.nl"]) == "ah.nl")
        let made = try LiveCardInput.card(Self.arguments(), sourceText: Self.mail, conversations: ["t1"],
                                          senders: ["noreply@mail.ah.nl"], accountID: nil, asOf: Date())
        #expect(made.card.logoDomain == "ah.nl")
        // An update from mail without a company keeps the one it had.
        let later = try LiveCardInput.card(Self.arguments(), sourceText: Self.mail, conversations: ["t2"],
                                           senders: ["friend@gmail.com"], accountID: nil, asOf: Date().addingTimeInterval(60))
        #expect(LiveCardInput.merge(later.card, into: [made.card]).kept.logoDomain == "ah.nl")
    }

    /// A card per arrival takes the combined card from the same mail off the calendar.
    @Test func aCardPerArrivalReplacesTheCombinedOne() throws {
        var combined = try LiveCardInput.card(Self.arguments(key: "amazon order 402", start: "2026-12-04").merging(["end": .string("2026-12-10")]) { $1 },
                                              sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date()).card
        combined.title = "Amazon deliveries 4–9 Dec"
        let friday = try LiveCardInput.card(Self.arguments(key: "amazon order 402 fri 4 dec", start: "2026-12-04").merging(["end": .null]) { $1 },
                                            sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date()).card
        #expect(LiveCardInput.superseded(by: friday, in: [combined]).map(\.id) == [combined.id])
        // Not from other mail, and a multi-day card never replaces anything.
        let other = try LiveCardInput.card(Self.arguments(key: "bol order", start: "2026-12-05").merging(["end": .null]) { $1 },
                                           sourceText: "", conversations: ["t9"], accountID: nil, asOf: Date()).card
        #expect(LiveCardInput.superseded(by: other, in: [combined]).isEmpty)
        #expect(LiveCardInput.superseded(by: combined, in: [friday]).isEmpty)
    }

    /// The card already sits on its day: a weekday at the end of the title goes.
    @Test func titlesLeaveOutTheDay() {
        #expect(LiveCardInput.withoutTrailingDay("Amazon delivery Wed", calendar: .current) == "Amazon delivery")
        #expect(LiveCardInput.withoutTrailingDay("Parcel on Saturday", calendar: .current) == "Parcel")
        #expect(LiveCardInput.withoutTrailingDay("Wednesday", calendar: .current) == "Wednesday")
        #expect(LiveCardInput.withoutTrailingDay("KL1234 to Lisbon", calendar: .current) == "KL1234 to Lisbon")
        #expect(LiveCardInput.withoutTrailingDay("Amazon delivery Fri 4 Dec", calendar: .current) == "Amazon delivery")
        #expect(LiveCardInput.withoutTrailingDay("Amazon deliveries 4–9 Dec", calendar: .current) == "Amazon deliveries")
        #expect(LiveCardInput.withoutTrailingDay("Flight KL 1234", calendar: .current) == "Flight KL 1234")
    }

    /// Both names are kept, so the setting switches at once; an update without one keeps it.
    @Test func keepsBothTitles() throws {
        var arguments = Self.arguments()
        arguments["title"] = .string("Groceries")
        arguments["general_title"] = .string("AH delivery Wed")
        let made = try LiveCardInput.card(arguments, sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date()).card
        #expect(made.title(.contents) == "Groceries")
        #expect(made.title(.general) == "AH delivery")
        arguments["general_title"] = nil
        let later = try LiveCardInput.card(arguments, sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date().addingTimeInterval(60)).card
        #expect(LiveCardInput.merge(later, into: [made]).kept.title(.general) == "AH delivery")
    }

    /// The header names the company as people say it, not its web address.
    @Test func headersNameTheCompany() {
        #expect(LiveCardInput.brand("Amazon.nl") == "Amazon")
        #expect(LiveCardInput.brand("bol.com") == "bol")
        #expect(LiveCardInput.brand("Shop.co.uk") == "Shop")
        #expect(LiveCardInput.brand("Albert Heijn") == "Albert Heijn")
        #expect(LiveCardInput.brand("Dr. Smit") == "Dr. Smit")
    }

    /// New cards say which instructions made them; saved ones from before load without it, so
    /// they're made again.
    @Test func cardsKnowTheirFormat() throws {
        let made = try LiveCardInput.card(Self.arguments(), sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date()).card
        #expect(made.format == LiveCard.currentFormat)
        var old = made
        old.format = nil
        let data = try JSONEncoder().encode(old)
        let loaded = try JSONDecoder().decode(LiveCard.self, from: data)
        #expect((loaded.format ?? 0) < LiveCard.currentFormat)
        #expect(LiveCardInput.merge(made, into: [loaded]).kept.format == LiveCard.currentFormat)
        // Made again from part of its mail (the rest archived): it still replaces the old one.
        var older = made
        older.asOf = loaded.asOf.addingTimeInterval(-3600)
        older.title = "Photo albums"
        let remade = LiveCardInput.merge(older, into: [loaded])
        #expect(!remade.isStale)
        #expect(remade.kept.title == "Photo albums")
        #expect(remade.kept.asOf == loaded.asOf)
    }

    /// An order arriving in parts shares its number, but each day stays its own card; the same
    /// number on the same day is the same card, however the key is worded.
    @Test func partsOfAnOrderOnOtherDaysStaySeparate() throws {
        func part(_ key: String, _ day: String) throws -> LiveCard {
            var arguments = Self.arguments(key: key, start: day)
            arguments["end"] = .null
            arguments["watch_words"] = .array([.string("402-2179800-4849941")])
            return try LiveCardInput.card(arguments, sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date()).card
        }
        let saturday = try part("amazon 402 sat", "2026-12-05")
        let wednesday = try part("amazon 402 wed", "2026-12-09")
        let cards = LiveCardInput.merge(wednesday, into: [saturday]).cards
        #expect(cards.count == 2)
        let reworded = try part("amazon.nl order 402 saturday", "2026-12-05")
        #expect(LiveCardInput.merge(reworded, into: cards).cards.count == 2)
    }

    /// Once the assistant has looked at mail for a card, that mail isn't sent again.
    @Test func checkedMailIsntWatchedAgain() throws {
        var card = try LiveCardInput.card(Self.arguments(), sourceText: "", conversations: ["t1"], senders: ["noreply@ah.nl"],
                                          accountID: nil, asOf: Date(timeIntervalSince1970: 1_000)).card
        card.checkedUntil = Date(timeIntervalSince1970: 2_000)
        #expect(!card.watches(from: "x@ah.nl", subject: "", snippet: "", date: Date(timeIntervalSince1970: 2_000)))
        #expect(card.watches(from: "x@ah.nl", subject: "", snippet: "", date: Date(timeIntervalSince1970: 2_001)))
    }

    /// A time without seconds is that time, not midnight.
    @Test func readsTimesWithoutSeconds() throws {
        let made = try LiveCardInput.card(Self.arguments(start: "2026-11-30T18:00").merging(["end": .null]) { $1 },
                                          sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date())
        #expect(!made.card.isAllDay)
        #expect(Calendar.current.component(.hour, from: made.card.start) == 18)
    }

    /// Saved cards load even with blocks a newer version wrote.
    @Test func decodesUnknownBlocks() throws {
        let json = #"[{"type":"header","title":"Hi"},{"type":"map","lat":1},{"type":"link","label":"x"}]"#
        let blocks = try JSONDecoder().decode([LiveBlock].self, from: Data(json.utf8))
        #expect(blocks == [.header(title: "Hi", status: nil, subtitle: nil), .unknown, .unknown])
        let again = try JSONDecoder().decode([LiveBlock].self, from: JSONEncoder().encode(blocks))
        #expect(again == blocks)
    }

    @Test func refusesCardsWithNothingToShow() {
        var arguments = Self.arguments()
        arguments["blocks"] = .array([.object(["type": .string("hologram")])])
        #expect(throws: LiveCardInput.Problem.self) {
            try LiveCardInput.card(arguments, sourceText: "", conversations: [], accountID: nil, asOf: Date())
        }
    }
}

private extension MCPValue {
    var objectValue: [String: MCPValue] { if case .object(let values) = self { values } else { [:] } }
}
