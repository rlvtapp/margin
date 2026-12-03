import Foundation
import Testing
@testable import MailCore

/// The person ticks a card off themselves (DHL said so over WhatsApp): an event like the
/// assistant's, which stands over mail that comes after until they untick it.
@Suite struct LiveCardMarkedDoneTests {
    typealias P = LiveCardParcelTests

    static func mark(_ key: String, done: Bool, at offset: TimeInterval, references: [String] = []) -> LiveCardEvent {
        var input: [String: MCPValue] = ["key": .string(key), "finished": .bool(done)]
        if done {
            input["progress"] = .number(99)
            input["status"] = .string("· marked delivered by you")
        }
        return LiveCardEvent(action: .edit, mailDate: P.t0.addingTimeInterval(offset), sequence: 1000 + Int(offset), target: key,
                             conversations: [], messages: [], references: references, input: .object(input), by: LiveCardEvent.byYou)
    }

    static func progress(_ card: LiveCard) -> Int? {
        card.blocks.lazy.compactMap { block -> Int? in if case .progress(_, let current) = block { current } else { nil } }.first
    }

    static func status(_ card: LiveCard) -> String? {
        card.blocks.lazy.compactMap { block -> String? in if case .header(_, let status, _) = block { status } else { nil } }.first
    }

    @Test func markingFinishesTheCardAndFillsTheBar() throws {
        let events = [try P.dhl(at: 0), Self.mark("dhl parcel \(P.parcel)", done: true, at: P.hour)]
        let card = try #require(LiveCardLedger.project(events).first)
        #expect(card.isFinished)
        #expect(Self.progress(card) == 3)
        #expect(Self.status(card) == "· marked delivered by you")
        #expect(events[1].marksDone == true)
    }

    /// Unmarking takes the mark back: the card is what its mail says again, not finished.
    @Test func unmarkingGivesBackWhatTheMailSaid() throws {
        var mark = Self.mark("dhl parcel \(P.parcel)", done: true, at: P.hour)
        let unmark = Self.mark("dhl parcel \(P.parcel)", done: false, at: 2 * P.hour)
        mark.replacedBy = unmark.id
        let before = try #require(LiveCardLedger.project([try P.dhl(at: 0)]).first)
        let card = try #require(LiveCardLedger.project([try P.dhl(at: 0), mark, unmark]).first)
        #expect(!card.isFinished)
        #expect(Self.progress(card) == Self.progress(before))
        #expect(Self.status(card) == "is delivering your parcel")
    }

    /// A mark isn't mail: the card's newest mail stays what it was, so carrier mail that came
    /// while it was marked still reaches it, and once unmarked the card is that mail's.
    @Test func mailWhileMarkedStillCountsOnceUnmarked() throws {
        var mark = Self.mark("dhl parcel \(P.parcel)", done: true, at: P.hour)
        let marked = try #require(LiveCardLedger.project([try P.dhl(at: 0), mark]).first)
        #expect(marked.asOf == P.t0)
        #expect(marked.watches(from: "noreply@dhl.de", subject: "Your parcel \(P.parcel)", snippet: "", date: P.t0.addingTimeInterval(P.hour)) == false)

        let unmark = Self.mark("dhl parcel \(P.parcel)", done: false, at: 3 * P.hour)
        mark.replacedBy = unmark.id
        let events = [try P.dhl(at: 0), mark, try P.dhl(at: 2 * P.hour, status: "will try again tomorrow", current: 2), unmark]
        let card = try #require(LiveCardLedger.project(events).first)
        #expect(!card.isFinished)
        #expect(Self.status(card) == "will try again tomorrow")
        #expect(card.asOf == P.t0.addingTimeInterval(2 * P.hour))
        #expect(card.watches(from: "noreply@dhl.de", subject: "Your parcel \(P.parcel)", snippet: "", date: P.t0.addingTimeInterval(4 * P.hour)))
    }

    /// Mail sent after the mark (a late "shipped", a whole card made again) doesn't undo it;
    /// mail sent before it but read later lands before it.
    @Test func laterMailDoesNotUndoTheMark() throws {
        let events = [try P.dhl(at: 0, status: "has your parcel", current: 1),
                      Self.mark("dhl parcel \(P.parcel)", done: true, at: 2 * P.hour),
                      try P.dhl(at: 3 * P.hour, status: "is delivering your parcel", current: 2),
                      try P.dhl(at: P.hour, status: "is on its way", current: 1)]
        let card = try #require(LiveCardLedger.project(events).first)
        #expect(card.isFinished)
        #expect(Self.progress(card) == 3)
        #expect(Self.status(card) == "· marked delivered by you")
    }

    /// One parcel told about by Apple and DHL: marking it reaches both companies' cards, so the
    /// joined card is done and stays done when either writes again.
    @Test func markingAParcelReachesEveryCompanysCard() throws {
        let events = [try P.apple(tracking: [P.parcel], at: 0, status: "has shipped your order", current: 1),
                      try P.dhl(at: P.hour),
                      Self.mark("apple order \(P.order)", done: true, at: 2 * P.hour, references: [P.order, P.parcel]),
                      try P.dhl(at: 3 * P.hour, status: "is delivering your parcel", current: 2)]
        let cards = LiveCardLedger.project(events)
        #expect(cards.count == 1)
        let card = try #require(cards.first)
        #expect(card.isFinished)
        #expect(card.blocks.contains(.progress(steps: ["Ordered", "Shipped", "Delivered"], current: 2)))
    }

    /// A carrier's first mail after the shop's card was marked: its card joins as done.
    @Test func aCarriersNewCardForAMarkedParcelIsDone() throws {
        let events = [try P.apple(tracking: [P.parcel], at: 0, status: "has shipped your order", current: 1),
                      Self.mark("apple order \(P.order)", done: true, at: P.hour, references: [P.order, P.parcel]),
                      try P.dhl(at: 2 * P.hour)]
        let card = try #require(LiveCardLedger.project(events).first)
        #expect(card.isFinished)
    }
}
