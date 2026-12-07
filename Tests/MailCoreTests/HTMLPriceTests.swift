import Testing
@testable import MailCore

/// Prices whose cents a shop draws small and raised keep their point in the text the
/// assistant reads (a card showed Amazon's €4,22 as €422).
@Suite struct HTMLPriceTests {
    @Test func raisedCentsKeepTheirPoint() {
        #expect(HTMLText.plain("<p><sup>€</sup>4<sup>22</sup></p>") == "€4.22")
        #expect(HTMLText.plain(#"<span>€</span><span style="font-size:20px">7</span><span style="font-size:11px; vertical-align: top">69</span>"#) == "€7.69")
        #expect(HTMLText.plain(#"<span class="a-price-whole">18<span class="a-price-decimal">,</span></span><span class="a-price-fraction">20</span>"#) == "18,20")
    }

    @Test func otherSuperscriptsAndPlainPricesStay() {
        #expect(HTMLText.plain("<p>Total €123.95</p>") == "Total €123.95")
        #expect(HTMLText.plain("<p>Room 12<sup>th</sup> floor</p>") == "Room 12th floor")
        #expect(HTMLText.plain("<p>E = mc<sup>2</sup></p>") == "E = mc2")
    }
}

extension HTMLPriceTests {
    /// Amazon.nl's own markup.
    @Test func amazonsMarkup() {
        let html = #"<span role="region" aria-label="{amount=59.06}" style="font-size:18px; font-weight:400; vertical-align:baseline"><sup style="font-size:10px; top:2px">€</sup>59<sup style="font-size:10px; top:2px">06</sup> </span>"#
        #expect(HTMLText.plain(html) == "€59.06")
    }
}

/// What the assistant reads of a mail: the plain part, unless the HTML says much more.
struct ReadableTextTests {
    @Test func aPlainPartMissingTheBookingIsReadFromTheHTML() {
        let text = "Booking number\n\nWKFRHGG\n\nThank you for your order! You will find your ticket(s) in this email.\n\n[www.pathe.nl] http://click.pathe.nl/f/a/abc"
        let html = """
        <body><p>Booking number</p><p>WKFRHGG</p><p>Thank you for your order! You will find your ticket(s) in this email.</p>
        <p>Avengers: Doomsday OV</p><p>Wednesday 16/12/26, 13:00</p><p>Expected to end at 15:51</p>
        <a href="https://example.com/cal">Add to calendar</a><p>Pathé Schouwburgplein, Schouwburgplein 101, 3012CL Rotterdam</p>
        <p>Auditorium 1 - Row 5 Seat 27</p></body>
        """
        let read = HTMLText.readable(text: text, html: html)
        #expect(read.contains("Avengers: Doomsday") && read.contains("13:00") && read.contains("Row 5 Seat 27"))
    }

    @Test func aWholePlainPartStays() {
        let text = "Your order 123 has shipped. It arrives Monday between 17:00 and 20:00."
        let html = "<body><p>Your order 123 has shipped.</p><p>It arrives Monday between 17:00 and 20:00.</p><a href=\"https://shop.example/track?id=1\">Track package</a></body>"
        #expect(HTMLText.readable(text: text, html: html) == text)
        #expect(HTMLText.readable(text: text, html: nil) == text)
    }
}
