import Foundation

/// One mailbox address, with an optional display name.
public struct EmailAddress: Hashable, Codable, Sendable {
    public var name: String?
    public var address: String

    public init(name: String? = nil, address: String) {
        let trimmed = name?.trimmingCharacters(in: .whitespaces)
        self.name = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.address = address.trimmingCharacters(in: .whitespaces)
    }

    /// The name if there is one, otherwise the part before the @.
    public var displayName: String {
        if let name { return name }
        return address.split(separator: "@").first.map(String.init) ?? address
    }

    /// Lowercased part before the @, used for sender heuristics.
    public var localPart: String {
        address.split(separator: "@").first.map { $0.lowercased() } ?? ""
    }

    public var domain: String {
        address.split(separator: "@").last.map { $0.lowercased() } ?? ""
    }

    /// `"Name" <address>` for people to read and type: the recipient fields, quotes in a reply,
    /// what the assistant is shown. The name as it is, quoted when it has to be; just the
    /// address when there's no name.
    public var headerValue: String {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return address }
        return "\(Self.quotedIfNeeded(name, specials: ",;<>\"@:()[]")) <\(address)>"
    }

    /// The same as written into a message's From, To and Cc: a name with other than plain
    /// ASCII as encoded words, never inside quotes (RFC 2047 §5); a blank name left out, so no
    /// stray space comes before the address. iCloud refuses messages written otherwise
    /// ([HM108]).
    public var encodedHeaderValue: String {
        let cleanAddress = Self.stripHeaderBreaks(address)
        guard let rawName = name?.trimmingCharacters(in: .whitespaces), !rawName.isEmpty else { return cleanAddress }
        let cleanName = Self.stripHeaderBreaks(rawName)
        guard !cleanName.isEmpty else { return cleanAddress }
        // A dot is special in a header's phrase too (RFC 5322 §3.2.3), as in "Kaan M.".
        if cleanName.unicodeScalars.allSatisfy(\.isASCII) { return "\(Self.quotedIfNeeded(cleanName, specials: ",;<>\"@:()[].\\")) <\(cleanAddress)>" }
        return "\(MIMEWords.encodeWords(cleanName)) <\(cleanAddress)>"
    }

    private static func stripHeaderBreaks(_ text: String) -> String {
        text.filter { $0 != "\r" && $0 != "\n" && $0 != "\0" }
    }

    private static func quotedIfNeeded(_ name: String, specials: String) -> String {
        guard name.contains(where: { specials.contains($0) }) else { return name }
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Parses a typed list such as `Maya <maya@example.com>, sam@example.com`.
    /// Returns nil when any entry isn't an address.
    public static func parseList(_ text: String) -> [EmailAddress]? {
        var result: [EmailAddress] = []
        var current = ""
        var inQuotes = false
        var inAngle = false
        for char in text {
            switch char {
            case "\"": inQuotes.toggle(); current.append(char)
            case "<": inAngle = true; current.append(char)
            case ">": inAngle = false; current.append(char)
            case _ where (char == "," || char == ";") && !inQuotes && !inAngle:
                if !current.trimmingCharacters(in: .whitespaces).isEmpty {
                    guard let address = parseOne(current) else { return nil }
                    result.append(address)
                }
                current = ""
            default: current.append(char)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let address = parseOne(current) else { return nil }
            result.append(address)
        }
        return result
    }

    static func parseOne(_ raw: String) -> EmailAddress? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
            let address = String(text[text.index(after: open)..<close])
            let name = String(text[..<open]).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            return isValid(address) ? EmailAddress(name: name, address: address) : nil
        }
        return isValid(text) ? EmailAddress(address: text) : nil
    }

    public static func isValid(_ address: String) -> Bool {
        guard !address.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return false }
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !address.contains(" ")
    }
}
