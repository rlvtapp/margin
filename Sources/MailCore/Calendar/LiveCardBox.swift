import Foundation

/// One box a shop sends, as its shipping mail lists it: Amazon packs several orders into one
/// box ("Out for delivery: ‘UGREEN USB C Charger…’ and 3 more items") and its mail lists every
/// item in it, but names only some of the orders. The items are what tie the box to the
/// order cards (`members`), so the calendar shows the box as one card (`LiveCardInput.boxed`).
/// Read by Margin from the mail itself, never by the assistant; kept as an event (`boxOrders`).
public struct LiveCardBox: Equatable, Sendable {
    /// The shop's id for the shipment ("T3Fq3V3K2"): a mail naming exactly one is about one box.
    public var shipment: String
    /// Every item in the box, as the mail writes it.
    public var items: [String]
    /// The order numbers the mail names, normalized: some of the box's, not always all.
    public var orders: Set<String>

    private static let shipmentID = try! NSRegularExpression(pattern: #"shipmentId(?:=|%3D)([A-Za-z0-9]{5,30})"#)
    /// "* UGREEN USB C Charger 65W, …" (or the name alone, in a plain text made from the HTML)
    /// on the line before "Quantity: 1", blank lines between or not.
    private static let item = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:\*[ \t]+)?(\S[^\r\n]*?)[ \t]*(?:\r?\n[ \t]*)+(?:Quantity|Qty|Aantal|Menge|Quantité|Cantidad|Quantità|Ilość|Antal|Miktar|Quantidade)[ \t]*:"#,
        options: [.caseInsensitive])

    public init(shipment: String, items: [String], orders: [String]) {
        (self.shipment, self.items) = (shipment, items)
        self.orders = Set(orders.map(LiveCard.normalized))
    }

    /// The box a shipping mail is about (its plain text, and its HTML, where the links are when
    /// the text was made from it), or nil when it isn't one: no items listed, or no single
    /// shipment (an order confirmation, a mail about several boxes).
    public static func read(text: String, html: String = "") -> LiveCardBox? {
        let range = NSRange(text.startIndex..., in: text)
        let both = text + "\n" + html
        let shipments = Set(shipmentID.matches(in: both, range: NSRange(both.startIndex..., in: both)).compactMap { match in
            Range(match.range(at: 1), in: both).map { String(both[$0]) }
        })
        guard shipments.count == 1, let shipment = shipments.first else { return nil }
        var items: [String] = []
        for match in item.matches(in: text, range: range) {
            guard let r = Range(match.range(at: 1), in: text) else { continue }
            let name = String(text[r])
            if !items.contains(name) { items.append(name) }
        }
        guard !items.isEmpty else { return nil }
        return LiveCardBox(shipment: shipment, items: items, orders: LiveCard.amazonOrders(in: both))
    }

    /// The same item, as the mail and a card write it: one the start of the other, cut short
    /// ("GLOBLELAND 4 Sheets Japanese Labe..." and the whole name). Long enough a start to tell
    /// two near-twins apart ("…Japanese Label…" and "…Japanese Transparent…").
    public static func isSameItem(_ a: String, _ b: String) -> Bool {
        func plain(_ name: String) -> String {
            var name = name.lowercased()
            for cut in ["...", "…"] where name.hasSuffix(cut) { name.removeLast(cut.count) }
            return name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let (x, y) = (plain(a), plain(b))
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        return short.count >= 8 && long.hasPrefix(short)
    }

    /// The shop's order cards that are this box: on the day of the orders it names, those with
    /// an item in it. Nil unless it's clear: a named order has a card, every card found holds
    /// only things in the box, and it's more than one card (one is a card already).
    public func members(in cards: [LiveCard], calendar: Calendar = .current) -> [LiveCard]? {
        let named = cards.filter { !Set($0.allReferences).isDisjoint(with: orders) && !($0.items ?? []).isEmpty }
        guard let shop = named.first.flatMap(LiveCardInput.company(of:)),
              named.allSatisfy({ LiveCardInput.company(of: $0) == shop }) else { return nil }
        let inBox = { (name: String) in items.contains { Self.isSameItem($0, name) } }
        var found: [[LiveCard]] = []
        for day in named.map(\.start) where !found.contains(where: { calendar.isDate($0[0].start, inSameDayAs: day) }) {
            let members = cards.filter { card in
                calendar.isDate(card.start, inSameDayAs: day) && LiveCardInput.company(of: card) == shop
                    && LiveCardInput.shopOfParcel(card) == nil && (card.items ?? []).contains { inBox($0.name) }
            }
            let namedThatDay = named.filter { calendar.isDate($0.start, inSameDayAs: day) }
            guard !members.isEmpty, members.allSatisfy({ ($0.items ?? []).allSatisfy { inBox($0.name) } }),
                  namedThatDay.allSatisfy({ card in members.contains { $0.id == card.id } }) else { continue }
            found.append(members)
        }
        guard found.count == 1, let members = found.first, members.count > 1 else { return nil }
        return members
    }

    /// The order numbers of its members, for the event (`LiveCardEvent.boxOrders`).
    public static func orders(of members: [LiveCard]) -> [String] {
        Array(Set(members.flatMap { Set($0.allReferences).subtracting($0.trackingNumbers) })).sorted()
    }
}

extension LiveCardInput {
    /// The cards of one box (`LiveCardBox`), each on the same day, as one: every item, the time
    /// and status of the furthest along, every order number and link.
    static func boxed(_ members: [LiveCard], calendar: Calendar = .current) -> LiveCard {
        var card = members.dropFirst().reduce(members[0]) { joined($0, $1, calendar: calendar) }
        // Items once each: a card for one order may have listed the box's other items too.
        var items: [LiveItem] = []
        for item in members.flatMap({ $0.items ?? [] }) where !items.contains(where: { LiveCardBox.isSameItem($0.name, item.name) }) {
            items.append(item)
        }
        card.items = items
        var rows: [LiveRow] = []
        var listTitle: String?
        for case .list(let title, let found) in members.flatMap(\.blocks) {
            listTitle = listTitle ?? title
            for row in found.map(itemRow) where !rows.contains(where: { LiveCardBox.isSameItem($0.label, row.label) }) { rows.append(row) }
        }
        // The furthest along says where the box is: its header and bar.
        let ahead = members.max { (progress(of: $0), $0.asOf) < (progress(of: $1), $1.asOf) } ?? card
        var blocks: [LiveBlock] = []
        for block in card.blocks {
            switch block {
            case .header(let title, _, _):
                let status = ahead.blocks.lazy.compactMap { b -> String? in if case .header(_, let s, _) = b { s } else { nil } }.first
                blocks.append(.header(title: title, status: status, subtitle: nil))
            case .progress:
                blocks.append(ahead.blocks.first { if case .progress = $0 { true } else { false } } ?? block)
            case .list:
                if !blocks.contains(where: { if case .list = $0 { true } else { false } }) {
                    blocks.append(.list(title: listTitle, rows: Array(rows.prefix(maxBlocks * 2))))
                }
            case .total:
                continue // each order's own; the box's isn't in the mail
            default:
                blocks.append(block)
            }
        }
        card.blocks = blocks
        LiveCardInput.withParcels(&card, [])
        card.total = nil
        // Every order's number, past the usual few: taking the card off or ticking it reaches each.
        var seen = Set<String>()
        card.references = members.flatMap { $0.references ?? [] }.filter { seen.insert(LiveCard.normalized($0)).inserted }
        card.isFinished = members.contains(where: \.isFinished)
        // The first order's title and how many more, counting the orders inside boxes already
        // joined ("Japanese label sheets +6" for two boxes of seven orders).
        let first = members[0].title.replacingOccurrences(of: #" \+\d+$"#, with: "", options: .regularExpression)
        let count = Set(members.flatMap { Set($0.allReferences).subtracting($0.trackingNumbers) }).count
        card.title = count > 1 ? "\(first) +\(count - 1)" : first
        return card
    }

    private static func progress(of card: LiveCard) -> Double {
        for case .progress(let steps, let current) in card.blocks where steps.count > 1 {
            return Double(current) / Double(steps.count - 1)
        }
        return card.isFinished ? 1 : 0
    }
}
