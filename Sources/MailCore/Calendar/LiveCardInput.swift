import Foundation

/// Turns what the assistant (or an AI app over MCP) asked for into a card the calendar can
/// show. The arguments come from a model that read mail, so mail decides what's in them:
/// everything is checked and clipped here, not trusted to the tool's schema.
public enum LiveCardInput {
    public struct Problem: Error, Equatable, Sendable {
        public var message: String
        init(_ message: String) { self.message = message }
    }

    static let maxBlocks = 30
    static let maxRows = 200
    static let maxText = 300
    static let maxSpan: TimeInterval = 14 * 86_400
    static let maxNumbers = 5

    /// Order, booking or tracking numbers as given: clipped, only ones that look like a number.
    static func numbers(_ value: MCPValue?) -> [String] {
        let all = (value?.arrayValue ?? []).compactMap(\.string).compactMap { clip($0, 60) }
            .filter { LiveCard.isReference(LiveCard.normalized($0)) }
        var seen = Set<String>()
        return Array(all.filter { seen.insert(LiveCard.normalized($0)).inserted }.prefix(maxNumbers))
    }

    /// The card the arguments describe. `sourceText` is the text and HTML of the mail it was
    /// made from: a link the mail doesn't contain is dropped (and named in `dropped`), so a card
    /// can't send the person somewhere the sender didn't.
    /// `senders` are the addresses the mail came from: only their domains can be watched, so a
    /// card can't be told to read everything from a big mail provider.
    public static func card(_ arguments: [String: MCPValue], sourceText: String, conversations: [String], senders: [String] = [],
                            accountID: UUID?, asOf: Date, now: Date = Date(), calendar: Calendar = .current) throws -> (card: LiveCard, dropped: [String]) {
        guard let key = clip(arguments["key"]?.string, 120), !key.isEmpty else { throw Problem("“key” is needed: what the card is about, like the shop and order number.") }
        guard let title = clip(arguments["title"]?.string.map { withoutTrailingDay($0, calendar: calendar) }, 80), !title.isEmpty else { throw Problem("“title” is needed.") }
        guard let startText = arguments["start"]?.string, let start = date(startText) else { throw Problem("“start” must be an ISO 8601 date or date and time.") }
        let allDay = arguments["all_day"]?.bool ?? (startText.count <= 10)
        var end = arguments["end"]?.string.flatMap(date) ?? (allDay ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start)) ?? start : start.addingTimeInterval(3600))
        if end <= start { end = start.addingTimeInterval(allDay ? 86_400 : 1800) }
        guard end.timeIntervalSince(start) <= maxSpan else { throw Problem("A card can cover two weeks at most.") }

        var dropped: [String] = []
        var blocks: [LiveBlock] = []
        for value in arguments["blocks"]?.arrayValue ?? [] {
            guard blocks.count < maxBlocks, case .object(let fields) = value else { continue }
            if let block = block(fields, sourceText: sourceText, dropped: &dropped) { blocks.append(block) }
        }
        guard !blocks.isEmpty else { throw Problem("“blocks” needs at least one block to show.") }

        let symbol = arguments["symbol"]?.string.flatMap { LiveCard.symbols.contains($0) ? $0 : nil } ?? "calendar"
        let watched = (arguments["watch_senders"]?.arrayValue ?? []).compactMap(\.string)
            .map { $0.lowercased().split(separator: "@").last.map(String.init) ?? "" }
            .filter { domain in
                domain.contains(".") && senders.contains { sender in
                    let from = LiveCard.unrelayed(sender).lowercased().split(separator: "@").last.map(String.init) ?? ""
                    return from == domain || from.hasSuffix("." + domain)
                }
            }.prefix(5)
        let words = (arguments["watch_words"]?.arrayValue ?? []).compactMap(\.string)
            .map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 4 }.prefix(5)
        var card = LiveCard(id: UUID().uuidString, key: key, title: title, symbol: symbol, start: start, end: end, isAllDay: allDay,
                            blocks: blocks, conversations: conversations, accountID: accountID,
                            watchSenders: Array(watched), watchWords: Array(words), asOf: asOf, updated: now,
                            isFinished: arguments["finished"]?.bool ?? false)
        card.logoDomain = LiveCard.company(of: senders)
        card.format = LiveCard.currentFormat
        card.timeAsOf = asOf
        card.generalTitle = clip(arguments["general_title"]?.string.map { withoutTrailingDay($0, calendar: calendar) }, 80)
        let given = numbers(.array([arguments["reference"] ?? .null] + (arguments["references"]?.arrayValue ?? [])))
        if !given.isEmpty { card.references = given }
        // The Amazon order the mail is about, when it names exactly one (a carrier's mail
        // linking to "Track package" on amazon.nl): kept on the card by Margin itself, so the
        // carrier's card and Amazon's join on their day without the assistant having to.
        let orders = LiveCard.amazonOrders(in: sourceText)
        if orders.count == 1, !(card.references ?? []).contains(where: LiveCard.isAmazonOrder) {
            card.references = Array(((card.references ?? []) + orders).prefix(maxNumbers))
        }
        let parcels = numbers(arguments["tracking_numbers"])
        if !parcels.isEmpty { card.tracking = parcels }
        card.kind = arguments["kind"]?.string.flatMap(LiveCardKind.init(rawValue:))?.rawValue
        let items = (arguments["items"]?.arrayValue ?? []).prefix(maxRows).compactMap(LiveItem.parse)
        if !items.isEmpty { card.items = Array(items) }
        card.total = clip(arguments["total"]?.string, 40) ?? blocks.lazy.compactMap { block -> String? in
            if case .total(_, let value) = block { value } else { nil }
        }.first
        card.placeInWindow(calendar: calendar)
        return (card, dropped)
    }

    /// A time range written in a block's facts or rows, like "6 pm - 10 pm", "6–10pm" or
    /// "18:00 - 22:00", as minutes after midnight. Needs minutes or am/pm on a side, so an order
    /// number or "2-3 days" isn't read as one.
    static func timeWindow(in block: LiveBlock) -> (from: Int, to: Int)? {
        let texts: [String]
        switch block {
        case .facts(let rows), .list(_, let rows): texts = rows.flatMap { [$0.value, $0.detail].compactMap { $0 } }
        case .row(let row): texts = [row.value, row.detail].compactMap { $0 }
        default: return nil
        }
        for text in texts {
            if let window = timeWindow(in: text) { return window }
        }
        return nil
    }

    private static let windowPattern = try! NSRegularExpression(
        pattern: #"(?<![\d:.])(\d{1,2})(?:[:.](\d{2}))?\s*([ap]\.?m\.?)?\s*(?:-|–|—|to|tot|bis|à|a)\s*(\d{1,2})(?:[:.](\d{2}))?\s*([ap]\.?m\.?)?(?![\d:.])"#,
        options: [.caseInsensitive])

    static func timeWindow(in text: String) -> (from: Int, to: Int)? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = windowPattern.firstMatch(in: text, range: range) else { return nil }
        func part(_ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]).lowercased() }
        }
        guard let h1 = part(1).flatMap(Int.init), let h2 = part(4).flatMap(Int.init) else { return nil }
        let m1 = part(2).flatMap(Int.init) ?? 0, m2 = part(5).flatMap(Int.init) ?? 0
        let suffix2 = part(6), suffix1 = part(3) ?? suffix2
        guard part(2) != nil || part(5) != nil || suffix1 != nil || suffix2 != nil else { return nil }
        func minutes(_ hour: Int, _ minute: Int, _ suffix: String?) -> Int? {
            guard minute < 60 else { return nil }
            guard let suffix else { return hour < 24 ? hour * 60 + minute : nil }
            guard (1...12).contains(hour) else { return nil }
            let pm = suffix.hasPrefix("p")
            return ((hour % 12) + (pm ? 12 : 0)) * 60 + minute
        }
        guard var from = minutes(h1, m1, suffix1), let to = minutes(h2, m2, suffix2) else { return nil }
        // "11-2 pm": the first side is the morning.
        if from >= to, part(3) == nil, suffix2 != nil, from >= 12 * 60 { from -= 12 * 60 }
        guard to > from else { return nil }
        return (from, to)
    }

    /// Puts a card in: one with the same key is replaced, keeping its id (so an open card stays
    /// open), unless the new one was made from older mail than it.
    ///
    /// A card from another company's mail about the same parcel (the carrier's, beside the
    /// shop's) is kept beside it, each moved on by its own mail; the calendar shows them as one
    /// (`joinedParcels`).
    public static func merge(_ card: LiveCard, into cards: [LiveCard]) -> (cards: [LiveCard], kept: LiveCard, isStale: Bool) {
        var cards = cards
        guard let index = cards.firstIndex(where: { $0.isSameThing(as: card) && !fromOtherSources($0, card) }) else {
            cards.append(card)
            return (cards, card, false)
        }
        let old = cards[index]
        // Made again with newer instructions (`LiveCard.format`): from the same mail, though some
        // of it may be archived now and so not read, which makes it look older. Not stale.
        let remade = (card.format ?? 0) > (old.format ?? 0)
        guard card.asOf >= old.asOf || remade else { return (cards, old, true) }
        // A double from the same mail under another key adds nothing new: the fuller one stays.
        if card.asOf == old.asOf, LiveCard.normalized(card.key) != LiveCard.normalized(old.key), card.blocks.count < old.blocks.count {
            var kept = old
            kept.conversations = Array(Set(old.conversations + card.conversations)).sorted()
            cards[index] = kept
            return (cards, kept, false)
        }
        var merged = card
        merged.id = old.id
        merged.asOf = max(card.asOf, old.asOf)
        // The key it was first put on with stays, so later mail finds it the same way.
        merged.key = old.key
        merged.conversations = Array(Set(old.conversations + card.conversations)).sorted()
        merged.watchSenders = card.watchSenders.isEmpty ? old.watchSenders : card.watchSenders
        merged.watchWords = card.watchWords.isEmpty ? old.watchWords : card.watchWords
        merged.checkedUntil = old.checkedUntil
        merged.logoDomain = card.logoDomain ?? old.logoDomain
        merged.format = max(card.format ?? 0, old.format ?? 0)
        merged.generalTitle = card.generalTitle ?? old.generalTitle
        merged.kind = card.kind ?? old.kind
        merged.items = card.items ?? old.items
        merged.total = card.total ?? old.total
        let references = (card.references ?? []) + (old.references ?? []).filter { mine in
            !(card.references ?? []).contains { LiveCard.normalized($0) == LiveCard.normalized(mine) }
        }
        merged.references = references.isEmpty ? nil : Array(references.prefix(5))
        let parcels = (card.tracking ?? []) + (old.tracking ?? []).filter { mine in
            !(card.tracking ?? []).contains { LiveCard.normalized($0) == LiveCard.normalized(mine) }
        }
        merged.tracking = parcels.isEmpty ? nil : Array(parcels.prefix(maxNumbers))
        cards[index] = merged
        return (cards, merged, false)
    }

    /// Cards saved before matching by order number, with doubles folded into one.
    public static func collapsed(_ cards: [LiveCard]) -> [LiveCard] {
        cards.sorted { $0.asOf < $1.asOf }.reduce(into: [LiveCard]()) { kept, card in kept = merge(card, into: kept).cards }
    }

    /// Cards a new one makes redundant: one made earlier from the same mail that ran over
    /// several days ("Amazon deliveries 4–9 Dec") while this one is a single day inside it. An
    /// order that arrives in parts is a card per arrival; the combined one goes.
    public static func superseded(by card: LiveCard, in cards: [LiveCard]) -> [LiveCard] {
        let day: TimeInterval = 86_400
        guard card.end.timeIntervalSince(card.start) <= day else { return [] }
        let key = LiveCard.normalized(card.key)
        return cards.filter { other in
            LiveCard.normalized(other.key) != key && !Set(other.conversations).isDisjoint(with: card.conversations)
                && other.end.timeIntervalSince(other.start) > day + 3600
                && card.start >= other.start && card.start < other.end
        }
    }

    private static func block(_ f: [String: MCPValue], sourceText: String, dropped: inout [String]) -> LiveBlock? {
        let s = { (name: String) in clip(f[name]?.string, maxText) }
        switch f["type"]?.string {
        case "header":
            guard let title = s("title"), !title.isEmpty else { return nil }
            return .header(title: brand(title), status: s("status"), subtitle: s("subtitle"))
        case "progress":
            let steps = (f["steps"]?.arrayValue ?? []).compactMap { clip($0.string, 40) }.prefix(6)
            guard steps.count >= 2 else { return nil }
            return .progress(steps: Array(steps), current: min(max(f["current"]?.int ?? 0, 0), steps.count - 1))
        case "row":
            guard let label = s("label"), !label.isEmpty else { return nil }
            return .row(LiveRow(label: label, value: clip(f["value"]?.string, 60), detail: s("detail")))
        case "list":
            let rows = rowsIn(f, limit: maxRows)
            return rows.isEmpty ? nil : .list(title: s("title"), rows: rows)
        case "facts":
            let rows = rowsIn(f, limit: 4).filter { $0.value != nil }
            return rows.isEmpty ? nil : .facts(rows)
        case "total":
            guard let label = s("label"), let value = clip(f["value"]?.string, 60) else { return nil }
            return .total(label: label, value: value)
        case "text":
            guard let text = s("text"), !text.isEmpty else { return nil }
            return .text(text)
        case "divider": return .divider
        case "link":
            guard let label = clip(f["label"]?.string, 40), let raw = f["url"]?.string, let url = URL(string: raw),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            guard appears(raw, in: sourceText) else { dropped.append(raw); return nil }
            return .link(label: label, url: url)
        default: return nil
        }
    }

    private static func rowsIn(_ f: [String: MCPValue], limit: Int) -> [LiveRow] {
        (f["rows"]?.arrayValue ?? []).prefix(limit).compactMap { value -> LiveRow? in
            guard case .object(let r) = value, let label = clip(r["label"]?.string, maxText), !label.isEmpty else { return nil }
            return LiveRow(label: label, value: clip(r["value"]?.string, 60), detail: clip(r["detail"]?.string, maxText))
        }
    }

    /// "Amazon delivery Wed" as "Amazon delivery": the card sits on its day already. Only a
    /// weekday name at the very end goes (in English or the device's language), never the
    /// whole title.
    /// A company as people say it: "Amazon.nl" is Amazon, "bol.com" is bol. Anything that
    /// isn't a bare web address stays as written.
    public static func brand(_ name: String) -> String {
        guard let match = name.range(of: #"^[\p{L}0-9][\p{L}0-9&'-]*(?=\.(?:[a-z]{2,6})(?:\.[a-z]{2})?$)"#, options: [.regularExpression, .caseInsensitive])
        else { return name }
        return String(name[match])
    }

    /// Weekday and month names, in English and this device's language.
    static let dateNames = dateNames(for: [Locale(identifier: "en"), .current])

    static func dateNames(for locales: [Locale]) -> Set<String> {
        var names = Set<String>()
        for locale in locales {
            var c = Calendar(identifier: .gregorian)
            c.locale = locale
            for name in c.weekdaySymbols + c.shortWeekdaySymbols + c.monthSymbols + c.shortMonthSymbols {
                names.insert(name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))
            }
        }
        return names
    }

    static func withoutTrailingDay(_ title: String, calendar: Calendar = .current) -> String {
        let names: Set<String>
        if let locale = calendar.locale, locale.identifier != Locale.current.identifier {
            names = dateNames(for: [locale]).union(Self.dateNames)
        } else {
            names = Self.dateNames
        }
        let trim = CharacterSet(charactersIn: ".,–-·/")
        func isDatePart(_ word: String) -> Bool {
            let w = word.lowercased().trimmingCharacters(in: trim)
            if names.contains(w) || ["on", "op", "am", "le", "el", "the"].contains(w) { return true }
            // "4", "4th", "04/12", "4–9": a day or a short date.
            let digits = w.replacingOccurrences(of: "(st|nd|rd|th|e)$", with: "", options: .regularExpression)
            return !digits.isEmpty && digits.allSatisfy { $0.isNumber || "/–-.".contains($0) } && digits.count <= 10
        }
        var words = title.split(separator: " ").map(String.init)
        var removed: [String] = []
        while words.count > 1, let last = words.last, isDatePart(last) { removed.append(words.removeLast()) }
        // Only a weekday or month makes it a date: "KL 1234" or "Room 12" stay.
        guard removed.contains(where: { names.contains($0.lowercased().trimmingCharacters(in: trim)) }) else { return title }
        return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,–-·"))
    }

    /// In the mail as written, or as HTML writes it (`&amp;` between parameters).
    static func appears(_ url: String, in text: String) -> Bool {
        text.contains(url) || text.contains(url.replacingOccurrences(of: "&", with: "&amp;"))
    }

    static func clip(_ text: String?, _ limit: Int) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    private static let dateParser = DateParser()

    public static func date(_ text: String) -> Date? {
        dateParser.parse(text)
    }

    private final class DateParser: @unchecked Sendable {
        private let lock = NSLock()
        private let iso = ISO8601DateFormatter()
        private let localDateTime: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
            return f
        }()
        private let localDate: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withFullDate]
            return f
        }()

        func parse(_ text: String) -> Date? {
            let candidate = text.count == 16 && text.dropFirst(10).first == "T" ? text + ":00" : text
            return lock.withLock {
                if let date = iso.date(from: candidate) { return date }
                let tz = TimeZone.current
                localDateTime.timeZone = tz
                if let date = localDateTime.date(from: candidate) { return date }
                localDate.timeZone = tz
                return localDate.date(from: candidate)
            }
        }
    }
}

extension MCPValue {
    public var arrayValue: [MCPValue]? { if case .array(let values) = self { values } else { nil } }
}

extension LiveCard {
    /// A whole day whose card shows a time window ("Window: 6 pm - 10 pm") moves into that
    /// window. Whether it moved.
    @discardableResult
    public mutating func placeInWindow(calendar: Calendar = .current) -> Bool {
        guard isAllDay, calendar.dateComponents([.day], from: start, to: end).day ?? 0 <= 1,
              let window = blocks.lazy.compactMap({ LiveCardInput.timeWindow(in: $0) }).first else { return false }
        let day = calendar.startOfDay(for: start)
        guard let from = calendar.date(byAdding: .minute, value: window.from, to: day),
              let to = calendar.date(byAdding: .minute, value: window.to, to: day), to > from else { return false }
        (start, end, isAllDay) = (from, to, false)
        return true
    }
}
