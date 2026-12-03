import Foundation
import Observation
import SwiftUI
import WebKit

/// The link under the pointer in an email, shown at the bottom of the reader like a browser's
/// status bar: where it really goes, the site first. When the link's text names one site and
/// it goes to another, that's said plainly, the commonest sign of a phishing link.
@MainActor @Observable
final class LinkPeek {
    static let shared = LinkPeek()

    struct Link: Equatable {
        let url: URL
        /// The site it goes to, without "www.".
        let site: String
        /// The site the link's own text names, when that's a different one.
        let claimed: String?
        let isMail: Bool
    }

    private(set) var current: Link?

    func show(href: String?, text: String?) {
        current = href.flatMap { Self.link(href: $0, text: text ?? "") }
    }

    func clear() { current = nil }

    /// What a link stands for: where it goes, and the site its text names if that's another.
    nonisolated static func link(href: String, text: String) -> Link? {
        guard let url = URL(string: href), let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "mailto" {
            return Link(url: url, site: String(href.dropFirst("mailto:".count)).components(separatedBy: "?").first ?? "", claimed: nil, isMail: true)
        }
        guard scheme == "http" || scheme == "https", let host = url.host() else { return nil }
        let site = bare(host)
        // Text that reads as an address ("paypal.com", "https://paypal.com/login"): one word
        // with a dot and no spaces. Plain words ("Sign in here") claim nothing.
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var claimed: String?
        if !words.isEmpty, !words.contains(where: \.isWhitespace), words.contains("."),
           let named = (URL(string: words.contains("://") ? words : "https://" + words)?.host()).map(bare),
           named.contains("."), !sameSite(named, site) {
            claimed = named
        }
        return Link(url: url, site: site, claimed: claimed, isMail: false)
    }

    nonisolated static func bare(_ host: String) -> String {
        let lower = host.lowercased()
        return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
    }

    /// The same site, or one inside the other ("mail.example.com" and "example.com").
    nonisolated static func sameSite(_ a: String, _ b: String) -> Bool {
        a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
    }

    /// Runs in Margin's own script world, never the email's (whose scripts stay off): tells
    /// Margin which link is under the pointer.
    static let script = """
    (function () {
      var last = null;
      function post(a) {
        if (a === last) { return; }
        last = a;
        window.webkit.messageHandlers.marginLink.postMessage(a ? { href: a.href, text: (a.textContent || '').trim().slice(0, 200) } : null);
      }
      document.addEventListener('mouseover', function (e) {
        var t = e.target;
        while (t && t.nodeType !== 1) { t = t.parentNode; }
        post(t && t.closest ? t.closest('a[href]') : null);
      }, true);
      document.addEventListener('mouseout', function (e) { if (!e.relatedTarget) { post(null); } }, true);
    })();
    """

    #if os(macOS)
    /// Passes the script's messages to whichever page view holds the web view now.
    final class Handler: NSObject, WKScriptMessageHandler {
        weak var view: MailWebView?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body as? [String: Any]
            let href = body?["href"] as? String, text = body?["text"] as? String
            Task { @MainActor [weak view] in view?.onLinkHover?(href, text) }
        }
    }
    #endif
}

/// The bar at the bottom of the reader while the pointer is on a link.
struct LinkPeekBar: View {
    @State private var peek = LinkPeek.shared

    var body: some View {
        if let link = peek.current {
            HStack(spacing: 6) {
                if let claimed = link.claimed {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Status.danger)
                    Text(String(localized: "Goes to \(link.site), not \(claimed)"))
                        .font(TypeScale.label.weight(.medium)).foregroundStyle(Ink.primary)
                } else if link.isMail {
                    Image(systemName: "envelope").foregroundStyle(Ink.tertiary)
                    Text(verbatim: link.site).font(TypeScale.label.weight(.medium)).foregroundStyle(Ink.primary)
                } else {
                    Text(verbatim: link.site).font(TypeScale.label.weight(.medium)).foregroundStyle(Ink.primary)
                    Text(verbatim: link.url.absoluteString).font(TypeScale.label).foregroundStyle(Ink.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .font(.system(size: Look.size(11)))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Paper.popover, in: Capsule())
            .overlay(Capsule().strokeBorder(Line.edge))
            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
            .frame(maxWidth: 560, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
