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
}
