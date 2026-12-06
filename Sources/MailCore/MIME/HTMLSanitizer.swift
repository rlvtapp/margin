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

    /// Scans HTML start tags by Unicode scalar (not grapheme cluster, so a combining mark like
    /// U+034F right after `>` in preheader spacers cannot merge with `>` and hide the tag end),
    /// respecting quoted values and removing event-handler attributes (`on*`), `srcdoc`, and
    /// neutralizing dangerous URL attributes without touching text outside tags or harmless values.
    private static func sanitizeTagAttributes(_ html: String) -> String {
        let scalars = html.unicodeScalars
        guard scalars.contains("<") else { return html }
        var output = ""
        output.reserveCapacity(html.count)
        let end = scalars.endIndex
        var cursor = scalars.startIndex

        while cursor < end {
            guard let lt = scalars[cursor...].firstIndex(of: "<") else {
                output.unicodeScalars.append(contentsOf: scalars[cursor...])
                break
            }
            output.unicodeScalars.append(contentsOf: scalars[cursor..<lt])
            let afterLT = scalars.index(after: lt)
            guard afterLT < end, isASCIIAlpha(scalars[afterLT]) else {
                output.unicodeScalars.append("<")
                cursor = afterLT
                continue
            }
            // Read tag name.
            var pos = afterLT
            while pos < end, isTagNameChar(scalars[pos]) { pos = scalars.index(after: pos) }
            output.unicodeScalars.append(contentsOf: scalars[lt..<pos])

            // Parse attributes until `>` (respecting quoted attribute values).
            while pos < end {
                let sc = scalars[pos]
                if sc == ">" {
                    output.unicodeScalars.append(">")
                    pos = scalars.index(after: pos)
                    break
                }
                if isWhitespace(sc) || sc == "/" {
                    let sepStart = pos
                    var sawSlash = false
                    while pos < end, isWhitespace(scalars[pos]) || scalars[pos] == "/" {
                        if scalars[pos] == "/" { sawSlash = true }
                        pos = scalars.index(after: pos)
                    }
                    // Keep self-closing `/>` or plain whitespace; normalize slashes before attributes to space.
                    if pos < end, scalars[pos] == ">" {
                        output.unicodeScalars.append(contentsOf: scalars[sepStart..<pos])
                    } else if sawSlash {
                        output.unicodeScalars.append(" ")
                    } else {
                        output.unicodeScalars.append(contentsOf: scalars[sepStart..<pos])
                    }
                    continue
                }
                // Attribute name.
                let attrStart = pos
                while pos < end {
                    let c = scalars[pos]
                    if c == "=" || c == ">" || c == "/" || isWhitespace(c) { break }
                    pos = scalars.index(after: pos)
                }
                let attrName = String(scalars[attrStart..<pos])
                let lowerName = attrName.lowercased()

                // Optional whitespace before `=`.
                var look = pos
                while look < end, isWhitespace(scalars[look]) { look = scalars.index(after: look) }

                var hasValue = false
                var valueQuote: Unicode.Scalar? = nil
                var valueInnerStart = pos
                var valueInnerEnd = pos
                var valueEnd = pos
                var beforeValueEnd = pos

                if look < end, scalars[look] == "=" {
                    hasValue = true
                    var valPos = scalars.index(after: look)
                    while valPos < end, isWhitespace(scalars[valPos]) { valPos = scalars.index(after: valPos) }
                    beforeValueEnd = valPos
                    if valPos < end, scalars[valPos] == "\"" || scalars[valPos] == "'" {
                        let q = scalars[valPos]
                        valueQuote = q
                        valueInnerStart = scalars.index(after: valPos)
                        var qEnd = valueInnerStart
                        while qEnd < end, scalars[qEnd] != q { qEnd = scalars.index(after: qEnd) }
                        valueInnerEnd = qEnd
                        valueEnd = qEnd < end ? scalars.index(after: qEnd) : qEnd
                    } else {
                        valueInnerStart = valPos
                        var uEnd = valPos
                        while uEnd < end, !isWhitespace(scalars[uEnd]) && scalars[uEnd] != ">" {
                            uEnd = scalars.index(after: uEnd)
                        }
                        valueInnerEnd = uEnd
                        valueEnd = uEnd
                    }
                    pos = valueEnd
                }

                let isEventHandler = hasValue && lowerName.hasPrefix("on") && lowerName.count > 2
                    && lowerName.unicodeScalars.dropFirst(2).allSatisfy(isASCIIAlpha)
                if isEventHandler || lowerName == "srcdoc" {
                    output.unicodeScalars.append(" ")
                    continue
                }
                if hasValue, urlAttributeNames.contains(lowerName) {
                    let rawValue = String(scalars[valueInnerStart..<valueInnerEnd])
                    if isDangerousURL(rawValue) {
                        output.unicodeScalars.append(contentsOf: scalars[attrStart..<beforeValueEnd])
                        if let q = valueQuote {
                            output.unicodeScalars.append(q)
                            output.unicodeScalars.append("#")
                            output.unicodeScalars.append(q)
                        } else {
                            output.unicodeScalars.append("#")
                        }
                        continue
                    }
                }
                output.unicodeScalars.append(contentsOf: scalars[attrStart..<pos])
            }
            cursor = pos
        }
        return output
    }

    private static func isASCIIAlpha(_ sc: Unicode.Scalar) -> Bool {
        (sc.value >= 0x61 && sc.value <= 0x7A) || (sc.value >= 0x41 && sc.value <= 0x5A)
    }

    private static func isTagNameChar(_ sc: Unicode.Scalar) -> Bool {
        isASCIIAlpha(sc) || (sc.value >= 0x30 && sc.value <= 0x39) || sc == "-" || sc == ":"
    }

    private static func isWhitespace(_ sc: Unicode.Scalar) -> Bool {
        sc.value == 0x20 || sc.value == 0x09 || sc.value == 0x0A || sc.value == 0x0C || sc.value == 0x0D
            || sc.properties.isWhitespace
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
