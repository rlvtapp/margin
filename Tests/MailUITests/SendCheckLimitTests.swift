import Foundation
import MailCore
import Testing
@testable import MailUI

@Suite struct SendCheckLimitTests {
    @Test func answersAtTheLimitEvenWhenTheWorkIgnoresCancelling() async {
        let start = ContinuousClock.now
        // Work that doesn't stop when cancelled, like a command line assistant used to,
        // without blocking a thread on the Swift cooperative pool.
        let answer: Bool? = await MailModel.answer(within: .milliseconds(200)) {
            await uncooperativeDelay(seconds: 2)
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

/// Ignores task cancellation without starving the Swift cooperative thread pool.
private func uncooperativeDelay(seconds: TimeInterval) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
            continuation.resume()
        }
    }
}

/// Answers yes after a moment, and counts how often it was asked.
private final class SlowAttachmentModel: MailLanguageModel, @unchecked Sendable {
    let lock = NSLock()
    private var askedCount = 0
    private var finishedFlag = false
    var asked: Int { lock.withLock { askedCount } }
    var isFinished: Bool { lock.withLock { finishedFlag } }
    var attribution: String { "slow" }
    var transcriptBudget: Int { 40_000 }
    func summary(_ request: ModelRequest) async throws -> ThreadSummary { ThreadSummary(headline: "", points: [], action: nil) }
    func labels(_ request: ModelRequest) async throws -> [String] { [] }
    func reply(_ request: ModelRequest) async throws -> String {
        lock.withLock { askedCount += 1 }
        defer { lock.withLock { finishedFlag = true } }
        try await Task.sleep(for: .milliseconds(250))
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
        for _ in 0..<250 where !slow.isFinished { try await Task.sleep(for: .milliseconds(20)) }
        #expect(slow.isFinished)
        let start = ContinuousClock.now
        #expect(await model.forgotAttachment(state))
        #expect(ContinuousClock.now - start < .milliseconds(500))
        #expect(slow.asked == 1)
    }
}
