import Foundation

/// One thing on an order or booking, as data: what it is, how many, what it cost, where it is.
public struct LiveItem: Codable, Hashable, Sendable {
    public enum State: String, Codable, CaseIterable, Sendable {
        case ordered, dispatched, outForDelivery = "out_for_delivery", delivered, cancelled, returned
    }
    public var name: String
    public var quantity: Int?
    /// As the mail writes it ("€9.99").
    public var price: String?
    /// A `State` raw value, kept as text so a state added later doesn't break older apps.
    public var state: String?

    public init(name: String, quantity: Int? = nil, price: String? = nil, state: State? = nil) {
        (self.name, self.quantity, self.price, self.state) = (name, quantity, price, state?.rawValue)
    }

    /// The same item, as a shop names it from one mail to the next ("goldbuch 27723 Photo
    /// Album with C…" and "goldbuch photo album"): one name inside the other.
    public func isNamed(_ other: String) -> Bool { Self.name(name, matches: other) }

    /// Whether `query` names the item `label`: one inside the other, or every word of the
    /// query among the label's ("goldbuch photo album" for "goldbuch 27723 Photo Album with C…").
    public static func name(_ label: String, matches query: String) -> Bool {
        let label = label.lowercased(), query = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard query.count >= 3 else { return false }
        if label.contains(query) || query.contains(label.replacingOccurrences(of: "…", with: "")) { return true }
        func words(_ text: String) -> [String] { text.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let wanted = words(query), have = words(label)
        return !wanted.isEmpty && wanted.allSatisfy { word in have.contains { $0 == word || ($0.count >= 4 && word.hasPrefix($0)) } }
    }

    static func parse(_ value: MCPValue) -> LiveItem? {
        guard case .object(let f) = value, let name = LiveCardInput.clip(f["name"]?.string, LiveCardInput.maxText) else { return nil }
        var item = LiveItem(name: name, quantity: f["quantity"]?.int, price: LiveCardInput.clip(f["price"]?.string, 40))
        item.state = f["state"]?.string.flatMap(State.init(rawValue:))?.rawValue
        return item
    }
}

/// What the assistant (or an AI app) made of one mail, kept for good: the card it put on, a
/// change to one, or one taken off; or what the person did themselves (`byYou`: took one off,
/// ticked one off). Cards are never changed directly; they're what these events
/// come to when applied in the order the mail was sent (`LiveCardLedger.project`), so a mail
/// found late lands in its place, and the calendar can be made again at any time without asking
/// a model. Nothing here is deleted: reading a mail again replaces its events (`replacedBy`)
/// and keeps the old ones.
public struct LiveCardEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Action: String, Codable, Sendable { case put, edit, remove }

    public var id: String
    public var action: Action
    /// The order things happened in: the newest mail the event comes from.
    public var mailDate: Date
    /// When saved; among events from mail sent at the same moment, the earlier saved goes first.
    public var sequence: Int
    public var parsedAt: Date
    /// The card it's about (its key), for edit and remove; put's is in `card`.
    public var target: String?
    public var conversations: [String]
    /// The messages it was read from: a mail with events is never sent to a model again unless asked.
    public var messages: [String]
    public var references: [String]
    /// Exactly what the model sent, untouched, including fields Margin doesn't use (yet).
    public var input: MCPValue
    /// put: the card as made then, its links checked against the mail and its company read
    /// from the senders, which a replay can't do again without the mail.
    public var card: LiveCard?
    /// "Claude Code", "an AI app", "you".
    public var by: String?
    /// Who `by` is when the person did it themselves: took a card off, or marked it done.
    public static let byYou = "you"
    /// Done by the person, not read from mail.
    public var isByYou: Bool { by == Self.byYou }
    /// The person's own "delivered" (or "not delivered"), when this is one: it stands over mail.
    public var marksDone: Bool? {
        guard isByYou, action == .edit else { return nil }
        return LiveCardLedger.fields(input)["finished"]?.bool
    }
    /// The person's "these aren't the same parcel", when this is one: a guessed join undone.
    public var apart: LiveCardApart? {
        guard isByYou, action == .edit else { return nil }
        return LiveCardApart(LiveCardLedger.fields(input))
    }
    /// The orders Margin found in one box (`LiveCardBox`), when this is that: shown as one card.
    public var boxOrders: Set<String>? {
        guard action == .edit, let orders = LiveCardLedger.fields(input)["box"]?.arrayValue else { return nil }
        let numbers = Set(orders.compactMap(\.string).map(LiveCard.normalized).filter { !$0.isEmpty })
        return numbers.count > 1 ? numbers : nil
    }
    /// Who reads boxes from the shop's mail.
    public static let byMargin = "Margin"
    /// The person's own change that isn't to any one card (kept apart, or joined again).
    var isAboutJoining: Bool {
        isByYou && action == .edit && LiveCardLedger.fields(input)["apart"] != nil
    }
    /// The run it came from: events of one run never replace each other.
    public var run: String?
    /// `LiveCard.currentFormat` when it was made.
    public var instructions: Int
    /// A later reading of the same mail that took its place.
    public var replacedBy: String?

    public init(action: Action, mailDate: Date, sequence: Int, parsedAt: Date = Date(), target: String? = nil,
                conversations: [String], messages: [String], references: [String] = [], input: MCPValue,
                card: LiveCard? = nil, by: String? = nil, run: String? = nil) {
        id = UUID().uuidString
        (self.action, self.mailDate, self.sequence, self.parsedAt, self.target) = (action, mailDate, sequence, parsedAt, target)
        (self.conversations, self.messages, self.references, self.input, self.card) = (conversations, messages, references, input, card)
        (self.by, self.run) = (by, run)
        instructions = LiveCard.currentFormat
    }
}

/// Reads one event, or nothing when it can't (a newer version's), so one doesn't sink the rest.
public struct LossyLiveCardEvent: Decodable {
    public let event: LiveCardEvent?
    public init(from decoder: Decoder) throws { event = try? LiveCardEvent(from: decoder) }
}

/// The cards the events come to, and how an order changed over time.
public enum LiveCardLedger {
    /// The events that count, in the order they happened.
    public static func ordered(_ events: [LiveCardEvent]) -> [LiveCardEvent] {
        events.filter { $0.replacedBy == nil }.sorted { ($0.mailDate, $0.sequence) < ($1.mailDate, $1.sequence) }
    }

    /// Every card, from nothing: each event applied in order. One that no longer fits (an
    /// item already gone, a card already taken off) is passed over.
    ///
    /// A card the person marked done themselves (DHL said so over WhatsApp) stays done whatever
    /// mail comes after, until they say it isn't: their mark is applied again after each change.
    public static func project(_ events: [LiveCardEvent], calendar: Calendar = .current) -> [LiveCard] {
        var cards: [LiveCard] = []
        // Card id → the person's own mark, applied again after later mail changes the card.
        var marks: [String: [String: MCPValue]] = [:]
        func remark(_ index: Int) {
            // Its own mark, or one on another company's card for the same parcel (a carrier's
            // first mail after the person marked the shop's card).
            let parcels = Set(cards[index].trackingNumbers)
            let marked = marks[cards[index].id] ?? (parcels.isEmpty ? nil : cards.first {
                marks[$0.id] != nil && !parcels.isDisjoint(with: $0.trackingNumbers)
            }.flatMap { marks[$0.id] })
            guard let mark = marked,
                  var card = try? LiveCardEdit.apply(mark, to: cards[index], now: cards[index].asOf, strict: false).card else { return }
            card.updated = cards[index].updated
            marks[card.id] = mark
            cards[index] = card
        }
        var apart: [LiveCardApart] = []
        var boxes: [Set<String>] = []
        for event in ordered(events) {
            if event.isAboutJoining {
                if let pair = event.apart { apart.append(pair) }
                continue
            }
            if let box = event.boxOrders {
                if !boxes.contains(box) { boxes.append(box) }
                continue
            }
            switch event.action {
            case .put:
                guard var card = event.card else { continue }
                card.placeInWindow(calendar: calendar)
                let result = LiveCardInput.merge(card, into: cards)
                let replaced = LiveCardInput.superseded(by: result.kept, in: result.cards)
                cards = result.cards.filter { kept in !replaced.contains { $0.id == kept.id } }
                if let index = cards.firstIndex(where: { $0.id == result.kept.id }) { remark(index) }
            case .edit:
                guard let index = target(of: event, in: cards, calendar: calendar) else { continue }
                // The person's own mark is about the parcel: every company's card for it.
                var parcels = Set(cards[index].trackingNumbers)
                // And a parcel guessed onto the card they saw (its numbers are among the event's).
                if event.isByYou { parcels.formUnion(cards.flatMap(\.trackingNumbers).filter(event.references.contains)) }
                let indices = event.isByYou
                    ? cards.indices.filter { $0 == index || !parcels.isDisjoint(with: cards[$0].trackingNumbers)
                        || inSameBox(cards[$0], as: cards[index], references: event.references, calendar: calendar) }
                    : [index]
                for index in indices {
                    // What still fits is applied: an item already gone doesn't stop a new status.
                    // The person's own mark isn't mail: the card's newest mail (`asOf`) stays, so
                    // mail that comes while it's marked still reaches it once it's unmarked.
                    let now = event.isByYou ? cards[index].asOf : event.mailDate
                    guard var card = try? LiveCardEdit.apply(fields(event.input), to: cards[index], now: now, strict: false).card else { continue }
                    if event.isByYou { card.updated = event.mailDate }
                    for id in event.conversations where !card.conversations.contains(id) && card.conversations.count < 10 { card.conversations.append(id) }
                    card.placeInWindow(calendar: calendar)
                    cards[index] = card
                    switch event.marksDone {
                    case true?: marks[card.id] = fields(event.input)
                    case false?: marks[card.id] = nil
                    case nil: remark(index)
                    }
                }
            case .remove:
                guard let index = target(of: event, in: cards, calendar: calendar) else { continue }
                // The parcel goes with it: a carrier's card for an order taken off isn't coming either.
                // The person took off the card they saw: with a guessed parcel on it, that too
                // (its numbers are among the event's).
                var parcels = Set(cards[index].trackingNumbers)
                if event.isByYou { parcels.formUnion(cards.flatMap(\.trackingNumbers).filter(event.references.contains)) }
                let target = cards[index]
                cards.removeAll { $0.id == target.id || !parcels.isDisjoint(with: $0.trackingNumbers)
                    || (event.isByYou && inSameBox($0, as: target, references: event.references, calendar: calendar)) }
            }
        }
        // Each company's card moved on by its own mail; one parcel shows as one card.
        return LiveCardInput.joinedParcels(cards, boxes: boxes, apart: apart, calendar: calendar).sorted { $0.start < $1.start }
    }

    /// An order's or booking's events, oldest first: how it changed, mail by mail.
    public static func history(of reference: String, in events: [LiveCardEvent]) -> [LiveCardEvent] {
        let wanted = LiveCard.normalized(reference)
        return ordered(events).filter { event in
            event.references.contains(wanted) || (event.card?.allReferences.contains(wanted) ?? false)
        }
    }

    /// Messages already read into events: these never go to a model again unless asked.
    public static func readMessages(_ events: [LiveCardEvent]) -> Set<String> {
        Set(events.flatMap(\.messages))
    }

    /// A new reading of mail that was read before (a rebuild, or Find asked again) takes the
    /// place of the earlier one about the same card, from another run. The old ones are kept,
    /// marked, never deleted.
    ///
    /// A put is the whole card from the mail it read, so it replaces an earlier put of the same
    /// card read from no more mail, and keeps that card's id (an open card stays open, and what
    /// this Mac noted on it stays). An edit or a removal is one change, so it replaces only one
    /// from exactly the same mail; changes from other mail, or from the same run, all count.
    public static func adding(_ event: LiveCardEvent, to events: [LiveCardEvent], calendar: Calendar = .current) -> [LiveCardEvent] {
        var events = events
        var event = event
        let read = Set(event.messages)
        if !read.isEmpty, let run = event.run {
            for index in events.indices where events[index].replacedBy == nil && events[index].action == event.action && events[index].run != run {
                let old = events[index]
                let same: Bool = switch event.action {
                case .put:
                    Set(old.messages).isSubset(of: read)
                        && (old.card.map { mine in event.card.map { mine.isSameThing(as: $0, calendar: calendar) } ?? false } ?? false)
                case .edit, .remove:
                    Set(old.messages) == read && old.target.map(LiveCard.normalized) == event.target.map(LiveCard.normalized)
                }
                guard same else { continue }
                events[index].replacedBy = event.id
                if event.action == .put, let id = old.card?.id { event.card?.id = id }
            }
        }
        events.append(event)
        return events
    }

    /// Cards made before there were events: each becomes the event that made it, dated by its
    /// newest mail, so nothing is lost and nothing has to be read again.
    public static func events(from cards: [LiveCard]) -> [LiveCardEvent] {
        cards.sorted { $0.asOf < $1.asOf }.enumerated().map { number, card in
            LiveCardEvent(action: .put, mailDate: card.asOf, sequence: number, parsedAt: card.updated,
                          conversations: card.conversations, messages: [], references: card.allReferences,
                          input: .null, card: card, by: nil)
        }
    }

    /// Another order of the box the person saw as one card (its order numbers are among the
    /// event's), on that card's day: not the order's other days.
    private static func inSameBox(_ card: LiveCard, as target: LiveCard, references: [String], calendar: Calendar) -> Bool {
        card.id != target.id && calendar.isDate(card.start, inSameDayAs: target.start) && card.trackingNumbers.isEmpty
            && !Set(card.allReferences).isDisjoint(with: references)
            && LiveCardInput.company(of: card) != nil && LiveCardInput.company(of: card) == LiveCardInput.company(of: target)
    }

    static func target(of event: LiveCardEvent, in cards: [LiveCard], calendar: Calendar) -> Int? {
        if let key = event.target.map(LiveCard.normalized), let index = cards.firstIndex(where: { LiveCard.normalized($0.key) == key }) {
            return index
        }
        // The card's key changed since (made again under another one): its order number and day.
        let input = fields(event.input)
        guard let reference = input["reference"]?.string ?? event.references.first else { return nil }
        let day = input["day"]?.string.flatMap(LiveCardInput.date)
        let found = cards.indices.filter { index in
            cards[index].has(reference: reference) && (day.map { calendar.isDate(cards[index].start, inSameDayAs: $0) } ?? true)
        }
        return found.count == 1 ? found[0] : nil
    }

    public static func fields(_ value: MCPValue) -> [String: MCPValue] {
        if case .object(let fields) = value { fields } else { [:] }
    }
}

extension MCPValue: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode([MCPValue].self) { self = .array(value) }
        else { self = .object(try c.decode([String: MCPValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .bool(let value): try c.encode(value)
        case .null: try c.encodeNil()
        case .array(let values): try c.encode(values)
        case .object(let values): try c.encode(values)
        }
    }
}
