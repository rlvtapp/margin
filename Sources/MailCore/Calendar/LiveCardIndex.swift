import Foundation

/// What a live card is, for finding it again. Kept apart from `symbol`, which is only how it looks.
public enum LiveCardKind: String, CaseIterable, Sendable {
    case delivery, pickup, flight, train, stay, table, appointment, ticket, rental, other
}

/// Finds live cards by what they are about, inside Margin: an order or booking number, the
/// company, the kind, a stretch of days. New mail, cancellations and the assistant's edits go
/// through it, so they reach exactly the cards they're about.
public struct LiveCardQuery: Sendable {
    public var reference: String?
    public var company: String?
    public var kind: LiveCardKind?
    public var from: Date?
    public var to: Date?
    public var includesFinished = true

    public init(reference: String? = nil, company: String? = nil, kind: LiveCardKind? = nil,
                from: Date? = nil, to: Date? = nil, includesFinished: Bool = true) {
        (self.reference, self.company, self.kind, self.from, self.to, self.includesFinished) = (reference, company, kind, from, to, includesFinished)
    }

    public func matches(_ card: LiveCard) -> Bool {
        if let reference, !card.has(reference: reference) { return false }
        if let company {
            let wanted = LiveCard.normalized(company)
            // The header names who it's from too: a carrier's card for an Apple parcel says "Apple".
            let headers = card.blocks.compactMap { block -> String? in if case .header(let title, _, _) = block { title } else { nil } }
            let names = ([card.logoDomain].compactMap { $0 } + card.watchSenders + headers).map(LiveCard.normalized).filter { !$0.isEmpty }
            guard !wanted.isEmpty, names.contains(where: { $0.contains(wanted) || wanted.contains($0) }) else { return false }
        }
        if let kind, card.kind != kind.rawValue { return false }
        if let from, card.end <= from { return false }
        if let to, card.start >= to { return false }
        if !includesFinished, card.isFinished { return false }
        return true
    }
}

extension Array where Element == LiveCard {
    public func matching(_ query: LiveCardQuery) -> [LiveCard] { filter(query.matches) }
}

extension LiveCard {
    /// Every order, booking or tracking number the card is known by, normalized: the ones it was
    /// given, and on older cards the ones among its watched words or in its header ("Order 406-…").
    public var allReferences: [String] {
        var found = ((references ?? []) + (tracking ?? [])).map(Self.normalized).filter(Self.isReference)
        found += watchWords.map(Self.normalized).filter(Self.isReference)
        for case .header(let title, _, let subtitle) in blocks {
            found += Self.references(in: [title, subtitle ?? ""].joined(separator: " "))
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
    }

    /// The parcels it is, normalized.
    public var trackingNumbers: [String] {
        (tracking ?? []).map(Self.normalized).filter(Self.isReference)
    }

    public func has(reference: String) -> Bool {
        let wanted = Self.normalized(reference)
        return !wanted.isEmpty && allReferences.contains(wanted)
    }

    private static let amazonOrder = try! NSRegularExpression(pattern: #"(?<!\d)\d{3}-\d{7}-\d{7}(?!\d)"#)
    /// A number after a word that says what it is, in the languages Margin speaks most:
    /// "Order # 402-…", "Bestelnummer: 12345", "Booking code ABC12D", "PNR X7Y8Z9".
    private static let labelled = try! NSRegularExpression(
        pattern: #"(?:order|bestelling|bestelnummer|ordernummer|bestellnummer|bestellung|commande|pedido|ordine|zamówienie|sipariş|booking|boeking|boekingscode|buchung|buchungsnummer|reservation|reservering|reserveringsnummer|réservation|reserva|prenotazione|confirmation|bevestiging|pnr|tracking|track\s*&\s*trace|zendingnummer|sendungsnummer)\s*(?:number|nummer|nr\.?|no\.?|n°|nº|#|code|id)?\s*[:#.]?\s*([A-Z0-9][A-Z0-9-]{3,30}[A-Z0-9])"#,
        options: [.caseInsensitive])

    /// Order, booking and tracking numbers in a piece of text, normalized (`normalized`).
    public static func references(in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        var found: [String] = []
        for regex in [amazonOrder, labelled] {
            for match in regex.matches(in: text, range: range) {
                let group = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
                guard let r = Range(group, in: text) else { continue }
                let value = normalized(String(text[r]))
                if isReference(value), !found.contains(value) { found.append(value) }
            }
        }
        return found
    }

    private static let webLink = try! NSRegularExpression(pattern: #"https?(?::|%3A)[^\s"'<>]+"#, options: [.caseInsensitive])

    /// Amazon order numbers a mail names, as written: in its words, or inside its links even
    /// when they're wrapped in another company's click tracker
    /// (`…/CL0/https:%2F%2Fwww.amazon.nl%2Fgp%2Fr.html%3F…orderId%253D402-…`), so a carrier's
    /// mail that links to the Amazon order says which order its parcel is.
    public static func amazonOrders(in source: String) -> [String] {
        var texts = [source]
        let range = NSRange(source.startIndex..., in: source)
        for match in webLink.matches(in: source, range: range) {
            guard let r = Range(match.range, in: source) else { continue }
            var link = String(source[r]).replacingOccurrences(of: "&amp;", with: "&")
            for _ in 0..<3 {
                guard let decoded = link.removingPercentEncoding, decoded != link else { break }
                link = decoded
                texts.append(link)
            }
        }
        var found: [String] = []
        for text in texts {
            let range = NSRange(text.startIndex..., in: text)
            for match in amazonOrder.matches(in: text, range: range) {
                guard let r = Range(match.range, in: text) else { continue }
                let number = String(text[r])
                if !found.contains(where: { normalized($0) == normalized(number) }) { found.append(number) }
            }
        }
        return found
    }

    static func isAmazonOrder(_ number: String) -> Bool {
        let digits = normalized(number)
        return digits.count == 17 && digits.allSatisfy(\.isNumber)
    }
}

/// Small changes to a card, made by Margin itself rather than by putting the whole card again:
/// a new status or stage, items cancelled or moving on, a new total or time, finished.
public enum LiveCardEdit {
    typealias Step = @Sendable (inout LiveCard, [String: MCPValue]) throws -> String?

    /// `strict`, as the tool calls it: anything that doesn't fit the card is an error, said back
    /// to the model. Not strict, as a replay applies it: the parts that fit are applied, the rest
    /// passed over.
    public static func apply(_ arguments: [String: MCPValue], to card: LiveCard, now: Date = Date(),
                             strict: Bool = true) throws -> (card: LiveCard, done: [String]) {
        var card = card
        var done: [String] = []
        for step in steps {
            var changed = card
            do {
                if let what = try step(&changed, arguments) {
                    card = changed
                    done.append(what)
                }
            } catch where !strict {}
        }
        guard !done.isEmpty else {
            if strict { throw LiveCardInput.Problem("Nothing to change: give status, progress, remove_items, items, total, start, finished or tracking_numbers.") }
            return (card, [])
        }
        card.updated = now
        card.asOf = max(card.asOf, now)
        if done.contains("time") { card.timeAsOf = max(card.timeAsOf ?? now, now) }
        return (card, done)
    }

    static let steps: [Step] = [status, progress, removeItems, total, time, items, finished, tracking]

    /// Parcel numbers added: from the shop's dispatch mail or the carrier's own.
    static func tracking(_ card: inout LiveCard, _ arguments: [String: MCPValue]) throws -> String? {
        let given = LiveCardInput.numbers(arguments["tracking_numbers"])
        let known = Set(card.trackingNumbers)
        let new = given.filter { !known.contains(LiveCard.normalized($0)) }
        guard !new.isEmpty else { return nil }
        card.tracking = Array(((card.tracking ?? []) + new).prefix(LiveCardInput.maxNumbers))
        return "tracking number"
    }

    static func status(_ card: inout LiveCard, _ arguments: [String: MCPValue]) throws -> String? {
        guard let status = LiveCardInput.clip(arguments["status"]?.string, 80) else { return nil }
        guard let index = card.blocks.firstIndex(where: { if case .header = $0 { true } else { false } }),
              case .header(let title, _, let subtitle) = card.blocks[index] else { throw LiveCardInput.Problem("The card has no header to put a status in.") }
        card.blocks[index] = .header(title: title, status: status, subtitle: subtitle)
        return "status"
    }

    static func progress(_ card: inout LiveCard, _ arguments: [String: MCPValue]) throws -> String? {
        guard let current = arguments["progress"]?.int else { return nil }
        guard let index = card.blocks.firstIndex(where: { if case .progress = $0 { true } else { false } }),
              case .progress(let steps, _) = card.blocks[index] else { throw LiveCardInput.Problem("The card has no progress bar.") }
        card.blocks[index] = .progress(steps: steps, current: max(0, min(current, steps.count - 1)))
        return "progress"
    }

    static func removeItems(_ card: inout LiveCard, _ arguments: [String: MCPValue]) throws -> String? {
        let removing = (arguments["remove_items"]?.arrayValue ?? []).compactMap(\.string)
            .map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 3 }
        guard !removing.isEmpty else { return nil }
        var removed = 0
        func keep(_ row: LiveRow) -> Bool {
            let gone = removing.contains { LiveItem.name(row.label, matches: $0) }
            if gone { removed += 1 }
            return !gone
        }
        let labels = card.blocks.flatMap { block -> [String] in
            switch block {
            case .list(_, let rows): rows.map(\.label)
            case .row(let row): [row.label]
            default: []
            }
        }
        card.blocks = card.blocks.compactMap { block in
            switch block {
            case .list(let title, let rows): .list(title: title, rows: rows.filter(keep))
            case .row(let row): keep(row) ? block : nil
            default: block
            }
        }
        // The data keeps them, marked cancelled: what was ordered doesn't change.
        var marked = 0
        if var items = card.items {
            for index in items.indices where items[index].state != LiveItem.State.cancelled.rawValue && removing.contains(where: items[index].isNamed) {
                items[index].state = LiveItem.State.cancelled.rawValue
                marked += 1
            }
            card.items = items
        }
        guard removed > 0 || marked > 0 else {
            throw LiveCardInput.Problem("No item on the card matches. Its items: " + labels.joined(separator: "; "))
        }
        card.blocks.removeAll { if case .list(_, let rows) = $0 { rows.isEmpty } else { false } }
        let count = max(removed, marked)
        return "removed \(count) item\(count == 1 ? "" : "s")"
    }

    static func total(_ card: inout LiveCard, _ arguments: [String: MCPValue]) throws -> String? {
        guard let total = LiveCardInput.clip(arguments["total"]?.string, 40) else { return nil }
        guard let index = card.blocks.firstIndex(where: { if case .total = $0 { true } else { false } }),
              case .total(let label, _) = card.blocks[index] else { throw LiveCardInput.Problem("The card has no total.") }
        card.blocks[index] = .total(label: label, value: total)
        card.total = total
        return "total"
    }

    static func time(_ card: inout LiveCard, _ arguments: [String: MCPValue]) throws -> String? {
        guard let text = arguments["start"]?.string else { return nil }
        guard let start = LiveCardInput.date(text) else { throw LiveCardInput.Problem("“start” must be an ISO 8601 date or date and time.") }
        let allDay = arguments["all_day"]?.bool ?? (text.count <= 10)
        let length = card.end.timeIntervalSince(card.start)
        var end = arguments["end"]?.string.flatMap(LiveCardInput.date)
            ?? (allDay ? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: start)) ?? start
                       : start.addingTimeInterval(card.isAllDay ? 3600 : length))
        if end <= start { end = start.addingTimeInterval(allDay ? 86_400 : 1800) }
        guard end.timeIntervalSince(start) <= LiveCardInput.maxSpan else { throw LiveCardInput.Problem("A card can cover two weeks at most.") }
        (card.start, card.end, card.isAllDay) = (start, end, allDay)
        return "time"
    }

    /// Items moving on by themselves: one dispatched, another delivered, a quantity changed.
    static func items(_ card: inout LiveCard, _ arguments: [String: MCPValue]) throws -> String? {
        let changes = (arguments["items"]?.arrayValue ?? []).compactMap(LiveItem.parse)
        guard !changes.isEmpty else { return nil }
        var items = card.items ?? []
        for change in changes {
            if let index = items.firstIndex(where: { $0.isNamed(change.name) }) {
                items[index].state = change.state ?? items[index].state
                items[index].quantity = change.quantity ?? items[index].quantity
                items[index].price = change.price ?? items[index].price
            } else {
                items.append(change)
            }
        }
        card.items = items
        return "items"
    }

    static func finished(_ card: inout LiveCard, _ arguments: [String: MCPValue]) throws -> String? {
        guard let finished = arguments["finished"]?.bool else { return nil }
        card.isFinished = finished
        return finished ? "finished" : "not finished"
    }
}
