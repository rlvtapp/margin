import Foundation

/// A card the assistant puts on the calendar from mail that isn't a meeting: a delivery, a
/// flight, a table booked, a parcel to collect. The envelope (when, which mail, what to watch
/// for) is fixed; what the card shows is a short list of generic blocks the assistant picks, so
/// any kind of thing can be shown without the app knowing about it. It's kept up to date as
/// newer mail about it comes in (docs/calendar.md, "Live cards").
public struct LiveCard: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// What the card is about, as the assistant names it ("albert heijn order 4821"): newer mail
    /// with the same key updates this card instead of making another, whatever thread it's in.
    public var key: String
    /// A few words for the grid and the agenda: what's coming ("Photo albums & stickers").
    public var title: String
    /// Who and what kind instead ("Amazon delivery"), for people who'd rather see that
    /// (`LiveCardTitles.general`). Nil on cards made before it was asked for.
    public var generalTitle: String?
    /// Which instructions it was made with (`currentFormat`). An older card is made again from
    /// its own mail, a few at a time, so cards look as new ones do without anyone asking.
    public var format: Int?

    /// Raise when the instructions change what a card holds (titles, header, progress…).
    public static let currentFormat = 5
    /// An SF Symbol from `LiveCard.symbols`, so mail can't choose what's drawn.
    public var symbol: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var blocks: [LiveBlock]
    /// The conversations it was made from, for Show Email and for checking links.
    public var conversations: [String]
    public var accountID: UUID?
    /// Sender domains and words (an order number) that mean a new message is about this.
    public var watchSenders: [String]
    public var watchWords: [String]
    /// The newest message it was made from: older mail never takes a card back a step.
    public var asOf: Date
    public var updated: Date
    /// Delivered, flown, eaten: nothing more will change, so new mail isn't looked at for it.
    public var isFinished: Bool
    /// Mail up to this date has been looked at for it already (by the assistant, which found
    /// nothing to change), so it isn't sent again, even after a restart.
    public var checkedUntil: Date?
    /// The company the mail came from ("ah.nl"), taken from the senders' addresses on the
    /// device, not from the assistant: its logo stands in for `symbol` when it has one.
    public var logoDomain: String?
    /// Order, booking and tracking numbers as the mail writes them ("402-7935778-5594766"): what
    /// Margin finds it by (`LiveCardQuery`), so new mail and edits reach exactly this card.
    /// `allReferences` adds the ones older cards only had in their words or header.
    public var references: [String]?
    /// Parcel tracking numbers as the mail writes them, the shop's or the carrier's. Unlike an
    /// order number, one is a single parcel: mail naming it is about this card whatever day the
    /// parcel moves to, so a carrier's mail and the shop's join on it (`isSameThing`), in
    /// whichever order they come.
    public var tracking: [String]?
    /// The carrier's parcels shown on this card by a guess rather than a number both name: on
    /// its day, this was the shop's only order and the carrier's only parcel from that shop
    /// (`LiveCardInput.joinedParcels`). Set only on the card the calendar shows, so the person
    /// can take them apart (`LiveCardApart`).
    public var guessedParcels: [String]?
    /// The date of the mail that last set its time (put on, or an edit moving it): when one
    /// parcel's cards are joined, the newer time wins, not merely the newer mail. Nil on cards
    /// made before it was kept, which go by `asOf`.
    public var timeAsOf: Date?
    /// What it is (`LiveCardKind`), as a raw value, so a kind added later doesn't break older apps.
    public var kind: String?
    /// What was ordered, as data rather than as rows to show: each item's name, quantity, price
    /// and where it is (`LiveItem.State`). A cancelled item stays here, marked so, while it
    /// leaves the card's rows; how it got there is in the card's events (`LiveCardLedger`).
    public var items: [LiveItem]?
    /// The total as the mail writes it ("€11.99").
    public var total: String?

    public static let symbols: Set<String> = [
        "shippingbox", "box.truck", "airplane", "tram", "car", "bed.double", "fork.knife", "ticket",
        "bag", "cross.case", "wrench.and.screwdriver", "doc.text", "creditcard", "calendar", "star",
    ]

    /// The same order, trip or booking: the same key, the same parcel, or a shared order or
    /// booking number among the words it watches for on the same day. Models word keys
    /// differently from one mail to the next ("amazon order 403-…" and "amazon.nl order 403-…");
    /// the number doesn't change. An order arriving in parts shares its number across days, and
    /// each day is its own card, so an order number alone never joins two days. A tracking
    /// number is one parcel, so it does: the carrier may move it to another day.
    public func isSameThing(as other: LiveCard, calendar: Calendar = .current) -> Bool {
        if Self.normalized(key) == Self.normalized(other.key) { return true }
        // Unless one mail gave the number to cards on two days: each is its own arrival.
        if !Set(trackingNumbers).isDisjoint(with: other.trackingNumbers),
           calendar.isDate(start, inSameDayAs: other.start) || Set(conversations).isDisjoint(with: other.conversations) { return true }
        guard calendar.isDate(start, inSameDayAs: other.start) else { return false }
        return !Set(allReferences).isDisjoint(with: other.allReferences)
    }

    /// An order, booking or tracking number rather than a plain word: five or more letters and
    /// digits, with at least one digit.
    static func isReference(_ normalized: String) -> Bool {
        normalized.count >= 5 && normalized.contains(where: \.isNumber)
    }

    /// The title to show: what's coming, or who and what kind when that's the choice.
    public func title(_ style: LiveCardTitles) -> String {
        // Cards made before titles left the day out lose it here too.
        LiveCardInput.withoutTrailingDay(style == .general ? (generalTitle ?? title) : title)
    }

    /// The same thing, as two keys are compared: case, spaces and punctuation don't count.
    public static func normalized(_ key: String) -> String {
        key.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// The company's own domain for an address: "bezorging@mail.ah.nl" is ah.nl, "x@shop.co.uk"
    /// is shop.co.uk. Nil for free mail (gmail.com) and anything without a company of its own.
    /// Mail to a Hide My Email address comes from iCloud, naming the real sender in the local
    /// part: "your_order_NL_at_orders_apple_com_6fmvzxcsh95467_a0554f49@icloud.com" is
    /// your_order_NL@orders.apple.com.
    public static func unrelayed(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
        let parts = trimmed.split(separator: "@")
        guard parts.count == 2, parts[1].lowercased() == "icloud.com",
              let at = parts[0].range(of: "_at_", options: .backwards) else { return address }
        // The sender's domain with dots as underscores, then two codes iCloud adds.
        let tokens = parts[0][at.upperBound...].split(separator: "_", omittingEmptySubsequences: false)
        guard tokens.count >= 4, tokens.allSatisfy({ !$0.isEmpty }) else { return address }
        let domain = tokens.dropLast(2).joined(separator: ".")
        return parts[0][..<at.lowerBound] + "@" + domain
    }

    public static func companyDomain(of address: String) -> String? {
        guard let host = unrelayed(address).split(separator: "@").last.map({ $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "> ")) }) else { return nil }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return nil }
        // "co.uk", "com.au": a country's own second level keeps one more label.
        let keep = labels.count >= 3 && labels.last!.count == 2 && ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or"].contains(labels[labels.count - 2]) ? 3 : 2
        let domain = labels.suffix(keep).joined(separator: ".")
        return DomainLogos.isCompanyDomain(domain) ? domain : nil
    }

    /// The company most of these addresses belong to, the first one on a tie.
    public static func company(of senders: [String]) -> String? {
        let companies = senders.compactMap(companyDomain(of:))
        let counts = Dictionary(companies.map { ($0, 1) }, uniquingKeysWith: +)
        return companies.max { counts[$0, default: 0] < counts[$1, default: 0] }
    }

    /// Whether a new message may be about this card: from a watched sender's domain, or with
    /// one of its words in the subject or preview. Only then is the assistant asked.
    ///
    /// `known` are the numbers of all the cards there are: mail naming one of them is about that
    /// card, and only that one, so a shop's mail about another order leaves this card alone.
    /// Numbers no card has (a dispatch mail's tracking number) say nothing either way, and the
    /// sender decides.
    public func watches(from address: String, subject: String, snippet: String, date: Date, known: Set<String> = []) -> Bool {
        watches(from: address, subject: subject, snippet: snippet, date: date, known: known, references: nil)
    }

    /// Same check, reusing precomputed `allReferences` when scanning many messages for one card.
    public func watches(from address: String, subject: String, snippet: String, date: Date,
                        known: Set<String> = [], references precomputed: [String]?) -> Bool {
        guard !isFinished, date > max(asOf, checkedUntil ?? asOf) else { return false }
        let mine = precomputed ?? allReferences
        // The card's own numbers anywhere in it, labelled or not ("Ihre Sendung 00340434…"):
        // long ones only, so a short number can't turn up by chance.
        let text = Self.normalized(subject + " " + snippet)
        if mine.contains(where: { $0.count >= 10 && text.contains($0) }) { return true }
        // Amazon's order numbers (402-7935778-5594766) are always orders, with a card or not.
        let named = Set(Self.references(in: subject + " " + snippet)).filter { number in
            known.contains(number) || mine.contains(number) || (number.count == 17 && number.allSatisfy(\.isNumber))
        }
        if !named.isEmpty, !mine.isEmpty { return !named.isDisjoint(with: mine) }
        let domain = Self.unrelayed(address).split(separator: "@").last.map { $0.lowercased() } ?? ""
        if watchSenders.contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) { return true }
        let words = (subject + " " + snippet).lowercased()
        return watchWords.contains { $0.count >= 4 && words.contains($0) }
    }
}

/// How cards are named on the calendar (Settings → AI → Calendar cards).
public enum LiveCardTitles: String, CaseIterable, Sendable {
    /// "Photo albums & stickers": the logo already says who.
    case contents
    /// "Amazon delivery".
    case general

    public static let key = "liveCardTitles"
    /// Until the person picks: what's coming, since the logo beside it already says who.
    public static let standard = LiveCardTitles.contents
}

/// One piece of a live card. Unknown kinds (from a newer version) are kept as `.unknown` and
/// left out when drawn, so saved cards always load.
public enum LiveBlock: Hashable, Sendable {
    /// `title` is who ("Amazon", drawn bold), `status` what has happened ("has dispatched your
    /// order", on the same line), `subtitle` a second line ("Order 402-2179800").
    case header(title: String, status: String? = nil, subtitle: String?)
    /// Steps in order; `current` is the last one reached.
    case progress(steps: [String], current: Int)
    case row(LiveRow)
    /// Short facts side by side: Gate · Seat · Boarding.
    case facts([LiveRow])
    /// A list that shows its first few rows, then "Show N more".
    case list(title: String?, rows: [LiveRow])
    case total(label: String, value: String)
    case text(String)
    case divider
    /// Only links found in the card's own mail (`LiveCardInput.card`).
    case link(label: String, url: URL)
    case unknown
}

public struct LiveRow: Codable, Hashable, Sendable {
    public var label: String
    public var value: String?
    public var detail: String?

    public init(label: String, value: String? = nil, detail: String? = nil) {
        self.label = label
        self.value = value
        self.detail = detail
    }
}

extension LiveBlock: Codable {
    private enum Keys: String, CodingKey { case type, title, status, subtitle, steps, current, label, value, detail, rows, text, url }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let s = { (key: Keys) in try? c.decodeIfPresent(String.self, forKey: key) }
        switch s(.type) {
        case "header": self = .header(title: s(.title) ?? "", status: s(.status), subtitle: s(.subtitle))
        case "progress": self = .progress(steps: (try? c.decode([String].self, forKey: .steps)) ?? [], current: (try? c.decode(Int.self, forKey: .current)) ?? 0)
        case "row": self = .row(LiveRow(label: s(.label) ?? "", value: s(.value), detail: s(.detail)))
        case "facts": self = .facts((try? c.decode([LiveRow].self, forKey: .rows)) ?? [])
        case "list": self = .list(title: s(.title), rows: (try? c.decode([LiveRow].self, forKey: .rows)) ?? [])
        case "total": self = .total(label: s(.label) ?? "", value: s(.value) ?? "")
        case "text": self = .text(s(.text) ?? "")
        case "divider": self = .divider
        case "link":
            if let url = s(.url).flatMap(URL.init(string:)) { self = .link(label: s(.label) ?? "", url: url) } else { self = .unknown }
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .header(let title, let status, let subtitle):
            try c.encode("header", forKey: .type); try c.encode(title, forKey: .title)
            try c.encodeIfPresent(status, forKey: .status); try c.encodeIfPresent(subtitle, forKey: .subtitle)
        case .progress(let steps, let current):
            try c.encode("progress", forKey: .type); try c.encode(steps, forKey: .steps); try c.encode(current, forKey: .current)
        case .row(let row):
            try c.encode("row", forKey: .type); try c.encode(row.label, forKey: .label)
            try c.encodeIfPresent(row.value, forKey: .value); try c.encodeIfPresent(row.detail, forKey: .detail)
        case .facts(let rows):
            try c.encode("facts", forKey: .type); try c.encode(rows, forKey: .rows)
        case .list(let title, let rows):
            try c.encode("list", forKey: .type); try c.encodeIfPresent(title, forKey: .title); try c.encode(rows, forKey: .rows)
        case .total(let label, let value):
            try c.encode("total", forKey: .type); try c.encode(label, forKey: .label); try c.encode(value, forKey: .value)
        case .text(let text): try c.encode("text", forKey: .type); try c.encode(text, forKey: .text)
        case .divider: try c.encode("divider", forKey: .type)
        case .link(let label, let url): try c.encode("link", forKey: .type); try c.encode(label, forKey: .label); try c.encode(url, forKey: .url)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}
