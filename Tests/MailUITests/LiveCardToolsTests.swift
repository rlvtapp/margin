import Foundation
import MailCore
import Testing
@testable import MailUI

/// Live cards through the tools (docs/calendar.md, "Live cards").
@MainActor @Suite struct LiveCardToolsTests {
    func model(changes: Bool) async -> MailModel {
        let model = MailModel(environment: .preview())
        await model.reload()
        var settings = model.connectionSettings
        settings.enabled = true
        settings.allowChanges = changes
        model.connectionSettings = settings
        return model
    }

    func card(key: String, thread: String, start: Date) -> [String: MCPValue] {
        ["key": .string(key), "title": .string("Parcel"), "symbol": .string("shippingbox"),
         "start": .string(MailModel.iso(start)), "conversation_ids": .array([.string(thread)]),
         "blocks": .array([.object(["type": .string("header"), "title": .string("Your parcel is on its way")])])]
    }

    @Test func puttingACardOnNeedsChanges() async throws {
        let reading = await MailToolbox(model: await model(changes: false)).tools().map(\.name)
        #expect(reading.contains("list_calendar_cards"))
        #expect(!reading.contains("put_card_on_calendar"))
        let model = await model(changes: true)
        let toolbox = MailToolbox(model: model)
        let thread = try #require(model.inboxThreads(nil).first)
        // Noon tomorrow, so moving it an hour stays on that day whenever the test runs.
        let start = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date().addingTimeInterval(86_400))!
        _ = try await toolbox.call("put_card_on_calendar", arguments: card(key: "Shop order 1", thread: thread.id, start: start))
        // The same key again replaces it rather than adding a second.
        _ = try await toolbox.call("put_card_on_calendar", arguments: card(key: "shop order 1", thread: thread.id, start: start.addingTimeInterval(3600)))
        #expect(model.liveCards.count == 1)
        #expect(model.liveCards(on: start).count == 1)
        // Cards aren't meetings: they don't fill the agenda that free time and reminders read.
        #expect(!model.agenda(from: Date(), to: start.addingTimeInterval(86_400)).contains { $0.title == "Parcel" })
        _ = try await toolbox.call("remove_calendar_card", arguments: ["key": .string("SHOP ORDER 1")])
        #expect(model.liveCards.isEmpty)
    }

    /// Ask reads the cards: "what's delivered tomorrow" is answered from them, not a search.
    @Test func askSeesTheCards() async throws {
        let model = await model(changes: true)
        #expect(model.askFacts().contains("Deliveries, trips and bookings on the calendar: none."))
        let thread = try #require(model.inboxThreads(nil).first)
        let start = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date().addingTimeInterval(86_400))!
        _ = try await MailToolbox(model: model).call("put_card_on_calendar", arguments: card(key: "Shop order 1", thread: thread.id, start: start))
        let facts = model.askFacts()
        #expect(facts.contains("Parcel, " + start.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())))
        #expect(facts.contains("(still to come or under way)"))
    }

    /// Every change is an event, kept; the cards are what they come to, made again the same
    /// way at any time without asking a model.
    @Test func changesAreEventsAndReplay() async throws {
        let model = await model(changes: true)
        let toolbox = MailToolbox(model: model)
        let thread = try #require(model.inboxThreads(nil).first)
        let start = Date().addingTimeInterval(86_400)
        var put = card(key: "Shop order 402-7935778-5594766", thread: thread.id, start: start)
        put["reference"] = .string("402-7935778-5594766")
        put["blocks"] = .array([
            .object(["type": .string("header"), "title": .string("Shop"), "status": .string("has confirmed your order")]),
            .object(["type": .string("list"), "rows": .array([.object(["label": .string("Photo album")]), .object(["label": .string("Label sheets")])])]),
        ])
        _ = try await toolbox.call("put_card_on_calendar", arguments: put)
        _ = try await toolbox.call("edit_calendar_card", arguments: [
            "reference": .string("402 7935778 5594766"), "remove_items": .array([.string("photo album")]),
            "status": .string("has cancelled an item"), "conversation_ids": .array([.string(thread.id)]),
        ])
        #expect(model.liveCardEvents.map(\.action) == [.put, .edit])
        #expect(model.liveCardHistory(of: "402-7935778-5594766").count == 2)
        let made = try #require(model.liveCards.first)
        #expect(model.liveCardHistory(of: made).map(\.action) == [.put, .edit])
        #expect(model.liveCardConversationIDs(made) == [thread.id])
        #expect(model.liveCardOwnConversationIDs(made) == [thread.id])
        #expect(LiveCardPage.describe(model.liveCardHistory(of: made)[1]) == "Cancelled: photo album")
        let shown = model.liveCards
        model.replayLiveCards()
        #expect(model.liveCards == shown)
        #expect(shown.first?.blocks.contains(.header(title: "Shop", status: "has cancelled an item", subtitle: nil)) == true)
        // Taken off by the person: an event too, and a replay doesn't bring it back.
        model.removeLiveCard(try #require(shown.first))
        model.replayLiveCards()
        #expect(model.liveCards.isEmpty)
        #expect(model.liveCardEvents.count == 3)
    }

    /// Ticked off by the person (the carrier said so over WhatsApp): kept as an event, so a
    /// replay keeps it; unticked, the card is what its mail said again.
    @Test func markingACardDeliveredByHand() async throws {
        let model = await model(changes: true)
        let toolbox = MailToolbox(model: model)
        let thread = try #require(model.inboxThreads(nil).first)
        let start = Date().addingTimeInterval(86_400)
        _ = try await toolbox.call("put_card_on_calendar", arguments: card(key: "Shop order 7", thread: thread.id, start: start))
        let before = try #require(model.liveCards.first)
        #expect(!before.isFinished)
        #expect(before.doneWord == .delivered)

        model.markLiveCard(before, done: true)
        model.replayLiveCards()
        let marked = try #require(model.liveCards.first)
        #expect(marked.isFinished)
        #expect(marked.id == before.id)
        #expect(model.isLiveCardMarkedByYou(marked))
        #expect(marked.blocks.contains(.header(title: "Your parcel is on its way", status: "· Delivered", subtitle: nil)))
        #expect(LiveCardPage.describe(try #require(model.liveCardHistory(of: marked).last)) == "You marked it done")

        model.markLiveCard(marked, done: false)
        model.replayLiveCards()
        let unmarked = try #require(model.liveCards.first)
        #expect(!unmarked.isFinished)
        #expect(!model.isLiveCardMarkedByYou(unmarked))
        #expect(unmarked.blocks == before.blocks)
        // Nothing deleted: the mark is kept, taken back by the unmark.
        #expect(model.liveCardEvents.count == 3)
        #expect(model.liveCardEvents.filter { $0.replacedBy != nil }.count == 1)
    }

    /// An order arriving on two days: each day is ticked off on its own, and unticking one
    /// leaves the other's mark, though they share the order number.
    @Test func unmarkingOneDayOfAnOrderLeavesTheOther() async throws {
        let model = await model(changes: true)
        let toolbox = MailToolbox(model: model)
        let thread = try #require(model.inboxThreads(nil).first)
        let day = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date().addingTimeInterval(86_400))!
        for (key, start) in [("Shop order 8 part 1", day), ("Shop order 8 part 2", day.addingTimeInterval(2 * 86_400))] {
            var put = card(key: key, thread: thread.id, start: start)
            put["reference"] = .string("ORD-80001")
            _ = try await toolbox.call("put_card_on_calendar", arguments: put)
        }
        #expect(model.liveCards.count == 2)
        for card in model.liveCards { model.markLiveCard(card, done: true) }
        #expect(model.liveCards.filter(\.isFinished).count == 2)
        model.markLiveCard(try #require(model.liveCards.first), done: false)
        model.replayLiveCards()
        #expect(model.liveCards.map(\.isFinished) == [false, true])
    }

    /// A lesson the calendar already has isn't a card as well; a delivery at the same time is.
    /// The shop's card and the carrier's, put from two conversations through the tools: one card
    /// on the calendar, on the carrier's time, with the shop's items. Edits by the tracking number
    /// reach it, and a replay makes the same card again, with the same id.
    @Test func aCarriersCardJoinsTheShopsThroughTheTools() async throws {
        let model = await model(changes: true)
        let toolbox = MailToolbox(model: model)
        let threads = model.inboxThreads(nil)
        try #require(threads.count >= 2)
        let (shopThread, carrierThread) = (threads[0], threads[1])
        let day = Calendar.current.startOfDay(for: Date().addingTimeInterval(2 * 86_400))
        var shop = card(key: "Shop order 402-7935778-5594766", thread: shopThread.id, start: day)
        shop["all_day"] = .bool(true)
        shop["reference"] = .string("402-7935778-5594766")
        shop["tracking_numbers"] = .array([.string("00340434161094042557")])
        shop["items"] = .array([.object(["name": .string("Photo album")]), .object(["name": .string("Label sheets")])])
        shop["blocks"] = .array([
            .object(["type": .string("header"), "title": .string("Shop"), "status": .string("has shipped your order")]),
            .object(["type": .string("list"), "rows": .array([.object(["label": .string("Photo album")]), .object(["label": .string("Label sheets")])])]),
        ])
        _ = try await toolbox.call("put_card_on_calendar", arguments: shop)
        let window = day.addingTimeInterval(10 * 3600)
        var carrier = card(key: "dhl parcel 00340434161094042557", thread: carrierThread.id, start: window)
        carrier["end"] = .string(MailModel.iso(window.addingTimeInterval(2 * 3600)))
        carrier["tracking_numbers"] = .array([.string("0034 0434 1610 9404 2557")])
        carrier["blocks"] = .array([.object(["type": .string("header"), "title": .string("Shop"), "status": .string("is delivering your parcel")])])
        _ = try await toolbox.call("put_card_on_calendar", arguments: carrier)

        #expect(model.liveCards.count == 1)
        let joined = try #require(model.liveCards.first)
        #expect(joined.start == window && !joined.isAllDay)
        #expect(joined.items?.map(\.name) == ["Photo album", "Label sheets"])
        #expect(Set(joined.conversations) == [shopThread.id, carrierThread.id])

        _ = try await toolbox.call("edit_calendar_card", arguments: [
            "reference": .string("00340434161094042557"), "status": .string("has delivered your parcel"), "finished": .bool(true),
            "conversation_ids": .array([.string(carrierThread.id)]),
        ])
        model.replayLiveCards()
        #expect(model.liveCards.count == 1)
        let delivered = try #require(model.liveCards.first)
        #expect(delivered.id == joined.id)
        #expect(delivered.isFinished)
        #expect(delivered.items?.count == 2)
    }

    @Test func anEventInTheCalendarIsNotACardToo() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func card(_ symbol: String, kind: String?) throws -> LiveCard {
            var arguments: [String: MCPValue] = ["key": .string(symbol), "title": .string("Lesson"), "symbol": .string(symbol),
                                                 "start": .string(MailModel.iso(start.addingTimeInterval(300))),
                                                 "blocks": .array([.object(["type": .string("text"), "text": .string("x")])])]
            if let kind { arguments["kind"] = .string(kind) }
            return try LiveCardInput.card(arguments, sourceText: "", conversations: ["c"], accountID: nil, asOf: start).card
        }
        let lesson = AgendaItem(id: "e", title: "Lesson with Kaito", start: start, end: start.addingTimeInterval(3600), isAllDay: false,
                                isMine: false, repeats: false, source: .device(eventID: "e"))
        #expect(MailModel.event(for: try card("ticket", kind: "appointment"), among: [lesson])?.id == "e")
        #expect(MailModel.event(for: try card("shippingbox", kind: "delivery"), among: [lesson]) == nil)
        #expect(MailModel.event(for: try card("ticket", kind: nil), among: []) == nil)
    }

    /// An update from newer mail keeps the tracking link the first mail had, though the new mail
    /// doesn't contain it, and a link in neither is still dropped.
    @Test func updatesKeepLinksFromEarlierMail() async throws {
        let model = await model(changes: true)
        let toolbox = MailToolbox(model: model)
        // Oldest first: the second mail is the newer one, so it moves the card on.
        let threads = model.inboxThreads(nil).sorted { $0.date < $1.date }
        let first = try #require(threads.first)
        let second = try #require(threads.last)
        let link = "https://track.example/1"
        let message = try #require(first.messages.first)
        let text = model.body(of: message, in: first)?.text ?? message.snippet
        // Put the link in the first conversation's text, as the shop's mail would have it.
        model.bodies[MailModel.bodyKey(first.accountID, first.messages[0].id)] = MessageBody(text: text + " " + link)
        let start = Date().addingTimeInterval(86_400)
        func put(_ thread: MailThread, current: Int, url: String) -> [String: MCPValue] {
            var arguments = self.card(key: "Shop order 2", thread: thread.id, start: start)
            arguments["blocks"] = .array([
                .object(["type": .string("progress"), "steps": .array([.string("Packed"), .string("Shipped")]), "current": .number(Double(current))]),
                .object(["type": .string("link"), "label": .string("Track"), "url": .string(url)]),
            ])
            return arguments
        }
        _ = try await toolbox.call("put_card_on_calendar", arguments: put(first, current: 0, url: link))
        let answer = try await toolbox.call("put_card_on_calendar", arguments: put(second, current: 1, url: link))
        #expect(!answer.contains("Left out"))
        let saved = try #require(model.liveCards.first)
        #expect(saved.blocks.first == .progress(steps: ["Packed", "Shipped"], current: 1))
        #expect(saved.blocks.contains(.link(label: "Track", url: URL(string: link)!)))
        let other = try await toolbox.call("put_card_on_calendar", arguments: put(second, current: 1, url: "https://elsewhere.example"))
        #expect(other.contains("Left out"), "\(other)")
    }

    /// "Find deliveries and bookings" may put cards on with changes off, and do nothing else.
    @Test func aFindRunOnlyGetsMailAndCards() async throws {
        #expect(MailModel.liveCardRunTools == ["search_mail", "read_conversation", "list_calendar_cards", "put_card_on_calendar", "edit_calendar_card", "remove_calendar_card"])
        let model = await model(changes: false)
        let thread = try #require(model.inboxThreads(nil).first)
        let agent = ScriptedMailAgent(first: [
            AgentToolCall(id: "a", name: "put_card_on_calendar", arguments: card(key: "Shop order 3", thread: thread.id, start: Date().addingTimeInterval(86_400))),
            AgentToolCall(id: "b", name: "archive", arguments: ["ids": .array([.string(thread.id)])]),
        ])
        model.startAgent(.cards, request: "Find deliveries and bookings", agent: agent)
        await model.agentTask?.value
        let run = try #require(model.agentRun)
        #expect(run.steps.map(\.isError) == [false, true])
        #expect(Set(agent.toolNames) == MailModel.liveCardRunTools)
        #expect(model.liveCards.count == 1)
        #expect(model.connectionSettings.allowChanges == false)
    }

    /// New cards come only from mail the sorting put in Orders, Travel or Meetings, each looked at once.
    @Test func newCardsComeFromOrdersAndTravel() async throws {
        let model = await model(changes: true)
        #expect(model.cardCandidates().isEmpty)
        let thread = try #require(model.inboxThreads(nil).max { $0.date < $1.date })
        let orders = try #require(model.emailGroups.first { MailModel.cardGroupNames.contains($0.name) })
        _ = try await MailToolbox(model: model).call("sort_into_group", arguments: ["ids": .array([.string(thread.id)]), "group": .string(orders.name)])
        let now = thread.date.addingTimeInterval(60)
        #expect(model.cardCandidates(now: now).map(\.id) == [thread.id])
        model.liveCardSeen = [thread.id: thread.date]
        #expect(model.cardCandidates(now: now).isEmpty)
    }

    /// A renamed or re-localized Orders group still feeds live cards via its starter detail, and
    /// `read_conversation` exposes both the message's weekday (`day`) and HTML tracking links even
    /// when raised cents (`<sup>`) trigger plain-text regeneration.
    @Test func renamedOrdersGroupAndHTMLTrackingLinksWork() async throws {
        let renamed = EmailGroup(name: "Bestellingen", detail: EmailGroup.starters[5].detail)
        #expect(MailModel.isCardGroup(renamed))
        #expect(!MailModel.isCardGroup(EmailGroup.starters[4])) // Receipts

        let model = await model(changes: true)
        let thread = try #require(model.inboxThreads(nil).first)
        let message = try #require(thread.messages.first)
        let html = #"<p>Total €12<sup>99</sup></p><a href="https://www.amazon.nl/gp/r.html?U=https%3A%2F%2Fwww.amazon.nl%2Fprogress-tracker%2Fpackage">Track package</a>"#
        model.bodies[MailModel.bodyKey(thread.accountID, message.id)] = MessageBody(text: "Total €1299", html: html)
        let raw = try await MailToolbox(model: model).call("read_conversation", arguments: ["id": .string(thread.id)])
        #expect(raw.contains("€12.99"))
        #expect(raw.contains("Track package"))
        #expect(raw.contains("progress-tracker"))
        #expect(raw.contains("\"day\""))
    }
}

/// What's coming on the calendar, unless there's no logo to say who: then the shop and kind.
@MainActor @Suite struct LiveCardTitleTests {
    @Test func withoutALogoTheShopStays() throws {
        var card = try LiveCardInput.card(["key": .string("amazon 1"), "title": .string("Photo albums"),
                                           "general_title": .string("Amazon delivery"), "start": .string("2026-12-04"),
                                           "blocks": .array([.object(["type": .string("header"), "title": .string("Amazon")])])],
                                          sourceText: "", conversations: ["t1"], accountID: nil, asOf: Date()).card
        card.logoDomain = "no-logo-here.example"
        #expect(card.shownTitle(.contents) == "Amazon delivery")
        #expect(card.shownTitle(.general) == "Amazon delivery")
        // A card made before it had a second title keeps the one it has.
        card.generalTitle = nil
        #expect(card.shownTitle(.contents) == "Photo albums")
    }
}

/// Settings → AI → Calendar cards, switched off: nothing is looked for, the cards are hidden
/// and kept, and the tools and Find are gone.
@MainActor @Suite struct LiveCardSwitchTests {
    @Test func switchedOffHidesAndStops() async throws {
        let model = MailModel(environment: .preview())
        await model.reload()
        var settings = model.connectionSettings
        settings.enabled = true
        settings.allowChanges = true
        model.connectionSettings = settings
        #expect(model.makesLiveCards)
        let thread = try #require(model.inboxThreads(nil).first)
        let start = Date().addingTimeInterval(86_400)
        _ = try await MailToolbox(model: model).call("put_card_on_calendar", arguments: [
            "key": .string("shop 1"), "title": .string("Parcel"), "start": .string(MailModel.iso(start)),
            "conversation_ids": .array([.string(thread.id)]),
            "blocks": .array([.object(["type": .string("header"), "title": .string("Shop")])])])
        #expect(model.liveCards(on: start).count == 1)
        model.makesLiveCards = false
        #expect(model.liveCards(on: start).isEmpty)
        #expect(model.liveCards.count == 1)
        #expect(!(await MailToolbox(model: model).tools()).contains { $0.name == "put_card_on_calendar" })
        #expect(!MailCommand.all(for: model).contains { $0.id == "agent.cards" })
        model.makesLiveCards = true
        #expect(model.liveCards(on: start).count == 1)
    }
}

/// Timed cards on the Day and Week grid (docs/calendar.md, "Live cards").
@Suite struct PlacedCardTests {
    static func card(_ shop: String, _ from: String, _ to: String) throws -> LiveCard {
        let json = """
        {"id":"\(UUID().uuidString)","key":"\(UUID().uuidString)","title":"Parcel","symbol":"shippingbox",
         "start":"2026-12-07T\(from):00Z","end":"2026-12-07T\(to):00Z","isAllDay":false,"blocks":[],"conversations":[],
         "watchSenders":[],"watchWords":[],"asOf":"2026-12-01T10:00:00Z","updated":"2026-12-01T10:00:00Z",
         "isFinished":false,"logoDomain":"\(shop)"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LiveCard.self, from: Data(json.utf8))
    }

    /// Six parcels from one shop in the same window are one bar; another window, or another
    /// shop, gets a bar of its own beside it.
    @Test func oneShopsCardsWithTheSameWindowAreOneBar() throws {
        var cards = try (0..<6).map { _ in try Self.card("amazon.nl", "17:00", "21:00") }
        var placed = PlacedCard.layout(cards)
        #expect(placed.lanes == 1 && placed.bars.count == 1)
        if case .more(let grouped) = placed.bars[0].bar { #expect(grouped.count == 6) } else { Issue.record("not grouped") }

        cards.append(try Self.card("amazon.nl", "18:00", "20:00"))
        cards.append(try Self.card("bol.com", "17:00", "21:00"))
        placed = PlacedCard.layout(cards)
        #expect(placed.lanes == 3 && placed.bars.count == 3)
        #expect(Set(placed.bars.map(\.lane)) == [0, 1, 2])
    }

    /// More overlapping windows than fit share the last lane.
    @Test func pastThreeLanesTheRestShareTheLast() throws {
        let cards = try ["a.nl", "b.nl", "c.nl", "d.nl"].map { try Self.card($0, "17:00", "21:00") }
        let placed = PlacedCard.layout(cards)
        #expect(placed.lanes == 3 && placed.bars.count == 3)
        if case .more(let rest) = placed.bars.first(where: { $0.lane == 2 })?.bar { #expect(rest.count == 2) } else { Issue.record("no shared lane") }
    }
}

@Suite struct LiveCardStateTests {
    /// A grouped order says where it has got to: the step reached, else the header's status.
    @Test func theStateIsTheStepReached() throws {
        var card = try PlacedCardTests.card("amazon.nl", "17:00", "21:00")
        #expect(card.state == nil && card.progress == nil)
        card.blocks = [.header(title: "Amazon", status: "has your order", subtitle: nil)]
        #expect(card.state == "has your order")
        card.blocks.append(.progress(steps: ["Ordered", "Dispatched", "Out for delivery", "Delivered"], current: 1))
        #expect(card.state == "Dispatched")
        #expect(card.progress?.steps.count == 4)
    }
}
