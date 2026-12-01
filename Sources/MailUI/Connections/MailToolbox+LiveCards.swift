import Foundation
import MailCore

/// Live cards on the calendar (docs/calendar.md, "Live cards"): things in the mail that happen
/// at a time but aren't meetings, drawn from blocks the assistant picks. Listing is reading;
/// putting a card on or taking it off needs "Allow changes", or a "Find on calendar" run.
enum LiveCardTools {
    static let names: Set<String> = ["list_calendar_cards", "put_card_on_calendar", "remove_calendar_card"]

    static func tools(allowChanges: Bool) -> [MCPTool] {
        var tools = [
            MCPTool(name: "list_calendar_cards",
                    description: "The live cards on Margin's calendar (deliveries, trips, bookings and the like, not meetings): key, title, when, whether finished, and the blocks they show. Check here before putting a card on, so an existing one is updated (same key) rather than doubled.",
                    inputSchema: #"{"type":"object","properties":{},"additionalProperties":false}"#),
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
                    existing one off with remove_calendar_card (when only some items of an order are cancelled, leave them off the card).
                    """,
                    inputSchema: #"""
                    {"type":"object","properties":{
                      "key":{"type":"string","description":"What it's about, stable across mails: sender plus order or booking number, like 'albert heijn order 4821'."},
                      "title":{"type":"string","description":"What it is, in two to four words, for the calendar grid: what's coming or happening, not who sends it (the company's logo shows that), like 'Photo albums & stickers', 'Groceries', 'Flight to Lisbon', 'Dentist check-up'. When the items share a kind, name it ('Photo albums & stickers', 'Stamp supplies'); when they're too mixed to sum up, the same as general_title ('Amazon delivery'), since 'Delivery' alone says nothing. No day or date: the card already sits on its day."},
                      "general_title":{"type":"string","description":"The same card named by who and what kind instead, in the mail's language, like 'Amazon delivery', 'KLM flight', 'Dentist appointment' (some people choose to see this). No day or date."},
                      "symbol":{"type":"string","enum":["shippingbox","box.truck","airplane","tram","car","bed.double","fork.knife","ticket","bag","cross.case","wrench.and.screwdriver","doc.text","creditcard","calendar","star"]},
                      "start":{"type":"string","description":"ISO 8601 with offset; a date alone (2026-12-01) for a whole day. The date or time the mail gives for the thing itself (delivery window, departure, booking), never when the mail was sent. When the mail gives none, don't put a card on."},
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
            MCPTool(name: "remove_calendar_card",
                    description: "Takes a live card off the calendar, by its key from list_calendar_cards.",
                    inputSchema: #"{"type":"object","properties":{"key":{"type":"string"}},"required":["key"],"additionalProperties":false}"#),
        ]
        return tools
    }
}

extension MailModel {
    func runLiveCardTool(_ name: String, _ arguments: [String: MCPValue]) async throws -> String? {
        switch name {
        case "list_calendar_cards":
            return json(liveCards.filter { $0.end > Date().addingTimeInterval(-7 * 86_400) }.map(Self.cardJSON))
        case "put_card_on_calendar":
            let ids = (arguments["conversation_ids"].flatMap { value -> [String]? in
                if case .array(let values) = value { values.compactMap(\.string) } else { nil }
            }) ?? []
            guard !ids.isEmpty else { throw MCPToolError("“conversation_ids” needs the conversations the card comes from.") }
            // Updating a card: its older mail may have been archived since, and its links were
            // checked against that mail when they were first put on.
            let existing = liveCards.first { LiveCard.normalized($0.key) == LiveCard.normalized(arguments["key"]?.string ?? "") }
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
                let result = LiveCardInput.merge(made.card, into: liveCards)
                if result.isStale { return "A card with that key already shows newer mail (\(result.kept.asOf.formatted())); nothing changed." }
                let replaced = LiveCardInput.superseded(by: result.kept, in: result.cards)
                saveLiveCards(result.cards.filter { card in !replaced.contains { $0.id == card.id } })
                var answer = "On the calendar: “\(result.kept.title)”, \(result.kept.start.formatted())."
                if !replaced.isEmpty { answer += " Took off the combined card " + replaced.map { "“\($0.title)”" }.joined(separator: ", ") + ": each arrival is its own card." }
                if !made.dropped.isEmpty { answer += " Left out links not found in the mail: " + made.dropped.joined(separator: ", ") }
                return answer
            } catch let problem as LiveCardInput.Problem {
                throw MCPToolError(problem.message)
            }
        case "remove_calendar_card":
            let key = LiveCard.normalized(arguments["key"]?.string ?? "")
            guard liveCards.contains(where: { LiveCard.normalized($0.key) == key }) else {
                throw MCPToolError("No card with that key. Use list_calendar_cards.")
            }
            saveLiveCards(liveCards.filter { LiveCard.normalized($0.key) != key })
            return "Removed."
        default:
            return nil
        }
    }

    static func cardJSON(_ card: LiveCard) -> [String: Any] {
        let blocks = (try? JSONEncoder().encode(card.blocks)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        return ["key": card.key, "title": card.title, "general_title": card.generalTitle ?? "", "start": ISO8601DateFormatter().string(from: card.start),
                "end": ISO8601DateFormatter().string(from: card.end), "all_day": card.isAllDay, "finished": card.isFinished,
                "conversation_ids": card.conversations, "watch_senders": card.watchSenders, "watch_words": card.watchWords,
                "blocks": blocks]
    }
}
