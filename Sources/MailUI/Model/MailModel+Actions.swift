import Foundation
import MailCore

/// A Done or Trash waiting out its undo window.
struct PendingChange {
    var action: MailAction
    var threads: [MailThread]
    var task: Task<Void, Never>
    /// The conversations it took out of the inboxes; Undo puts these back where they were.
    var removed: [MailThread]
    var folder: [MailThread]
    var place: Place
    var selection: MailThread.ID?
    /// Several changes at once (what rules did to new mail), each sent with its own action;
    /// empty for one `action` on all of `threads`.
    var batches: [(action: MailAction, threads: [MailThread])] = []
    /// The rules run these came from, so Undo can mark them undone in Recent activity.
    var ruleBatch: UUID?
}

extension MailModel {
    /// Done and Trash wait this long before reaching the server, so Undo is just a cancel.
    /// (After an IMAP move the messages have new ids, so undoing later would be guesswork.)
    static let undoWindow: Duration = .seconds(5)

    /// Acts on the selected conversations, or on the open one when nothing is selected.
    public func perform(_ action: MailAction) {
        let targets = actionTargets
        guard !targets.isEmpty else { return }
        selection = []
        Task { await apply(action, to: targets, announce: true) }
    }

    /// Acts on one conversation without opening it: a swipe or a long press on a row.
    public func perform(_ action: MailAction, on thread: MailThread) {
        Task { await apply(action, to: [thread], announce: true) }
    }

    public func toggleStar() {
        let targets = actionTargets
        guard !targets.isEmpty else { return }
        perform(targets.allSatisfy(\.isStarred) ? .unstar : .star)
    }

    public func toggleRead() {
        let targets = actionTargets
        guard !targets.isEmpty else { return }
        perform(targets.contains(where: \.isUnread) ? .markRead : .markUnread)
    }

    /// Whether a conversation sits in its mailbox's Junk folder, so it offers Not Junk.
    public func isJunk(_ thread: MailThread) -> Bool {
        guard let accountID = thread.accountID, let junk = mailboxes[accountID]?.first(where: { $0.role == .junk }) else { return false }
        return thread.messages.contains { $0.mailboxID == junk.id }
    }

    /// Whether what Junk or Not Junk would act on is all in Junk already.
    public var targetsAreJunk: Bool {
        let targets = actionTargets
        return !targets.isEmpty && targets.allSatisfy(isJunk)
    }

    /// Moves to Junk, or out of it when everything chosen is in Junk already.
    public func toggleJunk() {
        guard !actionTargets.isEmpty else { return }
        perform(targetsAreJunk ? .notJunk : .junk)
    }

    public func undo() {
        switch notice?.undo {
        case .send: undoSend(); return
        case .snooze: undoSnooze(); return
        case .calendar:
            let action = calendarUndo
            calendarUndo = nil
            notice = nil
            if let action { Task { await action() } }
            return
        default: break
        }
        guard let pending = pendingChange else { return }
        pending.task.cancel()
        pendingChange = nil
        mutationRevision += 1
        restoreToInboxes(pending.removed)
        if place == pending.place {
            folder = pending.folder
            selectedThreadID = pending.selection
        }
        if let batch = pending.ruleBatch { markRuleActivityUndone(batch) }
        notice = nil
        focusRequest += 1
    }

    /// Changes local state first so the list answers instantly, then tells the server.
    func apply(_ action: MailAction, to threads: [MailThread], announce: Bool) async {
        let ids = Set(threads.map(\.id))
        // Filing by hand, for the rule Settings → Rules offers once it's a habit.
        if announce, case .move(let target) = action { noteFiling(threads, into: target) }
        let leaves: Bool = switch action {
        case .done, .trash, .junk, .notJunk: true
        case .move(let target): target != "INBOX"
        default: false
        }
        guard leaves else {
            // Only these conversations are touched: a read mark costs the same in a mailbox of
            // two hundred and of two hundred thousand.
            changeInInboxes(threads) { Self.changed($0, by: action) }
            if folder.contains(where: { ids.contains($0.id) }) {
                folder = folder.map { ids.contains($0.id) ? Self.changed($0, by: action) : $0 }
            }
            if announce, action == .markUnread { notice = Notice(text: String(localized: "Marked unread")) }
            await commit(action, threads)
            return
        }
        while pendingChange != nil { await flushPendingChange() }
        let snapshot = (folder, place, selectedThreadID)
        let visible = visibleThreads
        if let index = visible.firstIndex(where: { ids.contains($0.id) }), ids.contains(selectedThreadID ?? "") {
            let remaining = visible.filter { !ids.contains($0.id) }
            selectedThreadID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
        }
        mutationRevision += 1
        let removed = removeFromInboxes(threads)
        if folder.contains(where: { ids.contains($0.id) }) { folder.removeAll { ids.contains($0.id) } }
        let task = Task { [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            guard !Task.isCancelled else { return }
            await self?.commitPending()
        }
        pendingChange = PendingChange(action: action, threads: threads, task: task, removed: removed, folder: snapshot.0, place: snapshot.1, selection: snapshot.2)
        let count = threads.count
        let text = switch (action, count == 1) {
        case (.trash, true): String(localized: "Conversation moved to Trash")
        case (.trash, false): String(localized: "\(count) conversations moved to Trash")
        case (.junk, true): String(localized: "Conversation moved to Junk")
        case (.junk, false): String(localized: "\(count) conversations moved to Junk")
        case (.notJunk, true): String(localized: "Conversation moved to the inbox")
        case (.notJunk, false): String(localized: "\(count) conversations moved to the inbox")
        case (_, true): String(localized: "Conversation marked done")
        case (_, false): String(localized: "\(count) conversations marked done")
        }
        notice = Notice(text: text, undo: .change)
        if selectedThreadID != nil { await loadBodies() }
    }

    private func commitPending() async {
        guard let pending = pendingChange else { return }
        pendingChange = nil
        if notice?.canUndo == true { notice = nil }
        if pending.batches.isEmpty {
            await commit(pending.action, pending.threads)
        } else {
            for batch in pending.batches { await commit(batch.action, batch.threads) }
        }
    }

    /// Holds several moves for the undo window, like `apply` does for one: what rules did to new
    /// mail. The conversations are already out of the inboxes; `removed` is what Undo puts back.
    func holdForUndo(_ batches: [(action: MailAction, threads: [MailThread])], removed: [MailThread],
                     notice text: String, ruleBatch: UUID?) async {
        guard let first = batches.first else { return }
        while pendingChange != nil { await flushPendingChange() }
        let task = Task { [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            guard !Task.isCancelled else { return }
            await self?.commitPending()
        }
        pendingChange = PendingChange(action: first.action, threads: batches.flatMap(\.threads), task: task, removed: removed,
                                      folder: folder, place: place, selection: selectedThreadID, batches: batches, ruleBatch: ruleBatch)
        notice = Notice(text: text, undo: .change)
    }

    /// Sends a waiting Done or Trash now, before another change or when the app quits.
    public func flushPendingChange() async {
        guard let pending = pendingChange else { return }
        pending.task.cancel()
        await commitPending()
    }

    /// Done for mail Margin files away by itself (delivery reports): out of the inbox now and
    /// to the server straight away, with no notice, no undo, and the user's own undo window left
    /// alone. A failure isn't shown; the next check brings the mail back.
    func fileAwayQuietly(_ threads: [MailThread]) async {
        guard !threads.isEmpty else { return }
        let ids = Set(threads.map(\.id))
        let visible = visibleThreads
        if let index = visible.firstIndex(where: { ids.contains($0.id) }), ids.contains(selectedThreadID ?? "") {
            let remaining = visible.filter { !ids.contains($0.id) }
            selectedThreadID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
        }
        mutationRevision += 1
        _ = removeFromInboxes(threads)
        if folder.contains(where: { ids.contains($0.id) }) { folder.removeAll { ids.contains($0.id) } }
        if selectedThreadID != nil { await loadBodies() }
        await commit(.done, threads, showsFailure: false)
    }

    /// Sends the change to each account's own server.
    private func commit(_ action: MailAction, _ threads: [MailThread], showsFailure: Bool = true) async {
        for (accountID, group) in Dictionary(grouping: threads, by: \.accountID) {
            guard let account = account(accountID) else { continue }
            committingChanges[account.id, default: 0] += 1
            mutationRevision += 1
            var failure: Error?
            do {
                try await provider(for: account).perform(action, on: group)
            } catch {
                failure = error
            }
            committingChanges[account.id, default: 1] -= 1
            if committingChanges[account.id] == 0 { committingChanges[account.id] = nil }
            mutationRevision += 1
            if let failure {
                if showsFailure { show(failure) }
                await reload(only: account)
            } else if action == .notJunk || action == .moveToInbox {
                // Back in the inbox: fetch it so it shows there now, not at the next check.
                await reload(only: account)
            } else {
                await saveInbox(of: account.id)
            }
        }
        saveLastScreen()
    }

    /// Writes an inbox as it is now to saved mail: read marks, stars and what left. A check that
    /// finds the server just as the model has it saves nothing, so without this a change made
    /// here stayed out of saved mail, and the next launch showed old unread counts for a moment.
    func saveInbox(of accountID: UUID) async {
        guard let inbox = mailboxes[accountID]?.first(where: { $0.role == .inbox }), let shelf = shelves[accountID] else { return }
        await environment.cache.saveThreads(shelf.threads.map(Self.untagged), account: accountID, mailbox: inbox.id, limit: inboxLimit(accountID))
    }

    nonisolated static func changed(_ thread: MailThread, by action: MailAction) -> MailThread {
        var copy = thread
        for index in copy.messages.indices {
            switch action {
            case .markRead: copy.messages[index].flags.insert(.seen)
            case .markUnread: copy.messages[index].flags.remove(.seen)
            case .star: copy.messages[index].flags.insert(.flagged)
            case .unstar: copy.messages[index].flags.remove(.flagged)
            default: break
            }
        }
        return copy
    }

    // MARK: Writing

    public func startCompose() {
        compose = withSentFrom(ComposeState(account: currentAccount))
    }

    /// A mailto: link clicked inside a mail: compose from the account that mail came in on.
    public func startCompose(mailto url: URL) {
        let account = account(selectedThread?.accountID) ?? currentAccount
        var state = ComposeState(account: account)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        state.to = components?.path ?? ""
        for item in components?.queryItems ?? [] {
            switch item.name.lowercased() {
            case "subject": state.draft.subject = item.value ?? ""
            case "body": state.draft.text = item.value ?? ""
            case "cc": state.cc = item.value ?? ""; state.showsCc = true
            case "to":
                let more = item.value ?? ""
                state.to = [state.to, more].filter { !$0.isEmpty }.joined(separator: ", ")
            default: break
            }
        }
        compose = withSentFrom(state)
    }

    /// Replies go out from the account the conversation arrived in.
    public func startReply(all: Bool = false) {
        guard let thread = selectedThread, let account = account(thread.accountID) else { return }
        // Mail sent to an alias is answered from that alias.
        var state = ComposeState(account: account, draft: Draft.reply(to: withoutReactions(thread), from: account.replyAddress(for: thread), all: all),
                                 isReply: true)
        // The message answered goes along underneath, as other mail apps do.
        let answered = thread.messages.last { $0.messageID != nil && $0.messageID == state.draft.inReplyTo } ?? thread.latest
        state.quoted = QuotedOriginal(message: answered, body: body(of: answered, in: thread))
        reply = withSentFrom(state)
    }

    /// A reply to one message of the open conversation, not necessarily the latest.
    public func startReply(to message: MailMessage, all: Bool = false) {
        guard let thread = selectedThread, let account = account(thread.accountID) else { return }
        var state = ComposeState(account: account,
                                 draft: Draft.reply(to: message, in: thread, from: account.replyAddress(for: thread), all: all),
                                 isReply: true)
        state.answersOneMessage = true
        state.quoted = QuotedOriginal(message: message, body: body(of: message, in: thread))
        reply = withSentFrom(state)
    }

    /// Strips leading reply prefixes ("Re:", "Aw:", "Sv:", "Antw:", "Re[2]:"), preserving case.
    nonisolated static func strippingReplyPrefix(_ subject: String) -> String {
        var text = subject.trimmingCharacters(in: .whitespaces)
        let pattern = #"^(?:re|aw|sv|antw)(?:\[\d+\])?\s*:\s*"#
        while let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
            text = String(text[range.upperBound...])
        }
        return text
    }

    /// Forwards the latest message, or the one given.
    public func startForward(_ message: MailMessage? = nil) {
        guard let thread = selectedThread, let account = account(thread.accountID) else { return }
        let last = message ?? thread.latest
        let original = ForwardedOriginal(message: last, body: body(of: last, in: thread))
        let subject = "Fwd: " + Self.strippingReplyPrefix(thread.subject)
        if original.html.isEmpty {
            // Plain mail is quoted as text in the message, as before.
            // The line goes above the quoted original, where the message ends.
            var state = withSentFrom(ComposeState(account: account, draft: Draft(from: account.address, subject: subject)))
            state.draft.text += original.quotedText
            compose = state
        } else {
            // HTML mail goes along underneath with its formatting; the cursor starts above it.
            var state = ComposeState(account: account, draft: Draft(from: account.address, subject: subject))
            state.forwarded = original
            compose = withSentFrom(state)
        }
    }

    /// Sends from the draft's account; on failure the draft stays open with the error.
    public func send(_ state: ComposeState) async -> Bool {
        if let error = await attemptSend(state) {
            // Probably sent: its own notice is already up and says what to check.
            if error as? MailError != .deliveryUnconfirmed { show(error, account: state.accountID) }
            return false
        }
        return true
    }

    /// Builds the outgoing draft with resized images, formatted signature, and forwarded/quoted body.
    func preparedDraft(from state: ComposeState) throws -> Draft {
        var draft = try state.validated(includingForward: false)
        // Very large photos are made smaller first, as most mail apps do.
        draft.attachments = draft.attachments.map { attachment in
            let sized = ImageResizer.forSending(attachment.data, mimeType: attachment.mimeType)
            var copy = attachment
            copy.data = sized.data
            copy.mimeType = sized.mimeType
            if sized.mimeType == "image/jpeg", !["jpg", "jpeg"].contains((copy.filename as NSString).pathExtension.lowercased()) {
                copy.filename = (copy.filename as NSString).deletingPathExtension + ".jpg"
            }
            return copy
        }
        // A formatted signature goes out formatted. The Mac's editor already shows it that way
        // and its HTML has it; otherwise it takes the plain one's place now.
        if let used = state.signatureInUse, used.isFormatted, !(draft.html ?? "").contains(Self.signatureMark) {
            draft = Self.withFormattedSignature(draft, plain: state.signature, html: used.html,
                                                pictures: used.pictures ?? [], after: state.sentFrom)
        }
        if let forwarded = state.forwarded { draft = forwarded.appended(to: draft) }
        if let quoted = state.quoted { draft = quoted.appended(to: draft) }
        return draft
    }

    /// Sends, and on failure returns why instead of showing it. When the server got the whole
    /// message but its answer was lost, it's kept as probably sent (`keepUnconfirmed`).
    func attemptSend(_ state: ComposeState) async -> Error? {
        var sending: Draft?
        do {
            guard let account = account(state.accountID) else { throw MailError.missingCredentials }
            let draft = try preparedDraft(from: state)
            sending = draft
            try await provider(for: account).send(withSenderName(draft, account: account))
            noteSent(draft, account: account)
            learnWriting(from: draft, account: account)
            if let days = state.remindAfterDays { remindIfNoReply(draft, accountID: account.id, after: days) }
            // Another message still in its Undo moment keeps its notice; otherwise this one
            // says where it went from (the address, when it went out from an alias).
            if notice?.undo != .send {
                let sender = draft.from.address.lowercased() == account.address.address.lowercased() ? account.label : draft.from.address
                notice = Notice(text: String(localized: "Sent from \(sender)"), isSent: true)
            }
            return nil
        } catch MailError.deliveryUnconfirmed {
            keepUnconfirmed(sending ?? state.draft, accountID: state.accountID, replacing: state.editedDraft)
            return MailError.deliveryUnconfirmed
        } catch {
            return error
        }
    }

    /// The server got the whole message, then the connection broke before it said so: it was
    /// most likely sent. It's never sent again by itself (that would deliver it twice); a copy
    /// goes to Drafts in case it didn't arrive, and the notice says to check Sent first.
    func keepUnconfirmed(_ draft: Draft, accountID: UUID, replacing old: MailThread?) {
        notice = Notice(text: String(localized: "The connection dropped as your message went out, so it was probably sent. A copy is in Drafts in case it wasn't: check Sent before sending it again."))
        guard let account = account(accountID), let provider = try? provider(for: account) else { return }
        Task {
            do {
                try await provider.saveDraft(draft)
                if let old { await apply(.trash, to: [old], announce: false) }
            } catch {
                notice = Notice(text: String(localized: "The connection dropped as your message went out, so it was probably sent. Check Sent before writing it again."))
            }
        }
    }
}

/// A message being written in the composer or the reply bar.
public struct ComposeState: Equatable {
    public var accountID: UUID
    /// The saved draft this message came from, removed once it's sent or saved again.
    public var editedDraft: MailThread?
    /// The signature block added at the start, so it can be told apart from what was written.
    var signature: String?
    /// The signature that block came from, with its formatting and pictures.
    var signatureInUse: NamedSignature?
    /// "Sent from Margin" under the signature ("\n\n" and the line), when it was added.
    var sentFrom: String?
    public var draft: Draft
    public var to: String
    public var cc: String
    public var showsCc: Bool
    /// Hidden recipients: they get the message, nobody sees them.
    public var bcc: String = ""
    public var showsBcc: Bool = false
    /// Days after which to remind if nobody has replied; nil for no reminder.
    public var remindAfterDays: Int?
    /// A forwarded email carried underneath with its formatting; nil once it's made text.
    public var forwarded: ForwardedOriginal?
    /// In a reply, the message answered, quoted underneath when it goes; nil once removed.
    public var quoted: QuotedOriginal?
    /// Started from one message's own Reply: the reply box opens under that message.
    public var answersOneMessage = false
    /// Files that couldn't be attached, and why, shown under the attachments until the next try.
    public var attachmentProblem: String?

    /// Edit as Text: the forwarded email becomes quoted text in the message, to trim it.
    public mutating func forwardAsText() {
        guard let forwarded else { return }
        draft.text += forwarded.quotedText
        self.forwarded = nil
    }

    public init(account: MailAccount, draft: Draft? = nil, isReply: Bool = false) {
        accountID = account.id
        self.draft = draft ?? Draft(from: account.address)
        to = self.draft.to.map(\.headerValue).joined(separator: ", ")
        cc = self.draft.cc.map(\.headerValue).joined(separator: ", ")
        showsCc = !self.draft.cc.isEmpty
        bcc = self.draft.bcc.map(\.headerValue).joined(separator: ", ")
        showsBcc = !self.draft.bcc.isEmpty
        let chosen = account.signatureChoice(sendingAs: self.draft.from, forReply: isReply)
        signature = Self.block(of: chosen)
        signatureInUse = signature == nil ? nil : chosen
        if self.draft.text.isEmpty, let signature {
            self.draft.text = signature
        }
    }

    /// Switches the sending account, keeping what was written and swapping the signature.
    /// `address` picks one of the account's aliases; the main address when nil.
    public mutating func send(from account: MailAccount, previous: MailAccount? = nil, as address: EmailAddress? = nil) {
        let newAddress = address ?? account.address
        // A send-as address with its own signature brings it along; leaving one puts the
        // mailbox's back.
        let leavingOwn = previous?.hasOwnSignature(draft.from) == true
        if previous?.id != account.id || leavingOwn || account.hasOwnSignature(newAddress) {
            useSignature(account.signatureChoice(sendingAs: newAddress, forReply: false))
        }
        accountID = account.id
        draft.from = newAddress
    }

    /// Swaps the signature at the end of the message, keeping what was written; nil for none.
    public mutating func use(signature text: String?) {
        useSignature(text.map { NamedSignature(name: "", text: $0) })
    }

    /// Swaps in one of the mailbox's signatures, formatting and pictures included; nil for none.
    public mutating func useSignature(_ new: NamedSignature?) {
        // "Sent from Margin" stays last.
        let keepsSentFrom = sentFrom.map { draft.text.hasSuffix($0) } ?? false
        if keepsSentFrom, let sentFrom { draft.text.removeLast(sentFrom.count) }
        if let old = signature, draft.text.hasSuffix(old) { draft.text.removeLast(old.count) }
        signature = Self.block(of: new)
        signatureInUse = signature == nil ? nil : new
        draft.text += signature ?? ""
        if keepsSentFrom, let sentFrom { draft.text += sentFrom }
    }

    /// The block a signature adds. The Mac's editor shows a formatted one as it's sent, pictures
    /// and all, so it gets the text with the pictures' places in it; elsewhere it's the words.
    static func block(of signature: NamedSignature?) -> String? {
        #if os(macOS)
        block(signature?.rich != nil ? signature?.text : signature?.plainText)
        #else
        block(signature?.plainText)
        #endif
    }

    /// Adds "Sent from Margin" under what's there, once.
    mutating func addSentFrom(_ line: String) {
        guard sentFrom == nil, let block = Self.block(line) else { return }
        sentFrom = block
        draft.text += block
    }

    /// Two blank lines for the message, then the signature.
    static func block(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return "\n\n" + text
    }

    /// Worth keeping as a draft: text beyond the signature, an attachment, or a subject on a
    /// new message. A reply with nothing typed isn't.
    public var hasContent: Bool {
        var text = draft.text
        if let sentFrom, text.hasSuffix(sentFrom) { text.removeLast(sentFrom.count) }
        if let signature, text.hasSuffix(signature) { text.removeLast(signature.count) }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty { return true }
        return draft.inReplyTo == nil && !draft.subject.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// What was written: without the signature and "Sent from Margin" (a disclaimer such as "this
    /// email and any attachments are confidential" isn't a file coming along), and without quoted
    /// or forwarded mail, which can mention earlier files.
    public var writtenText: String {
        var text = draft.text
        if let sentFrom, text.hasSuffix(sentFrom) { text.removeLast(sentFrom.count) }
        if let signature, text.hasSuffix(signature) { text.removeLast(signature.count) }
        return WritingProfile.ownWriting(text, signature: signature)
    }

    /// The message as it goes out. `includingForward` false leaves the forwarded email off, for
    /// sending, which adds it after the formatted signature is in place.
    func validated(includingForward: Bool = true) throws -> Draft {
        var draft = self.draft
        if includingForward, let forwarded { draft = forwarded.appended(to: draft) }
        if includingForward, let quoted { draft = quoted.appended(to: draft) }
        guard let to = EmailAddress.parseList(to) else { throw MailError.invalidAddress(self.to) }
        guard let cc = EmailAddress.parseList(cc) else { throw MailError.invalidAddress(self.cc) }
        guard let bcc = EmailAddress.parseList(bcc) else { throw MailError.invalidAddress(self.bcc) }
        guard !(to + cc + bcc).isEmpty else { throw MailError.notSupported(String(localized: "Add at least one recipient.")) }
        draft.to = to
        draft.cc = cc
        draft.bcc = bcc
        return draft
    }
}

extension MailModel {
    /// The formatting tools above the text in the composer and the reply: on until hidden with Aa.
    public var showsFormattingBar: Bool {
        get { _ = contactSettingsRevision; return environment.defaults.object(forKey: "showsFormattingBar") as? Bool ?? true }
        set { environment.defaults.set(newValue, forKey: "showsFormattingBar"); contactSettingsRevision += 1 }
    }

    /// Experimental: hold the space bar to dictate while writing. Off by default.
    public var holdSpaceDictates: Bool {
        get { _ = contactSettingsRevision; return environment.defaults.bool(forKey: "holdSpaceDictates") }
        set { environment.defaults.set(newValue, forKey: "holdSpaceDictates"); contactSettingsRevision += 1 }
    }

}

extension MailModel {
    /// How long Send waits on the attachment check before sending anyway.
    static let attachmentCheckLimit: Duration = .seconds(3)

    /// Whether to remind about a missing file before sending: nothing is attached, and the
    /// assistant reads that the text says something is. Waits `attachmentCheckLimit` at most;
    /// with AI off there's no reminder, since no word list guesses it.
    public func forgotAttachment(_ state: ComposeState) async -> Bool {
        guard state.draft.attachments.isEmpty, let check = attachmentCheck(for: state) else { return false }
        return await Self.answer(within: Self.attachmentCheckLimit) { await check.value } ?? false
    }

    /// Starts the attachment check while the message is still being written (the composer
    /// calls this when typing pauses), so Send usually finds the answer waiting and goes at once.
    public func checkAttachmentAhead(_ state: ComposeState) {
        guard state.draft.attachments.isEmpty else { return }
        _ = attachmentCheck(for: state)
    }

    /// The check for this text: the one already asked, else a new one. Only the latest text's
    /// check is kept; an older one still running is stopped, so typing doesn't pile them up.
    private func attachmentCheck(for state: ComposeState) -> Task<Bool?, Never>? {
        guard remindsAboutAttachments, let intelligence = quickIntelligence else { return nil }
        let text = state.writtenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let known = attachmentChecks.first(where: { $0.text == text }) { return known.check }
        // One check per composer: the reply bar and a composer can be open together.
        let check = Task { try? await intelligence.mentionsAttachment(text) }
        if attachmentChecks.count >= 2 { attachmentChecks.removeFirst().check.cancel() }
        attachmentChecks.append((text, check))
        return check
    }

    /// The answer if it comes within the limit, else nil, at the limit, whatever the work does.
    /// A task group can't do this: it waits for every child, and an assistant run as a command
    /// line tool (Claude Code, Codex) can take far longer than asked to notice it was cancelled.
    nonisolated static func answer<T: Sendable>(within limit: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let job = Task { await work() }
        let once = FirstAnswer()
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            Task {
                let value = await job.value
                if once.claim() { continuation.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(for: limit)
                if once.claim() {
                    job.cancel()
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Sends, or asks first when a file seems forgotten (`forgotAttachment`).
    /// The composer stays open while that check runs (`attachmentCheckLimit` at most), so a second press
    /// in that time is ignored rather than sending the message twice.
    public func sendChecking(_ state: ComposeState, isReply: Bool, warn: @escaping @MainActor () -> Void) {
        guard checkingSend.insert(isReply).inserted else { return }
        let before = isReply ? reply : compose
        Task {
            defer { checkingSend.remove(isReply) }
            let forgot = await forgotAttachment(state)
            let current = isReply ? reply : compose
            if let before {
                guard current == before else { return }
            }
            if forgot { warn() } else { queueSend(state, isReply: isReply) }
        }
    }
}

/// Lets one of several racing tasks answer, once.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
}
