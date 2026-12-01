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
