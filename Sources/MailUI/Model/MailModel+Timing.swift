import Foundation
import MailCore
import Network
#if os(macOS)
import AppKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Quick filter buttons over the list.
public enum QuickFilter: String, CaseIterable, Sendable {
    case unread, starred, attachments

    public var title: String {
        switch self {
        case .unread: String(localized: "Unread")
        case .starred: String(localized: "Starred")
        case .attachments: String(localized: "Attachments")
        }
    }

    /// The toggle's symbol; ".fill" is added while it's on.
    public var symbol: String {
        switch self {
        case .unread: "envelope.badge"
        case .starred: "star"
        case .attachments: "paperclip.circle"
        }
    }
}

/// Which new mail gets a notification.
public enum NewMailAlerts: String, CaseIterable, Sendable {
    /// Only mail from people you know (contacts, VIPs, people you've written to), and sign-in codes.
    case people
    case all
    /// Only VIPs (and sign-in codes).
    case vips
    case none

    public var title: String {
        switch self {
        case .people: String(localized: "Smart: people you know and sign-in codes")
        case .all: String(localized: "All new mail")
        case .vips: String(localized: "Only VIPs and sign-in codes")
        case .none: String(localized: "None")
        }
    }
}

/// A message on its way out, still inside its undo window.
struct PendingSend {
    var state: ComposeState
    var isReply: Bool
    var threadID: MailThread.ID?
    var task: Task<Void, Never>
}

extension MailModel {
    // MARK: Undo send and send later

    /// Closes the composer at once and sends after the undo window, so Undo can bring the
    /// message back. A failed send reopens it with the error.
    ///
    /// One notice follows the message the whole way: "Sending…" with a ring that fills and
    /// Undo; once the ring is full Undo goes, and when the message is out the same notice
    /// turns into where it was sent from (see `NoticeBar`).
    public func queueSend(_ state: ComposeState, isReply: Bool) {
        // The very same message already on its way (Send pressed twice while it lagged): once is enough.
        if pendingSend?.state == state { return }
        do { _ = try state.validated() } catch { show(error); return }
        if isReply { reply = nil } else { compose = nil }
        focusRequest += 1
        if let previous = pendingSend {
            // Another message before the first has gone: the first goes now.
            pendingSend = nil
            previous.task.cancel()
            Task { await deliver(previous) }
        }
        let delay = max(undoSendDelay, 0)
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            // Undo cancels this task and clears `pendingSend` in one step on the main actor,
            // with nothing awaited in between, so an undone message can't also go out.
            guard !Task.isCancelled, let self, let pending = self.pendingSend else { return }
            self.pendingSend = nil
            if self.notice?.undo == .send { self.notice?.undo = nil }
            await self.deliver(pending)
        }
        pendingSend = PendingSend(state: state, isReply: isReply, threadID: selectedThreadID, task: task)
        let now = Date()
        notice = Notice(text: String(localized: "Sending…"), undo: delay > 0 ? .send : nil,
                        countdown: now...now.addingTimeInterval(TimeInterval(delay)))
    }

    /// Sends a message whose undo window is over. Offline it waits in the outbox; any other
    /// failure puts it back in the composer with the error.
    private func deliver(_ pending: PendingSend) async {
        let state = pending.state
        if let error = await attemptSend(state) {
            if error as? MailError == .deliveryUnconfirmed {
                // Probably sent already: kept in Drafts by `attemptSend`, never queued to go again.
                return
            }
            if MailError.isConnectionProblem(error), let draft = try? preparedDraft(from: state) {
                // Offline: it waits in the outbox and goes out once there's a connection.
                let item = ScheduledMessage(accountID: state.accountID, draft: draft, sendAt: Date(), waitsForConnection: true)
                outbox.append(item)
                if let days = state.remindAfterDays { setScheduledReminder(days, for: item.id) }
                saveOutbox()
                if let old = state.editedDraft { await apply(.trash, to: [old], announce: false) }
                notice = Notice(text: String(localized: "No connection. It'll send as soon as you're back online."))
            } else {
                show(error, account: state.accountID)
                reopen(pending)
            }
        } else if let old = state.editedDraft {
            await apply(.trash, to: [old], announce: false)
        }
    }

    /// Takes the waiting message back: it isn't sent, and opens in the composer as it was.
    func undoSend() {
        guard let pending = pendingSend else { return }
        pending.task.cancel()
        pendingSend = nil
        notice = nil
        reopen(pending)
    }

    /// Puts a message back where it was written: the reply bar when its conversation is still
    /// open, the composer otherwise. Whatever was started there meanwhile goes to Drafts first.
    private func reopen(_ pending: PendingSend) {
        let inReplyBar = pending.isReply && pending.threadID == selectedThreadID
        if let occupant = inReplyBar ? reply : compose, occupant != pending.state {
            // Cleared first, so a message tucked into the top bar isn't kept twice.
            if inReplyBar { reply = nil } else { compose = nil }
            saveToDrafts(occupant)
        }
        if inReplyBar { reply = pending.state } else { compose = pending.state }
    }

    /// Keeps the message on this Mac and sends it at `date` (while Margin is running).
    public func schedule(_ state: ComposeState, at date: Date, isReply: Bool, clearComposer: Bool = true) {
        let draft: Draft
        do { draft = try preparedDraft(from: state) } catch { show(error); return }
        let item = ScheduledMessage(accountID: state.accountID, draft: draft, sendAt: date)
        outbox.append(item)
        outbox.sort { $0.sendAt < $1.sendAt }
        if let days = state.remindAfterDays { setScheduledReminder(days, for: item.id) }
        saveOutbox()
        if let old = state.editedDraft { Task { await apply(.trash, to: [old], announce: false) } }
        if clearComposer {
            if isReply { reply = nil } else { compose = nil }
            focusRequest += 1
        }
        notice = Notice(text: String(localized: "Scheduled for \(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))"))
    }

    public func cancelScheduled(_ id: ScheduledMessage.ID) {
        guard !sendingOutbox.contains(id) else { return }
        outbox.removeAll { $0.id == id }
        setScheduledReminder(nil, for: id)
        saveOutbox()
    }

    /// Takes a scheduled message back into the composer.
    public func editScheduled(_ id: ScheduledMessage.ID) {
        guard !sendingOutbox.contains(id), let item = outbox.first(where: { $0.id == id }), let account = account(item.accountID) else { return }
        let remindDays = takeScheduledReminder(for: id)
        cancelScheduled(id)
        var state = ComposeState(account: account, draft: item.draft)
        state.to = item.draft.to.map(\.headerValue).joined(separator: ", ")
        state.cc = item.draft.cc.map(\.headerValue).joined(separator: ", ")
        state.showsCc = !item.draft.cc.isEmpty
        state.bcc = item.draft.bcc.map(\.headerValue).joined(separator: ", ")
        state.showsBcc = !item.draft.bcc.isEmpty
        state.remindAfterDays = remindDays
        compose = state
    }

    public func sendScheduledNow(_ id: ScheduledMessage.ID) {
        guard !sendingOutbox.contains(id), let index = outbox.firstIndex(where: { $0.id == id }) else { return }
        outbox[index].sendAt = Date()
        saveOutbox()
        Task { await tick() }
    }

    /// Flushes pending changes, any message waiting in Undo Send, and debounced unsent drafts
    /// right before Margin closes or goes to the background.
    public func flushBeforeClosing() async {
        // Persist drafts immediately first in case termination cuts off network flushes.
        flushUnsent()
        if let pending = pendingSend {
            pendingSend = nil
            pending.task.cancel()
            if notice?.undo == .send { notice?.undo = nil }
            await deliver(pending)
        }
        await flushPendingChange()
        flushUnsent()
    }

    private var outboxRemindersFile: JSONFile<[UUID: Int]> {
        JSONFile(url: environment.folder.appending(path: "outbox-reminders.json"))
    }

    private var scheduledReminders: [UUID: Int] {
        get {
            if let scheduledReminderStore { return scheduledReminderStore }
            let loaded = environment.isPreview ? [:] : (outboxRemindersFile.load() ?? [:])
            scheduledReminderStore = loaded
            return loaded
        }
        set {
            scheduledReminderStore = newValue
            if !environment.isPreview { outboxRemindersFile.save(newValue) }
        }
    }

    func setScheduledReminder(_ days: Int?, for id: UUID) {
        var map = scheduledReminders
        if let days { map[id] = days } else { map.removeValue(forKey: id) }
        scheduledReminders = map
    }

    func takeScheduledReminder(for id: UUID) -> Int? {
        var map = scheduledReminders
        guard let days = map.removeValue(forKey: id) else { return nil }
        scheduledReminders = map
        return days
    }

    func saveOutbox() {
        JSONFile<[ScheduledMessage]>(url: environment.folder.appending(path: "outbox.json")).save(outbox)
    }

    // MARK: Snooze

    public func isSnoozed(_ thread: MailThread) -> Bool {
        guard let until = snoozes[LabelStore.key(for: thread)] else { return false }
        return until > Date()
    }

    /// "Checking for mail…", "Offline · showing saved mail", or "Updated 20 minutes ago" once
    /// it's been a while. Blank while everything is fresh.
    public func statusLine(now: Date) -> String {
        if isLoading { return String(localized: "Checking for mail…") }
        // Not the connection: say so, instead of blaming the network for a refused sign-in.
        if refusalNote != nil { return String(localized: "Couldn't sign in · showing saved mail") }
        if isOffline { return String(localized: "Offline · showing saved mail") }
        guard let updated = lastUpdated else { return " " }
        // Fresh mail needs no note; it only says something once it's been a while.
        if now.timeIntervalSince(updated) < 10 * 60 { return " " }
        return String(localized: "Updated \(updated.formatted(.relative(presentation: .named)))")
    }

    public func snoozedUntil(_ thread: MailThread) -> Date? {
        snoozes[LabelStore.key(for: thread)].flatMap { $0 > Date() ? $0 : nil }
    }

    /// Hides the conversations until `date`; they come back to the inbox then.
    public func snooze(until date: Date) {
        snooze(actionTargets, until: date)
    }

    /// Snoozes one conversation without opening it: a swipe or a long press on a row.
    public func snooze(_ thread: MailThread, until date: Date) {
        snooze([thread], until: date)
    }

    private func snooze(_ targets: [MailThread], until date: Date) {
        guard !targets.isEmpty else { return }
        let ids = Set(targets.map(\.id))
        let visible = visibleThreads
        if ids.contains(selectedThreadID ?? ""), let index = visible.firstIndex(where: { ids.contains($0.id) }) {
            let remaining = visible.filter { !ids.contains($0.id) }
            selectedThreadID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
        }
        lastSnoozed = targets.map(LabelStore.key(for:))
        for key in lastSnoozed { snoozes[key] = date }
        for thread in targets { snoozedCopies[LabelStore.key(for: thread)] = thread }
        saveSnoozes()
        selection = []
        let until = date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        let text = targets.count == 1
            ? String(localized: "Snoozed until \(until)")
            : String(localized: "\(targets.count) conversations snoozed until \(until)")
        notice = Notice(text: text, undo: .snooze)
        Task { await loadBodies() }
    }

    public func unsnooze(_ thread: MailThread) {
        snoozes[LabelStore.key(for: thread)] = nil
        saveSnoozes()
    }

    func undoSnooze() {
        for key in lastSnoozed { snoozes[key] = nil }
        lastSnoozed = []
        saveSnoozes()
        notice = nil
    }

    func saveSnoozes() {
        JSONFile<[String: Date]>(url: environment.folder.appending(path: "snoozes.json")).save(snoozes)
        // Copies only of what's still snoozed.
        snoozedCopies = snoozedCopies.filter { snoozes[$0.key] != nil }
        saveSnoozedCopies()
    }

    // MARK: Waiting for reply

    /// Sent conversations taken off the waiting list.
    var dismissedWaitingKeys: Set<String> {
        get {
            if let dismissedWaiting { return dismissedWaiting }
            let loaded = JSONFile<Set<String>>(url: environment.folder.appending(path: "waiting-dismissed.json")).load() ?? []
            dismissedWaiting = loaded
            return loaded
        }
        set {
            dismissedWaiting = newValue
            JSONFile<Set<String>>(url: environment.folder.appending(path: "waiting-dismissed.json")).save(newValue)
        }
    }

    /// Sent mail older than the follow-up setting that nobody has answered.
    /// Sent mail still waiting for an answer. Read from the Sent mail saved on this device;
    /// with `refresh`, the server's Sent is checked first, at most every two minutes
    /// (`loadSentMail`), instead of downloaded again on every visit.
    func waitingThreads(_ accountID: UUID?, refresh: Bool = true) async -> [MailThread] {
        var sent: [MailThread] = []
        for account in accounts where accountID == nil || account.id == accountID {
            guard let mailbox = combinedMailbox(.sent, of: account.id) else { continue }
            if refresh { await loadSentMail(for: account) }
            var threads = await environment.cache.threads(account: account.id, mailbox: mailbox.id, limit: 100, bodies: false)
            // Nothing saved yet (a new mailbox, or previews): the server's.
            if threads.isEmpty, let provider = try? provider(for: account) {
                threads = (try? await provider.threads(in: mailbox, limit: 100)) ?? []
            }
            sent += threads.map { Self.tag($0, account: account.id) }
        }
        let me = Set(accounts.map { $0.address.address.lowercased() })
        let dismissed = dismissedWaitingKeys
        var waiting = FollowUp.waiting(sent: sent, inbox: inboxThreads(nil), me: me, olderThan: TimeInterval(followUpDays) * 86_400)
            .filter { !dismissed.contains(LabelStore.key(for: $0)) }
        // Someone you wrote to who has answered since in another way, in any folder: a meeting
        // invitation instead of a reply, or a new email on the same subject.
        var heardFrom: [MailThread.ID] = []
        for thread in waiting {
            let mine = thread.latest
            let subject = Subject.normalized(mine.subject)
            for address in Set((mine.to + mine.cc).map { $0.address.lowercased() }) where !me.contains(address) {
                let since = await environment.cache.history(with: address, limit: 60)
                    .filter { $0.from.address.lowercased() == address && $0.date > mine.date }
                // A new email on the subject, or an invitation, known by its calendar part.
                if since.contains(where: { Subject.normalized($0.subject) == subject || $0.calendarMethod == "REQUEST" }) {
                    heardFrom.append(thread.id)
                    break
                }
            }
        }
        waiting.removeAll { heardFrom.contains($0.id) }
        if accountID == nil { waitingCount = waiting.count }
        return waiting
    }

    /// A short nudge on the open conversation: drafted by the assistant when it's on.
    public func followUp() {
        guard selectedThread != nil else { return }
        if isAssistantOn {
            writeReply(.draft(note: "A short, friendly follow-up asking whether they had a chance to look at my last message."))
        } else {
            startReply()
            reply?.draft.text = String(localized: "Hi,\n\nJust following up on this. Did you have a chance to take a look?\n\n") + (reply?.draft.text ?? "")
        }
    }

    // MARK: Selection

    /// Selected conversations, or the open one when nothing is selected.
    public var actionTargets: [MailThread] {
        if !selection.isEmpty {
            let shown = visibleThreads.filter { selection.contains($0.id) }
            // Select All reaches past the rows shown so far.
            return shown.count == selection.count ? shown : wholeList.filter { selection.contains($0.id) }
        }
        return selectedThread.map { [$0] } ?? []
    }

    /// ⌘-click: add or remove one conversation.
    public func toggleSelection(_ id: MailThread.ID) {
        if selection.isEmpty, let current = selectedThreadID, current != id { selection.insert(current) }
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    /// ⇧-click: everything between the open conversation and this one.
    public func extendSelection(to id: MailThread.ID) {
        let threads = visibleThreads
        guard let anchor = threads.firstIndex(where: { $0.id == selectedThreadID }),
              let end = threads.firstIndex(where: { $0.id == id }) else { toggleSelection(id); return }
        for index in min(anchor, end)...max(anchor, end) { selection.insert(threads[index].id) }
    }

    /// ⇧↓ and ⇧↑: the selection grows (or shrinks back) one row at a time from the open
    /// conversation, which stays open.
    public func extendSelection(by delta: Int) {
        let threads = listSections(visibleThreads)?.flatMap(\.threads) ?? visibleThreads
        guard let anchor = threads.firstIndex(where: { $0.id == selectedThreadID }) else { moveSelection(delta); return }
        // Where the selection's moving end is: the furthest selected row from the open one.
        let chosen = threads.indices.filter { selection.contains(threads[$0].id) }
        let end = selection.isEmpty ? anchor : (chosen.max(by: { abs($0 - anchor) < abs($1 - anchor) }) ?? anchor)
        let next = min(max(end + delta, 0), threads.count - 1)
        selection = next == anchor ? [] : Set(threads[min(anchor, next)...max(anchor, next)].map(\.id))
        selectionEnd = threads[next].id
        if delta > 0, next >= threads.count - 5, canShowMore { listReachedEnd() }
    }

    public func selectAll() {
        // Everything in the list, also what hasn't been scrolled to yet.
        selection = Set(wholeList.map(\.id))
    }

    // MARK: Clock

    /// Wakes snoozes, sends due scheduled mail, and checks for new mail every few minutes.
    public func startClock() {
        startWatching()
        guard clock == nil else { return }
        if !environment.isPreview { startDownloading() }
        watchNetwork()
        clock = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self else { return }
                await self.tick()
                await self.retryUnreachable()
                ticks += 1
                if ticks % 9 == 0, !self.isLoading { await self.reload() } // about every 3 minutes
                if ticks % 180 == 0 { await self.refreshContacts() } // about every hour
                if ticks % 3 == 0 { await self.syncNow() } // about every minute, when Sync with iCloud is on
            }
        }
    }

    /// Reconnects when the network comes back or changes (Wi-Fi to a hotspot, a VPN going up)
    /// and, on the Mac, when it wakes from sleep. Without this the app would only find out at
    /// the next request, one connection at a time.
    private func watchNetwork() {
        guard !environment.isPreview else { return }
        let monitor = NWPathMonitor()
        let seen = NetworkSeen()
        monitor.pathUpdateHandler = { [weak self] path in
            let now = NetworkSeen.State(isUp: path.status == .satisfied, interfaces: path.availableInterfaces.map(\.name))
            // The first report is just how things are; only a change after it counts.
            guard let before = seen.swap(now), before != now, now.isUp else { return }
            Task { @MainActor [weak self] in await self?.reconnect() }
        }
        monitor.start(queue: DispatchQueue(label: "margin.network"))
        networkMonitor = monitor
        #if os(macOS)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                // The network needs a moment after waking.
                try? await Task.sleep(for: .seconds(3))
                await self?.reconnect()
            }
        }
        #endif
    }

    /// The mailbox whose Sent folder should be read next: the one read longest ago, once that's
    /// at least two minutes back. Nil when none is due yet.
    nonisolated static func dueForSentCheck(_ accounts: [UUID], lastChecked: [UUID: Date], now: Date) -> UUID? {
        guard let oldest = accounts.min(by: { (lastChecked[$0] ?? .distantPast) < (lastChecked[$1] ?? .distantPast) }),
              now.timeIntervalSince(lastChecked[oldest] ?? .distantPast) >= 120 else { return nil }
        return oldest
    }

    func tick() async {
        let now = Date()
        clockTick += 1
        checkReplyReminders(now: now)
        // Now and then, look for invitations in new mail so the calendar knows about them.
        if clockTick % 9 == 1 { await findInvites() }
        // And for read receipts and delivery reports, noted against the mail they're about.
        if clockTick % 3 == 2 { await findReports() }
        // New mail is sorted, and looked at for calendar cards, as it arrives (`handleArrivedMail`).
        // This only catches up, now and then, on what that couldn't do then: the assistant was
        // busy with Sort Now or a request, or a run failed.
        if clockTick % 45 == 0 { handleArrivedMail() }
        if clockTick % 3 == 1 { judgeInbox() }
        // Replies sent from other apps and devices: read each account's Sent now and then, so
        // "reply owed" clears and conversations show both sides without opening them first.
        // One mailbox at a time, the one checked longest ago, so several mailboxes take turns
        // instead of all going at once (each still gets its turn every couple of minutes).
        if let due = Self.dueForSentCheck(accounts.map(\.id), lastChecked: sentMailLoaded, now: now),
           let account = account(due) {
            await loadSentMail(for: account)
        }
        runAutomaticBackupIfDue(now: now)
        rememberSnoozedCopies()
        let woken = snoozes.filter { $0.value <= now }.map(\.key)
        if !woken.isEmpty {
            for key in woken { snoozes[key] = nil }
            saveSnoozes()
        }
        let due = outbox.filter { $0.sendAt <= now && !sendingOutbox.contains($0.id) }
        for item in due {
            guard !sendingOutbox.contains(item.id), let account = account(item.accountID) else { continue }
            sendingOutbox.insert(item.id)
            defer { sendingOutbox.remove(item.id) }
            do {
                try await provider(for: account).send(withSenderName(item.draft, account: account))
                noteSent(item.draft, account: account)
                learnWriting(from: item.draft, account: account)
                if let days = takeScheduledReminder(for: item.id) { remindIfNoReply(item.draft, accountID: account.id, after: days) }
                outbox.removeAll { $0.id == item.id }
                saveOutbox()
                notice = Notice(text: item.waitsForConnection ? String(localized: "Back online: your message was sent")
                                                              : String(localized: "Scheduled message sent"))
            } catch MailError.deliveryUnconfirmed {
                // Probably sent: out of the outbox, so it never goes a second time.
                outbox.removeAll { $0.id == item.id }
                setScheduledReminder(nil, for: item.id)
                saveOutbox()
                keepUnconfirmed(item.draft, accountID: item.accountID, replacing: nil)
            } catch where MailError.isConnectionProblem(error) {
                // Still offline: keep it and try again on the next tick, quietly.
                if let index = outbox.firstIndex(where: { $0.id == item.id }), !outbox[index].waitsForConnection {
                    outbox[index].waitsForConnection = true
                    saveOutbox()
                }
            } catch {
                if let index = outbox.firstIndex(where: { $0.id == item.id }) {
                    outbox[index].waitsForConnection = false
                    // Moved a day ahead, so it isn't retried every few seconds; Send now tries again.
                    outbox[index].sendAt = now.addingTimeInterval(86_400)
                    saveOutbox()
                }
                notice = Notice(text: String(localized: "A message couldn't be sent: \(error.localizedDescription)"), isError: true)
            }
        }
    }

    // MARK: Notifications

    /// Posts a notification for unread conversations that weren't there before. The first
    /// load only remembers what's there.
    // MARK: Push

    /// Keeps a connection open to each mailbox's server and reloads the moment it reports
    /// new mail. Servers that can't push are left to the timer above. No server of ours is
    /// involved: this works while Margin is running.
    public func startWatching() {
        guard !environment.isPreview else { return }
        for account in accounts where watchers[account.id] == nil {
            watchers[account.id] = Task { [weak self] in await self?.watch(account) }
        }
        for id in watchers.keys where !accounts.contains(where: { $0.id == id }) {
            watchers.removeValue(forKey: id)?.cancel()
        }
    }

    public func stopWatching() {
        for task in watchers.values { task.cancel() }
        watchers = [:]
        pushingAccounts = []
    }

    private func watch(_ account: MailAccount) async {
        var failures = 0
        while !Task.isCancelled {
            guard let provider = try? provider(for: account) else { return }
            do {
                // Servers end an IDLE after 30 minutes; start a new one before that.
                let changed = try await provider.waitForInboxChange(timeout: .seconds(25 * 60))
                pushingAccounts.insert(account.id)
                failures = 0
                // New mail in one mailbox refreshes that mailbox, not all of them: with six
                // mailboxes, every arrival used to fetch all six again and redo the work that
                // follows a full refresh.
                if changed { await reload(only: account) }
            } catch MailError.notSupported {
                pushingAccounts.remove(account.id)
                return
            } catch {
                // Offline or dropped: wait a little longer each time, up to five minutes.
                pushingAccounts.remove(account.id)
                failures += 1
                try? await Task.sleep(for: .seconds(min(300, 10 * failures * failures)))
            }
        }
    }

    // MARK: Notifications

    private var seenFile: JSONFile<Set<MailThread.ID>> {
        JSONFile(url: environment.folder.appending(path: "seen-unread.json"))
    }

    /// Fetches new mail and alerts about it; for background refresh on iPhone and iPad, where
    /// the system wakes Margin now and then. Returns whether anything new arrived.
    @discardableResult
    public func checkForNewMail() async -> Bool {
        let before = Set(inboxThreads(nil).map(\.id))
        await reload()
        return !Set(inboxThreads(nil).map(\.id)).subtracting(before).isEmpty
    }

    /// Whether a conversation comes from someone you know: in your contacts or VIPs, someone
    /// you've written to, or a reply in a conversation you're part of. Smart alerts are only for
    /// these, so promotions that look personal stay quiet.
    func isFromSomeoneYouKnow(_ thread: MailThread) -> Bool {
        if thread.messages.contains(where: isMine) { return true }
        let senders = Set(thread.messages.filter { !isMine($0) }.map { $0.from.address.lowercased() })
        if senders.contains(where: correspondents.contains) { return true }
        if thread.messages.contains(where: { isVIP($0.from) }) { return true }
        // Asked for conversation after conversation: the contacts' addresses are gathered once.
        let all = contacts
        if knownAddressCache?.count != all.count {
            knownAddressCache = (all.count, Set(all.flatMap(\.addresses).map { $0.address.lowercased() }))
        }
        let known = knownAddressCache?.addresses ?? []
        return senders.contains(where: known.contains)
    }

    func notifyAboutNewMail() {
        let unread = unreadInInboxes()
        let ids = Set(unread.map(\.id))
        // Remembered across launches, so a background check doesn't alert about old mail.
        if seenUnread == nil, !environment.isPreview { seenUnread = seenFile.load() }
        defer {
            seenUnread = (seenUnread ?? []).union(ids).intersection(Set(inboxThreads(nil).map(\.id)))
            if !environment.isPreview { seenFile.save(seenUnread ?? []) }
        }
        guard let seen = seenUnread, !environment.isPreview else { return }
        // Each mailbox can have its own setting. Sign-in codes come through unless a mailbox's
        // alerts are off entirely: they're needed now.
        let fresh = unread.filter { thread in
            let setting = alertSetting(for: thread)
            // Workspaces not in view stay quiet, except for sign-in codes.
            if isInOtherWorkspace(thread) { return !seen.contains(thread.id) && signInCode(in: thread) != nil }
            return !seen.contains(thread.id) && !isSnoozed(thread) && setting != .none && !isQuietByRule(thread)
                && (setting == .all || (setting == .people && thread.split == .people && isFromSomeoneYouKnow(thread))
                    || (setting == .vips && thread.messages.contains { isVIP($0.from) }) || signInCode(in: thread) != nil)
        }
        guard !fresh.isEmpty else { return }
        // A code that just arrived goes straight to the clipboard, ready to paste.
        if copiesSignInCodes, let newest = fresh.first(where: { signInCode(in: $0) != nil && Date().timeIntervalSince($0.date) < 15 * 60 }),
           let code = signInCode(in: newest) {
            Self.putOnPasteboard(code)
            notice = Notice(text: String(localized: "Code \(ReaderSuggestion.spaced(code)) copied"))
            typeIntoFocusedField(code)
        }
        // The sound is played here, so the Mac can use any of its alert sounds.
        playAlertSound()
        #if os(macOS)
        // While Margin runs on the Mac, the newest slides down from the top of the screen instead.
        if showsDropDownAlerts, let newest = fresh.first {
            dropDownAlert = newest
            return
        }
        #endif
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        let sound = alertSound
        let alerts = fresh.prefix(3).map { thread in
            let content = UNMutableNotificationContent()
            content.title = thread.latest.from.displayName
            content.subtitle = thread.subject
            content.body = thread.latest.snippet
            content.userInfo = ["threadID": thread.id]
            if let code = signInCode(in: thread) {
                // The code in the title, and a Copy button on the notification itself.
                content.title = String(localized: "Sign-in code \(ReaderSuggestion.spaced(code))")
                content.subtitle = thread.latest.from.displayName
                content.body = thread.subject
                content.userInfo["code"] = code
                content.categoryIdentifier = MailNotifications.codeCategory
                content.interruptionLevel = .timeSensitive
            }
            content.threadIdentifier = account(thread.accountID)?.label ?? "mail"
            #if os(iOS)
            content.sound = sound == .none ? nil : .default
            #endif
            return UNNotificationRequest(identifier: thread.id, content: content, trigger: nil)
        }
        MailNotifications.registerCategories()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
            for request in alerts { try? await center.add(request) }
        }
        #endif
    }

    /// Opens a conversation from a notification.
    public func reveal(_ threadID: MailThread.ID) {
        // Meetings made here have no message to open.
        guard !threadID.isEmpty else { return }
        if !visibleThreads.contains(where: { $0.id == threadID }) { go(to: .allInboxes) }
        select(threadID)
    }
}

/// What a swipe on a conversation does: on iPhone and iPad, and with two fingers on a Mac trackpad.
public enum SwipeAction: String, CaseIterable, Identifiable, Sendable {
    case done, star, read, snooze, trash, none

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .done: String(localized: "Done")
        case .star: String(localized: "Star")
        case .read: String(localized: "Read or unread")
        case .snooze: String(localized: "Snooze")
        case .trash: String(localized: "Trash")
        case .none: String(localized: "Nothing")
        }
    }

    /// Its picture: the same in Settings and behind a swiped row.
    public var symbol: String {
        switch self {
        case .done: "checkmark"
        case .star: "star.fill"
        case .read: "envelope.open.fill"
        case .snooze: "clock.fill"
        case .trash: "trash.fill"
        case .none: "nosign"
        }
    }
}

extension MailModel {
    /// The two actions behind a swipe right (leading) and a swipe left (trailing); the first
    /// of each runs on a full swipe.
    public var leadingSwipes: [SwipeAction] {
        get { swipes("swipeLeading", default: [.read, .none]) }
        set { environment.defaults.set(newValue.map(\.rawValue), forKey: "swipeLeading"); swipeRevision += 1 }
    }

    public var trailingSwipes: [SwipeAction] {
        get { swipes("swipeTrailing", default: [.trash, .none]) }
        set { environment.defaults.set(newValue.map(\.rawValue), forKey: "swipeTrailing"); swipeRevision += 1 }
    }

    private func swipes(_ key: String, default fallback: [SwipeAction]) -> [SwipeAction] {
        _ = swipeRevision
        let saved = environment.defaults.stringArray(forKey: key)?.compactMap(SwipeAction.init(rawValue:))
        return (saved?.count == 2 ? saved : nil) ?? fallback
    }
}

/// What the network looked like at the last report, shared with the monitor's own queue.
final class NetworkSeen: @unchecked Sendable {
    struct State: Equatable { var isUp: Bool; var interfaces: [String] }
    private let lock = NSLock()
    private var last: State?
    /// Remembers `state` and gives back what was there before (nil the first time).
    func swap(_ state: State) -> State? {
        lock.withLock { defer { last = state }; return last }
    }
}
