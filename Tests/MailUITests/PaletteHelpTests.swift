import Foundation
import MailCore
import Testing
@testable import MailUI

@MainActor @Suite struct PaletteHelpTests {
    @Test func theCommandPaletteFindsHelpAndFeedback() async {
        let model = MailModel(environment: .preview())
        await model.reload()
        let all = MailCommand.all(for: model)
        let help = all.filter { CommandPalette.matches($0.title.lowercased(), "help") }.map(\.id)
        #expect(help.contains("help"))
        let feedback = all.filter { CommandPalette.matches($0.title.lowercased(), "feedback") }.map(\.id)
        #expect(feedback.contains("help") && feedback.contains("feedback"))
    }

    @Test func typingNarrowsTheListAndTheBestFitComesFirst() async {
        let model = MailModel(environment: .preview())
        await model.reload()
        let titles = MailCommand.all(for: model).map(\.title)
        func found(_ query: String) -> [String] {
            titles.enumerated().compactMap { index, title in CommandPalette.score(title, query).map { (title, $0, index) } }
                .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }.map(\.0)
        }
        let help = found("help")
        #expect(help.first == "Help and feedback")
        #expect(help.count <= 3)   // scattered letters ("Show or hide the sidebar") no longer count
        #expect(found("new").first?.hasPrefix("New") == true)
        #expect(CommandPalette.score("Mark read or unread", "mr") != nil)      // initials
        #expect(CommandPalette.score("Mark done", "mkd") != nil)               // close letters
        #expect(CommandPalette.score("Show or hide the sidebar", "help") == nil)
        #expect(CommandPalette.score("Move to Trash", "trash")! > CommandPalette.score("Archive everything from Trashy", "rash") ?? 0)
        #expect(found("zzqx").isEmpty)
    }

    /// Another ending, or another word for it, still finds a command.
    @Test func findsDeliveriesByWhatPeopleType() async throws {
        let model = MailModel(environment: .preview())
        await model.reload()
        model.applyAssistant(AssistantSettings(provider: .claudeCode, model: ""), apiKey: nil)
        let cards = try? #require(MailCommand.all(for: model).first { $0.id == "agent.cards" })
        for query in ["find", "find deliveries", "find delivery", "find orders", "find packages", "find parcels", "find cards",
                      "refresh deliveries", "delivery", "bookings", "booking", "orders", "parcels", "calendar cards"] {
            #expect(cards.flatMap { CommandPalette.score($0, query) } != nil, "\(query)")
        }
        // Typing English still finds a command whose visible title is localized.
        var localized = try #require(cards)
        localized = MailCommand(id: localized.id, title: "Bezorgingen en boekingen zoeken", englishTitle: "Find deliveries and bookings",
                                symbol: localized.symbol, keys: localized.keys, needsThread: localized.needsThread,
                                needsAssistant: localized.needsAssistant, keywords: localized.keywords, run: localized.run)
        #expect(CommandPalette.score(localized, "find") != nil)
        #expect(CommandPalette.score(localized, "find deliveries") != nil)
        #expect(CommandPalette.score(localized, "find orders") != nil)
        #expect(CommandPalette.score("Find deliveries and bookings", "find delivery")! < CommandPalette.score("Find deliveries and bookings", "find deliveries")!)
        // Short words stay exact: "new" doesn't find "news".
        #expect(!CommandPalette.starts("news", with: "nex"))
    }
}
