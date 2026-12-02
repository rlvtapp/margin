import Foundation
import MailCore
import Testing
@testable import MailUI

/// A reply carries the message it answers underneath, as other mail apps do.
@MainActor @Suite struct QuotedReplyTests {
    let original = MailMessage(id: "1", mailboxID: "INBOX", from: EmailAddress(name: "Noor", address: "noor@post.example"),
                               to: [EmailAddress(address: "me@home.example")], subject: "Meet", date: Date())

    @Test func theOriginalGoesUnderWhatWasWritten() throws {
        let quoted = QuotedOriginal(message: original, body: MessageBody(text: "Can we meet?\nThursday?", html: "<html><body><p>Can we <b>meet</b>?</p></body></html>"))
        let draft = Draft(from: EmailAddress(address: "me@home.example"), to: [original.from], subject: "Re: Meet", text: "Thursday works.")
        let sent = quoted.appended(to: draft)
        let html = try #require(sent.html)
        #expect(html.hasPrefix("<div>Thursday works.</div>"))
        #expect(html.contains("wrote:") && html.contains("noor@post.example") && html.contains("<p>Can we <b>meet</b>?</p>"))
        #expect(html.contains("<blockquote") && !html.lowercased().contains("<body"))
        #expect(sent.text.hasPrefix("Thursday works.") && sent.text.contains("> Can we meet?\n> Thursday?"))
        // Margin's own reader folds it behind "···" like any other quoted reply.
        #expect(QuotedHistory.htmlWithoutQuote(html)?.contains("Thursday works.") == true)
        #expect(QuotedHistory.htmlWithoutQuote(html)?.contains("Can we") == false)
    }

    @Test func plainMailIsQuotedAsText() throws {
        let quoted = QuotedOriginal(message: original, body: MessageBody(text: "1 < 2 & more", html: nil))
        #expect(quoted.html == "<div>1 &lt; 2 &amp; more</div>")
    }

    @Test func aReplyCarriesTheConversationUnlessLeftOut() async throws {
        let model = MailModel(environment: .preview())
        await model.reload()
        let thread = try #require(model.visibleThreads.first)
        model.select(thread.id)
        model.startReply()
        var state = try #require(model.reply)
        let quoted = try #require(state.quoted)
        #expect(try state.validated().html?.contains(QuotedOriginal.escape(quoted.attribution)) == true)
        state.quoted = nil
        #expect(try state.validated().html?.contains("blockquote") != true)
    }
}
