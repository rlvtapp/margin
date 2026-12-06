import Foundation
import ImageIO

/// A mailbox's company logo: the icon its own domain publishes for phones and browsers
/// (`apple-touch-icon` and friends). Asked of that domain only, never of a third-party service,
/// and kept on the device. Free-mail domains (gmail.com, outlook.com…) have no logo of their own.
public actor DomainLogos {
    /// Smaller icons look blurry on an avatar.
    static let minimumSide = 48
    /// A logo is a small picture; anything bigger isn't one.
    static let maximumBytes = 1_000_000
    /// How long a domain without a usable icon is left alone.
    static let retryAfter: TimeInterval = 7 * 24 * 3600
    /// How long a site that couldn't be reached is left alone in this session: a list full of
    /// avatars asks again each time a row appears.
    static let unreachableFor: TimeInterval = 15 * 60
    /// Sites asked at once.
    static let atOnce = 3

    private let folder: URL?
    private let fetch: @Sendable (URL) async throws -> (Data, URLResponse)
    private var misses: [String: Date] = [:]
    private var inFlight: [String: Task<LookUp, Never>] = [:]
    private var unreachable: [String: Date] = [:]
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// What asking a site gave: its icon, an answer without one, or no answer at all.
    enum LookUp: Sendable { case found(Data), none, unreachable }

    /// `folder` nil keeps nothing on disk (previews and tests).
    public init(folder: URL?, fetch: @escaping @Sendable (URL) async throws -> (Data, URLResponse) = DomainLogos.fetchQuietly) {
        self.folder = folder
        self.fetch = fetch
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        if let folder {
            // Older builds noted a miss when the network failed too, which hid a logo for a week.
            // misses-2 came before the schema.org image and the square check, which find more logos.
            for old in ["misses.json", "misses-2.json"] { try? FileManager.default.removeItem(at: folder.appending(path: old)) }
            if let data = try? Data(contentsOf: folder.appending(path: Self.missesFile)),
               let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
                misses = saved
            }
        }
    }

    static let missesFile = "misses-3.json"

    /// Strict RFC hostname check: `[a-z0-9.-]`, at least two valid labels, no `/`, `..`, or leading/trailing `.`.
    static func isValidDomain(_ domain: String) -> Bool {
        guard !domain.isEmpty, domain.count <= 253,
              !domain.hasPrefix("."), !domain.hasSuffix("."), !domain.contains("..") else { return false }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            guard let first = label.first, let last = label.last,
                  first.isASCII && (first.isLetter || first.isNumber),
                  last.isASCII && (last.isLetter || last.isNumber) else { return false }
            guard label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return false }
        }
        return true
    }

    /// Whether `url` uses HTTPS and points to `domain` or a subdomain of `domain`.
    static func isSameDomain(_ url: URL, domain: String) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let normalized = domain.lowercased()
        return host == normalized || host.hasSuffix("." + normalized)
    }

    /// Whether a domain could have a logo of its own.
    public static func isCompanyDomain(_ domain: String) -> Bool {
        let lower = domain.lowercased()
        guard isValidDomain(lower), !lower.hasSuffix("privaterelay.appleid.com"),
              ![".example", ".test", ".invalid", ".local", ".localhost"].contains(where: lower.hasSuffix) else { return false }
        return !ProviderCatalog.all.contains { $0.domains.contains(lower) } && !freeMail.contains(lower)
    }

    /// Free-mail domains beyond the providers Margin lists.
    private static let freeMail: Set<String> = [
        "hotmail.nl", "hotmail.fr", "hotmail.de", "live.nl", "outlook.fr", "yahoo.nl", "ziggo.nl", "kpnmail.nl",
        "planet.nl", "home.nl", "xs4all.nl", "t-online.de", "web.de", "gmx.com", "mail.com", "yandex.com", "qq.com",
        "163.com", "icloud.com", "proton.me", "tutanota.com", "hey.com",
    ]

    /// The saved logo, if one was found before.
    public func saved(for domain: String) -> Data? {
        let lower = domain.lowercased()
        guard folder != nil, Self.isValidDomain(lower) else { return nil }
        return try? Data(contentsOf: file(for: lower))
    }

    /// The logo for a company domain: saved, or looked up once (and again after a week if the
    /// site had none; after a few minutes, or on the next start, if it couldn't be reached). Nil for free-mail domains and sites
    /// without a usable icon.
    public func logo(for domain: String) async -> Data? {
        let domain = domain.lowercased()
        guard Self.isCompanyDomain(domain) else { return nil }
        if let saved = saved(for: domain) { return saved }
        if let missed = misses[domain], Date().timeIntervalSince(missed) < Self.retryAfter { return nil }
        if let missed = unreachable[domain], Date().timeIntervalSince(missed) < Self.unreachableFor { return nil }
        if let running = inFlight[domain] {
            if case .found(let data) = await running.value { return data }
            return nil
        }
        let task = Task {
            await self.takeTurn()
            let result = await self.lookUp(domain)
            self.endTurn()
            return result
        }
        inFlight[domain] = task
        let result = await task.value
        inFlight[domain] = nil
        switch result {
        case .found(let data):
            if let folder { try? data.write(to: file(for: domain, in: folder)) }
            return data
        case .none:
            // Only a site that answered without a usable icon is left alone for a while.
            misses[domain] = Date()
            if let folder, let data = try? JSONEncoder().encode(misses) { try? data.write(to: folder.appending(path: Self.missesFile)) }
            return nil
        case .unreachable:
            // Offline, a timeout or a refused request: not noted on disk, asked again soon.
            unreachable[domain] = Date()
            return nil
        }
    }

    private func takeTurn() async {
        if running < Self.atOnce { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func endTurn() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }

    private func lookUp(_ domain: String) async -> LookUp {
        guard Self.isValidDomain(domain) else { return .none }
        var reached = false
        for host in [domain, "www.\(domain)"] {
            guard let home = URL(string: "https://\(host)/") else { continue }
            var candidates: [URL] = []
            if let (data, response) = try? await fetch(home) {
                reached = true
                let finalURL = response.url ?? home
                if Self.isSameDomain(finalURL, domain: domain) {
                    // Lossy: a page cut mid-character, or not quite UTF-8, still names its icons.
                    let page = String(decoding: data.prefix(400_000), as: UTF8.self)
                    // Redirects (to www, or a language path) set the base for relative links.
                    candidates = Self.iconLinks(in: page, base: finalURL)
                }
            }
            // The usual places, for sites that don't name their icons (apple.com); favicon.ico
            // last, since most are too small but some carry a large size too.
            candidates += ["/apple-touch-icon.png", "/apple-touch-icon-precomposed.png", "/favicon.ico"]
                .compactMap { URL(string: $0, relativeTo: home)?.absoluteURL }
            var tried: Set<URL> = []
            for url in candidates where Self.isSameDomain(url, domain: domain) && tried.insert(url).inserted {
                guard let (data, response) = try? await fetch(url) else { continue }
                reached = true
                if let finalURL = response.url, !Self.isSameDomain(finalURL, domain: domain) { continue }
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= Self.maximumBytes,
                      let image = Self.usableImage(data) else { continue }
                return .found(image)
            }
        }
        return reached ? .none : .unreachable
    }

    /// Icons a page names, best first: apple-touch-icon, then other icons by declared size.
    /// SVG is left out (iOS can't draw it as an image).
    static func iconLinks(in html: String, base: URL) -> [URL] {
        let pattern = #"<link\b[^>]*>"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var found: [(url: URL, score: Int)] = []
        for match in expression.matches(in: html, range: range) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            guard let rel = attribute("rel", in: tag)?.lowercased(), rel.contains("icon"),
                  let href = attribute("href", in: tag), !href.lowercased().hasSuffix(".svg"),
                  attribute("type", in: tag)?.lowercased() != "image/svg+xml",
                  let url = URL(string: href, relativeTo: base)?.absoluteURL else { continue }
            let side = attribute("sizes", in: tag)?.lowercased().split(separator: "x").first.flatMap { Int($0) } ?? 0
            let score = (rel.contains("apple-touch-icon") ? 10_000 : 0) + side
            found.append((url, score))
        }
        // The logo a page gives search engines (google.com names no icon big enough, only this).
        if let meta = try? NSRegularExpression(pattern: #"<meta\b[^>]*>"#, options: .caseInsensitive) {
            for match in meta.matches(in: html, range: range) {
                guard let tagRange = Range(match.range, in: html) else { continue }
                let tag = String(html[tagRange])
                guard attribute("itemprop", in: tag)?.lowercased() == "image", let content = attribute("content", in: tag),
                      !content.lowercased().hasSuffix(".svg"), let url = URL(string: content, relativeTo: base)?.absoluteURL else { continue }
                found.append((url, -1))
            }
        }
        return found.sorted { $0.score > $1.score }.map(\.url)
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = expression.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in 2...4 {
            if let range = Range(match.range(at: group), in: tag) { return String(tag[range]) }
        }
        return nil
    }

    /// A square bitmap at least `minimumSide` pixels on its shorter side.
    static func isUsableImage(_ data: Data) -> Bool { usableImage(data) != nil }

    /// The picture at least `minimumSide` pixels on its shorter side, or nil. A favicon.ico
    /// holding several sizes gives its largest as a PNG, since the first is often 16 pixels.
    static func usableImage(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let sides = (0..<CGImageSourceGetCount(source)).map { index -> Int in
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { return 0 }
            // A wide banner isn't a logo: it would be cropped to its middle.
            guard max(width, height) * 4 <= min(width, height) * 5 else { return 0 }
            return min(width, height)
        }
        guard let best = sides.indices.max(by: { sides[$0] < sides[$1] }), sides[best] >= minimumSide else { return nil }
        if sides.count == 1 { return data }
        guard let image = CGImageSourceCreateImageAtIndex(source, best, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private func file(for domain: String, in folder: URL? = nil) -> URL {
        (folder ?? self.folder ?? FileManager.default.temporaryDirectory).appending(path: "\(domain).logo")
    }

    private final class SameDomainRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        let allowedDomain: String
        init(url: URL) {
            let host = (url.host ?? "").lowercased()
            self.allowedDomain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            if let target = request.url, !allowedDomain.isEmpty, DomainLogos.isSameDomain(target, domain: allowedDomain) {
                return request
            }
            return nil
        }
    }

    /// A plain fetch with a short timeout, no cookies, and redirects restricted to the same domain.
    public static let fetchQuietly: @Sendable (URL) async throws -> (Data, URLResponse) = { url in
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        let delegate = SameDomainRedirectDelegate(url: url)
        return try await URLSession.shared.data(for: request, delegate: delegate)
    }
}

extension ProviderCatalog {
    /// The provider an account belongs to: the one chosen when it was added, or the one whose
    /// servers it uses (a Microsoft 365 address on its own domain still reads as Microsoft).
    public static func preset(for account: MailAccount) -> ProviderPreset? {
        if let id = account.providerID, let found = preset(id: id) { return found }
        if let byDomain = preset(forDomain: account.address.domain) { return byDomain }
        if case .graph = account.connection { return preset(id: "microsoft") }
        guard case .imap(let incoming, _) = account.connection else {
            if case .jmap(let url) = account.connection { return all.first { $0.connection == .jmap(sessionURL: url) } }
            return nil
        }
        return all.first { preset in
            if case .imap(let known, _) = preset.connection { return known.host.lowercased() == incoming.host.lowercased() }
            return false
        }
    }
}

/// Where a company's logo stands in for a sender's initials (Settings → Reading), when your
/// address books have no picture of them.
public enum SenderLogos: String, CaseIterable, Sendable {
    /// Initials for everyone.
    case off
    /// Shops, banks, newsletters and other mail no person wrote; people keep their initials.
    case services
    /// Everyone writing from a company's own domain, colleagues too.
    case everyone

    public static let key = "senderLogos"
    public static let standard = SenderLogos.services

    /// The company whose logo a sender gets, or nil. `automated` is what the message's headers
    /// say (`InboxSplit`); a no-reply or orders address counts as automated on its own.
    public func domain(for address: String, automated: Bool) -> String? {
        guard self != .off, let domain = LiveCard.companyDomain(of: address) else { return nil }
        return self == .everyone || automated || Self.isServiceAddress(address) ? domain : nil
    }

    /// An address a system sends from rather than a person: no-reply, orders, news and the like.
    public static func isServiceAddress(_ address: String) -> Bool {
        let local = LiveCard.unrelayed(address).split(separator: "@").first.map { $0.lowercased() } ?? ""
        let words = local.split(whereSeparator: { !$0.isLetter }).map(String.init)
        if local.contains("noreply") || local.contains("donotreply") || local.contains("no-reply") || local.contains("no_reply") { return true }
        return words.contains { serviceWords.contains($0) }
    }

    private static let serviceWords: Set<String> = [
        "info", "news", "newsletter", "newsletters", "nieuwsbrief", "order", "orders", "bestelling", "shipping", "delivery",
        "dispatch", "tracking", "notification", "notifications", "notify", "alerts", "alert", "updates", "update", "support",
        "service", "customerservice", "klantenservice", "billing", "invoice", "invoices", "receipt", "receipts", "payments",
        "account", "accounts", "security", "verify", "hello", "hi", "team", "store", "shop", "marketing", "mailer", "bounce",
        "automated", "auto", "bookings", "booking", "reservations", "confirmation", "welcome", "members", "community",
    ]
}
