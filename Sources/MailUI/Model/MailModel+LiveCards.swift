import Foundation
import MailCore

/// Live cards on the calendar: made by the person's assistant from mail (deliveries, trips,
/// bookings), kept on this device (`live-cards.json`) and brought up to date when newer mail
/// about them arrives. They sit beside meetings, not among them: they never count as busy,
/// never remind, and never show as the next meeting.
extension MailModel {
    private var liveCardFile: JSONFile<[LiveCard]> { JSONFile(url: environment.folder.appending(path: "live-cards.json")) }

    /// Settings → AI → Calendar cards. On unless switched off; off, no mail is looked at for
    /// cards (by itself or with Find) and the cards are hidden, kept for when it's on again.
    public var makesLiveCards: Bool {
        get { _ = actionSettingsRevision; return environment.defaults.object(forKey: "liveCards.on") as? Bool ?? true }
        set { environment.defaults.set(newValue, forKey: "liveCards.on"); actionSettingsRevision += 1 }
    }

    /// The cards to show: none while they're switched off.
    public var shownLiveCards: [LiveCard] { makesLiveCards ? liveCards : [] }

    /// Every card, soonest first: what the events come to (`replayLiveCards`), with what this
    /// Mac noted on them since (mail looked at, logos).
    public var liveCards: [LiveCard] {
        if let liveCardStore { return liveCardStore }
        let loaded = environment.isPreview ? [] : LiveCardInput.collapsed(liveCardFile.load() ?? []).sorted { $0.start < $1.start }
        liveCardStore = loaded
        if !liveCardEvents.isEmpty { replayLiveCards() }
        return liveCardStore ?? loaded
    }

    func saveLiveCards(_ cards: [LiveCard]) {
        let sorted = cards.sorted { $0.start < $1.start }
        liveCardStore = sorted
        if !environment.isPreview { liveCardFile.save(sorted) }
    }

    // MARK: Events

    /// The events' own database, `live-cards.sqlite` (in memory for previews and tests).
    var liveCardDatabase: LiveCardEventStore {
        if let liveCardDatabaseStore { return liveCardDatabaseStore }
        let store = LiveCardEventStore(url: environment.isPreview ? nil : environment.folder.appending(path: "live-cards.sqlite"))
        liveCardDatabaseStore = store
        return store
    }

    /// Everything the assistant and AI apps made of mail for cards, kept for good, in the
    /// order it was saved (`LiveCardEvent`). The first time, the events come from the JSON file
    /// a build before the database kept them in, or else from the cards there are, so nothing
    /// is lost.
    public var liveCardEvents: [LiveCardEvent] {
        if let liveCardEventStore { return liveCardEventStore }
        let database = liveCardDatabase
        if database.isEmpty, !environment.isPreview {
            database.add(importedLiveCardEvents() ?? LiveCardLedger.events(from: liveCardStore ?? LiveCardInput.collapsed(liveCardFile.load() ?? [])))
        }
        let loaded = database.all()
        liveCardEventStore = loaded
        return loaded
    }

    /// The events a build before the database kept in `live-card-events.json`, once: the file
    /// is then renamed, not deleted. Nil when there's none.
    private func importedLiveCardEvents() -> [LiveCardEvent]? {
        let url = environment.folder.appending(path: "live-card-events.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let events = ((try? decoder.decode([LossyLiveCardEvent].self, from: data)) ?? []).compactMap(\.event)
        let stamp = Int(Date().timeIntervalSince1970)
        try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appending(path: "live-card-events.imported-\(stamp).json"))
        return events
    }

    /// Saves what was made of some mail and brings the cards up to date from all events.
    /// `replacing`: earlier events this one takes back (the person unticking their own mark).
    func recordLiveCardEvent(_ event: LiveCardEvent, replacing taken: [String] = []) {
        var event = event
        event.sequence = (liveCardEvents.map(\.sequence).max() ?? -1) + 1
        event.by = event.by ?? LiveCardRun.by
        event.run = event.run ?? LiveCardRun.id
        var events = LiveCardLedger.adding(event, to: liveCardEvents)
        guard let added = events.last else { return }
        // Written once; of the earlier ones only which reading replaced them changes.
        liveCardDatabase.add([added])
        for index in events.indices where taken.contains(events[index].id) && events[index].replacedBy == nil {
            events[index].replacedBy = added.id
        }
        let replaced = zip(liveCardEvents, events).filter { $0.replacedBy == nil && $1.replacedBy == added.id }.map(\.0.id)
        liveCardDatabase.markReplaced(replaced, by: added.id)
        liveCardEventStore = events
        replayLiveCards()
    }

    /// The cards made again from their events, in the order the mail was sent, on this Mac:
    /// no model is asked. What this Mac noted on a card (mail looked at, its logo, a rebuild
    /// done) stays.
    public func replayLiveCards() {
        let earlier = liveCardStore ?? []
        let before = Dictionary(earlier.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byKey = Dictionary(earlier.map { (LiveCard.normalized($0.key), $0) }, uniquingKeysWith: { first, _ in first })
        let cards = LiveCardLedger.project(liveCardEvents).map { card -> LiveCard in
            guard let old = before[card.id] ?? byKey[LiveCard.normalized(card.key)] else { return card }
            var card = card
            if let checked = old.checkedUntil, checked > (card.checkedUntil ?? .distantPast) { card.checkedUntil = checked }
            card.format = max(card.format ?? 0, old.format ?? 0)
            card.logoDomain = card.logoDomain ?? old.logoDomain
            return card
        }
        saveLiveCards(cards)
    }

    /// An order's or booking's events, oldest first: how it changed, mail by mail.
    public func liveCardHistory(of reference: String) -> [LiveCardEvent] {
        LiveCardLedger.history(of: reference, in: liveCardEvents)
    }

    /// What happened to a card, oldest first: the events about it, by its key or its order
    /// numbers (an order's other days too, as a cancellation can be about any of them).
    public func liveCardHistory(of card: LiveCard) -> [LiveCardEvent] {
        let key = LiveCard.normalized(card.key)
        let references = Set(card.allReferences)
        return LiveCardLedger.ordered(liveCardEvents).filter { event in
            event.target.map(LiveCard.normalized) == key || event.card.map { LiveCard.normalized($0.key) == key } == true
                || (!references.isEmpty && !references.isDisjoint(with: event.references + (event.card?.allReferences ?? [])))
        }
    }

    /// Every conversation about a card: its own, and any its events were read from, newest last.
    public func liveCardConversationIDs(_ card: LiveCard) -> [String] {
        var ids: [String] = []
        for id in liveCardHistory(of: card).flatMap(\.conversations) + card.conversations where !ids.contains(id) { ids.append(id) }
        return ids
    }

    /// The conversations about this card itself, not its order's other days: its own mail and
    /// what its own events (by its key) were read from.
    public func liveCardOwnConversationIDs(_ card: LiveCard) -> [String] {
        let key = LiveCard.normalized(card.key)
        let own = liveCardHistory(of: card).filter { event in
            event.target.map(LiveCard.normalized) == key || event.card.map { LiveCard.normalized($0.key) == key } == true
        }
        var ids: [String] = []
        for id in own.flatMap(\.conversations) + card.conversations where !ids.contains(id) { ids.append(id) }
        return ids
    }

    public func openLiveCardDetails(_ card: LiveCard) {
        openedLiveCardID = card.id
    }

    /// The cards on a day: ones that touch it, timed or all day. Ones still to come first, those
    /// done with (delivered, or long past) after, so a full day shows what's still to come.
    public func liveCards(on day: Date) -> [LiveCard] {
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        return liveCards(on: day, among: calendarItems(from: start, to: end))
    }

    /// The same, given the calendar's items already read for a range that covers the day, so
    /// a week doesn't build the whole agenda again for each of its days.
    public func liveCards(on day: Date, among items: [AgendaItem]) -> [LiveCard] {
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        let now = Date()
        let events = items.filter { $0.end > start && $0.start < end }
        let cards = shownLiveCards.filter { $0.start < end && $0.end > start && Self.event(for: $0, among: events) == nil }
        return cards.filter { !$0.isCollapsed(now: now) } + cards.filter { $0.isCollapsed(now: now) }
    }

    /// The calendar event a card is the same as: a lesson or appointment the person's calendar
    /// already has, starting within a quarter of an hour of it. The event shows; the card doesn't.
    static func event(for card: LiveCard, among events: [AgendaItem]) -> AgendaItem? {
        guard card.canBeAnEvent else { return nil }
        return events.first { !$0.isAllDay && abs($0.start.timeIntervalSince(card.start)) <= 15 * 60 && $0.end > card.start }
    }

    /// Taken off by the person: an event like any other, so a replay doesn't bring it back
    /// (newer mail about it still can).
    public func removeLiveCard(_ card: LiveCard) {
        recordLiveCardEvent(LiveCardEvent(action: .remove, mailDate: max(Date(), card.asOf), sequence: 0, target: card.key,
                                          conversations: [], messages: [], references: card.allReferences,
                                          input: .object(["key": .string(card.key)]), by: LiveCardEvent.byYou))
    }

    /// Marked done by the person (delivered, collected, been): the carrier said so somewhere
    /// Margin can't read, like WhatsApp. An event like any other, so a replay keeps it, and it
    /// stands over mail that comes after until it's unmarked (`LiveCardLedger.project`). It
    /// looks as done as when the mail says so: the bar on its last step, the header naming it
    /// ("**Amazon** · Delivered"); only the card's history says who. It reaches every
    /// company's card for the same parcel.
    ///
    /// Unmarking takes the person's marks back (kept, `replacedBy`), so the card is again what
    /// its mail says, only not finished.
    public func markLiveCard(_ card: LiveCard, done: Bool) {
        var input: [String: MCPValue] = ["key": .string(card.key), "finished": .bool(done)]
        if done {
            input["progress"] = .number(99) // the last step: the bar clamps it
            input["status"] = .string("· " + (card.progress?.steps.last ?? card.doneWord.word))
        }
        let marks = done ? [] : liveCardMarks(card).map(\.id)
        recordLiveCardEvent(LiveCardEvent(action: .edit, mailDate: max(Date(), card.asOf), sequence: 0, target: card.key,
                                          conversations: [], messages: [], references: card.allReferences,
                                          input: .object(input), by: LiveCardEvent.byYou),
                            replacing: marks)
    }

    /// "Not the same parcel": a carrier's parcel the calendar guessed was this order's
    /// (`LiveCard.guessedParcels`) goes back to its own card, and stays there.
    public func unjoinLiveCard(_ card: LiveCard) {
        let pair = LiveCardApart(card)
        guard !pair.orders.isEmpty, !pair.parcels.isEmpty else { return }
        recordLiveCardEvent(LiveCardEvent(action: .edit, mailDate: max(Date(), card.asOf), sequence: 0, target: card.key,
                                          conversations: [], messages: [], references: card.allReferences,
                                          input: .object(pair.input), by: LiveCardEvent.byYou))
    }

    /// A card the person took apart from another (either half), so they can put it back.
    public func isLiveCardUnjoinedByYou(_ card: LiveCard) -> Bool { !liveCardUnjoins(card).isEmpty }

    /// Puts back what was taken apart: the unjoins kept, marked replaced, and the calendar
    /// guesses again.
    public func joinLiveCardAgain(_ card: LiveCard) {
        let unjoins = liveCardUnjoins(card).map(\.id)
        guard !unjoins.isEmpty else { return }
        recordLiveCardEvent(LiveCardEvent(action: .edit, mailDate: max(Date(), card.asOf), sequence: 0, target: card.key,
                                          conversations: [], messages: [], references: card.allReferences,
                                          input: .object(["apart": .bool(false)]), by: LiveCardEvent.byYou),
                            replacing: unjoins)
    }

    private func liveCardUnjoins(_ card: LiveCard) -> [LiveCardEvent] {
        let numbers = Set(card.allReferences)
        return LiveCardLedger.ordered(liveCardEvents).filter { event in
            guard let pair = event.apart else { return false }
            return !pair.parcels.isDisjoint(with: numbers) || !pair.orders.isDisjoint(with: numbers)
        }
    }

    /// Whether the person ticked this card off themselves (and so can take it back).
    public func isLiveCardMarkedByYou(_ card: LiveCard) -> Bool { !liveCardMarks(card).isEmpty }

    /// The person's ticks on this card, or on another company's card for the same parcel; not
    /// an order's other days, which share its order number but are ticked off one by one.
    func liveCardMarks(_ card: LiveCard) -> [LiveCardEvent] {
        let key = LiveCard.normalized(card.key)
        let parcels = Set(card.trackingNumbers)
        return LiveCardLedger.ordered(liveCardEvents).filter { event in
            event.marksDone == true && (event.target.map(LiveCard.normalized) == key
                || (!parcels.isEmpty && !parcels.isDisjoint(with: event.references.map(LiveCard.normalized))))
        }
    }

    /// The conversation a card came from, opened in the mail.
    public func openLiveCardMail(_ card: LiveCard) {
        guard let id = card.conversations.last else { return }
        showInvitation(threadID: id, title: card.title)
    }

    // MARK: Finding them

    /// The tools a "Find on calendar" run gets: reading mail and the cards, nothing else.
    static let liveCardRunTools: Set<String> = Set(["search_mail", "read_conversation"]).union(LiveCardTools.names)

    /// Asks the person's assistant to look through recent mail for deliveries, trips and
    /// bookings and put each on the calendar.
    public func findLiveCards() {
        guard makesLiveCards else { return }
        liveCardRefresh?.cancel()
        liveCardRefresh = nil
        liveCardsAgain = false
        // What was read before is applied again first, on this Mac; the run only reads what's new.
        replayLiveCards()
        // Apple's on-device model can't hold a card's blocks; a bigger one does it, or the run
        // says what to set up.
        startAgent(.cards, request: String(localized: "Find deliveries and bookings", table: "Calendar"),
                   choices: actionChoices().filter { !$0.model.isCompact })
    }

    static func liveCardRequest(now: Date = Date()) -> String {
        """
        Look through the last 30 days of mail for things that happen at a set time but aren't meetings: deliveries \
        and orders, flights and trains, hotel and restaurant bookings, appointments, pickups, tickets. Include ones \
        already over in those 30 days, at the time they happened, with finished set, so the calendar shows them too. \
        Call list_calendar_cards first. Margin keeps what was read before: a conversation already in a card's \
        conversation_ids needs reading again only for messages newer than the card. \
        Margin remakes cards made with older instructions by itself. For mail about a card that changes it (a new stage, \
        items cancelled, a new time), use edit_calendar_card with the conversation ids; take off a card whose whole order \
        or booking was cancelled. Mail from a carrier (DHL, PostNL, UPS and the like) gets a card of its own with the \
        parcel's tracking number; Margin shows it with the shop's card. Give each card its own parcel's tracking numbers. \
        Search with one word per call (like order, delivery, shipped, parcel, tracking, booking, reservation, flight, \
        ticket — in the mail's languages too — or empty query to list recent mail). Read each one and call put_card_on_calendar, with the same key as an \
        existing card when it's the same thing. An order arriving in parts is a card per arrival day; if an existing card \
        lumps several arrivals together, remove it with remove_calendar_card. Relative days like "tomorrow", "Monday", \
        "next Monday" or "in 2 days" DO count: work out the exact calendar date from the message's sent day/date. \
        Only things arranged ahead for a later time: skip receipts for \
        something bought and handed over there and then (a meal eaten out or a takeaway, a shop purchase, a ride or parking \
        already paid), since there was nothing to wait for (a meal kit, grocery box or food order delivered on a later day \
        is a delivery, not a meal), and mail that gives no delivery or event day at all \
        (don't use the sent date itself as the delivery date). Skip newsletters and adverts.
        """
    }

    // MARK: Keeping them up to date

    /// Home's starter groups whose mail can become a card: Orders, Travel, and Meetings (where an
    /// appointment at the dentist or the garage is sorted). Matched by current name, English name,
    /// or starter detail so renaming a group or switching language doesn't break card pickup.
    static var cardGroupNames: Set<String> {
        [EmailGroup.starters[5].name, EmailGroup.starters[6].name, EmailGroup.starters[7].name, "Orders", "Travel", "Meetings"]
    }

    static var cardGroupDetails: Set<String> {
        [EmailGroup.starters[5].detail, EmailGroup.starters[6].detail, EmailGroup.starters[7].detail]
    }

    static func isCardGroup(_ group: EmailGroup?) -> Bool {
        guard let group else { return false }
        return cardGroupNames.contains(group.name) || cardGroupDetails.contains(group.detail)
    }

    private var liveCardSeenFile: JSONFile<[String: Date]> { JSONFile(url: environment.folder.appending(path: "live-cards-seen.json")) }

    /// Conversations in Orders, Travel or Meetings already looked at for a new card, with their newest
    /// message then: kept, so the same mail isn't sent again after a restart.
    var liveCardSeen: [String: Date] {
        get {
            if let liveCardSeenStore { return liveCardSeenStore }
            let loaded = environment.isPreview ? [:] : (liveCardSeenFile.load() ?? [:])
            liveCardSeenStore = loaded
            return loaded
        }
        set {
            // Only the last month is worth remembering.
            let kept = newValue.filter { $0.value > Date().addingTimeInterval(-31 * 86_400) }
            liveCardSeenStore = kept
            if !environment.isPreview { liveCardSeenFile.save(kept) }
        }
    }

    /// Recent inbox mail the sorting put in Orders, Travel or Meetings that may need a new card: not
    /// looked at since its last message, and not already the mail of a card.
    func cardCandidates(now: Date = Date()) -> [MailThread] {
        let known = Set(liveCards.flatMap(\.conversations))
        let seen = liveCardSeen
        // Read into events before: replayed, never sent again.
        let read = LiveCardLedger.readMessages(liveCardEvents)
        // Asked for by hand: first, whatever group, folder or earlier look.
        var asked: [MailThread] = []
        for thread in inboxThreads(nil) + folder + visibleThreads
        where liveCardRechecks.contains(thread.id) && !asked.contains(where: { $0.id == thread.id }) {
            asked.append(thread)
        }
        return asked + inboxThreads(nil).filter { thread in
            !liveCardRechecks.contains(thread.id) &&
            thread.date > now.addingTimeInterval(-14 * 86_400) && isVisible(thread)
                && Self.isCardGroup(group(of: thread)) && !known.contains(thread.id)
                // A real invitation is an event already, not a card.
                && invite(in: thread) == nil
                && thread.date > seen[thread.id] ?? .distantPast
                && !thread.messages.allSatisfy { read.contains($0.id) }
        }
    }

    /// The boxes in the shop mail of cards still to come (`LiveCardBox`): Amazon's "Out for
    /// delivery" lists everything in one box, several orders, and the calendar shows them as
    /// one card. Read here on the device, not by the assistant, each mail once; kept as an event
    /// so a replay keeps it.
    func findLiveCardBoxes() async {
        let soon = Date().addingTimeInterval(-86_400)
        let cards = liveCards.filter { $0.end > soon && !($0.items ?? []).isEmpty }
        let conversations = Set(cards.flatMap(\.conversations))
        guard !conversations.isEmpty else { return }
        // The mail is named in the event's input, not its messages: an event from the same mail
        // would take the place of the assistant's reading of it (`LiveCardLedger.adding`).
        let read = Set(liveCardEvents.compactMap { LiveCardLedger.fields($0.input)["box_mail"]?.string })
        // The cards as they'd be without boxes, so a box isn't found again in its own card.
        var unboxed: [LiveCard]?
        var seen = Set<String>()
        let threads = (inboxThreads(nil) + folder + visibleThreads).filter { conversations.contains($0.id) && seen.insert($0.id).inserted }
        for thread in threads {
            let fresh = thread.messages.filter { !read.contains($0.id) }
            guard !fresh.isEmpty else { continue }
            await loadAllBodies(of: thread)
            for message in fresh {
                guard let mail = body(of: message, in: thread), let box = LiveCardBox.read(text: mail.text, html: mail.html ?? "") else { continue }
                let cards = unboxed ?? LiveCardLedger.project(liveCardEvents.filter { $0.boxOrders == nil })
                unboxed = cards
                guard let members = box.members(in: cards) else { continue }
                let orders = LiveCardBox.orders(of: members)
                // Already one card.
                if liveCardEvents.contains(where: { $0.replacedBy == nil && $0.boxOrders == Set(orders) }) { continue }
                recordLiveCardEvent(LiveCardEvent(action: .edit, mailDate: message.date, sequence: 0, target: members[0].key,
                                                  conversations: [thread.id], messages: [], references: orders,
                                                  input: .object(["box": .array(orders.map(MCPValue.string)), "shipment": .string(box.shipment),
                                                                  "box_mail": .string(message.id)]),
                                                  by: LiveCardEvent.byMargin, run: "box-\(box.shipment)"))
            }
        }
    }

    /// Every few minutes, with the invitation scan. Two kinds of work, both picked on the
    /// device so only that mail goes to the assistant: newer mail about a card (its sender or
    /// order number) updates it; mail the sorting just put in Orders, Travel or Meetings may become one.
    /// Only while the assistant is on and a model that can take actions is set up, never with
    /// Apple's on-device model, and never alongside another run.
    func refreshLiveCards() async {
        guard makesLiveCards else { return }
        fillInLogos()
        await findLiveCardBoxes()
        if liveCardRefresh != nil { liveCardsAgain = true; return }
        let choices = actionChoices().filter { !$0.model.isCompact }
        guard agentTask == nil, canAskAgent, !choices.isEmpty else { return }
        let recent = Date().addingTimeInterval(-14 * 86_400)
        let threads = inboxThreads(nil).filter { $0.date > recent && isVisible($0) }
        var jobs: [(request: String, tools: Set<String>, checked: [(id: String, until: Date)])] = []
        var cards = liveCards
        // New mail about cards, by order: an order over several days goes as one job with all
        // its cards, so a cancelled item comes off the day it was on and the others are left.
        var orders: [(cards: [Int], threads: [MailThread], checked: [(id: String, until: Date)])] = []
        let cardRefs = cards.map(\.allReferences)
        let known = Set(cardRefs.flatMap(\.self))
        for index in cards.indices where !cards[index].isFinished && cards[index].end > recent {
            let card = cards[index]
            let refs = cardRefs[index]
            let matching = threads.flatMap { thread in
                thread.messages.filter { card.watches(from: $0.from.address, subject: $0.subject, snippet: $0.snippet, date: $0.date, known: known, references: refs) }
                    .map { (thread, $0.date) }
            }
            guard let newest = matching.map(\.1).max() else { continue }
            var fresh: [MailThread] = []
            for (thread, _) in matching where !fresh.contains(where: { $0.id == thread.id }) { fresh.append(thread) }
            let references = Set(refs)
            if !references.isEmpty, let order = orders.firstIndex(where: { order in
                order.cards.contains { !references.isDisjoint(with: cardRefs[$0]) }
            }) {
                orders[order].cards.append(index)
                orders[order].checked.append((card.id, newest))
                for thread in fresh where !orders[order].threads.contains(where: { $0.id == thread.id }) { orders[order].threads.append(thread) }
            } else {
                // More orders than a pass takes: the rest go in the pass right after.
                guard orders.count < 3 else { liveCardsAgain = true; continue }
                orders.append(([index], fresh, [(card.id, newest)]))
            }
        }
        for order in orders {
            jobs.append((Self.updateRequest(order.cards.map { cards[$0] }, conversations: order.threads.prefix(3).map(\.id)),
                         ["read_conversation", "edit_calendar_card", "put_card_on_calendar", "remove_calendar_card"],
                         order.checked))
        }
        // Cards made with older instructions, made again from their own mail: still to come or
        // from the last day, a few a pass. Marked at once, so a failed one isn't sent again.
        var rebuilt = false
        for index in cards.indices where jobs.count < 3 && (cards[index].format ?? 0) < LiveCard.currentFormat
            && cards[index].end > Date().addingTimeInterval(-86_400) {
            cards[index].format = LiveCard.currentFormat
            rebuilt = true
            jobs.append((Self.rebuildRequest(cards[index]), ["read_conversation", "put_card_on_calendar", "edit_calendar_card", "remove_calendar_card"], []))
        }
        if rebuilt { saveLiveCards(cards) }
        // Mail an update job reads already isn't sent again as a new card in the same pass.
        let updating = Set(orders.flatMap { $0.threads.prefix(3).map(\.id) })
        let candidates = Array(cardCandidates().filter { !updating.contains($0.id) || liveCardRechecks.contains($0.id) }.prefix(3))
        // Marked as looked at only once the run gets through, so mail a failed run (signed out,
        // timed out, busy) didn't get to is tried again on the next pass.
        var newCardJob: Int?
        if !candidates.isEmpty {
            newCardJob = jobs.count
            jobs.append((Self.newCardRequest(candidates.map(\.id)), ["read_conversation", "list_calendar_cards", "put_card_on_calendar", "edit_calendar_card"], []))
        }
        guard !jobs.isEmpty else { return }
        var permissions = connectionSettings
        permissions.allowChanges = true
        permissions.allowSending = false
        permissions.allowSettings = false
        let instructions = Self.agentInstructions(compact: false, canChange: true, canSend: false)
        liveCardRefresh = Task { [weak self] in
            var choiceIndex = 0
            for (number, job) in jobs.enumerated() {
                guard let self, !Task.isCancelled else { break }
                let toolbox = MailToolbox(model: self, permissions: permissions, only: job.tools)
                let tools = await toolbox.tools()
                var finished = false
                while choiceIndex < choices.count, !Task.isCancelled {
                    let choice = choices[choiceIndex]
                    let attribution = choice.model.attribution
                    let runID = UUID().uuidString
                    let perform: AgentToolRunner = { [weak self] call in
                        do {
                            let text = try await LiveCardRun.$by.withValue(attribution) {
                                try await LiveCardRun.$id.withValue(runID) { try await toolbox.call(call.name, arguments: call.arguments) }
                            }
                            await self?.noteActivity(call.name, by: attribution)
                            return AgentToolResult(callID: call.id, name: call.name, text: text)
                        } catch {
                            return AgentToolResult(callID: call.id, name: call.name, text: error.localizedDescription, isError: true)
                        }
                    }
                    do {
                        let outcome = try await choice.model.run(instructions: instructions, request: job.request, tools: tools, maxSteps: 8, perform: perform)
                        finished = !outcome.reachedLimit
                        break
                    } catch AssistantError.needsSignIn {
                        self.actionSettingsRevision += 1
                        choiceIndex += 1
                    } catch {
                        break
                    }
                }
                if finished {
                    if !job.checked.isEmpty { self.markLiveCardsChecked(job.checked) }
                    if number == newCardJob { self.markCardCandidatesSeen(candidates) }
                }
            }
            if !Task.isCancelled {
                self?.liveCardRefresh = nil
                // Mail that came in while this ran is looked at now, not at some later pass.
                if self?.liveCardsAgain == true {
                    self?.liveCardsAgain = false
                    await self?.refreshLiveCards()
                }
            }
        }
    }

    func markLiveCardsChecked(_ checked: [(id: String, until: Date)]) {
        var cards = liveCards
        var changed = false
        for (id, until) in checked {
            guard let index = cards.firstIndex(where: { $0.id == id }),
                  until > (cards[index].checkedUntil ?? .distantPast) else { continue }
            cards[index].checkedUntil = until
            changed = true
        }
        if changed { saveLiveCards(cards) }
    }

    func markCardCandidatesSeen(_ threads: [MailThread]) {
        var seen = liveCardSeen
        for thread in threads { seen[thread.id] = thread.date }
        liveCardSeen = seen
        liveCardRechecks.subtract(threads.map(\.id))
    }

    /// A ticket's poster for its card: the one in its mail when the person shows that sender's
    /// pictures, or else the film's, from Wikipedia (`FilmPoster`). Nil for other cards.
    func liveCardPoster(_ card: LiveCard) async -> URL? {
        guard card.kind == "ticket" else { return nil }
        let key = card.id + "|" + card.title
        if liveCardPostersAsked.contains(key) { return liveCardPosters[key] }
        liveCardPostersAsked.insert(key)
        var htmls: [String] = []
        var trusted = false
        for id in liveCardOwnConversationIDs(card) {
            guard let thread = await invitationThread(id) else { continue }
            await loadAllBodies(of: thread)
            let mine = myAddresses(for: thread)
            trusted = trusted || thread.messages.contains { !mine.contains($0.from.address.lowercased()) && trustsPictures(from: $0.from) }
            htmls += thread.messages.compactMap { body(of: $0, in: thread)?.html }
        }
        let found: URL?
        if trusted, let poster = LiveCardPictures.poster(in: htmls) { found = poster } else { found = await filmPoster(card) }
        liveCardPosters[key] = found
        return found
    }

    /// The film's poster from Wikipedia, for a ticket card: by its title, asked once a run.
    func filmPoster(_ card: LiveCard) async -> URL? {
        guard card.kind == "ticket", !environment.isPreview else { return nil }
        let title = FilmPoster.filmTitle(card.title(.contents))
        if filmPostersAsked.contains(title) { return filmPosters[title] }
        filmPostersAsked.insert(title)
        let found = await FilmPoster.lookUp(title)
        filmPosters[title] = found
        return found
    }

    /// The person's "Check for Calendar Card": the conversation goes to the assistant again on
    /// the next pass, now, as new mail would (a ticket whose first look found nothing, mail
    /// sorted somewhere else).
    func recheckLiveCard(_ thread: MailThread) {
        liveCardRechecks.insert(thread.id)
        notice = Notice(text: String(localized: "Looking for a calendar card…"))
        Task { await refreshLiveCards() }
    }

    /// Cards made before they had a company (or whose mail wasn't loaded then) get one from
    /// their mail's senders, and all-day ones showing a time window move into it, on the
    /// device: no model is asked.
    func fillInLogos() {
        var cards = liveCards
        var changed = false
        for index in cards.indices where cards[index].placeInWindow() { changed = true }
        if cards.contains(where: { $0.logoDomain == nil }) {
            let loaded = inboxThreads(nil) + folder + visibleThreads
            for index in cards.indices where cards[index].logoDomain == nil {
                let senders = loaded.filter { cards[index].conversations.contains($0.id) }.flatMap { thread in
                    let mine = myAddresses(for: thread)
                    return thread.messages.map(\.from.address).filter { !mine.contains($0.lowercased()) }
                }
                guard let domain = LiveCard.company(of: senders) else { continue }
                cards[index].logoDomain = domain
                changed = true
            }
        }
        if changed { saveLiveCards(cards) }
    }

    static func newCardRequest(_ conversations: [String]) -> String {
        """
        Mail just sorted into Orders, Travel or Meetings: conversations \(conversations.joined(separator: ", ")). Read each with \
        read_conversation. For each one about a delivery, trip, booking, appointment or pickup that is still to come or \
        under way, call put_card_on_calendar. Relative days like "tomorrow", "Monday", "next Monday" or "in 2 days" DO \
        count: work out the exact date from the message's sent day/date. Call list_calendar_cards first and reuse a card's key when it's the same \
        thing. Mail from a carrier (DHL, PostNL, UPS and the like) about a parcel: put a card of its own with what it says \
        (when, status, track link) and the tracking number, under its own key, even when the shop's card is on; Margin \
        shows the two as one by the tracking number, now or once the shop's mail is read. When the shop's card is \
        clearly the same parcel but has no tracking number yet, also add it there with edit_calendar_card. Skip receipts for things already done or bought on the spot (a meal eaten out or a takeaway, a shop purchase; \
        a meal kit, grocery box or food order coming on a later day is a delivery and gets a card), \
        adverts, anything already over, and meetings or calls with people (those are calendar events, not cards); \
        do nothing for those.
        """
    }

    static func rebuildRequest(_ card: LiveCard) -> String {
        """
        This live card on the person's calendar was made with older instructions: key "\(card.key)", conversations \
        \(card.conversations.joined(separator: ", ")). Read them with read_conversation and call put_card_on_calendar \
        once with the same key and those conversation ids, built afresh as the tool describes now (title and \
        general_title, the header's name and status, the progress bar, prices as the mail writes them, the order or booking number as reference, any parcel tracking numbers, kind, items and total), not copied \
        from the old card. If the mail says all of it was cancelled, call remove_calendar_card with its key instead; items cancelled on their own are left off the card, with the total lowered.
        """
    }

    static func updateRequest(_ cards: [LiveCard], conversations: [String]) -> String {
        let current = (try? JSONSerialization.data(withJSONObject: cards.map(cardJSON), options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        let these = cards.count == 1 ? "This live card is" : "These live cards, one order or booking on several days, are"
        return """
        \(these) on the person's calendar:
        \(current)
        Newer mail may be about it: conversations \(conversations.joined(separator: ", ")). Read them with read_conversation. \
        Mail about another order or booking (another order number, items not on a card) leaves the cards alone. \
        For a small change use edit_calendar_card on the card it's about, by key, with the conversation ids: a new status \
        or stage, a new time, tracking numbers of the card's own parcel, delivered (finished), or items cancelled (remove_items, and the total lowered by what the mail \
        says was cancelled or refunded; only on the card those items are on, the order's other days stay as they are). \
        If everything on a card is cancelled, call remove_calendar_card with its key. Only when a card needs remaking \
        (items added, a whole new shape), call put_card_on_calendar with the same key and the whole card, keeping every \
        block it has. Mail from a carrier (DHL, PostNL, UPS and the like) about the card's parcel gets a \
        card of its own instead (put_card_on_calendar, its own key, its time, status, track link and the tracking number): \
        Margin shows it with the shop's card. If none is about them, do nothing and say so.
        """
    }
}
