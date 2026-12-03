import Foundation
import ImageIO
import os
import Testing
@testable import MailCore

@Suite struct IMAPPreviewTests {
    private func leaf(_ type: String, _ subtype: String, charset: String = "utf-8", encoding: String = "7BIT",
                      disposition: IMAPValue = .none) -> IMAPValue {
        .list([.quoted(type), .quoted(subtype), .list([.quoted("CHARSET"), .quoted(charset)]), .none, .none,
               .quoted(encoding), .atom("100"), .atom("5"), .none, disposition, .none])
    }

    @Test func picksThePlainPartOfAnAlternative() throws {
        let structure = IMAPValue.list([leaf("TEXT", "PLAIN"), leaf("TEXT", "HTML"), .quoted("ALTERNATIVE")])
        let part = try #require(IMAPTextPart.find(in: structure))
        #expect(part.section == "1")
        #expect(!part.isHTML)
    }

    @Test func findsHTMLInsideMixedWithAttachments() throws {
        let attachment = leaf("TEXT", "PLAIN", disposition: .list([.quoted("ATTACHMENT"), .none]))
        let structure = IMAPValue.list([.list([leaf("TEXT", "HTML", encoding: "BASE64"), .quoted("ALTERNATIVE")]), attachment, .quoted("MIXED")])
        let part = try #require(IMAPTextPart.find(in: structure))
        #expect(part.section == "1.1")
        #expect(part.isHTML)
    }

    @Test func singlePartIsSectionOne() throws {
        #expect(try #require(IMAPTextPart.find(in: leaf("TEXT", "PLAIN"))).section == "1")
    }

    @Test func htmlSentAsPlainTextPreviewsAsText() {
        // Some senders label HTML as text/plain; its style code must not become the preview.
        let html = "<style type=\"text/css\"> html { height: 100%; } body { width: 100% !important; }</style><table><tr><td>Nieuwe zoekresultaten: 3 nieuwe advertenties</td></tr></table>"
        let part = IMAPTextPart(section: "1", isHTML: false, encoding: "7BIT", charset: "utf-8")
        #expect(part.preview(from: Array(html.utf8)) == "Nieuwe zoekresultaten: 3 nieuwe advertenties")

        // Cut off inside the style block: nothing to show yet, so it's read again as HTML, longer.
        let start = Array(html.utf8.prefix(40))
        let cut = part.preview(from: start)
        #expect(cut.isEmpty)
        #expect(part.againAsHTML(after: start, preview: cut)?.previewBytes == 6144)
        #expect(IMAPTextPart(section: "1", isHTML: false, encoding: nil, charset: nil).againAsHTML(after: Array("Hello".utf8), preview: "") == nil)
    }

    @Test func previewsSavedAsStyleCodeAreCleanedWhenRead() {
        #expect(HTMLText.cleanedPreview("<style type=\"text/css\"> html { height: 100%; width: 100%; margin: 0; padding: 0; } body { width: 100% !important; height: 10…") == "")
        #expect(HTMLText.cleanedPreview("Lunch on Friday? ------ See you") == "Lunch on Friday? See you")
        #expect(!HTMLText.looksLikeHTML("<3 thanks for lunch"))
        #expect(!HTMLText.looksLikeHTML("Use <b> for bold"))
        #expect(HTMLText.looksLikeHTML("  <!DOCTYPE html><html>"))
    }

    @Test func decodesACutOffBase64HTMLStart() {
        let html = "<html><head><style>p{}</style></head><body><p>Hi Kaan,</p><p>Dinner on Friday?</p></body></html>"
        var encoded = Array(Data(html.utf8).base64EncodedString(options: .lineLength76Characters).utf8)
        encoded.removeLast(3) // cut mid-group, as a partial fetch does
        let part = IMAPTextPart(section: "1", isHTML: true, encoding: "BASE64", charset: "utf-8")
        #expect(part.preview(from: encoded).hasPrefix("Hi Kaan, Dinner on Friday?"))
    }

    @Test func decodesQuotedPrintableInLatin1() {
        let part = IMAPTextPart(section: "1", isHTML: false, encoding: "quoted-printable", charset: "iso-8859-1")
        let preview = part.preview(from: Array("Caf=E9 om drie?\r\n> old quote".utf8))
        #expect(preview == "Café om drie?", "\(preview.debugDescription)")
    }
}

@Suite struct PreviewCleanupTests {
    @Test func dropsAStyleBlockCutOffByThePartialFetch() {
        let html = "<html><head><style>@media only screen and (max-width: 640px) { .wrap { width: 100% } "
        #expect(HTMLText.plain(html) == "")
        let withBody = "<html><head><style>p{}</style></head><body><p>Approved</p><div style=\"x"
        #expect(HTMLText.plain(withBody) == "Approved")
    }

    @Test func decodesEntitiesInPlainText() {
        let part = IMAPTextPart(section: "1", isHTML: false, encoding: nil, charset: "utf-8")
        #expect(part.preview(from: Array("De voor- en nadelen&nbsp;op een rij&#160;| &amp;nbsp; caf&#xE9;".utf8))
                == "De voor- en nadelen op een rij | &nbsp; café")
    }
}

@Suite struct SignInCodeNearbyTests {
    @Test func ignoresNumbersInLinks() {
        let text = "Er is een nieuwe app verbonden. Beveiligingsmeldingen\nPrivacyverklaring: https://go.microsoft.com/fwlink/?LinkId=521839"
        #expect(SignInCode.detect(subject: "Nieuwe apps verbonden met uw Microsoft-account", text: text) == nil)
    }

    @Test func needsACodeWordNearTheNumber() {
        #expect(SignInCode.detect(subject: "Security alert", text: "We noticed a sign-in from a new device. Reference 482913 in our records.") == nil)
        #expect(SignInCode.detect(subject: "Uw beveiligingscode", text: "Gebruik deze code: 551 902") == "551902")
    }
}

@Suite struct DomainLogoTests {
    @Test func freeMailHasNoCompanyLogo() {
        #expect(!DomainLogos.isCompanyDomain("gmail.com"))
        #expect(!DomainLogos.isCompanyDomain("outlook.com"))
        #expect(DomainLogos.isCompanyDomain("relevate.app"))
    }

    @Test func prefersTheTouchIconAndResolvesRelativeLinks() {
        let page = """
        <link rel="icon" href="/favicon-32.png" sizes="32x32">
        <link rel="icon" type="image/svg+xml" href="/icon.svg">
        <link rel='apple-touch-icon' href="images/touch.png">
        """
        let links = DomainLogos.iconLinks(in: page, base: URL(string: "https://www.example.com/nl/")!)
        #expect(links.map(\.absoluteString) == ["https://www.example.com/nl/images/touch.png", "https://www.example.com/favicon-32.png"])
    }

    @Test func takesTheLogoAPageGivesSearchEnginesLast() {
        // google.com: a 32-pixel favicon and its logo only as schema.org's image.
        let page = """
        <meta content="/images/branding/googleg/1x/googleg_standard_color_128dp.png" itemprop="image">
        <link rel="icon" href="/favicon-32.png" sizes="32x32">
        """
        let links = DomainLogos.iconLinks(in: page, base: URL(string: "https://www.google.com/")!)
        #expect(links.map(\.absoluteString) == ["https://www.google.com/favicon-32.png",
                                                "https://www.google.com/images/branding/googleg/1x/googleg_standard_color_128dp.png"])
    }

    @Test func aWideBannerIsNoLogo() {
        let context = CGContext(data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        #expect(DomainLogos.usableImage(output as Data) == nil)
        #expect(DomainLogos.usableImage(Self.png(side: 128)) != nil)
    }

    /// A plain square PNG, `side` pixels.
    static func png(side: Int) -> Data {
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0.4, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    static func answer(_ url: URL, _ status: Int, _ body: Data) -> (Data, URLResponse) {
        (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    @Test func findsTheTouchIconASiteDoesNotName() async {
        // apple.com: no icon <link> on the page, but /apple-touch-icon.png is there.
        let icon = Self.png(side: 152)
        let logos = DomainLogos(folder: nil) { url in
            url.path == "/apple-touch-icon.png" ? Self.answer(url, 200, icon) : Self.answer(url, 200, Data("<html></html>".utf8))
        }
        #expect(await logos.logo(for: "apple.com") == icon)
    }

    @Test func anUnreachableSiteIsAskedAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let online = OSAllocatedUnfairLock(initialState: false)
        let icon = Self.png(side: 64)
        let fetch: @Sendable (URL) async throws -> (Data, URLResponse) = { url in
            guard online.withLock({ $0 }) else { throw URLError(.notConnectedToInternet) }
            return url.path == "/apple-touch-icon.png" ? Self.answer(url, 200, icon) : Self.answer(url, 404, Data())
        }
        #expect(await DomainLogos(folder: folder, fetch: fetch).logo(for: "shop.example.com") == nil)
        online.withLock { $0 = true }
        // A new start reads what was noted; being offline wasn't noted as "no logo".
        #expect(await DomainLogos(folder: folder, fetch: fetch).logo(for: "shop.example.com") == icon)
    }

    @Test func anUnreachableSiteIsNotAskedOverAndOver() async {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let logos = DomainLogos(folder: nil) { _ in
            asked.withLock { $0 += 1 }
            throw URLError(.timedOut)
        }
        #expect(await logos.logo(for: "shop.example.com") == nil)
        let first = asked.withLock { $0 }
        #expect(await logos.logo(for: "shop.example.com") == nil)
        #expect(asked.withLock { $0 } == first)
    }

    @Test func aSiteWithoutAnIconIsLeftAlone() async {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let logos = DomainLogos(folder: nil) { url in
            asked.withLock { $0 += 1 }
            return Self.answer(url, 404, Data())
        }
        #expect(await logos.logo(for: "shop.example.com") == nil)
        let first = asked.withLock { $0 }
        #expect(await logos.logo(for: "shop.example.com") == nil)
        #expect(asked.withLock { $0 } == first)
    }

    @Test func aFaviconGivesItsLargestSize() throws {
        // Two frames, small first, as most favicon.ico files are.
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "com.microsoft.ico" as CFString, 2, nil))
        for side in [16, 64] {
            let source = try #require(CGImageSourceCreateWithData(Self.png(side: side) as CFData, nil))
            CGImageDestinationAddImage(destination, try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), nil)
        }
        #expect(CGImageDestinationFinalize(destination))
        let best = try #require(DomainLogos.usableImage(output as Data))
        let source = try #require(CGImageSourceCreateWithData(best as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 64)
        #expect(DomainLogos.usableImage(Self.png(side: 32)) == nil)
    }

    @Test func senderLogosFollowTheSetting() {
        // Shops and services: automated mail and service addresses, not people.
        #expect(SenderLogos.services.domain(for: "order_acknowledgment@orders.apple.com", automated: false) == "apple.com")
        #expect(SenderLogos.services.domain(for: "jane@acme.com", automated: true) == "acme.com")
        // Mail to a Hide My Email address, as iCloud passes it on.
        #expect(SenderLogos.services.domain(for: "your_order_NL_at_orders_apple_com_6fmvzxcsh95467_a0554f49@icloud.com", automated: false) == "apple.com")
        #expect(SenderLogos.services.domain(for: "jane@acme.com", automated: false) == nil)
        #expect(SenderLogos.services.domain(for: "no-reply@bol.com", automated: false) == "bol.com")
        #expect(SenderLogos.everyone.domain(for: "jane@acme.com", automated: false) == "acme.com")
        #expect(SenderLogos.off.domain(for: "no-reply@bol.com", automated: true) == nil)
        // Free mail has no company, whatever the setting.
        #expect(SenderLogos.everyone.domain(for: "jane@gmail.com", automated: true) == nil)
        #expect(SenderLogos.isServiceAddress("Nieuwsbrief@hema.nl"))
        #expect(!SenderLogos.isServiceAddress("kaan.m@relevate.app"))
    }

    @Test func providerFromTheServerForCustomDomains() {
        let account = MailAccount(label: "Work", address: EmailAddress(address: "kaan@relevate.app"),
                                  connection: .graph(), auth: .oauth(provider: .microsoft, username: "kaan@relevate.app"))
        #expect(ProviderCatalog.preset(for: account)?.id == "microsoft")
    }
}
