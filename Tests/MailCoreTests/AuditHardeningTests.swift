import Foundation
import Testing
@testable import MailCore

@Suite struct AuditHardeningTests {
    // MARK: - HTML Sanitizer, MIME & TrackerBlocker

    @Test func htmlSanitizerBlocksNestedTagsAndTrackerReassembly() {
        let nested = "<scr<script></script>ipt>alert(1)</script><scr<iframe/>ipt>alert(2)</script>"
        let safeNested = HTMLSanitizer.sanitize(nested).html.lowercased()
        #expect(!safeNested.contains("<script"))
        #expect(!safeNested.contains("alert(1)"))
        #expect(!safeNested.contains("alert(2)"))

        let trackerReassembly = #"<scr<img src="https://t.example/pixel.gif" width="1" height="1">ipt>alert(3)</script>"#
        let safeTracked = HTMLSanitizer.sanitize(trackerReassembly, blockTrackers: true).html.lowercased()
        #expect(!safeTracked.contains("<script"))
        #expect(!safeTracked.contains("alert(3)"))

        let slashHandlers = #"<img src="x"/onerror=alert(1)><svg/x/onload=alert(2)>"#
        let safeHandlers = HTMLSanitizer.sanitize(slashHandlers).html.lowercased()
        #expect(!safeHandlers.contains("onerror"))
        #expect(!safeHandlers.contains("onload"))
    }

    @Test func htmlSanitizerDecodesUppercaseAndSemicolonlessEntitiesAndRemoteCSS() {
        #expect(HTMLText.decodeEntities("&#X6A;") == "j")
        #expect(HTMLSanitizer.isDangerousURL("&#X6A;avascript:alert(1)"))
        #expect(HTMLSanitizer.isDangerousURL("&#106avascript:alert(1)"))
        #expect(HTMLSanitizer.isDangerousURL("data:text/xml,<x/>"))
        #expect(HTMLSanitizer.isDangerousURL("data:application/xml,<x/>"))

        #expect(HTMLSanitizer.sanitize(#"<img src="//cdn.example/a.png">"#).remoteResources == 1)
        #expect(HTMLSanitizer.sanitize(#"<style>@import "https://cdn.example/a.css";</style>"#).remoteResources == 1)
        #expect(HTMLSanitizer.sanitize(#"<style>@import "//cdn.example/b.css";</style>"#).remoteResources == 1)
    }

    @Test func inlineImagesRejectSVGAndMalformedMIME() {
        let html = #"<img src="cid:svg1"><img src="cid:bad1"><img src="cid:ok1">"#
        let attachments = [
            AttachmentInfo(filename: "a.svg", mimeType: "image/svg+xml", data: Data("<svg/>".utf8), contentID: "svg1"),
            AttachmentInfo(filename: "b.png", mimeType: "image/png\" onload=\"alert(1)", data: Data([1, 2, 3]), contentID: "bad1"),
            AttachmentInfo(filename: "c.png", mimeType: "image/png", data: Data([4, 5, 6]), contentID: "ok1"),
        ]
        let embedded = MessageBody(text: "", html: html, attachments: attachments).embeddingInlineImages()
        let outHTML = embedded.html ?? ""
        #expect(!outHTML.contains("image/svg+xml"))
        #expect(!outHTML.contains("onload"))
        #expect(outHTML.contains("data:image/png;base64,"))
        #expect(embedded.attachments.map(\.filename) == ["a.svg", "b.png"])
    }

    @Test func trackerBlockerBoundsRecursionAndRejectsNonHTTP() {
        var nested = "https://dest.example/final"
        for i in 0..<10 {
            let encoded = nested.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
            nested = "https://t\(i).example/click?url=\(encoded)"
        }
        let cleaned = TrackerBlocker.cleanLink(nested)
        #expect(!cleaned.isEmpty)

        let jsRedirect = "https://tracker.example/click?url=javascript%3Aalert(1)"
        #expect(TrackerBlocker.cleanLink(jsRedirect) == jsRedirect)
    }

    // MARK: - Sieve, CRLF Header & Signature Injection

    @Test func sieveStripsLineBreaksAndDisablesSafely() {
        var rule = ServerRule(name: "Bad\r\nredirect \"evil@x.com\";", subject: "sub\r\nredirect \"evil@x.com\";", moveTo: "Archive")
        rule.isEnabled = false
        let options = SieveScript.Options(extensions: ["fileinto"])
        let script = SieveScript(parts: [.rule(rule)]).text(options: options)
        #expect(script.contains("if allof (false,"))
        #expect(!script.contains("\r"))
        #expect(!script.contains("\nredirect "))

        let parsed = SieveScript(parsing: script)
        #expect(parsed.rules.count == 1)
        #expect(parsed.rules.first?.isEnabled == false)
    }

    @Test func crlfInjectionIsRejectedOrStrippedAcrossMailBuilders() {
        #expect(!EmailAddress.isValid("victim@example.com\r\nBcc: evil@example.com"))
        let addr = EmailAddress(name: "Bob\r\nBcc: evil@example.com", address: "bob@example.com")
        #expect(!addr.encodedHeaderValue.contains("\r") && !addr.encodedHeaderValue.contains("\n"))
        #expect(!MIMEWords.encodeWords("Hello\r\nBcc: evil@example.com").contains("\n"))

        var draft = Draft(
            from: EmailAddress(address: "me@example.com"),
            to: [EmailAddress(address: "you@example.com")],
            subject: "Sub\r\nBcc: evil@example.com",
            text: "Body",
            inReplyTo: "id@example.com\r\nBcc: evil@example.com",
            attachments: [OutgoingAttachment(filename: "a.pdf\r\nX-Evil: 1", mimeType: "application/pdf\r\nX-Evil: 2", data: Data("x".utf8))]
        )
        draft.references = ["ref@example.com\r\nX-Evil: 3"]
        let raw = String(decoding: MessageBuilder.build(draft), as: UTF8.self)
        let lines = raw.components(separatedBy: "\r\n")
        #expect(!lines.contains { $0.lowercased().hasPrefix("bcc:") })
        #expect(!lines.contains { $0.lowercased().hasPrefix("x-evil:") })

        let invite = CalendarInvite(
            uid: "u1\r\nATTENDEE:mailto:evil@example.com",
            method: "REQUEST",
            summary: "Hi\r\nSUMMARY:Spoofed",
            start: nil, end: nil, isAllDay: false, location: nil,
            organizer: EmailAddress(name: "Org\r\nX-EVIL:1", address: "org@example.com"),
            sequence: 0, joinURL: nil, raw: ""
        )
        let reply = invite.reply(from: EmailAddress(name: "Me\r\nX-EVIL:2", address: "me@example.com"), status: .accepted)
        let replyLines = reply.components(separatedBy: "\r\n")
        #expect(!replyLines.contains { $0.hasPrefix("X-EVIL:") })
        #expect(!replyLines.contains { $0.hasPrefix("SUMMARY:Spoofed") })

        let sig = SignatureTools.make(.init(name: #"Alice "A" 'B'"#, website: #"http:javascript:alert(1)"#))
        #expect(sig.html.contains("&quot;") && sig.html.contains("&#39;"))
        #expect(sig.html.contains(#"href="https://http:javascript:alert(1)""#))
    }

    // MARK: - Host Suffix & Cross-Origin Checks

    @Test func hostSuffixAndOriginChecksPreventSpoofing() {
        #expect(CalendarInvite.meetingLink(in: "https://evilzoom.us/j/123") == nil)
        #expect(CalendarInvite.meetingLink(in: "https://us02web.zoom.us/j/123") != nil)

        #expect(MeetingNotice.webLink(in: "https://eviloutlook.live.com/cal") == nil)
        #expect(MeetingNotice.webLink(in: "http://outlook.live.com/cal") == nil)
        #expect(MeetingNotice.webLink(in: "https://outlook.live.com/cal") != nil)

        #expect(!IMAPProvider.serverFilesSent("notgmail.com"))
        #expect(IMAPProvider.serverFilesSent("imap.gmail.com"))

        let session = URL(string: "https://api.fastmail.com/jmap/session")!
        #expect(JMAPSession.isAllowedURL(URL(string: "https://api.fastmail.com/jmap/api/")!, for: session))
        #expect(!JMAPSession.isAllowedURL(URL(string: "https://evil.example/jmap/api/")!, for: session))
        #expect(!JMAPSession.isAllowedURL(URL(string: "http://api.fastmail.com/jmap/api/")!, for: session))

        #expect(!CardDAVClient.sameOrigin(URL(string: "https://cards.example/a")!, URL(string: "https://evil.example/a")!))
        #expect(!CardDAVClient.sameOrigin(URL(string: "https://cards.example:8443/a")!, URL(string: "https://cards.example/a")!))
        #expect(CardDAVClient.sameOrigin(URL(string: "https://cards.example:443/a")!, URL(string: "https://cards.example/b")!))

        #expect(MicrosoftGraphClient.isGraph(URL(string: "https://graph.microsoft.com/v1.0/me")!))
        #expect(!MicrosoftGraphClient.isGraph(URL(string: "https://evil.example/v1.0/me")!))

        #expect(!DomainLogos.isCompanyDomain("../../etc/passwd"))
        #expect(DomainLogos.isSameDomain(URL(string: "https://cdn.acme.com/logo.png")!, domain: "acme.com"))
        #expect(!DomainLogos.isSameDomain(URL(string: "https://evilacme.com/logo.png")!, domain: "acme.com"))
    }

    // MARK: - MCP, AttachmentSafety & BackupBox

    @Test func mcpRejectsNegativeContentLengthNullOriginAndNonFiniteInts() {
        #expect(HTTPRequest(Data("POST /mcp HTTP/1.1\r\nContent-Length: -5\r\n\r\n".utf8)) == nil)
        #expect(HTTPRequest(Data("POST /mcp HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n".utf8)) == nil)
        #expect(!MCPHTTPServer.isLocal("null"))
        #expect(MCPHTTPServer.isLocal("http://localhost:3000"))
        #expect(MCPValue.number(.infinity).int == nil)
        #expect(MCPValue.number(1e30).int == nil)
        #expect(MCPValue.number(42).int == 42)
    }

    @Test func attachmentSafetyStripsWhitespaceAndDotsInLoop() {
        #expect(AttachmentSafety.safeFilename(" ..") == "")
        #expect(AttachmentSafety.safeFilename(" . ") == "")
        #expect(AttachmentSafety.safeFilename(" . .. report.pdf") == "report.pdf")
    }

    @Test func backupBoxEnforcesRoundsAndSlotLimits() throws {
        let lowRounds = BackupBox.File(
            format: BackupBox.format, version: 1, encrypted: true,
            slots: [BackupBox.Slot(kind: "password", salt: Data(repeating: 1, count: 16), rounds: 1, key: Data(repeating: 2, count: 32))],
            contents: Data(repeating: 3, count: 32)
        )
        #expect(throws: BackupBox.Failure.notABackup) {
            _ = try BackupBox.open(try JSONEncoder().encode(lowRounds), password: "pw")
        }

        let highRounds = BackupBox.File(
            format: BackupBox.format, version: 1, encrypted: true,
            slots: [BackupBox.Slot(kind: "password", salt: Data(repeating: 1, count: 16), rounds: 50_000_000, key: Data(repeating: 2, count: 32))],
            contents: Data(repeating: 3, count: 32)
        )
        #expect(throws: BackupBox.Failure.notABackup) {
            _ = try BackupBox.open(try JSONEncoder().encode(highRounds), password: "pw")
        }

        let tooManySlots = BackupBox.File(
            format: BackupBox.format, version: 1, encrypted: true,
            slots: Array(repeating: BackupBox.Slot(kind: "password", salt: Data(repeating: 1, count: 16), rounds: 310_000, key: Data(repeating: 2, count: 32)), count: 9),
            contents: Data(repeating: 3, count: 32)
        )
        #expect(throws: BackupBox.Failure.notABackup) {
            _ = try BackupBox.open(try JSONEncoder().encode(tooManySlots), password: "pw")
        }
    }

    // MARK: - Remote Crash, Calendar & Protocol Hardening

    @Test func unsubscribePlainTextHandlesTurkishCapitalIWithoutCrashing() {
        let text = String(repeating: "\u{0130}", count: 60) + " To unsubscribe visit https://example.com/unsub"
        let found = Unsubscribe.link(inHTML: "", text: text, loose: true)
        #expect(found == .web(URL(string: "https://example.com/unsub")!))
    }

    @Test func calendarTimeZonesRejectNonASCIIDigitsAndReadZonesAfterVEvent() {
        #expect(ZoneRules.offset("+\u{0660}\u{0661}\u{0660}\u{0660}") == nil)
        #expect(ZoneRules.offset("+0100") == 3600)

        let lines = [
            "BEGIN:VCALENDAR",
            "BEGIN:VEVENT",
            "UID:e1",
            "DTSTART;TZID=Custom/Zone:20260601T100000",
            "END:VEVENT",
            "BEGIN:VTIMEZONE",
            "TZID:Custom/Zone",
            "BEGIN:STANDARD",
            "DTSTART:19700101T000000",
            "TZOFFSETFROM:+0200",
            "TZOFFSETTO:+0200",
            "END:STANDARD",
            "END:VTIMEZONE",
            "END:VCALENDAR",
        ]
        let defs = CalendarTimeZones.definitions(in: lines)
        #expect(defs["Custom/Zone"] != nil)
    }

    @Test func googleCalendarIDIsEncodedOnceNotDoubled() {
        let url = GoogleCalendarClient.calendarEventsURL(calendarID: "en.usa#holiday@group.v.calendar.google.com")
        #expect(url.absoluteString.contains("en.usa%23holiday%40group.v.calendar.google.com"))
        #expect(!url.absoluteString.contains("%2540"))
        #expect(!url.absoluteString.contains("%2523"))
    }

    @Test func parsersAndTreeHandleHostileInputsSafely() {
        #expect(IMAPParser.literalLength(endingLine: Array("{99999999999999}\r\n".utf8)) == nil)
        #expect(throws: MailError.self) {
            _ = try IMAPParser.parse(Array(("* " + String(repeating: "(", count: 80) + String(repeating: ")", count: 80)).utf8))
        }
        #expect(ManageSieveClient.literalLength("{-5}") == nil)
        #expect(ManageSieveClient.literalLength("{999999999}") == nil)
        #expect(ManageSieveClient.literalLength("{128+}") == 128)

        let query = SearchQuery("older_than:999999999999999999w")
        #expect(query.before != nil)

        let formatted = IMAPSearch.date(Date(timeIntervalSince1970: 1_773_446_400), calendar: Calendar(identifier: .hebrew))
        #expect(formatted.contains("2026"))

        let cycle = [
            Mailbox(id: "", name: "Empty", role: .other),
            Mailbox(id: "a", name: "A", role: .other, parentID: "b"),
            Mailbox(id: "b", name: "B", role: .other, parentID: "a"),
        ]
        let ordered = Mailbox.tree(cycle)
        #expect(ordered.map(\.mailbox.id) == ["a", "b"])
    }
}
