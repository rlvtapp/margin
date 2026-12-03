import Foundation
import Testing
@testable import MailUI

/// Hovering a link says where it really goes, and calls it out when its text names another site.
@Suite struct LinkPeekTests {
    @Test func showsTheSiteALinkGoesTo() throws {
        let link = try #require(LinkPeek.link(href: "https://www.example.com/account/settings?x=1", text: "Open your settings"))
        #expect(link.site == "example.com")
        #expect(link.claimed == nil)
        #expect(!link.isMail)
    }

    @Test func warnsWhenTheTextNamesAnotherSite() throws {
        let fake = try #require(LinkPeek.link(href: "https://paypa1-secure.example.net/login", text: "https://www.paypal.com/signin"))
        #expect(fake.site == "paypa1-secure.example.net")
        #expect(fake.claimed == "paypal.com")
        let bare = try #require(LinkPeek.link(href: "http://evil.example/", text: "apple.com"))
        #expect(bare.claimed == "apple.com")
    }

    @Test func theSameSiteOrASubdomainIsFine() throws {
        #expect(try #require(LinkPeek.link(href: "https://mail.example.com/x", text: "example.com")).claimed == nil)
        #expect(try #require(LinkPeek.link(href: "https://example.com/x", text: "www.example.com/x")).claimed == nil)
    }

    @Test func plainWordsAndOtherSchemesClaimNothing() throws {
        #expect(try #require(LinkPeek.link(href: "https://tracker.example/abc", text: "Read more.")).claimed == nil)
        let mail = try #require(LinkPeek.link(href: "mailto:sam@example.com?subject=Hi", text: "Write to Sam"))
        #expect(mail.isMail)
        #expect(mail.site == "sam@example.com")
        #expect(LinkPeek.link(href: "javascript:alert(1)", text: "x") == nil)
    }
}
