import Foundation
import MailCore
import Testing
@testable import MailUI

@Suite struct SendCheckLimitTests {
    @Test func answersAtTheLimitEvenWhenTheWorkIgnoresCancelling() async {
        let start = ContinuousClock.now
        // Work that doesn't stop when cancelled, like a command line assistant used to.
        let answer: Bool? = await MailModel.answer(within: .milliseconds(200)) {
            blockFor(seconds: 2)
            return true
        }
        #expect(answer == nil)
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    @Test func givesTheAnswerWhenItComesInTime() async {
        let answer: Bool? = await MailModel.answer(within: .seconds(2)) { true }
        #expect(answer == true)
    }
}

/// Blocks its thread, as a tool waited on without looking at cancellation does.
private func blockFor(seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

/// Answers yes after a moment, and counts how often it was asked.
private final class SlowAttachmentModel: MailLanguageModel, @unchecked Sendable {
    let lock = NSLock()
    private(set) var asked = 0
    var attribution: String { "slow" }
    var transcriptBudget: Int { 40_000 }
    func summary(_ request: ModelRequest) async throws -> ThreadSummary { ThreadSummary(headline: "", points: [], action: nil) }
    func labels(_ request: ModelRequest) async throws -> [String] { [] }
    func reply(_ request: ModelRequest) async throws -> String {
        lock.withLock { asked += 1 }
        try await Task.sleep(for: .milliseconds(400))
        return #"{"answer": true}"#
    }
    func answer(_ request: ModelRequest) async throws -> MailAnswer { MailAnswer(text: "", sources: []) }
}

@MainActor @Suite struct AttachmentCheckAheadTests {
    @Test func sendFindsTheAnswerCheckedWhileWriting() async throws {
        let model = MailModel(environment: .preview())
        await model.reload()
        let slow = SlowAttachmentModel()
        model.intelligence = MailIntelligence(model: slow)
        let account = try #require(model.accounts.first)
        var state = ComposeState(account: account, draft: Draft(from: account.address, subject: "Offer"))
        state.draft.text = "Here's the offer, see the attachment."
        state.to = "sam@example.com"

        model.checkAttachmentAhead(state)
        try await Task.sleep(for: .milliseconds(700))
        let start = ContinuousClock.now
        #expect(await model.forgotAttachment(state))
        #expect(ContinuousClock.now - start < .milliseconds(200))
        #expect(slow.asked == 1)
    }
}
