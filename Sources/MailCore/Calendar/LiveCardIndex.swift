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
            let names = ([card.logoDomain].compactMap { $0 } + card.watchSenders).map(LiveCard.normalized)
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
        var found = (references ?? []).map(Self.normalized).filter(Self.isReference)
        found += watchWords.map(Self.normalized).filter(Self.isReference)
        for case .header(let title, _, let subtitle) in blocks {
            found += Self.references(in: [title, subtitle ?? ""].joined(separator: " "))
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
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
}

/// Small changes to a card, made by Margin itself rather than by putting the whole card again:
/// a new status or stage, items cancelled, a new total or time, finished.
public enum LiveCardEdit {
    public static func apply(_ arguments: [String: MCPValue], to card: LiveCard, now: Date = Date()) throws -> (card: LiveCard, done: [String]) {
        var card = card
        var done: [String] = []
        if let status = LiveCardInput.clip(arguments["status"]?.string, 80) {
            guard let index = card.blocks.firstIndex(where: { if case .header = $0 { true } else { false } }),
                  case .header(let title, _, let subtitle) = card.blocks[index] else { throw LiveCardInput.Problem("The card has no header to put a status in.") }
            card.blocks[index] = .header(title: title, status: status, subtitle: subtitle)
            done.append("status")
        }
        if let current = arguments["progress"]?.int {
            guard let index = card.blocks.firstIndex(where: { if case .progress = $0 { true } else { false } }),
                  case .progress(let steps, _) = card.blocks[index] else { throw LiveCardInput.Problem("The card has no progress bar.") }
            card.blocks[index] = .progress(steps: steps, current: max(0, min(current, steps.count - 1)))
            done.append("progress")
        }
        let removing = (arguments["remove_items"]?.arrayValue ?? []).compactMap(\.string)
            .map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 3 }
        if !removing.isEmpty {
            var removed = 0
            func keep(_ row: LiveRow) -> Bool {
                let label = row.label.lowercased()
                let gone = removing.contains { label.contains($0) || $0.contains(label) }
                if gone { removed += 1 }
                return !gone
            }
            card.blocks = card.blocks.compactMap { block in
                switch block {
                case .list(let title, let rows): return .list(title: title, rows: rows.filter(keep))
                case .row(let row): return keep(row) ? block : nil
                default: return block
                }
            }
            guard removed > 0 else {
                let items = card.blocks.flatMap { block -> [String] in
                    switch block {
                    case .list(_, let rows): rows.map(\.label)
                    case .row(let row): [row.label]
                    default: []
                    }
                }
                throw LiveCardInput.Problem("No item on the card matches. Its items: " + items.joined(separator: "; "))
            }
            card.blocks.removeAll { if case .list(_, let rows) = $0 { rows.isEmpty } else { false } }
            done.append("removed \(removed) item\(removed == 1 ? "" : "s")")
        }
        if let total = LiveCardInput.clip(arguments["total"]?.string, 40) {
            guard let index = card.blocks.firstIndex(where: { if case .total = $0 { true } else { false } }),
                  case .total(let label, _) = card.blocks[index] else { throw LiveCardInput.Problem("The card has no total.") }
            card.blocks[index] = .total(label: label, value: total)
            done.append("total")
        }
        if let text = arguments["start"]?.string {
            guard let start = LiveCardInput.date(text) else { throw LiveCardInput.Problem("“start” must be an ISO 8601 date or date and time.") }
            let allDay = arguments["all_day"]?.bool ?? (text.count <= 10)
            let length = card.end.timeIntervalSince(card.start)
            var end = arguments["end"]?.string.flatMap(LiveCardInput.date)
                ?? (allDay ? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: start)) ?? start
                           : start.addingTimeInterval(card.isAllDay ? 3600 : length))
            if end <= start { end = start.addingTimeInterval(allDay ? 86_400 : 1800) }
            guard end.timeIntervalSince(start) <= LiveCardInput.maxSpan else { throw LiveCardInput.Problem("A card can cover two weeks at most.") }
            (card.start, card.end, card.isAllDay) = (start, end, allDay)
            done.append("time")
        }
        if let finished = arguments["finished"]?.bool {
            card.isFinished = finished
            done.append(finished ? "finished" : "not finished")
        }
        guard !done.isEmpty else { throw LiveCardInput.Problem("Nothing to change: give status, progress, remove_items, total, start or finished.") }
        card.updated = now
        card.asOf = max(card.asOf, now)
        return (card, done)
    }
}
