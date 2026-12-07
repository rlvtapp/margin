import Foundation

/// One parcel told about by two companies: the shop ("Apple has dispatched your order", the
/// items, the total) and whoever delivers it ("DHL: tomorrow 10:00–12:00"). Each company's mail
/// moves its own card on as the events are applied, and the cards that turn out to be the same
/// parcel (a tracking number both name) show as one, joined at the end. So it comes out the
/// same whichever mail was read first or found later, and newer mail from one company never
/// wipes what the other said (docs/calendar.md, "Parcels and carriers").
extension LiveCardInput {
    /// Two cards from different companies' mail: they add up rather than one replacing the
    /// other, so a carrier's few lines never wipe the shop's items.
    static func fromOtherSources(_ a: LiveCard, _ b: LiveCard) -> Bool {
        guard Set(a.conversations).isDisjoint(with: b.conversations) else { return false }
        // Without a company to tell them apart (free mail, a sender with no domain of its own),
        // other mail under another key is another source: kept beside, never written over.
        guard let one = a.logoDomain.map(brand), let two = b.logoDomain.map(brand) else {
            return LiveCard.normalized(a.key) != LiveCard.normalized(b.key)
        }
        // amazon.nl and amazon.com are the same shop.
        return LiveCard.normalized(one) != LiveCard.normalized(two)
    }

    /// One card from two. What it is (title, items, total, header, logo) comes from the fuller
    /// one, the shop's; when it is from the mail that set it last; how far along (status,
    /// progress, finished) from the newer mail; links, numbers and mail from both. `a` is the card that was on the calendar
    /// first: its id stays, so an open card stays open. The key is the fuller card's, so changes
    /// to what was ordered go to the card that has it.
    static func joined(_ a: LiveCard, _ b: LiveCard, calendar: Calendar = .current) -> LiveCard {
        let aIsBase = richness(a) >= richness(b)
        let (base, other) = aIsBase ? (a, b) : (b, a)
        let newerIsA = a.asOf >= b.asOf
        let newer = newerIsA ? a : b
        var card = base
        card.id = a.id

        // When: from the mail that set it last, not just the newest mail (a status alone doesn't
        // move it); a day that mail only knows keeps the other's window on that same day.
        let aTimeIsNewer = (a.timeAsOf ?? a.asOf) >= (b.timeAsOf ?? b.asOf)
        let (later, earlier) = aTimeIsNewer ? (a, b) : (b, a)
        let keepsWindow = later.isAllDay && !earlier.isAllDay && calendar.isDate(later.start, inSameDayAs: earlier.start)
        let when = keepsWindow ? earlier : later
        (card.start, card.end, card.isAllDay, card.timeAsOf) = (when.start, when.end, when.isAllDay, later.timeAsOf)
        card.isFinished = a.isFinished || b.isFinished

        if newerIsA != aIsBase {
            card.blocks = movedOn(base.blocks, by: newer.blocks, finished: newer.isFinished)
        }
        let links = Set(card.blocks.compactMap { block -> URL? in if case .link(_, let url) = block { url } else { nil } })
        for case .link(let label, let url) in other.blocks where !links.contains(url) && card.blocks.count < maxBlocks {
            card.blocks.append(.link(label: label, url: url))
        }

        card.references = union(base.references, other.references)
        card.tracking = union(base.tracking, other.tracking)
        card.conversations = Array(Set(a.conversations + b.conversations)).sorted()
        // Not the carrier's senders: every other parcel it delivers would come to this card.
        card.watchWords = base.watchWords.isEmpty ? other.watchWords : base.watchWords
        card.logoDomain = base.logoDomain ?? other.logoDomain
        card.generalTitle = base.generalTitle ?? other.generalTitle
        card.kind = base.kind ?? other.kind
        card.items = base.items ?? other.items
        card.total = base.total ?? other.total
        card.asOf = max(a.asOf, b.asOf)
        card.updated = max(a.updated, b.updated)
        card.checkedUntil = a.checkedUntil
        card.format = max(a.format ?? 0, b.format ?? 0)
        return card
    }

    /// The cards as the calendar shows them: those that are the same thing, through any chain
    /// (the shop's order card, its dispatch adding a parcel number, the carrier's card for that
    /// parcel), as one, in the order they were first put on.
    ///
    /// Then a guess, where no number joins them: a carrier's parcel from a shop (DHL's card
    /// whose header says "Amazon") and that shop's order on the same day, when that day has
    /// exactly one of each. Amazon's mail never names the carrier's code and DHL's never names
    /// the order, so this is all there is to go on; with two orders or two parcels on the day
    /// nothing is guessed. The card says it was a guess (`guessedParcels`), and pairs the person
    /// took apart (`apart`) stay apart.
    ///
    /// Before guessing, the orders a shop sent in one box (`boxes`, read from its shipping mail
    /// by Margin, `LiveCardBox`) show as one card on their day, so the guess counts boxes.
    public static func joinedParcels(_ cards: [LiveCard], boxes: [Set<String>] = [], apart: [LiveCardApart] = [],
                                     calendar: Calendar = .current) -> [LiveCard] {
        guessed(inBoxes(sureParcels(cards, calendar: calendar), boxes: boxes, calendar: calendar), apart: apart, calendar: calendar)
    }

    /// Each box's cards on one day as one card, where it's put first.
    private static func inBoxes(_ cards: [LiveCard], boxes: [Set<String>], calendar: Calendar) -> [LiveCard] {
        guard !boxes.isEmpty else { return cards }
        var shown = cards
        var gone = Set<Int>()
        for box in boxes {
            let inBox = shown.indices.filter { !gone.contains($0) && !orderNumbers(shown[$0]).isDisjoint(with: box) && shopOfParcel(shown[$0]) == nil }
            var days: [[Int]] = []
            for index in inBox {
                if let day = days.firstIndex(where: { calendar.isDate(shown[$0[0]].start, inSameDayAs: shown[index].start) }) {
                    days[day].append(index)
                } else {
                    days.append([index])
                }
            }
            for members in days where members.count > 1 {
                shown[members[0]] = boxed(members.map { shown[$0] }, calendar: calendar)
                gone.formUnion(members.dropFirst())
            }
        }
        return shown.indices.filter { !gone.contains($0) }.map { shown[$0] }
    }

    private static func sureParcels(_ cards: [LiveCard], calendar: Calendar) -> [LiveCard] {
        var used = Set<Int>()
        var shown: [LiveCard] = []
        for start in cards.indices where !used.contains(start) {
            var group = [start]
            used.insert(start)
            var next = 0
            while next < group.count {
                let card = cards[group[next]]
                for other in cards.indices where !used.contains(other) && cards[other].isSameThing(as: card, calendar: calendar) {
                    group.append(other)
                    used.insert(other)
                }
                next += 1
            }
            shown.append(group.sorted().dropFirst().reduce(cards[start]) { joined($0, cards[$1], calendar: calendar) })
        }
        return shown
    }

    /// Each day's parcels from a shop joined to that shop's orders (boxes) of the day, when
    /// there are as many of one as the other: one and one is that parcel; two boxes and two
    /// parcels from one carrier are both on its van, which box is which code unknown, so they
    /// show as one card in the carrier's window.
    private static func guessed(_ cards: [LiveCard], apart: [LiveCardApart], calendar: Calendar) -> [LiveCard] {
        // Carriers' cards by the shop their header names, and shops' cards by their company.
        let parcels = cards.indices.compactMap { index in shopOfParcel(cards[index]).map { (index, $0) } }
        guard !parcels.isEmpty else { return cards }
        var shown = cards
        var gone = Set<Int>()
        var done = Set<Int>()
        for (first, shop) in parcels where !done.contains(first) {
            let day = cards[first].start
            let sameDay = { (index: Int) in calendar.isDate(cards[index].start, inSameDayAs: day) }
            let found = parcels.filter { $0.1 == shop && sameDay($0.0) }.map(\.0)
            done.formUnion(found)
            let orders = cards.indices.filter { sameDay($0) && company(of: cards[$0]) == shop }
            guard found.count == orders.count else { continue }
            let (o, p) = (orders.map { cards[$0] }, found.map { cards[$0] })
            // Each an order without its own parcel yet, each parcel without an order, one carrier.
            guard o.allSatisfy({ $0.trackingNumbers.isEmpty && !orderNumbers($0).isEmpty }),
                  p.allSatisfy({ orderNumbers($0).isEmpty }),
                  Set(p.map { company(of: $0) }).count == 1,
                  Set(o.flatMap(\.conversations)).isDisjoint(with: p.flatMap(\.conversations)),
                  !apart.contains(where: { pair in o.contains { order in p.contains { pair.covers(order: order, parcel: $0) } } })
            else { continue }
            // The shop's boxes as one, then the carrier's parcels on it; the one put on first
            // keeps its place and id.
            let all = (orders + found).sorted()
            var card = o.count > 1 ? boxed(o, calendar: calendar) : o[0]
            if o.count > 1 { inPackages(&card, o) }
            for parcel in p { card = joined(card, parcel, calendar: calendar) }
            if let firstCard = all.first, cards[firstCard].id != card.id { card.id = cards[firstCard].id }
            card.guessedParcels = p.flatMap { $0.tracking ?? [] }
            // The carrier's window is what the van does; the shop's ("6 pm–10 pm") is wider.
            if let van = p.first(where: { !$0.isAllDay }) {
                (card.start, card.end, card.isAllDay) = (van.start, van.end, false)
            }
            withParcels(&card, p)
            shown[all[0]] = card
            gone.formUnion(all.dropFirst())
        }
        return shown.indices.filter { !gone.contains($0) }.map { shown[$0] }
    }

    /// The items of each package on its own ("Package 1", "Package 2") in place of one list of
    /// them all: as many packages as parcels, so each is a box that comes.
    static func inPackages(_ card: inout LiveCard, _ packages: [LiveCard]) {
        let isList = { (block: LiveBlock) in if case .list = block { true } else { false } }
        let lists = packages.map { package in
            package.blocks.flatMap { block -> [LiveRow] in if case .list(_, let rows) = block { rows } else { [] } }
        }
        guard lists.allSatisfy({ !$0.isEmpty }), let at = card.blocks.firstIndex(where: isList) else { return }
        card.blocks.removeAll(where: isList)
        let shown = lists.enumerated().map { index, rows in
            var once: [LiveRow] = []
            for row in rows.map(itemRow) where !once.contains(where: { LiveCardBox.isSameItem($0.label, row.label) }) { once.append(row) }
            return LiveBlock.list(title: String(localized: "Package \(index + 1)", table: "Calendar"), rows: once)
        }
        card.blocks.insert(contentsOf: shown, at: min(at, card.blocks.count))
    }

    private static let quantityOne = try! NSRegularExpression(
        pattern: #"^\s*(?:Quantity|Qty|Aantal|Menge|Anzahl|Quantité|Qté|Cantidad|Quantità|Ilość|Antal|Miktar|Adet|Quantidade|Qtd|Mennyiség|数量|수량|Количество|Кол-во|मात्रा)\s*[:：]\s*1\s*$"#,
        options: [.caseInsensitive])

    /// An item's row without "Quantity: 1" under it, which every row of a box would say.
    static func itemRow(_ row: LiveRow) -> LiveRow {
        guard let detail = row.detail,
              quantityOne.firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)) != nil else { return row }
        var row = row
        row.detail = nil
        return row
    }

    /// The carrier's parcels on the shop's card: a list under the carrier's name with each
    /// parcel's code and what its mail says of it (size, weight), and two links at most.
    static func withParcels(_ card: inout LiveCard, _ parcels: [LiveCard]) {
        let rows = parcels.compactMap { parcel -> LiveRow? in
            guard let code = parcel.tracking?.first else { return nil }
            let facts = parcel.blocks.flatMap { block -> [String] in
                if case .facts(let rows) = block { rows.compactMap(\.value) } else { [] }
            }
            return LiveRow(label: code, detail: facts.isEmpty ? nil : facts.joined(separator: " · "))
        }
        var blocks = card.blocks.filter { if case .link = $0 { false } else { true } }
        if !rows.isEmpty {
            let list = LiveBlock.list(title: parcels.first.map(carrierName), rows: rows)
            let after = blocks.lastIndex { if case .list = $0 { true } else { false } }
                ?? blocks.lastIndex { if case .progress = $0 { true } else { false } }
            blocks.insert(list, at: after.map { $0 + 1 } ?? blocks.count)
        }
        // Two buttons at most: the carrier's first link (its tracking) and the shop's. Each
        // order's "View order" and each carrier mail's "Change delivery" would be a wall of them.
        let first = { (blocks: [LiveBlock]) in blocks.lazy.compactMap { block -> LiveBlock? in if case .link = block { block } else { nil } }.first }
        let carrierURLs = Set(parcels.flatMap(\.blocks).compactMap { block -> URL? in if case .link(_, let url) = block { url } else { nil } })
        let shop = first(card.blocks.filter { if case .link(_, let url) = $0 { !carrierURLs.contains(url) } else { false } })
        blocks += [parcels.lazy.compactMap { first($0.blocks) }.first, shop].compactMap { $0 }
        card.blocks = blocks
    }

    /// "DHL" for a card keyed "dhl parcel JJD…": the word its key starts with, as a short name
    /// is written, or else its company.
    static func carrierName(_ card: LiveCard) -> String {
        let word = card.key.split(separator: " ").first.map(String.init) ?? ""
        if (2...4).contains(word.count), word.allSatisfy(\.isLetter) { return word.uppercased() }
        return company(of: card).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? word
    }

    /// The shop a carrier's card is from: its header names a company ("Amazon") that isn't the
    /// card's own (DHL's), and it has a parcel but no order number. Nil for anything else.
    static func shopOfParcel(_ card: LiveCard) -> String? {
        guard !card.trackingNumbers.isEmpty, let own = company(of: card) else { return nil }
        let header = card.blocks.lazy.compactMap { block -> String? in if case .header(let title, _, _) = block { title } else { nil } }.first
        guard let shop = header.map({ LiveCard.normalized(brand($0)) }), !shop.isEmpty, shop != own else { return nil }
        return shop
    }

    /// The company a card's mail came from, as one word ("amazon" for amazon.nl and amazon.de).
    static func company(of card: LiveCard) -> String? {
        guard let domain = card.logoDomain else { return nil }
        let name = LiveCard.normalized(brand(domain))
        return name.isEmpty ? nil : name
    }

    private static func orderNumbers(_ card: LiveCard) -> Set<String> {
        Set(card.allReferences).subtracting(card.trackingNumbers)
    }

    /// The shop's card is the fuller one: it has the items, then an order number, then more to show.
    private static func richness(_ card: LiveCard) -> (Int, Int, Int) {
        let orders = Set(card.allReferences).subtracting(card.trackingNumbers)
        return ((card.items ?? []).isEmpty ? 0 : 1, orders.isEmpty ? 0 : 1, card.blocks.count)
    }

    /// The fuller card's blocks, moved on to where the newer mail says: its header's status, and
    /// its progress as far along (never back), on the fuller card's own steps.
    private static func movedOn(_ blocks: [LiveBlock], by newer: [LiveBlock], finished: Bool) -> [LiveBlock] {
        var blocks = blocks
        let status = newer.lazy.compactMap { block -> String? in if case .header(_, let status, _) = block { status } else { nil } }.first
        if let status, let index = blocks.firstIndex(where: { if case .header = $0 { true } else { false } }),
           case .header(let title, _, let subtitle) = blocks[index] {
            blocks[index] = .header(title: title, status: status, subtitle: subtitle)
        }
        let progress = newer.lazy.compactMap { block -> (Int, Int)? in
            if case .progress(let steps, let current) = block { (steps.count, current) } else { nil }
        }.first
        if let index = blocks.firstIndex(where: { if case .progress = $0 { true } else { false } }),
           case .progress(let steps, let current) = blocks[index] {
            var reached = current
            if let (count, at) = progress, count > 1 {
                reached = max(reached, Int((Double(at) / Double(count - 1) * Double(steps.count - 1)).rounded()))
            }
            if finished { reached = steps.count - 1 }
            blocks[index] = .progress(steps: steps, current: min(reached, steps.count - 1))
        } else if let bar = newer.first(where: { if case .progress = $0 { true } else { false } }) {
            let header = blocks.firstIndex { if case .header = $0 { true } else { false } }
            blocks.insert(bar, at: header.map { $0 + 1 } ?? 0)
        }
        return blocks
    }

    private static func union(_ a: [String]?, _ b: [String]?) -> [String]? {
        var seen = Set<String>()
        let all = ((a ?? []) + (b ?? [])).filter { seen.insert(LiveCard.normalized($0)).inserted }
        return all.isEmpty ? nil : Array(all.prefix(maxNumbers))
    }
}

/// A shop's order and a carrier's parcel the person said aren't the same, after the calendar
/// guessed they were (`LiveCard.guessedParcels`): kept as their own event (`LiveCardEvent.apart`),
/// so a replay keeps them apart. Known by the numbers, not the keys, which a card made again
/// can change.
public struct LiveCardApart: Hashable, Sendable {
    /// Normalized (`LiveCard.normalized`).
    public var orders: Set<String>
    public var parcels: Set<String>

    public init(orders: [String], parcels: [String]) {
        self.orders = Set(orders.map(LiveCard.normalized).filter { !$0.isEmpty })
        self.parcels = Set(parcels.map(LiveCard.normalized).filter { !$0.isEmpty })
    }

    /// The card's order numbers (not its parcels) and the parcels guessed onto it.
    public init(_ card: LiveCard) {
        let parcels = (card.guessedParcels ?? []).map(LiveCard.normalized)
        self.init(orders: card.allReferences.filter { !card.trackingNumbers.contains($0) }, parcels: parcels)
    }

    func covers(order: LiveCard, parcel: LiveCard) -> Bool {
        !orders.isDisjoint(with: order.allReferences) && !parcels.isDisjoint(with: parcel.trackingNumbers)
    }

    /// For the event's input.
    public var input: [String: MCPValue] {
        ["apart": .bool(true), "orders": .array(orders.sorted().map(MCPValue.string)), "tracking": .array(parcels.sorted().map(MCPValue.string))]
    }

    init?(_ input: [String: MCPValue]) {
        guard input["apart"]?.bool == true else { return nil }
        let strings = { (name: String) in (input[name]?.arrayValue ?? []).compactMap(\.string) }
        self.init(orders: strings("orders"), parcels: strings("tracking"))
        guard !orders.isEmpty, !parcels.isEmpty else { return nil }
    }
}
