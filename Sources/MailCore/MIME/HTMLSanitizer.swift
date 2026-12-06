import Foundation

/// HTML mail made safe to show. The renderer also runs with scripts off and the network
/// blocked; this is the second lock, so neither one has to be perfect alone.
public struct SafeHTML: Hashable, Sendable {
    public var html: String
    /// Images, stylesheets and fonts the message would fetch from the internet. Each fetch
    /// tells the sender you opened it, so they stay blocked until allowed.
    public var remoteResources: Int
    /// Remote images that look like tracking pixels (1×1, or hidden).
    public var trackers: Int
    /// The message says it was designed for dark backgrounds.
    public var supportsDarkMode: Bool
    /// Pictures of any kind: images, picture and SVG elements, background images. Only mail
    /// without them is turned dark, so a picture is never shown with its colours turned around.
    public var hasPictures = false
    /// Trackers taken out by tracker blocking, by where they came from ("list-manage.com").
    public var blockedTrackers: [String] = []
    /// Links that went through a tracker and now go straight to where they point.
    public var cleanedLinks = 0

    public var hasRemoteContent: Bool { remoteResources > 0 }
}

public enum HTMLSanitizer {
    /// With `blockTrackers`, tracking pixels are removed and links untracked (see TrackerBlocker),
    /// so loading pictures no longer tells the sender you opened the mail.
    public static func sanitize(_ input: String, blockTrackers: Bool = false) -> SafeHTML {
        let html = stripDangerous(input)

        let trackers = count(in: html, pattern: "<img\\b(?=[^>]*https?://)(?=[^>]*(width\\s*=\\s*[\"']?[01][\"'\\s>/]|height\\s*=\\s*[\"']?[01][\"'\\s>/]|display\\s*:\\s*none))[^>]*>")
        // <meta name="color-scheme" content="light dark">, CSS `color-scheme: light dark`,
        // or styles written for a dark appearance.
        let dark = count(in: html, pattern: "<meta\\b[^>]*color-scheme[^>]*content\\s*=\\s*[\"'][^\"']*dark")
            + count(in: html, pattern: "color-scheme\\s*:[^;}\"']*dark")
            + count(in: html, pattern: "prefers-color-scheme\\s*:\\s*dark") > 0
        var safe = SafeHTML(html: html, remoteResources: countRemoteResources(in: html), trackers: trackers, supportsDarkMode: dark)
        safe.hasPictures = count(in: html, pattern: "<(img|picture|svg|video|canvas)\\b|background-image\\s*:|\\bbackground\\s*=|url\\(") > 0
        if blockTrackers {
            let cleaned = TrackerBlocker.clean(html)
            // Re-sanitize after removing tracker tags so tag removal cannot reassemble dangerous markup.
            let finalHTML = stripDangerous(cleaned.html)
            safe.html = finalHTML
            safe.blockedTrackers = cleaned.blocked
            safe.cleanedLinks = cleaned.cleanedLinks
            safe.trackers = max(trackers, cleaned.blocked.count)
            safe.remoteResources = countRemoteResources(in: finalHTML)
        }
        return safe
    }

    private static let dangerousTags = [
        "script", "iframe", "object", "embed", "applet", "frameset", "frame", "noscript", "template",
        "foreignobject", "animate", "set", "animatemotion", "animatetransform", "math",
    ]

    private static let urlAttributeNames: Set<String> = [
        "href", "src", "action", "formaction", "background", "poster", "xlink:href", "dynsrc", "lowsrc",
    ]

    /// Strips dangerous tags, event handlers, `srcdoc`, and dangerous URL schemes in a bounded
    /// fixed-point loop so nested/split payloads like `<scr<script></script>ipt>` cannot survive.
    private static func stripDangerous(_ input: String) -> String {
        var html = input
        for _ in 0..<5 {
            let before = html
            // Elements that run code, embed other pages, or redirect: strip paired blocks to a
            // fixed point before stripping stray opening tags so nested payloads like
            // `<scr<script></script>ipt>alert(1)</script>` lose their body too.
            for _ in 0..<5 {
                let pairedBefore = html
                for tag in dangerousTags {
                    html = html.replacing(pattern: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)\\s*>", with: "")
                }
                if html == pairedBefore { break }
            }
            for tag in dangerousTags {
                html = html.replacing(pattern: "<\(tag)\\b[^>]*/?>", with: "")
            }
            html = html.replacing(pattern: "<meta\\b[^>]*http-equiv\\s*=\\s*[\"']?refresh[^>]*>", with: "")
            html = html.replacing(pattern: "<base\\b[^>]*>", with: "")
            // Forms could post what you type to anywhere; keep their content, drop the form.
            html = html.replacing(pattern: "</?form\\b[^>]*>", with: "")
            // Strip event handlers (including slash- or quote-separated), `srcdoc`, and dangerous URLs inside tags.
            html = sanitizeTagAttributes(html)
            if html == before { break }
        }
        return html
    }

    private static func countRemoteResources(in html: String) -> Int {
        count(in: html, pattern: "(src|background|srcset)\\s*=\\s*[\"']?\\s*(?:https?:)?//")
            + count(in: html, pattern: "url\\s*\\(\\s*[\"']?\\s*(?:https?:)?//")
            + count(in: html, pattern: "<link\\b[^>]*href\\s*=\\s*[\"']?\\s*(?:https?:)?//")
            + count(in: html, pattern: "@import\\s+[\"']\\s*(?:https?:)?//")
    }

    /// Scans HTML start tags respecting quoted values and removes event-handler attributes (`on*`),
    /// `srcdoc`, and neutralizes dangerous URL attributes without touching text outside tags or
    /// harmless attribute values.
    private static func sanitizeTagAttributes(_ html: String) -> String {
        guard html.contains("<") else { return html }
        var output = ""
        output.reserveCapacity(html.count)
        let end = html.endIndex
        var cursor = html.startIndex

        while cursor < end {
            guard let lt = html[cursor...].firstIndex(of: "<") else {
                output.append(contentsOf: html[cursor...])
                break
            }
            output.append(contentsOf: html[cursor..<lt])
            let afterLT = html.index(after: lt)
            guard afterLT < end, isASCIIAlpha(html[afterLT]) else {
                output.append("<")
                cursor = afterLT
                continue
            }
            // Read tag name.
            var pos = afterLT
            while pos < end, isTagNameChar(html[pos]) { pos = html.index(after: pos) }
            output.append(contentsOf: html[lt..<pos])

            // Parse attributes until `>` (respecting quoted attribute values).
            while pos < end {
                let ch = html[pos]
                if ch == ">" {
                    output.append(">")
                    pos = html.index(after: pos)
                    break
                }
                if ch.isWhitespace || ch == "/" {
                    let sepStart = pos
                    while pos < end, html[pos].isWhitespace || html[pos] == "/" {
                        pos = html.index(after: pos)
                    }
                    // Keep self-closing `/>` or plain whitespace; normalize slashes before attributes to space.
                    if pos < end, html[pos] == ">" {
                        output.append(contentsOf: html[sepStart..<pos])
                    } else if html[sepStart..<pos].contains("/") {
                        output.append(" ")
                    } else {
                        output.append(contentsOf: html[sepStart..<pos])
                    }
                    continue
                }
                // Attribute name.
                let attrStart = pos
                while pos < end {
                    let c = html[pos]
                    if c == "=" || c == ">" || c == "/" || c.isWhitespace { break }
                    pos = html.index(after: pos)
                }
                let attrName = String(html[attrStart..<pos])
                let lowerName = attrName.lowercased()

                // Optional whitespace before `=`.
                var look = pos
                while look < end, html[look].isWhitespace { look = html.index(after: look) }

                var hasValue = false
                var valueQuote: Character? = nil
                var valueInnerStart = pos
                var valueInnerEnd = pos
                var valueEnd = pos
                var beforeValueEnd = pos

                if look < end, html[look] == "=" {
                    hasValue = true
                    var valPos = html.index(after: look)
                    while valPos < end, html[valPos].isWhitespace { valPos = html.index(after: valPos) }
                    beforeValueEnd = valPos
                    if valPos < end, html[valPos] == "\"" || html[valPos] == "'" {
                        let q = html[valPos]
                        valueQuote = q
                        valueInnerStart = html.index(after: valPos)
                        var qEnd = valueInnerStart
                        while qEnd < end, html[qEnd] != q { qEnd = html.index(after: qEnd) }
                        valueInnerEnd = qEnd
                        valueEnd = qEnd < end ? html.index(after: qEnd) : qEnd
                    } else {
                        valueInnerStart = valPos
                        var uEnd = valPos
                        while uEnd < end, !html[uEnd].isWhitespace && html[uEnd] != ">" {
                            uEnd = html.index(after: uEnd)
                        }
                        valueInnerEnd = uEnd
                        valueEnd = uEnd
                    }
                    pos = valueEnd
                }

                let isEventHandler = hasValue && lowerName.hasPrefix("on") && lowerName.count > 2
                    && lowerName.dropFirst(2).allSatisfy(isASCIIAlpha)
                if isEventHandler || lowerName == "srcdoc" {
                    output.append(" ")
                    continue
                }
                if hasValue, urlAttributeNames.contains(lowerName) {
                    let rawValue = String(html[valueInnerStart..<valueInnerEnd])
                    if isDangerousURL(rawValue) {
                        output.append(contentsOf: html[attrStart..<beforeValueEnd])
                        if let q = valueQuote {
                            output.append(q)
                            output.append("#")
                            output.append(q)
                        } else {
                            output.append("#")
                        }
                        continue
                    }
                }
                output.append(contentsOf: html[attrStart..<pos])
            }
            cursor = pos
        }
        return output
    }

    private static func isASCIIAlpha(_ ch: Character) -> Bool {
        ch.isASCII && ((ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z"))
    }

    private static func isTagNameChar(_ ch: Character) -> Bool {
        isASCIIAlpha(ch) || (ch.isASCII && ch.isNumber) || ch == "-" || ch == ":"
    }

    static func neutralizingURLs(_ html: String) -> String {
        sanitizeTagAttributes(html)
    }

    private static let semicolonlessNumericEntity = try! NSRegularExpression(pattern: "&#(x[0-9a-f]+|[0-9]+);?", options: [.caseInsensitive])

    /// Whether a link or source runs script or replaces the mail with another page.
    static func isDangerousURL(_ raw: String) -> Bool {
        // Browsers ignore spaces, tabs, newlines and control characters inside the scheme, and
        // decode references like &#x6A;, &#X6A, &#106 or &colon; first (with or without `;`).
        var decoded = raw
            .replacing(pattern: "&colon;?", with: ":")
            .replacing(pattern: "&tab;?", with: "")
            .replacing(pattern: "&newline;?", with: "")
        if decoded.contains("&#") {
            for match in semicolonlessNumericEntity.matches(in: decoded, range: NSRange(decoded.startIndex..., in: decoded)).reversed() {
                guard let whole = Range(match.range, in: decoded), let value = Range(match.range(at: 1), in: decoded) else { continue }
                let digits = decoded[value]
                let code = digits.hasPrefix("x") || digits.hasPrefix("X") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                if let scalar = code.flatMap(Unicode.Scalar.init) {
                    decoded.replaceSubrange(whole, with: String(Character(scalar)))
                }
            }
        }
        decoded = HTMLText.decodeEntities(decoded)
        let compact = String(decoded.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) })
            .lowercased()
        for scheme in [
            "javascript:", "vbscript:", "livescript:",
            "data:text/html", "data:application/xhtml", "data:image/svg+xml",
            "data:text/xml", "data:application/xml",
        ] where compact.hasPrefix(scheme) {
            return true
        }
        return false
    }

    private static let regexCache = RegexCache()

    static func regex(_ pattern: String) -> NSRegularExpression? {
        regexCache.get(pattern)
    }

    private static func count(in text: String, pattern: String) -> Int {
        guard let regex = regex(pattern) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private final class RegexCache: @unchecked Sendable {
        private let lock = NSLock()
        private var table: [String: NSRegularExpression] = [:]
        func get(_ pattern: String) -> NSRegularExpression? {
            lock.withLock {
                if let cached = table[pattern] { return cached }
                guard let compiled = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
                table[pattern] = compiled
                return compiled
            }
        }
    }
}

extension String {
    fileprivate func replacing(pattern: String, with template: String) -> String {
        guard let regex = HTMLSanitizer.regex(pattern) else { return self }
        return regex.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: template)
    }
}
