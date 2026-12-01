import Foundation
import MailCore
import Testing
@testable import MailUI

/// Onboarding's assistant step: the + adds a tool found on this Mac and sorting comes on.
@MainActor @Suite struct OnboardingAssistantTests {
    @Test func addingAFoundAssistantMakesItTheMainOneAndSorts() async {
        let model = MailModel(environment: .preview())
        #expect(!model.sortsNewMail)
        model.addFoundAssistant(.claudeCode)
        #expect(model.assistantSettings.provider == .claudeCode)
        #expect(model.usesAI)
        // Sorting comes on only with an assistant that's actually working.
        #expect(model.sortsNewMail == model.isAssistantOn)
        // A second one is added beside it, not over it.
        model.addFoundAssistant(.codex)
        #expect(model.assistantSettings.provider == .claudeCode)
        #expect(model.assistantProfiles[.codex] != nil)
    }

    @Test func aSortingChoiceIsNeverOverridden() async {
        let model = MailModel(environment: .preview())
        model.sortsNewMail = false
        model.addFoundAssistant(.claudeCode)
        #expect(!model.sortsNewMail)
    }

    @Test func theAssistantStepComesOnlyWithAI() async {
        let model = MailModel(environment: .preview())
        model.usesAI = false
        #expect(!OnboardingView.steps(for: model).contains(.assistant))
        model.usesAI = true
        #expect(OnboardingView.steps(for: model).contains(.assistant))
    }
}

/// Back after a day away: everything unsorted since sorting came on is sorted, not just the
/// last hours; older mail only when the person chose the whole inbox.
@MainActor @Suite struct SortingCatchUpTests {
    func sortAll(_ model: MailModel) async {
        // Batch after batch, as the clock does every minute.
        for _ in 0..<50 { await model.sortNewMail(model.inboxThreads(nil)) }
    }

    @Test func sortsEverythingSinceItCameOnAndOlderOnlyWhenAsked() async throws {
        let model = MailModel(environment: .preview())
        await model.reload()
        model.sortsNewMail = true
        #expect(model.sortsFrom != nil)
        let unsorted = model.inboxThreads(nil).filter(model.needsSorting).sorted { $0.date < $1.date }
        try #require(unsorted.count >= 2)
        let start = unsorted[unsorted.count / 2].date
        model.sortsFrom = start
        await sortAll(model)
        #expect(!unsorted.filter { $0.date >= start }.contains(where: model.needsSorting))
        #expect(unsorted.filter { $0.date < start }.allSatisfy(model.needsSorting))
        model.sortWholeInbox(true)
        await sortAll(model)
        #expect(!model.inboxThreads(nil).contains(where: model.needsSorting))
    }
}

/// The one-off setup after updating to 2026.12.1 (remove with `AssistantSetupSheet`).
@MainActor @Suite struct AssistantSetupOfferTests {
    func updated() -> MailModel {
        let model = MailModel(environment: .preview())
        model.hasOnboarded = true
        model.usesAI = true
        return model
    }

    @Test func offeredOnceToPeopleWithoutSorting() {
        let model = updated()
        model.offerAssistantSetupIfNeeded()
        #expect(model.isShowingAssistantSetup)
        model.isShowingAssistantSetup = false
        model.offerAssistantSetupIfNeeded()
        #expect(!model.isShowingAssistantSetup)
    }

    @Test func notForJustMailOrAfterTheNewOnboarding() {
        let justMail = updated()
        justMail.usesAI = false
        justMail.offerAssistantSetupIfNeeded()
        #expect(!justMail.isShowingAssistantSetup)
        let onboarded = updated()
        onboarded.assistantSetupOffered = true
        onboarded.offerAssistantSetupIfNeeded()
        #expect(!onboarded.isShowingAssistantSetup)
    }

    @Test func notWhenAlreadySetUp() {
        let model = updated()
        model.addFoundAssistant(.claudeCode)
        model.sortsNewMail = true
        model.offerAssistantSetupIfNeeded()
        #expect(!model.isShowingAssistantSetup)
    }
}
