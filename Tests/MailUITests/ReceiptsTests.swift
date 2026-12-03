import Foundation
import MailCore
import Testing
@testable import MailUI

/// A mailbox with one report and one email asking for a read receipt; it records what's sent
/// and what's done.
private actor ReportsProvider: MailProvider {
    var sent: [Draft] = []
    var actions: [MailAction] = []
    let inbox = Mailbox(id: "INBOX", name: "Inbox", role: .inbox)
    let threads: [MailThread]
    let bodies: [String: MessageBody]

    init(threads: [MailThread], bodies: [String: MessageBody]) {
        self.threads = threads
        self.bodies = bodies
    }

    func mailboxes() async throws -> [Mailbox] { [inbox, Mailbox(id: "Archive", name: "Archive", role: .archive)] }
    func threads(in mailbox: Mailbox, limit: Int) async throws -> [MailThread] { mailbox.role == .inbox ? threads : [] }
    func body(of message: MailMessage) async throws -> MessageBody {
        bodies[message.id] ?? bodies[String(message.id.split(separator: "|").last ?? "")] ?? MessageBody(text: "")
    }
    func perform(_ action: MailAction, on threads: [MailThread]) async throws { actions.append(action) }
    func send(_ draft: Draft) async throws { sent.append(draft) }
    func saveDraft(_ draft: Draft) async throws {}
    func attachmentData(_ attachment: AttachmentInfo, of message: MailMessage) async throws -> Data { Data() }
    func disconnect() async {}
}

@MainActor @Suite(.serialized) struct ReceiptsTests {
    let me = EmailAddress(name: "Kaan", address: "me@example.com")
    let sam = EmailAddress(name: "Sam", address: "sam@example.com")

    private func setup(threads: [MailThread] = [], bodies: [String: MessageBody] = [:]) async throws -> (MailModel, ReportsProvider, MailAccount) {
        let environment = MailEnvironment.preview()
        let account = MailAccount(label: "Work", address: me, connection: .sample, auth: .password(username: "me"))
        try environment.accounts.save([account])
        let model = MailModel(environment: environment)
        let provider = ReportsProvider(threads: threads, bodies: bodies)
        model.providers[account.id] = provider
        await model.reload()
        return (model, provider, account)
    }

    @Test func aReportIsShownWithTheMessageItIsAbout() async throws {
        let (model, _, _) = try await setup()
        let sentMessage = MailMessage(id: "s1", mailboxID: "Sent", messageID: "Plan-1@example.com", from: me, to: [sam], subject: "Plan", date: Date())
        #expect(model.receiptStatus(of: sentMessage) == nil)
        model.note(MailReport(kind: .delivered, originalMessageID: "<plan-1@example.com>", recipient: "sam@example.com"), at: Date(timeIntervalSince1970: 100))
        model.note(MailReport(kind: .read, originalMessageID: "plan-1@example.com", recipient: "sam@example.com"), at: Date(timeIntervalSince1970: 200))
        // A second copy of the same report changes nothing.
        model.note(MailReport(kind: .read, originalMessageID: "plan-1@example.com", recipient: "sam@example.com"), at: Date(timeIntervalSince1970: 300))
        let status = try #require(model.receiptStatus(of: sentMessage))
        #expect(status.delivered["sam@example.com"] == Date(timeIntervalSince1970: 100))
        #expect(status.read["sam@example.com"] == Date(timeIntervalSince1970: 200))
    }

    @Test func reportsInTheInboxAreNotedAndArchived() async throws {
        var report = MailMessage(id: "r1", mailboxID: "INBOX", messageID: "r1@example.net", from: EmailAddress(address: "mailer-daemon@example.net"),
                                 to: [me], subject: "Delivered: Plan", date: Date())
        report.reportType = "delivery-status"
        var body = MessageBody(text: "Delivered.")
        body.report = MailReport(kind: .delivered, originalMessageID: "plan-2@example.com", recipient: "sam@example.com")
        let (model, provider, _) = try await setup(threads: [MailThread(id: "r1", messages: [report])], bodies: ["r1": body])
        await model.findReports()
        #expect(model.receipts["plan-2@example.com"]?.delivered["sam@example.com"] != nil)
        // Archived right away, quietly: no notice, and nothing held for Undo.
        let actions = await provider.actions
        #expect(actions.filter { $0 == .done }.count == 1, "\(actions)")
        #expect(model.notice == nil)
        #expect(model.inboxThreads(nil).isEmpty)
        // Looked at once: the next check leaves it alone.
        await model.findReports()
        let again = await provider.actions
        #expect(again.filter { $0 == .done }.count == 1, "\(again)")
    }

    @Test func aReportStaysWhereThereIsNoArchiveAndIsNotTriedAgain() async throws {
        var report = MailMessage(id: "r2", mailboxID: "INBOX", messageID: "r2@example.net", from: EmailAddress(address: "mailer-daemon@example.net"),
                                 to: [me], subject: "Delivered: Notes", date: Date())
        report.reportType = "delivery-status"
        var body = MessageBody(text: "Delivered.")
        body.report = MailReport(kind: .delivered, originalMessageID: "notes@example.com", recipient: "sam@example.com")
        let (model, provider, account) = try await setup(threads: [MailThread(id: "r2", messages: [report])], bodies: ["r2": body])
        model.mailboxes[account.id] = [Mailbox(id: "INBOX", name: "Inbox", role: .inbox)]
        await model.findReports()
        await model.findReports()
        #expect(model.receipts["notes@example.com"]?.delivered["sam@example.com"] != nil)
        let actions = await provider.actions
        #expect(!actions.contains(.done), "\(actions)")
        #expect(model.notice == nil)
    }

    @Test func askingForAReceiptCanBeAnsweredOnce() async throws {
        let original = MailMessage(id: "q1", mailboxID: "INBOX", messageID: "contract@example.com", from: sam, to: [me], subject: "Contract", date: Date())
        let thread = MailThread(id: "q1", messages: [original])
        var body = MessageBody(text: "Please confirm.")
        body.readReceiptTo = sam
        let (model, provider, account) = try await setup(threads: [thread], bodies: ["q1": body])
        let (shown, held1) = try held(model, "Contract")
        model.bodies[MailModel.bodyKey(account.id, held1.id)] = body
        let request = held1
        #expect(model.readReceiptRequest(for: request, in: shown) == sam)

        await model.answerReadReceipt(for: request, in: shown, send: true)
        let sent = try #require(await provider.sent.first)
        #expect(sent.readReceipt?.originalMessageID == "contract@example.com")
        #expect(sent.to == [sam])
        // Answered: never asked again, also after a restart.
        #expect(model.readReceiptRequest(for: request, in: shown) == nil)
        let again = MailModel(environment: model.environment)
        again.bodies[MailModel.bodyKey(account.id, request.id)] = body
        #expect(again.readReceiptRequest(for: request, in: shown) == nil)
    }

    @Test func neverDeclinesWithoutSending() async throws {
        let original = MailMessage(id: "q2", mailboxID: "INBOX", messageID: "q2@example.com", from: sam, to: [me], subject: "Hi", date: Date())
        var body = MessageBody(text: "Hi")
        body.readReceiptTo = sam
        let (model, provider, account) = try await setup(threads: [MailThread(id: "q2", messages: [original])], bodies: ["q2": body])
        model.readReceiptAnswers = .never
        let (thread, request) = try held(model, "Hi")
        model.bodies[MailModel.bodyKey(account.id, request.id)] = body
        await model.readReceipts(in: request, of: thread, body: body)
        #expect(await provider.sent.isEmpty)
        #expect(model.readReceiptRequest(for: request, in: thread) == nil)
    }

    @Test func alwaysSendsOnlyBackToTheSender() async throws {
        let fromSam = MailMessage(id: "q3", mailboxID: "INBOX", messageID: "q3@example.com", from: sam, to: [me], subject: "One", date: Date())
        let elsewhere = MailMessage(id: "q4", mailboxID: "INBOX", messageID: "q4@example.com", from: sam, to: [me], subject: "Two", date: Date())
        var toSam = MessageBody(text: "One")
        toSam.readReceiptTo = sam
        var toOther = MessageBody(text: "Two")
        toOther.readReceiptTo = EmailAddress(address: "tracker@elsewhere.example")
        let (model, provider, account) = try await setup(threads: [MailThread(id: "q3", messages: [fromSam]), MailThread(id: "q4", messages: [elsewhere])],
                                                         bodies: ["q3": toSam, "q4": toOther])
        model.readReceiptAnswers = .always
        let (oneThread, one) = try held(model, "One")
        let (twoThread, two) = try held(model, "Two")
        model.bodies[MailModel.bodyKey(account.id, one.id)] = toSam
        model.bodies[MailModel.bodyKey(account.id, two.id)] = toOther
        await model.readReceipts(in: one, of: oneThread, body: toSam)
        await model.readReceipts(in: two, of: twoThread, body: toOther)
        let sent = await provider.sent
        #expect(sent.count == 1)
        #expect(sent.first?.to == [sam])
        // The other one is still asked about.
        #expect(model.readReceiptRequest(for: two, in: twoThread) != nil)
    }

    @Test func outlookSettingsOpenOnTheRightSite() {
        #expect(MailModel.outlookReceiptSettings(for: "kaanmol@outlook.com").host() == "outlook.live.com")
        #expect(MailModel.outlookReceiptSettings(for: "someone@hotmail.nl").host() == "outlook.live.com")
        #expect(MailModel.outlookReceiptSettings(for: "kaan@relevate.app").host() == "outlook.office.com")
    }

    /// The thread and its first message as the model holds them (ids carry the account).
    private func held(_ model: MailModel, _ subject: String) throws -> (MailThread, MailMessage) {
        let thread = try #require(model.inboxThreads(nil).first { $0.subject == subject })
        return (thread, try #require(thread.messages.first))
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 where !(await condition()) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await condition())
    }
}
