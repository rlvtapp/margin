import Foundation

/// Pictures of what's on a card, found on the device in the card's own mail: a shop's mail
/// shows each item with an image whose description (`alt`) is the item's name ("UGREEN 40Gbbps
/// NVMe Gehäuse compatible with…"), so a picture belongs to an item when the names agree. No
/// model is asked and nothing is stored: older cards get pictures too. Recommendations and
/// trackers in the same mail match no item and are left out.
public enum LiveCardPictures {
    public struct Picture: Hashable, Sendable {
        public let name: String
        public let url: URL
        /// The product's page, as the mail links the picture: where it really goes
        /// (`TrackerBlocker.destination`).
        public var link: URL?
    }

    private static let tag = try! NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive])
    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = try? NSRegularExpression(pattern: name + #"\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: [.caseInsensitive])
        guard let match = pattern?.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in [1, 2] { if let range = Range(match.range(at: group), in: tag) { return String(tag[range]) } }
        return nil
    }

    private static let anchor = try! NSRegularExpression(pattern: #"<a\b([^>]*)>(.*?)</a>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// Every link in the HTML: where it goes (unwrapped), its text, and where it is.
    static func links(in html: String) -> [(range: Range<String.Index>, text: String, url: URL)] {
        anchor.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { match -> (Range<String.Index>, String, URL)? in
            guard let range = Range(match.range, in: html), let open = Range(match.range(at: 1), in: html),
                  let inner = Range(match.range(at: 2), in: html),
                  let href = attribute("href", in: "<a " + html[open] + ">"),
                  let url = URL(string: TrackerBlocker.destination(of: href)), url.scheme == "https" else { return nil }
            let text = HTMLText.decodeEntities(html[inner].replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return (range, text, url)
        }
    }

    /// Every web image in the HTML with a description, in order.
    public static func images(in html: String) -> [(alt: String, url: URL)] {
        imagesWithLinks(in: html).map { ($0.alt, $0.url) }
    }

    /// The same, with the link each sits in.
    static func imagesWithLinks(in html: String) -> [(alt: String, url: URL, link: URL?)] {
        let links = links(in: html)
        return tag.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { match -> (alt: String, url: URL, link: URL?)? in
            guard let range = Range(match.range, in: html) else { return nil }
            let tag = String(html[range])
            guard let src = attribute("src", in: tag).map(HTMLText.decodeEntities), let url = URL(string: src), url.scheme == "https",
                  let alt = attribute("alt", in: tag).map(HTMLText.decodeEntities)?.trimmingCharacters(in: .whitespaces), alt.count >= 6 else { return nil }
            // A pixel isn't a picture.
            if let width = attribute("width", in: tag).flatMap({ Int($0) }), width < 24 { return nil }
            return (alt, url, links.first { $0.range.contains(range.lowerBound) }?.url)
        }
    }

    /// A picture for each name that has one, in the names' order.
    public static func pictures(for names: [String], in htmls: [String]) -> [Picture] {
        let images = htmls.flatMap(imagesWithLinks(in:))
        let pages = productLinks(for: names, in: htmls)
        var used = Set<URL>()
        return names.compactMap { name in
            guard let image = images.first(where: { !used.contains($0.url) && matches(name, $0.alt) }) else { return nil }
            used.insert(image.url)
            return Picture(name: name, url: larger(image.url), link: image.link ?? pages[name])
        }
    }

    /// Each item's page, by its name: the link around its picture, or a link whose text is its
    /// name. Only links in the mail, unwrapped.
    public static func productLinks(for names: [String], in htmls: [String]) -> [String: URL] {
        let images = htmls.flatMap(imagesWithLinks(in:))
        let links = htmls.flatMap(links(in:))
        var found: [String: URL] = [:]
        for name in names {
            if let link = images.first(where: { $0.link != nil && matches(name, $0.alt) })?.link
                ?? links.first(where: { matches(name, $0.text) })?.url {
                found[name] = link
            }
        }
        return found
    }

    /// The same item: one name the start of the other, as both are cut short in different places
    /// ("Japanese label sheets 4…" and "Japanese label sheets 4 pack"), or every word of the
    /// shorter among the longer's.
    static func matches(_ name: String, _ alt: String) -> Bool {
        func plain(_ text: String) -> String {
            text.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let a = plain(name), b = plain(alt)
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard short.count >= 8 else { return false }
        return long.hasPrefix(short) || LiveItem.name(long, matches: short)
    }

    /// Shops send small thumbnails; Amazon's address says the size, so a bigger one is asked
    /// of the same server.
    static func larger(_ url: URL) -> URL {
        guard url.host()?.hasSuffix("media-amazon.com") == true else { return url }
        let text = url.absoluteString.replacingOccurrences(of: #"\._[A-Z]{2}[0-9,_]*_\."#, with: "._SL500_.", options: .regularExpression)
        return URL(string: text) ?? url
    }
}

extension LiveCard {
    /// Done with: delivered (finished); something at a time (a lesson, a table, a flight) once
    /// it's over; a whole day two days after. Shown small and out of the way.
    public func isCollapsed(now: Date = Date()) -> Bool {
        isFinished || (!isAllDay && end <= now) || end < now.addingTimeInterval(-2 * 86_400)
    }

    /// Something that can be an event in a calendar as well (an appointment, a lesson, a table),
    /// unlike a delivery or pickup, which has a window rather than a meeting.
    public var canBeAnEvent: Bool {
        guard !isAllDay else { return false }
        if let kind { return ![LiveCardKind.delivery.rawValue, LiveCardKind.pickup.rawValue].contains(kind) }
        return !["shippingbox", "box.truck", "bag"].contains(symbol)
    }

    /// What's on it, by name: its items, or on older cards the rows of its lists.
    public var itemNames: [String] {
        if let items, !items.isEmpty { return items.filter { $0.state != LiveItem.State.cancelled.rawValue }.map(\.name) }
        return rowLabels
    }

    /// The labels of its rows and lists, as the card shows them.
    public var rowLabels: [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .list(_, let rows): rows.map(\.label)
            case .row(let row): [row.label]
            default: []
            }
        }
    }
}

extension LiveCard {
    /// Words a tracking link says what it is with, in its label or its address, in the
    /// languages Margin speaks.
    static let trackingWords = [
        "track", "trace", "volg", "zending", "sendung", "verfolg", "suivi", "suivre", "seguimiento", "seguir", "rastre",
        "traccia", "tracciamento", "śledź", "śledzen", "отслед", "spåra", "takip", "nyomon", "追踪", "追蹤", "追跡", "조회", "ट्रैक",
    ]

    /// The card's track-and-trace link, when it has one: by what its button says, or its address.
    public var trackingLink: (label: String, url: URL)? {
        let links = blocks.compactMap { block -> (label: String, url: URL)? in
            if case .link(let label, let url) = block { (label, url) } else { nil }
        }
        return links.first { link in
            let label = link.label.lowercased(), address = link.url.absoluteString.lowercased()
            return Self.trackingWords.contains { label.contains($0) || address.contains($0) }
        }
    }
}
