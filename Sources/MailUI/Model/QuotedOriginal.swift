import Foundation
import MailCore

/// The message being answered, carried under a reply as other mail apps do: "On …, Noor
/// wrote:" and the original (with its own earlier history) quoted underneath. The composer
/// folds it behind "···"; it goes out with the reply so the conversation travels along.
public struct QuotedOriginal: Equatable, Sendable {
    /// "On Mon 23 Nov 2026 at 14:26, Noor <noor@work.example> wrote:"
    public var attribution: String
    /// The original's HTML, ready to sit inside another message.
    public var html: String
    /// The original as text, for the plain part.
    public var text: String

    init(message: MailMessage, body: MessageBody?) {
        let when = message.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute())
        attribution = String(localized: "On \(when), \(message.from.headerValue) wrote:", table: "Composer")
        text = body?.text ?? message.snippet
        let html = ForwardedOriginal.embeddable(body?.html ?? "")
        self.html = html.isEmpty ? "<div>\(Self.escape(text))</div>" : html
    }

    /// The quote as plain text: the attribution line, then each line of the original after "> ".
    var quotedText: String {
        "\n\n" + attribution + "\n" + text.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
    }

    /// What's written, then the quoted original underneath, in both the HTML and the plain part.
    /// Marked up as mail apps quote (`gmail_quote`, `blockquote type="cite"`), so they fold it.
    func appended(to draft: Draft) -> Draft {
        var draft = draft
        let written = draft.html ?? "<div>\(Self.escape(draft.text))</div>"
        draft.html = written + "<br><div class=\"gmail_quote\"><div dir=\"ltr\" class=\"gmail_attr\">\(Self.escape(attribution))</div>"
            + "<blockquote type=\"cite\" class=\"gmail_quote\" style=\"margin:0 0 0 .8ex;border-left:1px solid #ccc;padding-left:1ex\">"
            + html + "</blockquote></div>"
        draft.text += quotedText
        return draft
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\n", with: "<br>")
    }
}
