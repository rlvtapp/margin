import Foundation
import MailCore

/// How an email asking for a read receipt is answered (Settings → Writing).
public enum ReadReceiptAnswers: String, CaseIterable, Sendable {
    /// A banner on the email: send one, or don't.
    case ask
    /// Never: the request is ignored, without asking.
    case never
    /// Sent as soon as the email is read, when it goes back to whoever sent it.
    case always
}

/// What reports said about one message sent from here: who it was delivered to, who read it,
/// who it couldn't reach, each with when. Keyed by recipient address ("" when a report
/// doesn't say).
public struct ReceiptStatus: Codable, Hashable, Sendable {
    public var read: [String: Date] = [:]
    public var delivered: [String: Date] = [:]
    public var failed: [String: Date] = [:]
    public var delayed: [String: Date] = [:]

    public init() {}

    public var isEmpty: Bool { read.isEmpty && delivered.isEmpty && failed.isEmpty && delayed.isEmpty }
}

extension MailModel {
    static let receiptsFile = "receipts.json"
    static let answeredReceiptsFile = "receipt-requests-answered.json"

    // MARK: Reports about mail sent from here

    /// Notes what a report says about a message sent from here. The first report of each kind
    /// for each recipient counts; later copies change nothing.
    func note(_ report: MailReport, at date: Date) {
        let who = report.recipient ?? ""
        var status = receipts[report.originalMessageID] ?? ReceiptStatus()
        switch report.kind {
        case .read: if status.read[who] == nil { status.read[who] = date } else { return }
        case .delivered:
            if status.delivered[who] == nil { status.delivered[who] = date } else { return }
            status.delayed[who] = nil
        case .failed: if status.failed[who] == nil { status.failed[who] = date } else { return }
        case .delayed: if status.delayed[who] == nil, status.delivered[who] == nil { status.delayed[who] = date } else { return }
        }
        receipts[report.originalMessageID] = status
        JSONFile<[String: ReceiptStatus]>(url: environment.folder.appending(path: Self.receiptsFile)).save(receipts)
    }

    /// A message sent from here, by its Message-ID, among the sent mail Margin has read.
    public func sentMessage(withID id: String) -> MailMessage? {
        let wanted = MailReport.normalized(id)
        for messages in sentMail.values {
            if let found = messages.first(where: { $0.messageID.map(MailReport.normalized) == wanted }) { return found }
        }
        return nil
    }

    /// What reports said about this message, when it was sent from here and any came.
    public func receiptStatus(of message: MailMessage) -> ReceiptStatus? {
        guard let id = message.messageID else { return nil }
        let status = receipts[MailReport.normalized(id)]
        return status?.isEmpty == false ? status : nil
    }

    /// Reports in the inbox, known from their structure (`reportType`): each is read once,
    /// noted against the message it's about, and archived quietly, so it doesn't sit in the inbox
    /// as mail of its own. A report that says nothing Margin can match stays where it is, and so
    /// does one in a mailbox with no archive. Either way it's looked at only once a launch, so a
    /// move that fails isn't tried again every few seconds.
    func findReports() async {
        let candidates = inboxThreads(nil).filter { thread in
            thread.messages.contains { $0.reportType != nil && !handledReports.contains(Self.bodyKey(thread.accountID, $0.id)) }
        }
        for thread in candidates.prefix(40) {
            guard let account = account(thread.accountID), let provider = try? provider(for: account) else { continue }
            var noted = false
            for message in thread.messages where message.reportType != nil {
                let key = Self.bodyKey(thread.accountID, message.id)
                var body = bodies[key] ?? message.body
                if body == nil { body = await environment.cache.body(of: message.id, account: account.id) }
                if body == nil, let fetched = try? await provider.body(of: message) {
                    body = fetched
                    await environment.cache.saveBody(fetched, of: message, account: account.id)
                }
                guard let body else { continue }
                bodies[key] = body
                handledReports.insert(key)
                if let report = body.report {
                    note(report, at: message.date)
                    noted = true
                }
            }
            if noted, combinedMailbox(.archive, of: account.id) != nil { await fileAwayQuietly([thread]) }
        }
    }

    // MARK: Microsoft's own read receipts

    /// Microsoft mailboxes, which answer read receipts on the server by themselves, by their
    /// own setting in Outlook on the web: where that setting is, for each.
    public var microsoftReceiptSettings: [(account: MailAccount, page: URL)] {
        accounts.compactMap { account in
            let isMicrosoft: Bool = switch (account.connection, account.auth) {
            case (.graph, _), (_, .oauth(.microsoft, _)): true
            default: false
            }
            guard isMicrosoft else { return nil }
            return (account, Self.outlookReceiptSettings(for: account.address.address))
        }
    }

    /// Outlook on the web → Settings → Mail → Message handling, where "Read receipts" is: the
    /// personal site for Outlook.com addresses, the work site for the rest.
    static func outlookReceiptSettings(for address: String) -> URL {
        let domain = address.split(separator: "@").last.map { $0.lowercased() } ?? ""
        let personal = ["outlook.", "hotmail.", "live.", "msn."].contains { domain.hasPrefix($0) }
        return URL(string: personal ? "https://outlook.live.com/mail/0/options/mail/messageHandling"
                                    : "https://outlook.office.com/mail/options/mail/messageHandling")!
    }

    // MARK: Emails asking us for a read receipt

    /// The address this email asks a read receipt to go to, while it's still unanswered: not
    /// for mail sent from here, nor once a receipt was sent or declined.
    public func readReceiptRequest(for message: MailMessage, in thread: MailThread) -> EmailAddress? {
        guard let id = message.messageID, !answeredReceiptRequests.contains(MailReport.normalized(id)) else { return nil }
        guard !myAddresses(for: thread).contains(message.from.address.lowercased()) else { return nil }
        let body = bodies[Self.bodyKey(thread.accountID, message.id)] ?? message.body
        return body?.readReceiptTo
    }

    /// Whether a read receipt for this email can be sent without asking: Settings say always,
    /// and it goes back to whoever sent the email (RFC 8098 §2.1: a receipt is never sent by
    /// itself to an address the sender didn't write from).
    public func answersReadReceiptByItself(to address: EmailAddress, for message: MailMessage) -> Bool {
        readReceiptAnswers == .always && address.address.lowercased() == message.from.address.lowercased()
    }

    /// Sends a read receipt for this email, or declines (`send: false`); either way it isn't
    /// asked about again.
    public func answerReadReceipt(for message: MailMessage, in thread: MailThread, send: Bool) async {
        guard let id = message.messageID, let to = readReceiptRequest(for: message, in: thread) else { return }
        answeredReceiptRequests.insert(MailReport.normalized(id))
        JSONFile<Set<String>>(url: environment.folder.appending(path: Self.answeredReceiptsFile)).save(answeredReceiptRequests)
        guard send, let account = account(thread.accountID) else { return }
        let me = account.replyAddress(for: thread)
        let subject = message.subject
        var draft = Draft(from: me, to: [to], subject: String(localized: "Read: \(subject)"),
                          text: String(localized: "Your message “\(subject)” was read by \(me.address) on \(Date().formatted(date: .long, time: .shortened))."))
        draft.readReceipt = ReadReceiptAnswer(originalMessageID: id, reader: me.address, subject: subject)
        do {
            try await provider(for: account).send(draft)
        } catch {
            show(error, account: account.id)
        }
    }

    /// Reports and requests in a message that was just read, whatever the account: a report
    /// is noted, and a request answered by itself when Settings allow.
    func readReceipts(in message: MailMessage, of thread: MailThread, body: MessageBody) async {
        if let report = body.report { note(report, at: message.date) }
        guard let to = readReceiptRequest(for: message, in: thread) else { return }
        switch readReceiptAnswers {
        case .never: await answerReadReceipt(for: message, in: thread, send: false)
        case .always where answersReadReceiptByItself(to: to, for: message): await answerReadReceipt(for: message, in: thread, send: true)
        default: break
        }
    }
}
