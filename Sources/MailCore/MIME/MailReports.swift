import Foundation

/// What was asked for when a message was sent: a read receipt (RFC 8098), a delivery report
/// (RFC 3461). Only what the protocols offer: no tracking pixels, no server of ours.
public struct ReceiptRequest: Hashable, Codable, Sendable {
    public var read: Bool
    public var delivery: Bool

    public init(read: Bool = false, delivery: Bool = false) {
        self.read = read
        self.delivery = delivery
    }

    public var isEmpty: Bool { !read && !delivery }
}

/// A read receipt or delivery report about a message: which one, what it says, and when.
/// Matched to the message it's about by `originalMessageID`.
public struct MailReport: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The recipient's app showed the message (a read receipt, disposition "displayed").
        case read
        /// The receiving server took the message (Action: delivered).
        case delivered
        /// It couldn't be delivered (Action: failed).
        case failed
        /// It hasn't been delivered yet; the server keeps trying (Action: delayed).
        case delayed
    }

    public var kind: Kind
    /// The Message-ID it's about, without angle brackets, lowercased.
    public var originalMessageID: String
    /// Who it's about (Final-Recipient), when the report says.
    public var recipient: String?

    public init(kind: Kind, originalMessageID: String, recipient: String? = nil) {
        self.kind = kind
        self.originalMessageID = Self.normalized(originalMessageID)
        self.recipient = recipient
    }

    /// `<abc@host>` and `ABC@host` alike as `abc@host`.
    public static func normalized(_ id: String) -> String {
        id.trimmingCharacters(in: CharacterSet(charactersIn: " <>\t\r\n")).lowercased()
    }

    /// The machine-readable part of a report: `message/disposition-notification` (RFC 8098 §3.2)
    /// or `message/delivery-status` (RFC 3464 §2). `original` is the Message-ID from the report's
    /// copy of the original headers, for delivery reports that don't carry an envelope id.
    public static func parse(type: String, fields text: String, original: String?) -> MailReport? {
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map(fieldsOf)
            .filter { !$0.isEmpty }
        switch type {
        case "message/disposition-notification":
            guard let fields = blocks.first, let id = fields["original-message-id"] ?? original,
                  let disposition = fields["disposition"] else { return nil }
            // "manual-action/MDN-sent-manually; displayed": the part after the semicolon.
            let shown = disposition.split(separator: ";").last.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
            guard shown.hasPrefix("displayed") else { return nil }
            return MailReport(kind: .read, originalMessageID: id, recipient: address(fields["final-recipient"]))
        case "message/delivery-status":
            guard let message = blocks.first else { return nil }
            guard let id = original ?? message["original-envelope-id"].map(xtextDecoded) else { return nil }
            // The first recipient's action decides; a report names one recipient in practice.
            guard let recipient = blocks.dropFirst().first(where: { $0["action"] != nil }) else { return nil }
            let kind: Kind? = switch recipient["action"]?.lowercased() {
            case "delivered", "relayed", "expanded": .delivered
            case "failed": .failed
            case "delayed": .delayed
            default: nil
            }
            guard let kind else { return nil }
            return MailReport(kind: kind, originalMessageID: id, recipient: address(recipient["final-recipient"]))
        default:
            return nil
        }
    }

    /// `Name: value` lines, names lowercased, continuation lines joined.
    static func fieldsOf(_ block: String) -> [String: String] {
        var fields: [String: String] = [:]
        var last: String?
        for line in block.split(separator: "\n", omittingEmptySubsequences: true) {
            if let first = line.first, first == " " || first == "\t", let last {
                fields[last, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if fields[name] == nil { fields[name] = value }
            last = name
        }
        return fields
    }

    /// `rfc822; sam@example.com` → `sam@example.com`.
    static func address(_ value: String?) -> String? {
        guard let value else { return nil }
        let address = value.split(separator: ";").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? value
        return address.isEmpty ? nil : address.lowercased()
    }

    /// An envelope id as SMTP writes it (RFC 3461 §4): `+XX` for characters outside 33–126 and
    /// for `+` and `=`.
    public static func xtext(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            if byte < 33 || byte > 126 || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "=") {
                out += String(format: "+%02X", byte)
            } else {
                out.append(Character(Unicode.Scalar(byte)))
            }
        }
        return out
    }

    static func xtextDecoded(_ text: String) -> String {
        var bytes: [UInt8] = []
        let utf8 = Array(text.utf8)
        var i = 0
        while i < utf8.count {
            if utf8[i] == UInt8(ascii: "+"), i + 2 < utf8.count,
               let value = UInt8(String(decoding: utf8[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                bytes.append(value)
                i += 3
            } else {
                bytes.append(utf8[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A read receipt Margin sends for a message that asked for one (RFC 8098): to the address it
/// asked for, about that message's Message-ID, saying it was displayed.
public struct ReadReceiptAnswer: Hashable, Codable, Sendable {
    public var originalMessageID: String
    /// The address the message came to (this mailbox's), named as the one who read it.
    public var reader: String
    public var subject: String

    public init(originalMessageID: String, reader: String, subject: String) {
        self.originalMessageID = MailReport.normalized(originalMessageID)
        self.reader = reader
        self.subject = subject
    }

    /// The `message/disposition-notification` fields.
    public func fields(reportingUA: String) -> String {
        [
            "Reporting-UA: \(reportingUA)",
            "Final-Recipient: rfc822; \(reader)",
            "Original-Message-ID: <\(originalMessageID)>",
            "Disposition: manual-action/MDN-sent-manually; displayed",
        ].joined(separator: "\r\n")
    }
}
