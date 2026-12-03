import Foundation
import Testing
@testable import MailCore

/// Read receipts (RFC 8098) and delivery reports (RFC 3464), both ways.
@Suite struct MailReportsTests {
    private func lines(_ text: String) -> [UInt8] {
        Array(text.replacingOccurrences(of: "\n", with: "\r\n").utf8)
    }

    @Test func readsAReadReceipt() {
        let message = lines("""
        From: Sam <sam@example.com>
        To: me@example.com
        Subject: Read: Quarter plan
        Content-Type: multipart/report; report-type=disposition-notification; boundary="b1"

        --b1
        Content-Type: text/plain; charset=utf-8

        Your message was displayed.
        --b1
        Content-Type: message/disposition-notification

        Reporting-UA: Outlook
        Final-Recipient: rfc822; sam@example.com
        Original-Message-ID: <Plan-1@Example.com>
        Disposition: manual-action/MDN-sent-manually; displayed
        --b1--
        """)
        let report = MIMEMessage.parse(message).body.report
        #expect(report == MailReport(kind: .read, originalMessageID: "plan-1@example.com", recipient: "sam@example.com"))
    }

    @Test func aDeletedDispositionIsNotRead() {
        let fields = "Original-Message-ID: <x@y>\r\nDisposition: manual-action/MDN-sent-manually; deleted"
        #expect(MailReport.parse(type: "message/disposition-notification", fields: fields, original: nil) == nil)
    }

    @Test func readsADeliveryReport() {
        let message = lines("""
        From: Mail Delivery Subsystem <mailer-daemon@example.net>
        Subject: Delivered: Quarter plan
        Content-Type: multipart/report; report-type=delivery-status; boundary="b2"

        --b2
        Content-Type: text/plain

        Your message was delivered.
        --b2
        Content-Type: message/delivery-status

        Reporting-MTA: dns; mx.example.net
        Original-Envelope-Id: plan-2+40example.com

        Final-Recipient: rfc822; noor@example.net
        Action: delivered
        Status: 2.0.0
        --b2
        Content-Type: text/rfc822-headers

        Message-ID: <plan-2@example.com>
        Subject: Quarter plan
        --b2--
        """)
        let report = MIMEMessage.parse(message).body.report
        #expect(report?.kind == .delivered)
        #expect(report?.originalMessageID == "plan-2@example.com")
        #expect(report?.recipient == "noor@example.net")
    }

    @Test func aFailedDeliveryUsesTheEnvelopeIDWithoutHeaders() {
        let fields = "Original-Envelope-Id: abc+40example.com\r\n\r\nFinal-Recipient: rfc822; x@y.z\r\nAction: failed\r\nStatus: 5.1.1"
        let report = MailReport.parse(type: "message/delivery-status", fields: fields, original: nil)
        #expect(report == MailReport(kind: .failed, originalMessageID: "abc@example.com", recipient: "x@y.z"))
    }

    @Test func noticesAReadReceiptRequest() {
        let message = lines("""
        From: Sam <sam@example.com>
        Disposition-Notification-To: Sam <sam@example.com>
        Subject: Contract
        Content-Type: text/plain

        Please confirm.
        """)
        #expect(MIMEMessage.parse(message).body.readReceiptTo?.address == "sam@example.com")
    }

    @Test func asksForAReadReceiptWhenSending() {
        var draft = Draft(from: EmailAddress(name: "Kaan", address: "me@example.com"), to: [EmailAddress(address: "sam@example.com")], subject: "Hi", text: "Hi")
        draft.receipts = ReceiptRequest(read: true)
        let text = String(decoding: MessageBuilder.build(draft), as: UTF8.self)
        #expect(text.contains("Disposition-Notification-To: Kaan <me@example.com>\r\n"))
        draft.receipts = nil
        #expect(!String(decoding: MessageBuilder.build(draft), as: UTF8.self).contains("Disposition-Notification-To"))
    }

    @Test func sendsAReadReceiptOthersCanRead() {
        var draft = Draft(from: EmailAddress(address: "me@example.com"), to: [EmailAddress(address: "sam@example.com")],
                          subject: "Read: Contract", text: "Your message was read.")
        draft.readReceipt = ReadReceiptAnswer(originalMessageID: "<Contract-9@example.com>", reader: "me@example.com", subject: "Contract")
        let bytes = MessageBuilder.build(draft)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(text.contains("Content-Type: multipart/report; report-type=disposition-notification;"))
        // Margin reads its own receipt the way any app would.
        let report = MIMEMessage.parse(bytes).body.report
        #expect(report == MailReport(kind: .read, originalMessageID: "contract-9@example.com", recipient: "me@example.com"))
    }

    @Test func envelopeIDsAreWrittenAsXtext() {
        #expect(MailReport.xtext("a+b=c@d") == "a+2Bb+3Dc@d")
        #expect(MailReport.xtextDecoded(MailReport.xtext("plan 1+x@example.com")) == "plan 1+x@example.com")
    }

    @Test func recognisesReportsFromTheirStructure() throws {
        // (text part)(status part) "REPORT" ("REPORT-TYPE" "delivery-status" "BOUNDARY" "b") NIL NIL
        let structure = IMAPValue.list([
            .list([.quoted("TEXT"), .quoted("PLAIN"), .list([]), .none, .none, .quoted("7BIT"), .atom("20"), .atom("1")]),
            .list([.quoted("MESSAGE"), .quoted("DELIVERY-STATUS"), .none, .none, .none, .quoted("7BIT"), .atom("200")]),
            .quoted("REPORT"),
            .list([.quoted("REPORT-TYPE"), .quoted("delivery-status"), .quoted("BOUNDARY"), .quoted("b")]),
            .none, .none,
        ])
        #expect(IMAPFetchItem.reportType(in: structure) == "delivery-status")
        let plain = IMAPValue.list([.quoted("TEXT"), .quoted("PLAIN"), .list([]), .none, .none, .quoted("7BIT"), .atom("20"), .atom("1")])
        #expect(IMAPFetchItem.reportType(in: plain) == nil)
    }
}
