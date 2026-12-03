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
    public static func joinedParcels(_ cards: [LiveCard], calendar: Calendar = .current) -> [LiveCard] {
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
