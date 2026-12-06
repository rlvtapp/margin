import Foundation
import MailCore

/// Live cards on the calendar (docs/calendar.md, "Live cards"): things in the mail that happen
/// at a time but aren't meetings, drawn from blocks the assistant picks. Listing is reading;
/// putting a card on or taking it off needs "Allow changes", or a "Find on calendar" run.
enum LiveCardTools {
    static let names: Set<String> = ["list_calendar_cards", "put_card_on_calendar", "edit_calendar_card", "remove_calendar_card"]

    static func tools(allowChanges: Bool) -> [MCPTool] {
        var tools = [
            MCPTool(name: "list_calendar_cards",
                    description: "The live cards on Margin's calendar (deliveries, trips, bookings and the like, not meetings): key, title, when, whether finished, order or booking numbers, kind, company, and the blocks they show. Check here before putting a card on, so an existing one is updated (same key) rather than doubled. Filter by an order, booking or tracking number to get every card for it (an order arriving over several days has one per day).",
                    inputSchema: #"""
                    {"type":"object","properties":{
                      "reference":{"type":"string","description":"An order, booking or tracking number, as the mail writes it."},
                      "company":{"type":"string","description":"Like 'amazon' or 'ah.nl'."},
                      "kind":{"type":"string","enum":["delivery","pickup","flight","train","stay","table","appointment","ticket","rental","other"]},
                      "from":{"type":"string","description":"ISO 8601; cards ending after this."},
                      "to":{"type":"string","description":"ISO 8601; cards starting before this."}},
                     "additionalProperties":false}
                    """#),
        ]
        guard allowChanges else { return tools }
        tools += [
            MCPTool(name: "put_card_on_calendar",
                    description: """
                    Puts a live card on Margin's calendar for something in the mail that happens at a time but isn't a meeting: \
                    a delivery window, a flight or train, a table or room booked, an appointment, a pickup, an event ticket: \
                    something arranged ahead for a later time, not a receipt for a meal or purchase handed over on the spot. \
                    A card with the same key replaces the old one (newer mail moves it on: packed, shipped, delivered). \
                    Build what it shows from blocks, in the mail's language: a header saying who and what has happened \
                    (title "Albert Heijn", status "has packed your order", subtitle "Order 4821"; no date in it, the card shows when), a progress block when it moves through stages \
                    (always for a delivery or order: the mail's own tracker, like Ordered · Dispatched · Out for delivery · Delivered, \
                    in its words, with current at the stage it shows reached; without one, Ordered · Shipped · Out for delivery · Delivered), \
                    facts for a few short values side by side (gate, seat, boarding time), rows or a list for the details (each item with its price and quantity, so the person sees what's coming), a total, and \
                    links (only ones written in the mail). When the mail has a track-and-trace, manage-booking, check-in or ticket link, \
                    always add it, the most useful first, labelled with what it does in a few words ("Track parcel", "Manage booking"): \
                    links become the card's buttons. Keep it short and factual: only what the mail says, and say each thing once: \
                    when the header says the order is delivered, don't repeat it on every row or in a text block. \
                    One card per arrival: when an order comes in parts on different days, make a card for each day (its key with the date, \
                    like "amazon order 402-2179800 fri 4 dec") holding only what arrives then, never one card spanning them. \
                    Set finished when it has happened (delivered, flown). Something cancelled has no card: don't put one, and take an \
                    existing one off with remove_calendar_card (when only some items of an order are cancelled, leave them off the card). \
                    Give the tracking number of each parcel on the card (tracking_numbers), whoever sent the mail; when an order \
                    comes as parcels on different days, each card gets only its own parcel's number. Mail from whoever delivers \
                    a parcel (a carrier like DHL, PostNL or UPS) gets a card of its own, even when the shop's card is on already: \
                    its own key (like 'dhl parcel 00340434…'), what the carrier's mail says (when, status, its track link), the \
                    tracking number, and the header titled with the shop it's from when the mail names it. Margin shows it and the \
                    shop's card as one by the tracking number, the shop's items with the carrier's time, whichever mail comes first; \
                    when the shop's card has no tracking number yet but is clearly the same parcel (list_calendar_cards by the \
                    shop and day), add it there with edit_calendar_card.
                    """,
                    inputSchema: #"""
                    {"type":"object","properties":{
                      "key":{"type":"string","description":"What it's about, stable across mails: sender plus order or booking number, like 'albert heijn order 4821'."},
                      "title":{"type":"string","description":"What it is, in two to four words, for the calendar grid: what's coming or happening, not who sends it (the company's logo shows that), like 'Photo albums & stickers', 'Groceries', 'Flight to Lisbon', 'Dentist check-up'. When the items share a kind, name it ('Photo albums & stickers', 'Stamp supplies'); when they're too mixed to sum up, the same as general_title ('Amazon delivery'), since 'Delivery' alone says nothing. No day or date: the card already sits on its day."},
                      "general_title":{"type":"string","description":"The same card named by who and what kind instead, in the mail's language, like 'Amazon delivery', 'KLM flight', 'Dentist appointment' (some people choose to see this). No day or date."},
                      "reference":{"type":"string","description":"The order, booking or reservation number as the mail writes it ('402-7935778-5594766', 'ABC12D'). Always give it when the mail has one: Margin finds the card by it when newer mail about that order comes."},
                      "tracking_numbers":{"type":"array","items":{"type":"string"},"maxItems":5,"description":"The tracking numbers of the parcels on this card, as the mail writes them ('00340434161094042557', '1Z999AA10123456784'), from the shop's dispatch mail or the carrier's own; only the parcel arriving on this card's day. Margin shows the shop's card and the carrier's as one by them, whatever day the parcel moves to."},
                      "kind":{"type":"string","enum":["delivery","pickup","flight","train","stay","table","appointment","ticket","rental","other"]},
                      "items":{"type":"array","maxItems":200,"description":"What was ordered or booked, as data (the list block shows it): each with name, quantity, price as the mail writes it, and state.","items":{"type":"object","properties":{"name":{"type":"string"},"quantity":{"type":"integer"},"price":{"type":"string"},"state":{"type":"string","enum":["ordered","dispatched","out_for_delivery","delivered","cancelled","returned"]}},"required":["name"]}},
                      "total":{"type":"string","description":"The total as the mail writes it."},
                      "symbol":{"type":"string","enum":["shippingbox","box.truck","airplane","tram","car","bed.double","fork.knife","ticket","bag","cross.case","wrench.and.screwdriver","doc.text","creditcard","calendar","star"]},
                      "start":{"type":"string","description":"ISO 8601 with offset; a date alone (2026-12-01) only when the mail gives no time. When it gives a window ('between 6 pm and 10 pm'), start is the window's start and end its end, not a whole day. Relative days in the mail ('tomorrow', 'Monday', 'next Monday', 'this Friday', 'in 2 days') DO count: work out the exact YYYY-MM-DD date from the message's sent day/date. Never use the sent date itself as the delivery date; only skip when the mail gives no delivery or event day at all."},
                      "end":{"type":"string","description":"ISO 8601; the end of the window. Defaults to an hour after start."},
                      "all_day":{"type":"boolean"},
                      "conversation_ids":{"type":"array","items":{"type":"string"},"minItems":1,"maxItems":10,"description":"The conversations it comes from (from search_mail). Links must appear in them."},
                      "watch_senders":{"type":"array","items":{"type":"string"},"maxItems":5,"description":"Sender domains whose new mail may update it, like 'ah.nl'."},
                      "watch_words":{"type":"array","items":{"type":"string"},"maxItems":5,"description":"Words newer mail about it would contain, like the order number."},
                      "finished":{"type":"boolean"},
                      "blocks":{"type":"array","minItems":1,"maxItems":30,"items":{"type":"object","properties":{
                        "type":{"type":"string","enum":["header","progress","row","facts","list","total","text","divider","link"]},
                        "title":{"type":"string","description":"header: just who, as people call them ('Amazon', not 'Amazon.nl'; 'KLM', 'Dentist Smit'), drawn bold; list: an optional heading."},
                        "status":{"type":"string","description":"header: what has happened, read on after the name, matching the progress stage reached: 'has confirmed your order' (ordered), 'has dispatched your order', 'is delivering today', 'has delivered your order', 'confirmed your booking'. Never 'is arriving' or a day or date: the card's place on the calendar shows when."},
                        "subtitle":{"type":"string","description":"header: a second line, like the order or booking number."},
                        "steps":{"type":"array","items":{"type":"string"},"description":"progress: 2 to 6 stages in order, like Ordered, Packed, Shipped, Delivered."},
                        "current":{"type":"integer","description":"progress: index of the last stage reached, from 0."},
                        "label":{"type":"string","description":"row, total, link: the text."},
                        "value":{"type":"string","description":"row, total: what's on the right, like €2.69."},
                        "detail":{"type":"string","description":"row: a smaller line under it, like Qty: 2."},
                        "rows":{"type":"array","items":{"type":"object","properties":{"label":{"type":"string"},"value":{"type":"string"},"detail":{"type":"string"}},"required":["label"]},"description":"list: the rows; the first three show, the rest fold away. facts: 2 to 4 short label and value pairs shown side by side, like Gate 12, Seat 14C."},
                        "text":{"type":"string","description":"text: a short paragraph."},
                        "url":{"type":"string","description":"link: copied exactly from the mail."}},
                        "required":["type"]}}},
                     "required":["key","title","start","conversation_ids","blocks"],"additionalProperties":false}
                    """#),
            MCPTool(name: "edit_calendar_card",
                    description: "Changes part of a live card in place, for small news: a new status or stage, items cancelled, a new total or time, finished, a parcel's tracking number. A carrier's own mail gets a card of its own (put_card_on_calendar), which Margin shows with the shop's by tracking number. Pick the card by key, or by order, booking or tracking number (with day when the order has a card on several days). Use put_card_on_calendar only when the card needs remaking.",
                    inputSchema: #"""
                    {"type":"object","properties":{
                      "key":{"type":"string"},
                      "reference":{"type":"string","description":"An order, booking or tracking number, instead of key."},
                      "day":{"type":"string","description":"YYYY-MM-DD: which of an order's cards, when it has several."},
                      "status":{"type":"string","description":"The header's status, like 'has dispatched your order'."},
                      "progress":{"type":"integer","description":"The progress bar's current step, from 0."},
                      "remove_items":{"type":"array","items":{"type":"string"},"description":"Items to take off (cancelled), by their name on the card."},
                      "items":{"type":"array","description":"Items whose state, quantity or price changed (one dispatched, another delivered), by name.","items":{"type":"object","properties":{"name":{"type":"string"},"quantity":{"type":"integer"},"price":{"type":"string"},"state":{"type":"string","enum":["ordered","dispatched","out_for_delivery","delivered","cancelled","returned"]}},"required":["name"]}},
                      "total":{"type":"string","description":"The new total, as the mail writes it."},
                      "start":{"type":"string"},"end":{"type":"string"},"all_day":{"type":"boolean"},
                      "finished":{"type":"boolean"},
                      "tracking_numbers":{"type":"array","items":{"type":"string"},"description":"Parcel tracking numbers to add, as the mail writes them: carrier mail naming one then reaches this card."},
                      "conversation_ids":{"type":"array","items":{"type":"string"},"description":"The mail the change comes from: added to the card's mail."}},
                     "additionalProperties":false}
                    """#),
            MCPTool(name: "remove_calendar_card",
                    description: "Takes a live card off the calendar, by its key from list_calendar_cards.",
                    inputSchema: #"{"type":"object","properties":{"key":{"type":"string"},"conversation_ids":{"type":"array","items":{"type":"string"},"description":"The mail that says so (a cancellation), for when it happened."}},"required":["key"],"additionalProperties":false}"#),
        ]
        return tools
    }
}

extension MailModel {
    func runLiveCardTool(_ name: String, _ arguments: [String: MCPValue]) async throws -> String? {
        switch name {
        case "list_calendar_cards":
            var query = LiveCardQuery(reference: arguments["reference"]?.string, company: arguments["company"]?.string,
                                      kind: arguments["kind"]?.string.flatMap(LiveCardKind.init(rawValue:)),
                                      from: arguments["from"]?.string.flatMap(LiveCardInput.date), to: arguments["to"]?.string.flatMap(LiveCardInput.date))
            // Without a number or dates: what's coming and the last week, as before.
            if query.reference == nil, query.from == nil, query.to == nil { query.from = Date().addingTimeInterval(-7 * 86_400) }
            return json(liveCards.filter(isVisible).matching(query).map(Self.cardJSON))
        case "edit_calendar_card":
            let card = try cardToEdit(arguments)
            let source = await cardEventMail(arguments)
            do {
                // Checked against the card as it is now, so a change that doesn't fit is said at once.
                let edited = try LiveCardEdit.apply(arguments, to: card)
                recordLiveCardEvent(LiveCardEvent(action: .edit, mailDate: source.date, sequence: 0, target: card.key,
                                                  conversations: source.conversations, messages: source.messages,
                                                  references: card.allReferences, input: .object(arguments)))
                var answer = "Changed “\(edited.card.title)” (\(edited.card.start.formatted(date: .abbreviated, time: .omitted))): " + edited.done.joined(separator: ", ") + "."
                if let later = liveCardEvents.last(where: { $0.replacedBy == nil && $0.mailDate > source.date && $0.target.map(LiveCard.normalized) == LiveCard.normalized(card.key) }) {
                    answer += " Newer mail (\(later.mailDate.formatted())) changed it after this, so that still shows."
                }
                return answer
            } catch let problem as LiveCardInput.Problem {
                throw MCPToolError(problem.message)
            }
        case "put_card_on_calendar":
            let ids = (arguments["conversation_ids"].flatMap { value -> [String]? in
                if case .array(let values) = value { values.compactMap(\.string) } else { nil }
            }) ?? []
            guard !ids.isEmpty else { throw MCPToolError("“conversation_ids” needs the conversations the card comes from.") }
            // Updating a card: its older mail may have been archived since, and its links were
            // checked against that mail when they were first put on.
            let existing = liveCards.first { isVisible($0) && LiveCard.normalized($0.key) == LiveCard.normalized(arguments["key"]?.string ?? "") }
            var threads: [MailThread] = []
            for id in ids.prefix(10) {
                do {
                    let thread = try await toolThread(id)
                    await loadAllBodies(of: thread)
                    threads.append(thread)
                } catch {
                    if existing == nil || !(existing?.conversations.contains(id) ?? false) { throw error }
                }
            }
            guard !threads.isEmpty else { throw MCPToolError("None of those conversations is loaded. Find them with search_mail first.") }
            var source = threads.flatMap { thread in
                thread.messages.map { message in
                    let body = body(of: message, in: thread)
                    return [message.subject, body?.text ?? message.snippet, body?.html ?? ""].joined(separator: "\n")
                }
            }.joined(separator: "\n")
            for case .link(_, let url) in existing?.blocks ?? [] { source += "\n" + url.absoluteString }
            let newest = threads.flatMap(\.messages).map(\.date).max() ?? Date()
            do {
                let made = try LiveCardInput.card(arguments, sourceText: source, conversations: threads.map(\.id),
                                                  senders: threads.flatMap { thread in
                                                      // Not the person's own replies: the shop's mail names the company.
                                                      let mine = myAddresses(for: thread)
                                                      return thread.messages.map(\.from.address).filter { !mine.contains($0.lowercased()) }
                                                  },
                                                  accountID: threads.first?.accountID ?? existing?.accountID, asOf: newest)
                // Already an event in the person's calendar (a lesson, an appointment): it shows
                // there, so a card would be the same thing twice.
                let day = Calendar.current.startOfDay(for: made.card.start)
                if let event = Self.event(for: made.card, among: calendarItems(from: day, to: day.addingTimeInterval(2 * 86_400))) {
                    return "Not put on: it's in the calendar already, as “\(event.title)” at \(event.start.formatted(date: .omitted, time: .shortened))."
                }
                let before = liveCards
                let preview = LiveCardInput.merge(made.card, into: before)
                let replaced = LiveCardInput.superseded(by: preview.kept, in: preview.cards)
                // Kept whatever its date: mail older than the card's goes in its place among the
                // card's events, and the newer ones are applied after it again.
                recordLiveCardEvent(LiveCardEvent(action: .put, mailDate: newest, sequence: 0, conversations: threads.map(\.id),
                                                  messages: threads.flatMap { $0.messages.map(\.id) },
                                                  references: made.card.allReferences, input: .object(arguments), card: made.card))
                let shown = liveCards.first { $0.isSameThing(as: made.card) } ?? made.card
                var answer = "On the calendar: “\(shown.title)”, \(shown.start.formatted())."
                if preview.isStale { answer += " Newer mail about it (\(preview.kept.asOf.formatted())) was applied after this one, so the card shows that." }
                if !replaced.isEmpty { answer += " Took off the combined card " + replaced.map { "“\($0.title)”" }.joined(separator: ", ") + ": each arrival is its own card." }
                if !made.dropped.isEmpty { answer += " Left out links not found in the mail: " + made.dropped.joined(separator: ", ") }
                return answer
            } catch let problem as LiveCardInput.Problem {
                throw MCPToolError(problem.message)
            }
        case "remove_calendar_card":
            let key = LiveCard.normalized(arguments["key"]?.string ?? "")
            guard let card = liveCards.first(where: { isVisible($0) && LiveCard.normalized($0.key) == key }) else {
                throw MCPToolError("No card with that key. Use list_calendar_cards.")
            }
            let source = await cardEventMail(arguments)
            recordLiveCardEvent(LiveCardEvent(action: .remove, mailDate: source.date, sequence: 0, target: card.key,
                                              conversations: source.conversations, messages: source.messages,
                                              references: card.allReferences, input: .object(arguments)))
            return "Removed."
        default:
            return nil
        }
    }

    /// The mail a change comes from, for its place in the card's events: its newest message's
    /// date, or now when none is named.
    func cardEventMail(_ arguments: [String: MCPValue]) async -> (date: Date, conversations: [String], messages: [String]) {
        var threads: [MailThread] = []
        for id in (arguments["conversation_ids"]?.arrayValue ?? []).compactMap(\.string).prefix(10) {
            if let thread = try? await toolThread(id) { threads.append(thread) }
        }
        let messages = threads.flatMap(\.messages)
        // The mail this change is from: the messages not read into events before (a shop's
        // updates often share a thread), or, when it's all been read, the lot.
        let read = LiveCardLedger.readMessages(liveCardEvents)
        let fresh = messages.filter { !read.contains($0.id) }
        let from = fresh.isEmpty ? messages : fresh
        return (from.map(\.date).max() ?? Date(), threads.map(\.id), from.map(\.id))
    }

    private func isVisible(_ card: LiveCard) -> Bool {
        card.accountID.map { !connectionSettings.hiddenAccounts.contains($0) } ?? true
    }

    /// The card an edit is for: by key, or by order number and, for an order over several days, the day.
    func cardToEdit(_ arguments: [String: MCPValue]) throws -> LiveCard {
        let visible = liveCards.filter(isVisible)
        if let key = arguments["key"]?.string.map(LiveCard.normalized), !key.isEmpty {
            guard let card = visible.first(where: { LiveCard.normalized($0.key) == key }) else { throw MCPToolError("No card with that key. Use list_calendar_cards.") }
            return card
        }
        guard let reference = arguments["reference"]?.string else { throw MCPToolError("Give the card's key, or its order or booking number.") }
        var cards = visible.matching(LiveCardQuery(reference: reference))
        if let day = arguments["day"]?.string.flatMap(LiveCardInput.date) {
            cards = cards.filter { Calendar.current.isDate($0.start, inSameDayAs: day) }
        }
        guard !cards.isEmpty else { throw MCPToolError("No card with that number\(arguments["day"] == nil ? "" : " on that day"). Use list_calendar_cards.") }
        guard cards.count == 1 else {
            throw MCPToolError("That order has a card on several days: " + cards.map { "\($0.start.formatted(.iso8601.year().month().day())) (key “\($0.key)”)" }.joined(separator: ", ") + ". Give day or key.")
        }
        return cards[0]
    }

    static func cardJSON(_ card: LiveCard) -> [String: Any] {
        let blocks = (try? JSONEncoder().encode(card.blocks)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        return ["key": card.key, "title": card.title, "general_title": card.generalTitle ?? "", "start": ISO8601DateFormatter().string(from: card.start),
                "end": ISO8601DateFormatter().string(from: card.end), "all_day": card.isAllDay, "finished": card.isFinished,
                "conversation_ids": card.conversations, "watch_senders": card.watchSenders, "watch_words": card.watchWords,
                "references": card.allReferences, "tracking_numbers": card.tracking ?? [], "kind": card.kind ?? "", "company": card.logoDomain ?? "",
                "items": (card.items ?? []).map { item -> [String: Any] in
                    var row: [String: Any] = ["name": item.name]
                    if let quantity = item.quantity { row["quantity"] = quantity }
                    if let price = item.price { row["price"] = price }
                    if let state = item.state { row["state"] = state }
                    return row
                }, "total": card.total ?? "",
                "blocks": blocks]
    }
}
