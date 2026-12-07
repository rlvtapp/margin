import Foundation
import Testing
@testable import MailCore

@Suite struct LiveCardPicturesTests {
    /// As Amazon writes it: each item's picture described by its name, cut short; a tracker
    /// pixel and a recommendation beside them.
    static let html = """
    <img src="https://m.media-amazon.com/images/G/01/outbound/etc/pixel.gif" alt="Pending" width="1" height="1">
    <img src="https://m.media-amazon.com/images/I/613mLb1mXRL._SS90_.jpg" alt="UGREEN 40Gbbps NVMe Gehäuse compatible with Thunderbolt 4 bi">
    <td>UGREEN 40Gbbps NVMe Gehäuse compa... Quantity: 1</td>
    <img src='https://m.media-amazon.com/images/I/4178PzYZRnL._SR276,276_.jpg' alt='Amazon Basics Multifunctional Kitchen Cutter/Scraper, Stainl'>
    <img src="http://example.com/insecure.jpg" alt="UGREEN 40Gbbps NVMe Gehäuse">
    """

    @Test func findsEachItemsPictureByItsName() {
        let pictures = LiveCardPictures.pictures(for: ["UGREEN 40Gbbps NVMe Gehäuse compa…", "Japanese label sheets"], in: [Self.html])
        #expect(pictures.count == 1)
        #expect(pictures.first?.name == "UGREEN 40Gbbps NVMe Gehäuse compa…")
        // Asked bigger from the same server.
        #expect(pictures.first?.url.absoluteString == "https://m.media-amazon.com/images/I/613mLb1mXRL._SL500_.jpg")
    }

    /// A picture and a name open the product: the page the shop's redirect carries, not the redirect.
    @Test func linksGoStraightToTheProduct() {
        let html = """
        <a href="https://www.amazon.nl/gp/r.html?C=3TUB&amp;K=6GSL&amp;U=https%3A%2F%2Fwww.amazon.nl%2Fdp%2FB0CXYZ%3Fref_%3Dpe%26utm_source%3Dmail&amp;H=x">
        <img src="https://m.media-amazon.com/images/I/613mLb1mXRL._SS90_.jpg" alt="UGREEN 40Gbbps NVMe Gehäuse compatible with Thunderbolt 4 bi"></a>
        <a href="https://click.shop.example/c?url=https%3A%2F%2Fshop.example%2Fp%2Flabel-sheets%3Futm_campaign%3Dx">Japanese label sheets</a>
        <a href="https://news.example/ls/click?upn=opaque-code">Photo album with cover</a>
        """
        let links = LiveCardPictures.productLinks(for: ["UGREEN 40Gbbps NVMe Gehäuse compa…", "Japanese label sheets", "Photo album with cover"], in: [html])
        #expect(links["UGREEN 40Gbbps NVMe Gehäuse compa…"]?.absoluteString == "https://www.amazon.nl/dp/B0CXYZ?ref_=pe")
        #expect(links["Japanese label sheets"]?.absoluteString == "https://shop.example/p/label-sheets")
        // A code only the server knows: the link as the mail has it, which still gets there.
        #expect(links["Photo album with cover"]?.host() == "news.example")
        #expect(LiveCardPictures.pictures(for: ["UGREEN 40Gbbps NVMe Gehäuse compa…"], in: [html]).first?.link == links["UGREEN 40Gbbps NVMe Gehäuse compa…"])
    }

    /// The tracking link, by what its button says or where it goes, in the mail's language.
    @Test func findsTheTrackingLink() throws {
        func card(_ links: [(String, String)]) throws -> LiveCard {
            let blocks: [MCPValue] = links.map { .object(["type": .string("link"), "label": .string($0.0), "url": .string($0.1)]) }
            let source = links.map(\.1).joined(separator: " ")
            return try LiveCardInput.card(["key": .string("k"), "title": .string("Parcel"), "start": .string("2026-12-07"), "blocks": .array(blocks)],
                                          sourceText: source, conversations: ["c"], accountID: nil, asOf: Date()).card
        }
        let amazon = try card([("View order", "https://www.amazon.nl/orders/1"), ("Track package", "https://www.amazon.nl/progress-tracker/package/x")])
        #expect(amazon.trackingLink?.label == "Track package")
        #expect(try card([("Volg je pakket", "https://jouw.postnl.nl/x")]).trackingLink != nil)
        #expect(try card([("Bestelling bekijken", "https://www.bol.com/nl/rnwy/account/bestellingen")]).trackingLink == nil)
    }

    @Test func leavesOutPixelsRecommendationsAndPlainHTTP() {
        let images = LiveCardPictures.images(in: Self.html)
        #expect(!images.contains { $0.url.absoluteString.contains("pixel.gif") })
        #expect(!images.contains { $0.url.scheme == "http" })
        #expect(LiveCardPictures.pictures(for: ["Photo album"], in: [Self.html]).isEmpty)
    }

    @Test func doneWithMeansDeliveredOrLongPast() throws {
        let now = Date()
        var card = try LiveCardInput.card(["key": .string("a"), "title": .string("Parcel"), "start": .string(ISO8601DateFormatter().string(from: now)),
                                           "blocks": .array([.object(["type": .string("text"), "text": .string("x")])])],
                                          sourceText: "", conversations: ["c"], accountID: nil, asOf: now).card
        #expect(!card.isCollapsed(now: now))
        card.isFinished = true
        #expect(card.isCollapsed(now: now))
        card.isFinished = false
        // Something at a time is done with once it's over.
        #expect(card.isCollapsed(now: now.addingTimeInterval(2 * 3600)))
        card.isAllDay = true
        card.end = now.addingTimeInterval(86_400)
        #expect(!card.isCollapsed(now: now.addingTimeInterval(2 * 86_400)))
        #expect(card.isCollapsed(now: now.addingTimeInterval(4 * 86_400)))
    }

    @Test func actionLinksKeepTrackingURLsAndSkipFooterNoise() {
        let html = """
        <a href="https://www.amazon.nl/privacy">Privacy notice</a>
        <a href="https://www.facebook.com/amazon">Facebook</a>
        <a href="https://www.amazon.nl/gp/r.html?C=1&amp;U=https%3A%2F%2Fwww.amazon.nl%2Fprogress-tracker%2Fpackage">Track package</a>
        <a href="https://www.amazon.nl/unsubscribe">Unsubscribe</a>
        """
        let links = LiveCardPictures.actionLinks(in: html)
        #expect(links.count == 1)
        #expect(links[0].label == "Track package")
        #expect(links[0].url == "https://www.amazon.nl/gp/r.html?C=1&U=https%3A%2F%2Fwww.amazon.nl%2Fprogress-tracker%2Fpackage")
    }
}

/// A ticket's poster, from its mail.
struct LiveCardPosterTests {
    @Test func findsThePosterByItsAddress() {
        let html = """
        <img src="https://s.pathe.fr/media/mail/pathe-chbe-logo-color.png" width="82">
        <img src="https://s.pathe.nl/qrcode/default/WH64MT8" width="215">
        <img src="https://media.pathe.nl/movie/alex/HO00002816/poster/lg/4/movie&amp;uuid=E84A181D">
        """
        #expect(LiveCardPictures.poster(in: [html])?.absoluteString == "https://media.pathe.nl/movie/alex/HO00002816/poster/lg/4/movie&uuid=E84A181D")
    }

    @Test func noPosterIsNoPicture() {
        let html = """
        <img src="https://s.pathe.fr/qrcode/default/WKFRHGG" width="215">
        <img src="https://dl.asnapieu.com/binary/public/abc/4989ad50" width="82">
        <img src="http://example.com/poster.jpg">
        """
        #expect(LiveCardPictures.poster(in: [html]) == nil)
    }
}

/// A film's poster from Wikipedia, for a ticket whose mail has none.
struct FilmPosterTests {
    @Test func theTitleLosesHowItsShown() {
        #expect(FilmPoster.filmTitle("Avengers: Doomsday OV") == "Avengers: Doomsday")
        #expect(FilmPoster.filmTitle("Dune: Part Three (IMAX) 3D") == "Dune: Part Three")
    }

    @Test func onlyTheFilmWithThatTitleIsTaken() throws {
        let answer = """
        {"query":{"pages":[
          {"title":"Avengers: Endgame","index":2,"description":"2019 American superhero film","thumbnail":{"source":"https://upload.wikimedia.org/endgame.jpg"}},
          {"title":"Avengers: Doomsday","index":1,"description":"Upcoming American superhero film","thumbnail":{"source":"https://upload.wikimedia.org/doomsday.jpg"}},
          {"title":"Doomsday (band)","index":3,"description":"Band","thumbnail":{"source":"https://upload.wikimedia.org/band.jpg"}}]}}
        """
        #expect(FilmPoster.poster(in: Data(answer.utf8), for: "Avengers: Doomsday OV")?.absoluteString == "https://upload.wikimedia.org/doomsday.jpg")
        #expect(FilmPoster.poster(in: Data(answer.utf8), for: "Rammstein") == nil)
        let film = #"{"query":{"pages":[{"title":"Wicked (2024 film)","index":1,"description":"2024 film by Jon M. Chu","thumbnail":{"source":"https://upload.wikimedia.org/wicked.jpg"}}]}}"#
        #expect(FilmPoster.poster(in: Data(film.utf8), for: "Wicked") != nil)
        let museum = #"{"query":{"pages":[{"title":"Rijksmuseum","index":1,"description":"Dutch national museum","thumbnail":{"source":"https://upload.wikimedia.org/r.jpg"}}]}}"#
        #expect(FilmPoster.poster(in: Data(museum.utf8), for: "Rijksmuseum") == nil)
    }
}
