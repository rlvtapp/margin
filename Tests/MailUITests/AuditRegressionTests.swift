import Foundation
import MailCore
import Testing
@testable import MailUI

/// Holds a send in flight until the test releases it, counting how many times `send` was called.
private actor GatedOutboxProvider: MailProvider {
    private(set) var sent: [Draft] = []
    private var started = false
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startContinuations.append($0) }
    }

    func release() {
        isOpen = true
        let pending = releaseContinuations
        releaseContinuations = []
        pending.forEach { $0.resume() }
    }

    func send(_ draft: Draft) async throws {
        started = true
        let waiters = startContinuations
        startContinuations = []
        waiters.forEach { $0.resume() }
        if !isOpen {
            await withCheckedContinuation { releaseContinuations.append($0) }
        }
        sent.append(draft)
    }

    func mailboxes() async throws -> [Mailbox] { [] }
    func threads(in mailbox: Mailbox, limit: Int) async throws -> [MailThread] { [] }
    func body(of message: MailMessage) async throws -> MessageBody { MessageBody(text: "") }
    func perform(_ action: MailAction, on threads: [MailThread]) async throws {}
    func saveDraft(_ draft: Draft) async throws {}
    func attachmentData(_ attachment: AttachmentInfo, of message: MailMessage) async throws -> Data { Data() }
    func disconnect() async {}
}

@MainActor @Suite struct AuditRegressionTests {
    @Test func outboxPreventsDuplicateSendsAndBlocksEditWhileSending() async throws {
        let model = MailModel(environment: .preview())
        await model.reload()
        let account = try #require(model.accounts.first)
        let provider = GatedOutboxProvider()
        model.providers[account.id] = provider

        let draft = Draft(from: account.address, to: [EmailAddress(address: "sam@example.com")], subject: "Once only", text: "Hello")
        let scheduled = ScheduledMessage(accountID: account.id, draft: draft, sendAt: Date().addingTimeInterval(-10))
        model.outbox = [scheduled]

        let first = Task { await model.tick() }
        await provider.waitUntilStarted()

        // A second overlapping tick and sendScheduledNow must not send a duplicate copy.
        let second = Task { await model.tick() }
        model.sendScheduledNow(scheduled.id)
        // Editing an item that is currently being sent must be ignored.
        model.editScheduled(scheduled.id)
        #expect(model.compose == nil)

        await provider.release()
        await first.value
        await second.value

        #expect(await provider.sent.count == 1)
        #expect(model.outbox.isEmpty)
    }

    @Test func calendarOnlyAccountsAppearInAgenda() {
        let model = MailModel(environment: .preview())
        var calOnly = MailAccount.sample
        calOnly.id = UUID()
        calOnly.label = "Work Calendar"
        calOnly.calendarOnly = true
        model.calendarAccounts = [calOnly]

        let now = Date()
        let event = CalendarEvent(id: "cal-only-1", title: "Board sync", start: now.addingTimeInterval(3600),
                                  end: now.addingTimeInterval(7200), isOrganizer: true)
        model.calendarEvents[calOnly.id] = [event]

        let items = model.agenda(from: now, to: now.addingTimeInterval(86_400))
        #expect(items.contains { $0.title == "Board sync" && $0.accountID == calOnly.id })
    }

    @Test func accountIDInThreadIDHandlesMultiByteUTF8Safely() {
        // 10 four-byte emojis = 40 UTF-8 bytes (> 37), only 10 Characters (< 36): must never trap.
        let emojis = String(repeating: "🚀", count: 10)
        #expect(emojis.utf8.count == 40)
        #expect(MailModel.accountID(inThreadID: emojis) == nil)

        let cjk = String(repeating: "郵件", count: 10) + "|thread"
        #expect(MailModel.accountID(inThreadID: cjk) == nil)

        let id = UUID()
        #expect(MailModel.accountID(inThreadID: "\(id.uuidString)|abc") == id)
        #expect(MailModel.accountID(inThreadID: "not-a-valid-uuid-at-all-123456789012|abc") == nil)
    }

    @Test func otpIsRedactedInSummaryAndConversationJSON() throws {
        let model = MailModel(environment: .preview())
        let account = try #require(model.accounts.first)
        let message = MailMessage(
            id: "otp-1",
            mailboxID: "INBOX",
            from: EmailAddress(name: "Acme Auth", address: "security@acme.example"),
            to: [account.address],
            subject: "Your Acme verification code is 482913",
            date: Date(),
            snippet: "Use sign-in code 482913 to log in."
        )
        let thread = MailModel.tag(MailThread(id: "otp-1", messages: [message]), account: account.id)

        let summary = model.summaryJSON(thread)
        let summarySubject = try #require(summary["subject"] as? String)
        let summaryPreview = try #require(summary["preview"] as? String)
        #expect(!summarySubject.contains("482913"))
        #expect(!summaryPreview.contains("482913"))
        #expect(summarySubject.contains("[sign-in code hidden]"))
        #expect(summaryPreview.contains("[sign-in code hidden]"))

        let conversation = model.conversationJSON(thread)
        let conversationSubject = try #require(conversation["subject"] as? String)
        #expect(!conversationSubject.contains("482913"))
        #expect(conversationSubject.contains("[sign-in code hidden]"))
    }

    @Test func draftMutationToolsAreGatedByAllowChangesAndExcludedFromCore() async {
        let model = MailModel(environment: .preview())
        model.connectionSettings.allowChanges = false
        let readOnlyNames = Set(await MailToolbox(model: model).tools().map(\.name))
        #expect(!readOnlyNames.contains("save_draft"))
        #expect(!readOnlyNames.contains("update_draft"))
        #expect(readOnlyNames.contains("list_drafts"))

        model.connectionSettings.allowChanges = true
        let writableNames = Set(await MailToolbox(model: model).tools().map(\.name))
        #expect(writableNames.contains("save_draft"))
        #expect(writableNames.contains("update_draft"))

        let coreNames = Set(await CoreToolbox(model: model).tools().map(\.name))
        #expect(!coreNames.contains("open_in_margin"))
        #expect(!coreNames.contains("check_new_mail"))
        #expect(!coreNames.contains("save_draft"))
        #expect(!coreNames.contains("update_draft"))
    }

    @Test func startForwardStripsReplyPrefixesProperly() async throws {
        let model = MailModel(environment: .preview())
        await model.reload()
        let account = try #require(model.accounts.first)

        func forwardedSubject(for rawSubject: String) throws -> String {
            let message = MailMessage(id: UUID().uuidString, mailboxID: "INBOX",
                                      from: EmailAddress(address: "noor@example.com"),
                                      to: [account.address], subject: rawSubject, date: Date())
            let thread = MailModel.tag(MailThread(id: message.id, messages: [message]), account: account.id)
            model.setInbox([thread], for: account.id)
            model.select(thread.id)
            model.startForward()
            return try #require(model.compose?.draft.subject)
        }

        #expect(try forwardedSubject(for: "Antw: Budget review") == "Fwd: Budget review")
        #expect(try forwardedSubject(for: "Re:Hello") == "Fwd: Hello")
        #expect(try forwardedSubject(for: "AW: Re: Launch plan") == "Fwd: Launch plan")
    }

    #if os(macOS)
    @Test func addToNotesUsesLoadedBodiesDictionary() throws {
        let model = MailModel(environment: .preview())
        let account = try #require(model.accounts.first)
        let message = MailMessage(id: "note-1", mailboxID: "INBOX",
                                  from: EmailAddress(name: "Sam", address: "sam@example.com"),
                                  to: [account.address], subject: "Meeting notes", date: Date(),
                                  snippet: "Short snippet only")
        let thread = MailModel.tag(MailThread(id: "note-1", messages: [message]), account: account.id)
        model.bodies[MailModel.bodyKey(account.id, message.id)] = MessageBody(text: "Full loaded body text with action items.")

        #expect(model.notesBodyText(for: thread) == "Full loaded body text with action items.")
        #expect(model.notesHTML(for: thread).contains("Full loaded body text with action items."))
    }
    #endif

    @Test func printableHTMLStripsRemoteCSSAndProtocolRelativeURLs() throws {
        let model = MailModel(environment: .preview())
        let account = try #require(model.accounts.first)
        let message = MailMessage(id: "p-1", mailboxID: "INBOX",
                                  from: EmailAddress(address: "sam@example.com"),
                                  to: [account.address], subject: "Print test", date: Date())
        let thread = MailModel.tag(MailThread(id: "p-1", messages: [message]), account: account.id)
        let rawHTML = """
        <div style="background-image: URL('https://tracker.example/bg.png')">
            <img SRC="HTTP://tracker.example/pixel.gif">
            <img srcset="//cdn.example/a.png 1x, //cdn.example/b.png 2x">
            <p>Safe text</p>
        </div>
        """
        model.bodies[MailModel.bodyKey(account.id, message.id)] = MessageBody(text: "Safe text", html: rawHTML)

        let html = model.printableHTML(thread)
        #expect(!html.contains("tracker.example"))
        #expect(!html.contains("cdn.example"))
        #expect(html.contains("Safe text"))
    }

    @Test func quoteStartDetectsUnicodeFromLabels() {
        let russian = "<p>Спасибо</p><div><b>От:</b> Иван &lt;ivan@example.com&gt;<br><b>Отправлено:</b> Понедельник</div>"
        let swedish = "<p>Tack</p><div><b>Från:</b> Anna &lt;anna@example.com&gt;<br><b>Skickat:</b> Måndag</div>"
        let hungarian = "<p>Köszi</p><div><b>Feladó:</b> Béla &lt;bela@example.com&gt;<br><b>Dátum:</b> Hétfő</div>"
        #expect(HTMLTranslation.quoteStart(in: russian) != nil)
        #expect(HTMLTranslation.quoteStart(in: swedish) != nil)
        #expect(HTMLTranslation.quoteStart(in: hungarian) != nil)
    }
}
