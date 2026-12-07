import Foundation
import MailCore
import Observation
import os
import SwiftUI

/// Where the list is pointed. A nil account means every account together.
public enum Place: Hashable, Sendable {
    case inbox(account: UUID?, split: InboxSplit?)
    case starred(account: UUID?)
    case mailbox(account: UUID, Mailbox)
    /// One kind of folder from every mailbox at once: all Sent, all Drafts, all Trash.
    case combined(MailboxRole)
    /// Conversations snoozed until later (kept on this device).
    case snoozed(account: UUID?)
    /// Mail you sent that nobody has answered yet.
    case waiting(account: UUID?)
    /// Messages scheduled to send later.
    case scheduled
    /// Every newsletter from every mailbox, with how much of each was opened.
    case subscriptions
    /// Results from saved mail and every server.
    case search(String)
    /// A greeting, what not to forget today, and the inbox by group (nil: everything).
    case home(group: String?)
    /// Mail from the people marked as VIPs.
    case vips(account: UUID?)
    /// Meetings from invitations in the mail, and from calendars Margin may read.
    case calendar

    public static let allInboxes = Place.inbox(account: nil, split: nil)

    /// The folders "All" combines, in sidebar order.
    public static let combinedRoles: [MailboxRole] = [.drafts, .sent, .archive, .junk, .trash]

    public var accountID: UUID? {
        switch self {
        case .inbox(let account, _), .starred(let account): account
        case .mailbox(let account, _): account
        case .snoozed(let account), .waiting(let account), .vips(let account): account
        case .combined, .scheduled, .subscriptions, .search, .home, .calendar: nil
        }
    }

    /// Sent and Drafts: lists of mail you wrote, so rows name who it went to.
    public var isOutgoing: Bool {
        let role: MailboxRole? = switch self {
        case .combined(let role): role
        case .mailbox(_, let mailbox): mailbox.role
        default: nil
        }
        return role == .sent || role == .drafts
    }

    /// Lists that live in folders and are fetched when opened, not kept like inboxes.
    var isFolder: Bool {
        switch self {
        case .mailbox, .combined, .waiting: true
        default: false
        }
    }

    var isDraftsFolder: Bool {
        switch self {
        case .combined(.drafts): true
        case .mailbox(_, let mailbox): mailbox.role == .drafts
        default: false
        }
    }

    /// Inbox views, where snoozed conversations are hidden until they're due.
    var isInbox: Bool {
        switch self {
        case .inbox, .starred, .home, .vips: true
        default: false
        }
    }

    /// Combined views show which account each conversation belongs to.
    public var isCombined: Bool { accountID == nil }
}

/// Settings the app target supplies: where accounts and secrets are kept, OAuth ids.
/// `@unchecked` only for `UserDefaults`, which is documented as thread-safe.
public struct MailEnvironment: @unchecked Sendable {
    public var appName: String
    public var accounts: AccountStore
    public var keychain: Keychain
    public var oauth: OAuthClientRegistry
    public var labels: LabelStore
    /// Where assistant and connection settings are kept.
    public var defaults: UserDefaults
    /// Where snoozes and the outbox are kept.
    public var folder: URL
    /// Previews and snapshots don't post notifications.
    public var isPreview: Bool
    /// Mail kept on this device.
    public var cache: MailCache
    /// What each IMAP folder held at the last check, so a launch checks only what changed.
    public var imapSync: IMAPSyncStore?

    public init(appName: String, accounts: AccountStore, keychain: Keychain, oauth: OAuthClientRegistry,
                labels: LabelStore? = nil, defaults: UserDefaults = .standard, folder: URL? = nil, isPreview: Bool = false) {
        self.appName = appName
        self.accounts = accounts
        self.keychain = keychain
        self.oauth = oauth
        self.labels = labels ?? .standard(appName: appName)
        self.defaults = defaults
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: appName, directoryHint: .isDirectory)
        self.isPreview = isPreview
        cache = MailCache(url: isPreview ? nil : self.folder.appending(path: "mail.sqlite"))
        imapSync = isPreview ? nil : IMAPSyncStore(folder: self.folder.appending(path: "IMAP Sync", directoryHint: .isDirectory))
    }

    /// The app's own: mailboxes and settings on this device, secrets in the Keychain.
    public static var standard: MailEnvironment {
        MailEnvironment(
            appName: "Margin",
            accounts: .standard(appName: "Margin"),
            keychain: Keychain(service: Bundle.main.bundleIdentifier ?? "app.relevate.margin"),
            oauth: .fromInfoPlist()
        )
    }

    /// In memory only: the sample accounts, no saved files.
    public static func preview() -> MailEnvironment {
        MailEnvironment(
            appName: "Margin",
            accounts: AccountStore(fileURL: FileManager.default.temporaryDirectory.appending(path: "margin-preview-\(UUID()).json")),
            keychain: Keychain(service: "margin.preview"),
            oauth: .fromInfoPlist(),
            labels: LabelStore(fileURL: FileManager.default.temporaryDirectory.appending(path: "margin-preview-labels-\(UUID()).json")),
            defaults: UserDefaults(suiteName: "margin.preview.\(UUID().uuidString)") ?? .standard,
            folder: FileManager.default.temporaryDirectory.appending(path: "margin-preview-\(UUID().uuidString)", directoryHint: .isDirectory),
            isPreview: true
        )
    }
}

/// A short message at the bottom of the window, optionally with Undo.
public struct Notice: Identifiable, Equatable {
    public let id = UUID()
    public var text: String
    /// What Undo (Z) would take back, if anything.
    public var undo: UndoKind?
    public var isError = false
    /// While a message waits to go out: from now until it sends, drawn as a ring that fills.
    public var countdown: ClosedRange<Date>?
    /// A message has gone: the full ring shows a tick, and the text says where it went from.
    public var isSent = false
    public var canUndo: Bool { undo != nil }

    public init(text: String, undo: UndoKind? = nil, isError: Bool = false, countdown: ClosedRange<Date>? = nil, isSent: Bool = false) {
        self.text = text
        self.undo = undo
        self.isError = isError
        self.countdown = countdown
        self.isSent = isSent
    }
}

public enum UndoKind: Equatable, Sendable {
    case change, send, snooze, calendar
}



/// All accounts' mail, side by side. Each account talks to its own server directly.
@MainActor @Observable
public final class MailModel {
    public let environment: MailEnvironment
    /// The Mac app's updater, when this build has one (see `AppUpdates`).
    @ObservationIgnored public var updates: (any AppUpdates)?
    public internal(set) var accounts: [MailAccount] {
        // Each mailbox knows the shared signatures it falls back on.
        didSet { applySharedSignatures() }
    }
    /// Accounts used for their calendar only (`MailAccount.calendarOnly`): saved and synced with
    /// the mailboxes, but kept out of `accounts`, so nothing that reads or sends mail sees them.
    public internal(set) var calendarAccounts: [MailAccount] = []
    public internal(set) var mailboxes: [UUID: [Mailbox]] = [:]
    /// Each mailbox's inbox (see `InboxShelf`). Not watched itself: the two numbers below are,
    /// so that a read mark doesn't make everything that depends on the order start over.
    @ObservationIgnored var shelves: [UUID: InboxShelf] = [:]
    /// The formatting of messages opening in the editor, read from their HTML (`EditorStart`).
    @ObservationIgnored var editorStarts: [String: NSAttributedString] = [:]
    /// Goes up with every change to an inbox, a read mark included.
    var inboxRevision = 0
    /// Goes up when conversations arrive, leave or change places; not for read marks and stars.
    var inboxOrder = 0
    /// How many rows the list shows; it grows as its end comes on screen (`listReachedEnd`).
    public internal(set) var listWindow = MailModel.listPage
    /// How many conversations each mailbox's inbox is asked for; it grows when the list is
    /// scrolled past what's loaded, and goes back when the list is left.
    @ObservationIgnored var inboxLimits: [UUID: Int] = [:]
    /// How many conversations the open folder is asked for.
    @ObservationIgnored var folderLimit = MailModel.listPage
    /// Mailboxes (and the open folder, under nil) whose older mail is all here already.
    @ObservationIgnored var reachedOldest: Set<UUID?> = []
    /// Older mail is being fetched for the list.
    public internal(set) var isLoadingOlder = false
    /// How much of each folder this device keeps, downloaded in the background (per device).
    public var keepMail: KeepMail { didSet { environment.defaults.set(keepMail.rawValue, forKey: "keepMail") } }
    /// How far back mail's text is saved ahead of time (per device).
    public var keepText: KeepText { didSet { environment.defaults.set(keepText.rawValue, forKey: "keepText"); textWalked = [:] } }
    /// Per mailbox, how far down this walk for texts has come (see `downloadTexts`).
    @ObservationIgnored var textWalked: [UUID: Date] = [:]
    @ObservationIgnored var textWalkStarted: Date?
    @ObservationIgnored var downloadedTexts = 0
    /// The background download is fetching pages now.
    public internal(set) var isDownloadingOlder = false
    /// What's saved on this device, once asked for (`refreshSavedMailUsage`).
    public internal(set) var savedMailUsage: SavedMailUsage?
    @ObservationIgnored var downloadTask: Task<Void, Never>?
    /// The pause between pages of the background download.
    @ObservationIgnored var downloadPause: Duration = .seconds(2)
    @ObservationIgnored var downloadedPages = 0
    @ObservationIgnored var downloadNetwork: DownloadNetwork?
    /// Where the open conversation was last seen, so it's found again without a search.
    @ObservationIgnored var selectedDate: (id: String, date: Date)?
    /// The open folder when the place is a mailbox.
    public internal(set) var folder: [MailThread] = [] {
        // Archiving or deleting in a folder updates what's remembered for it too.
        didSet { if place.isFolder, !folder.isEmpty || oldValue.count == 1 { folderMemory[place] = folder } }
    }
    /// Message bodies by `BodyKey`. Bounded in memory to avoid unbounded growth over long sessions.
    public internal(set) var bodies: [String: MessageBody] = [:] {
        didSet { trimBodiesIfNeeded() }
    }
    @ObservationIgnored var isTrimmingBodies = false
    static let maxCachedBodies = 400
    public internal(set) var loadErrors: [UUID: String] = [:]
    /// The accounts whose last refresh failed because the network couldn't be reached, as
    /// opposed to the account refusing (a sign-in problem says so; it isn't "offline").
    var unreachable: Set<UUID> = []
    /// Accounts whose provider said no to the sign-in itself (an expired or withdrawn sign-in, a
    /// changed password). Only signing in again fixes these, so that's what is offered.
    public internal(set) var signInRefused: Set<UUID> = []
    /// Accounts that couldn't be reached, with how often in a row and when to try next. They're
    /// tried again by themselves, sooner than the regular refresh and a little later each time.
    var retries: [UUID: (failures: Int, next: Date)] = [:]
    @ObservationIgnored var lastReconnect: Date?
    /// Lists worked out from the mail and kept until it changes (see `Derived`).
    @ObservationIgnored let derived = DerivedValues()
    /// What was last handed to the system's search and Siri (see `reload`).
    @ObservationIgnored var systemIndexed: Int?
    /// Whether mail is fetched before it's asked for (see `readAhead`); off in previews.
    @ObservationIgnored lazy var readsAhead = !environment.isPreview
    /// Fetching the conversations next to the open one; a new selection starts it over.
    @ObservationIgnored var neighbourReading: Task<Void, Never>?
    /// Reading the newest conversations ahead after a check; the next check starts it over
    /// instead of starting a second one beside it.
    @ObservationIgnored var inboxReading: Task<Void, Never>?
    /// Saving the last screen (see `MailModel+LastScreen`); a newer change starts it over.
    @ObservationIgnored var lastScreenSaving: Task<Void, Never>?
    /// Mailboxes whose `sentMail` is only the last screen's few replies, until saved Sent is read.
    @ObservationIgnored var sentFromLastScreen: Set<UUID> = []
    /// Mailboxes whose folders and inbox came from the last screen at launch.
    @ObservationIgnored var restoredFromLastScreen: Set<UUID> = []
    /// Set by a "Sign in again" button in the window; the window's sign-in sheet picks it up.
    public var signingInAgain: MailAccount?
    /// A rule being made from a conversation (Create Rule…), shown as a sheet over the list.
    public var creatingRule: RuleForm?
    nonisolated static func isSignInRefusal(_ error: Error) -> Bool {
        switch error {
        case MailError.authenticationFailed, MailError.missingCredentials: true
        default: false
        }
    }

    /// Whether an error means "no connection" rather than something wrong with the account.
    nonisolated static func isNetworkFailure(_ error: Error) -> Bool {
        if error is URLError { return true }
        // A mail connection that couldn't be made, dropped, or took too long.
        if MailError.isConnectionProblem(error) { return true }
        let nsError = error as NSError
        if [NSURLErrorDomain, NSPOSIXErrorDomain, "kCFErrorDomainCFNetwork", "kNWErrorDomainDNS", "kNWErrorDomainPOSIX", "NWError"].contains(nsError.domain) { return true }
        let text = String(describing: type(of: error)) + " " + String(describing: error)
        return text.contains("NWError") || text.contains("POSIXError")
    }
    public internal(set) var isLoading = false
    /// A folder (Sent, Archive, a label…) is being fetched for the list.
    public internal(set) var isLoadingFolder = false
    /// Something the list is showing is still downloading, so empty means "not yet", not "none".
    public var isListLoading: Bool {
        isLoading || (isLoadingFolder && !place.isInbox)
    }
    public internal(set) var lastUpdated: Date?

    public var place: Place = .allInboxes
    public var selectedThreadID: MailThread.ID?
    public var searchText = ""
    public var notice: Notice?
    public var collapsedAccounts: Set<UUID> = []
    /// Show HTML mail as plain text instead of its own layout. Each message can still switch.
    public var prefersPlainText: Bool {
        didSet { environment.defaults.set(prefersPlainText, forKey: "prefersPlainText") }
    }
    /// Hides the sidebar for more reading room; the rail stays.
    public var isSidebarHidden = false

    // How the window's width shapes the columns (set by the window as it's resized; none of it
    // is a setting, and nothing here is saved).

    /// Too narrow for the mailbox column beside the mail: it becomes a drawer, opened with the
    /// sidebar button and closed by choosing a mailbox.
    public var sidebarNeedsDrawer = false
    public var isSidebarDrawerOpen = false
    /// Too narrow for the list and a message side by side: the list fills the window and a
    /// conversation opens over it, with a way back.
    public var isWindowNarrow = false

    /// A conversation opens over the list, not beside it: in the layouts made that way, and in
    /// any layout when the window is narrow.
    public var opensOverList: Bool { layout.opensOverList || isWindowNarrow }

    /// The mailbox column isn't on screen, by choice or for lack of room.
    public var isSidebarOutOfSight: Bool { isSidebarHidden || sidebarNeedsDrawer }

    /// The sidebar button and its shortcut: shows or hides the column, or the drawer when
    /// there's no room for the column. On the Calendar, its own sidebar (the month and calendars).
    public func toggleSidebar() {
        if place == .calendar {
            calendarSidebarHidden.toggle()
        } else if sidebarNeedsDrawer {
            isSidebarDrawerOpen.toggle()
        } else {
            isSidebarHidden.toggle()
        }
    }

    /// The narrowest the list and a message can be side by side: below this, one at a time.
    public static let narrowestSplit: CGFloat = 320 + 360
    static var sidebarWidth: CGFloat { Look.pick(220, roomy: 248) }

    /// Works out the columns for a window this wide.
    public func fit(windowWidth: CGFloat) {
        let content = windowWidth - MailLayout.railWidth
        let needsDrawer = content < Self.sidebarWidth + Self.narrowestSplit
        let sidebarInline = !isSidebarHidden && !needsDrawer && place != .calendar
        let narrow = content - (sidebarInline ? Self.sidebarWidth : 0) < Self.narrowestSplit
        if sidebarNeedsDrawer != needsDrawer { sidebarNeedsDrawer = needsDrawer }
        if !needsDrawer, isSidebarDrawerOpen { isSidebarDrawerOpen = false }
        if isWindowNarrow != narrow { isWindowNarrow = narrow }
    }
    /// Senders whose pictures load without asking (kept on this device only).
    public internal(set) var trustedPictureSenders: Set<String>

    // Overlays
    public var isPaletteOpen = false
    /// Text the palette opens with ("Snooze" when H is pressed).
    public var paletteSeed = ""
    public var isShowingShortcuts = false
    /// The Help panel: feedback, shortcuts, the tour and the settings that fix most problems.
    public var isShowingHelp = false
    /// A Settings page another part of Margin wants open ("notifications"); Settings clears it.
    public var settingsPageRequest: String?
    public var isAddingAccount = false
    public var isNewMeetingOpen = false
    public var isShowingOnboarding = false
    /// The new version's notes, open once after Margin updates (`Changelog`).
    public var isShowingWhatsNew = false
    /// One-off for 2026.12.1: setting up an assistant and sorting, offered once to people who
    /// had Margin before onboarding asked about them (`offerAssistantSetupIfNeeded`). Remove in a
    /// later release, with `AssistantSetupSheet`.
    public var isShowingAssistantSetup = false
    /// The live card open in its own window, with its pictures, all its mail and its history.
    public var openedLiveCardID: String?
    /// A crash report from the last time Margin quit unexpectedly, offered to send.
    public var pendingCrashReport: URL?
    /// The meeting shown on its own (one sent from here, with no message to open).
    public var shownMeetingID: String?
    /// Whether a new message, or a reply, is being written. These only change when writing starts
    /// or stops, so the views around the editor can depend on them without being redrawn on
    /// every keystroke; only the editor itself reads `compose` and `reply`.
    public private(set) var isWritingNew = false
    public private(set) var isWritingReply = false

    public var compose: ComposeState? {
        didSet {
            if (compose != nil) != isWritingNew { isWritingNew = compose != nil }
            if compose != oldValue { keepUnsent() }
            // Starting another message while one is put away keeps the first in Drafts.
            if isComposePutAway, let old = oldValue, compose != nil {
                isComposePutAway = false
                saveToDrafts(old)
            }
            // A new message, or one that's closed, is never put away.
            if compose == nil || oldValue == nil { isComposePutAway = false }
            // A message opening, or closing: its formatting is read now, not while it's drawn.
            if (compose == nil) != (oldValue == nil) { prepareEditorStart(compose) }
        }
    }
    public var reply: ComposeState? {
        didSet {
            if (reply != nil) != isWritingReply { isWritingReply = reply != nil }
            if reply != oldValue { keepUnsent() }
            if isReplyPutAway, let old = oldValue, reply != nil {
                isReplyPutAway = false
                saveToDrafts(old)
            }
            if reply == nil || oldValue == nil { isReplyPutAway = false }
            // A new or closed reply starts at its usual size.
            if reply == nil || oldValue == nil { isReplyExpanded = false }
            if (reply == nil) != (oldValue == nil) { prepareEditorStart(reply) }
        }
    }
    /// The message being written is tucked into the top bar while you search and read other
    /// mail; it comes back down with everything as it was.
    public var isComposePutAway = false
    public var isReplyPutAway = false
    /// The reply fills the reading pane, the conversation above it; see `MailModel+ReplySize.swift`.
    public internal(set) var isReplyExpanded = false
    var unsentSave: Task<Void, Never>?
    /// Bumped to ask the list to take keyboard focus back.
    public var focusRequest = 0
    /// Bumped to ask the search field to take focus.
    public var searchRequest = 0

    // Assistant
    public internal(set) var assistantSettings: AssistantSettings
    public internal(set) var summaries: [MailThread.ID: ThreadSummary] = [:]
    /// Saved summaries were put back once the inboxes first loaded.
    var summariesRestored = false
    public internal(set) var labelSuggestions: [MailThread.ID: [String]] = [:]
    /// Work in progress: "summary|<thread>", "labels|<thread>", "reply".
    public internal(set) var assistantWork: Set<String> = []
    public internal(set) var labelStore: LabelStore
    var intelligence: MailIntelligence?
    /// The Ask box: open, and its latest answer.
    public var isAsking = false
    public internal(set) var askAnswer: MailAnswer?
    /// Where the question being asked is: searching, reading, or the answer so far.
    public internal(set) var askProgress: AskProgress?
    public internal(set) var askSources: [MailThread] = []
    /// Past Ask conversations, newest first, kept on this device.
    public internal(set) var askChats: [AskChat] = []
    public var currentAskChatID: UUID?
    var askChatsLoaded = false
    @ObservationIgnored var askTask: Task<Void, Never>?
    @ObservationIgnored var askRunID = UUID()
    @ObservationIgnored var confirmingCalendarActions: Set<UUID> = []

    // Read receipts and delivery reports (MailModel+Receipts)
    /// What reports said about mail sent from here, by the sent message's Message-ID.
    public internal(set) var receipts: [String: ReceiptStatus] = [:]
    /// Messages whose request for a read receipt was answered (sent or declined), by Message-ID.
    var answeredReceiptRequests: Set<String> = []
    /// How Margin answers an email asking for a read receipt.
    public var readReceiptAnswers: ReadReceiptAnswers {
        didSet { environment.defaults.set(readReceiptAnswers.rawValue, forKey: "readReceiptAnswers") }
    }

    // Timing: snoozes, the outbox, undo send, follow-ups
    public internal(set) var snoozes: [String: Date]
    /// A saved copy of each snoozed conversation, by its snooze key, so Snoozed shows them at
    /// once even when they're older than the inbox mail in memory (`MailModel+SnoozedCopies`).
    var snoozedCopies: [String: MailThread] = [:]
    public internal(set) var outbox: [ScheduledMessage]
    public internal(set) var templates: [MailTemplate]
    /// Your answer to each invitation, by event id: answered in this session, or sent by email
    /// before (kept in `sentAnswers`).
    public internal(set) var rsvps: [String: CalendarInvite.Response] = [:]
    /// Answers on their way to the organizer, by event id. One at a time per invitation, so a
    /// second tap while the first is still sending can't send the reply twice.
    public internal(set) var answering: [String: CalendarInvite.Response] = [:]
    /// The answers already emailed, by invitation UID, with the invitation's SEQUENCE: the same
    /// answer to the same version isn't sent again. Kept across launches.
    var sentAnswers: [String: SentAnswer] = [:]
    /// Events read from accounts' own calendars (with Calendar access on), by account.
    public internal(set) var calendarEvents: [UUID: [CalendarEvent]] = [:]
    /// The days `calendarEvents` covers.
    @ObservationIgnored var calendarEventsRange: ClosedRange<Date>?
    @ObservationIgnored var calendarRefreshGeneration = 0
    @ObservationIgnored var deviceCalendarRefreshGeneration = 0
    /// Events last read for AI apps outside the Calendar page's months.
    @ObservationIgnored var lastToolEvents: [AgendaItem] = []
    /// Events from this device's Calendar app, when it's shown (`MailModel+DeviceCalendar`).
    public internal(set) var deviceEvents: [CalendarEvent] = []
    /// Reminders with a due date from the Reminders app, when they're shown.
    public internal(set) var dueReminders: [DueReminder] = []
    /// Whether the Calendar shows this device's calendars and its reminders. Asked for once.
    public internal(set) var showsDeviceCalendar = false
    public internal(set) var showsReminders = false
    /// The calendars in this device's Calendar app, once they're shown.
    public internal(set) var deviceCalendars: [DeviceCalendarInfo] = []
    /// Calendars ticked off in the Calendar's list (`AgendaItem.calendarKey`), kept across launches.
    public internal(set) var hiddenCalendars: Set<String> = []
    @ObservationIgnored var deviceCalendarRange: ClosedRange<Date>?
    @ObservationIgnored var deviceCalendarWatcher: NSObjectProtocol?
    /// What Undo does after an event was made, changed or deleted.
    @ObservationIgnored var calendarUndo: (() async -> Void)?
    /// Each connected mailbox's video call service (Teams, Meet), asked once.
    @ObservationIgnored var videoCallServices: [UUID: String?] = [:]
    /// Colleagues whose busy times the Calendar shows next to yours (`MailModel+Colleagues`).
    public internal(set) var comparedPeople: [ComparedPerson] = []
    /// People whose calendars a connected calendar can see (shared with you), for Compare with.
    public internal(set) var calendarSharers: [EmailAddress] = []
    /// Each connected mailbox's calendars (its own and ones shared with you), for the sidebar.
    public internal(set) var accountCalendars: [UUID: [AccountCalendar]] = [:]
    /// How tall an hour is in Day and Week: pinch, or ⌘+ and ⌘− while they're showing.
    public var calendarHourHeight: Double = 48 { didSet { environment.defaults.set(calendarHourHeight, forKey: "calendar.hourHeight") } }
    /// The shortest an hour may be: the whole day just fills the view. Set by the view.
    public var smallestHourHeight: Double = 20
    /// The Calendar's own sidebar (its month and list of calendars) put away; kept.
    public var calendarSidebarHidden = false { didSet { environment.defaults.set(calendarSidebarHidden, forKey: "calendar.sidebarHidden") } }
    /// When each of them is busy, by lowercased address, for `colleagueRange`.
    public internal(set) var colleagueBusy: [String: [BusyTime]] = [:]
    /// Those whose calendar couldn't be seen.
    public internal(set) var colleaguesHidden: Set<String> = []
    @ObservationIgnored var colleagueRange: ClosedRange<Date>?
    public internal(set) var waitingCount = 0
    var pendingSend: PendingSend? { didSet { keepUnsent() } }
    /// Scheduled/queued outbox messages currently being sent, preventing duplicate delivery.
    @ObservationIgnored var sendingOutbox: Set<UUID> = []
    /// Reply-reminder delays attached to scheduled outbox items (outbox item id → days).
    @ObservationIgnored var scheduledReminderStore: [UUID: Int]?
    /// Attachment previewed on iOS (also kept for tests/UI bindings).
    public var previewedAttachmentURL: URL?
    @ObservationIgnored var attachmentPresenter: AnyObject?
    @ObservationIgnored var isRefreshingPush = false
    @ObservationIgnored var refreshPushAgain = false
    @ObservationIgnored var isUndoingAgentRun = false
    /// Send pressed and its attachment check still running, for the reply bar (`true`) or the
    /// composer (`false`): pressing Send again meanwhile does nothing, so it can't go twice.
    @ObservationIgnored var checkingSend: Set<Bool> = []
    /// Attachment checks for the latest texts written (`checkAttachmentAhead`), oldest first.
    @ObservationIgnored var attachmentChecks: [(text: String, check: Task<Bool?, Never>)] = []
    /// Delivery reports and read receipts already read and noted (`findReports`), by body key.
    @ObservationIgnored var handledReports: Set<String> = []
    var lastSnoozed: [String] = []

    // Newsletters: which issues were opened, and which lists to stop suggesting
    var newsletterState = NewsletterState()
    var newsletterStateLoaded = false
    /// Mailing lists found in the mail (see `mailingListsNow`), what they were worked out
    /// for, and the work in progress.
    @ObservationIgnored var mailingListsStore: [NewsletterReport.MailingList] = []
    @ObservationIgnored var mailingListsKey: MailingListsKey?
    @ObservationIgnored var mailingListsWanted: MailingListsKey?
    @ObservationIgnored var mailingListsWork: Task<Void, Never>?
    var mailingListsRevision = 0
    /// Older issues from the archive, loaded when the clean-up is shown.
    public internal(set) var newsletterHistory: [MailThread] = []
    /// The newsletter whose emails are open in a sheet, by list id.
    public var openSubscriptionID: String?
    /// Bumped when folder order or hiding changes, so views read it again.
    var folderRevision = 0
    /// Bumped when saved searches change (`MailModel+SavedSearches`).
    var savedSearchRevision = 0
    var swipeRevision = 0
    var backupRevision = 0

    // How the person writes, learned from what they send (kept on this device)
    public internal(set) var writingProfile = WritingProfile()
    var writingProfileLoaded = false
    public internal(set) var isLearningWriting = false
    /// Short replies offered for an open conversation, by thread id.
    public internal(set) var replySuggestions: [MailThread.ID: [String]] = [:]
    /// The message each conversation's suggestions answer, so a new message gets new ones.
    @ObservationIgnored var replySuggestionsFor: [MailThread.ID: String] = [:]
    /// Offer short replies when mail from a person opens.
    public var suggestsReplies: Bool {
        get { environment.defaults.object(forKey: "suggestsReplies") as? Bool ?? true }
        set { environment.defaults.set(newValue, forKey: "suggestsReplies") }
    }
    /// Learning on or off; drafts follow the profile only while it's on.
    public var learnsWriting: Bool {
        get { environment.defaults.object(forKey: "learnsWriting") as? Bool ?? true }
        set { environment.defaults.set(newValue, forKey: "learnsWriting") }
    }
    var clock: Task<Void, Never>?
    /// One task per mailbox that waits for the server to say new mail arrived (IMAP IDLE).
    var watchers: [UUID: Task<Void, Never>] = [:]
    /// Tells when the network comes back or changes (see `watchNetwork`).
    @ObservationIgnored var networkMonitor: AnyObject?
    /// Mailboxes whose server pushes new mail, so the timer can relax for them.
    public internal(set) var pushingAccounts: Set<UUID> = []
    var seenUnread: Set<MailThread.ID>?
    /// Everyone you've written to, from saved mail; refreshed before each round of alerts.
    var correspondents: Set<String> = []
    /// Folders opened this session, so going back shows them at once while they refresh.
    @ObservationIgnored var folderMemory: [Place: [MailThread]] = [:]
    /// Each account's recent Sent mail, so a conversation shows both sides (`conversation(_:)`).
    var sentMail: [UUID: [MailMessage]] = [:] { didSet { sentIndexCache = nil } }
    /// What's been sent, indexed once per change of `sentMail` (see `sentIndex`).
    @ObservationIgnored var sentIndexCache: SentIndex?
    @ObservationIgnored var emailGroupsCache: (revision: Int, groups: [EmailGroup])?
    /// Home's notes per conversation, valid while `key` holds (see `marginNote(for:)`).
    @ObservationIgnored var marginNoteCache: (key: Int, notes: [String: KeptNote])?
    /// Goes up when one conversation's kept note is dropped (see `forgetNote`).
    var noteRevision = 0
    /// Addresses in your contacts, lowercased, for as many contacts as `count` says.
    @ObservationIgnored var knownAddressCache: (count: Int, addresses: Set<String>)?
    @ObservationIgnored var sentMailLoaded: [UUID: Date] = [:]
    @ObservationIgnored var loadingSentMail: Set<UUID> = []
    /// Sign-in codes and links already looked for, by message and whether its body was there.
    @ObservationIgnored var signInCodes: [String: String?] = [:]
    @ObservationIgnored var signInLinks: [String: FoundLink?] = [:]
    struct FoundLink { var url: URL; var kind: SignInLink.Kind }

    // Selection and filters
    public var selection: Set<MailThread.ID> = []
    /// Unsubscribe links found in a mail's own text, by message id (nil: looked, none).
    @ObservationIgnored var unsubscribeLinks: [String: Unsubscribe?] = [:]
    /// The row ⇧↓ or ⇧↑ last reached, so the list can keep it in view.
    public var selectionEnd: MailThread.ID?
    /// Servers are still being searched for the current search.
    public internal(set) var isSearchingServers = false
    /// The snooze date picker is open.
    public var isPickingSnoozeDate = false
    public var quickFilters: Set<QuickFilter> = []

    // Look and keys
    public var appearance: AppAppearance { didSet { environment.defaults.set(appearance.rawValue, forKey: "appearance") } }
    public var accentIndex: Int { didSet { environment.defaults.set(accentIndex, forKey: "accentIndex") } }
    public var appIcon: AppIconChoice {
        didSet {
            environment.defaults.set(appIcon.rawValue, forKey: "appIcon")
            if appIcon != oldValue { applyAppIcon() }
        }
    }
    public var appIconDark: Bool {
        didSet {
            environment.defaults.set(appIconDark, forKey: "appIconDark")
            if appIconDark != oldValue { applyAppIcon() }
        }
    }
    /// Roomy by default; Compact is the tighter look for people who want more on screen.
    public var density: Density { didSet { environment.defaults.set(density.rawValue, forKey: "density") } }
    public var compactRows: Bool { didSet { environment.defaults.set(compactRows, forKey: "compactRows") } }
    /// On the Mac: names beside the icons above a conversation (Done, Reply…), or icons only.
    public var buttonNames: Bool { didSet { environment.defaults.set(buttonNames, forKey: "buttonNames") } }
    /// On the Mac: the list and reader edge to edge on the window, or in a rounded inset panel.
    public var insetPanel: Bool { didSet { environment.defaults.set(insetPanel, forKey: "insetPanel") } }
    /// On the Mac: the Next up column right of the reader, when the window is wide enough.
    public var showsNextUp: Bool { didSet { environment.defaults.set(showsNextUp, forKey: "showsNextUp") } }
    /// Next up (the column, the badge in the top bar and its button) is set aside for now while
    /// it's reworked; the code and the saved preference stay, so turning this back on restores it.
    public static let nextUpAvailable = true
    /// Whether the Next up column is on screen now (it needs the setting, the layout and the room).
    public var isNextUpOnScreen = false
    public var layout: ListLayout {
        didSet {
            environment.defaults.set(layout.rawValue, forKey: "layout")
            // Minimal starts from Home, without the sidebar.
            if layout == .minimal, oldValue != .minimal { place = .home(group: nil) }
        }
    }
    /// In the wide list, a conversation is open over the list.
    public var isReaderOpen = false
    /// The Mac and iPad open the top conversation of a list straight away; an iPhone shows the
    /// list first, since opening one there covers the whole screen.
    public var opensFirstConversation = true
    /// Home opens none, so the reading pane is Ask, ready to type into, until a conversation is
    /// clicked (without the assistant there's nothing to ask, so it opens the top one).
    var firstConversation: MailThread.ID? {
        guard opensFirstConversation, !(place.isHome && isAssistantOn) else { return nil }
        return visibleThreads.first?.id
    }
    // Accessibility
    public var colorBlindSafe: Bool { didSet { environment.defaults.set(colorBlindSafe, forKey: "colorBlindSafe") } }
    public var increaseContrast: Bool { didSet { environment.defaults.set(increaseContrast, forKey: "increaseContrast") } }
    public var underlineLinks: Bool { didSet { environment.defaults.set(underlineLinks, forKey: "underlineLinks") } }
    /// In dark mode, light emails are shown dark (colours turned around, pictures kept).
    public var darkensMail: Bool { didSet { environment.defaults.set(darkensMail, forKey: "darkensMail") } }
    /// Mail in a language the reader doesn't read gets a Translate line above it.
    public var offersTranslation: Bool { didSet { environment.defaults.set(offersTranslation, forKey: "offersTranslation") } }
    /// Messages shown translated, in place.
    public let translations = MessageTranslations()
    public var reduceMotion: Bool { didSet { environment.defaults.set(reduceMotion, forKey: "reduceMotion") } }
    public var singleKeyShortcuts: Bool { didSet { environment.defaults.set(singleKeyShortcuts, forKey: "singleKeyShortcuts") } }
    /// Changed keys: command id → key.
    public var keyOverrides: [String: String] { didSet { environment.defaults.set(keyOverrides, forKey: "keyOverrides") } }

    /// How big all of Margin is, chosen by hand (⌘+ and ⌘−, Settings → Appearance); nil
    /// follows the system's text size. Overrides the system while set; ⌘0 goes back to it.
    public var appScaleOverride: Double? { didSet { environment.defaults.set(appScaleOverride ?? 0, forKey: "appScale") } }

    // Reading and alerts
    public var textScale: Double { didSet { environment.defaults.set(textScale, forKey: "textScale") } }
    public var newMailAlerts: NewMailAlerts { didSet { environment.defaults.set(newMailAlerts.rawValue, forKey: "newMailAlerts") } }
    /// Seconds a sent message waits so it can still be undone.
    public var undoSendDelay: Int { didSet { environment.defaults.set(undoSendDelay, forKey: "undoSendDelay") } }
    public var followUpDays: Int { didSet { environment.defaults.set(followUpDays, forKey: "followUpDays") } }

    // Connections (MCP)
    public internal(set) var connectionSettings: ConnectionSettings
    public internal(set) var connectionActivity: [MCPActivity] = []
    public internal(set) var connectionError: String?
    var mcpServer: MCPHTTPServer?
    /// A device-link file opened from another device, waiting for its password.
    public var pendingDeviceLink: URL?
    /// Bumped when Margin becomes the default mail app, so Settings looks again.
    public var defaultAppRevision = 0
    /// Pinned conversations, loaded on first use.
    var pinStore: Set<String>?
    /// Bumped when pins or VIPs change.
    public var priorityRevision = 0
    /// Junk listed for an AI app by `list_spam`, so `not_spam` can find it.
    var agentJunk: [MailThread] = []
    /// The Home section a group tab asked to scroll to.
    public var homeScrollTarget: String?
    /// Files added to the next Ask question.
    public var askAttachments: [AskAttachment] = []
    /// Bumped when workspaces change.
    public var workspaceRevision = 0
    /// Bumped when sorting groups change.
    public var sortingRevision = 0
    var sortingTask: Task<Void, Never>?
    /// Conversations sorting has looked at, by label key, with the newest message it saw: those
    /// aren't asked about again until something new arrives. Loaded once (see `sortingChecked`).
    @ObservationIgnored var sortingCheckedCache: [String: String]?
    /// The assistant reading the inbox (`judgeInbox`).
    @ObservationIgnored var verdictTask: Task<Void, Never>?
    @ObservationIgnored var verdictNotifyTask: Task<Void, Never>?
    @ObservationIgnored var verdictNotifyAgain = false
    @ObservationIgnored var verdictInFlight: Set<String> = []
    /// Newest messages the assistant couldn't read or left out, by `MailVerdicts.key`.
    @ObservationIgnored var verdictSkipped: Set<String> = []
    /// How far "Sort now" has come: done, of how many.
    public var sortingProgress: (done: Int, total: Int)?
    /// Counts clock ticks (every 20 seconds), so time-based views refresh.
    public var clockTick = 0
    /// Bumped when the writing instructions change.
    public var writingRevision = 0
    /// Sent messages to check for replies, loaded on first use.
    var replyReminderStore: [ReplyReminder]?
    /// Events from invitations, loaded on first use.
    var calendarStore: [CalendarEntry]?
    /// Live cards on the calendar, loaded on first use.
    var liveCardStore: [LiveCard]?
    var liveCardEventStore: [LiveCardEvent]?
    var liveCardDatabaseStore: LiveCardEventStore?
    /// Orders and Travel mail already looked at for a new card, loaded on first use.
    var liveCardSeenStore: [String: Date]?
    /// Conversations the person asked to be looked at again for a card (`recheckLiveCard`).
    var liveCardRechecks: Set<String> = []
    /// Posters found for ticket cards, by card and title (`liveCardPoster`); asked once a run.
    var liveCardPosters: [String: URL] = [:]
    var liveCardPostersAsked: Set<String> = []
    var filmPosters: [String: URL] = [:]
    var filmPostersAsked: Set<String> = []
    var liveCardRefresh: Task<Void, Never>?
    /// New mail came while cards were being looked at: looked at again right after.
    var liveCardsAgain = false
    /// Sorting and card-making for mail that just arrived (`handleArrivedMail`).
    var arrivalTask: Task<Void, Never>?
    var arrivalAgain = false
    var contactStore: [Contact]?
    /// What went wrong with each contact source, keyed like `ContactSourceKey`.
    public internal(set) var contactProblems: [String: String] = [:]
    public internal(set) var isRefreshingContacts = false
    /// What each account's extra API tokens allow (contacts, calendar, rooms).
    public internal(set) var apiAccess: [UUID: Set<APIAccess>] = [:]
    /// Outlook's own reactions read through Graph (opt-in), by `bodyKey`, and when each was read.
    var outlookReactions: [String: [MailReaction]] = [:]
    var outlookReactionsRead: [String: Date] = [:]
    var contactSettingsRevision = 0
    /// Sync with iCloud: why it can't run, when it last ran, and whether it's running.
    public internal(set) var syncProblem: String?
    public internal(set) var lastSync: Date?
    var isSyncing = false
    /// Bumped when alert settings change, so views read them again.
    public var alertRevision = 0
    var calendarRevision = 0
    /// New mail waiting to slide down from the top of the screen (Mac).
    public var dropDownAlert: MailThread?
    /// What was here before the last restore, so it can be undone.
    var restoreUndo: RestoreUndo?
    /// What AI apps changed, newest last, so `undo_last` can put it back. Kept for this run only.
    var agentChanges: [AgentChange] = []
    /// Margin's own assistant taking actions ("Sort my mail"): the latest run, shown with its
    /// steps until dismissed, and the task doing it.
    public internal(set) var agentRun: AgentRun?
    var agentTask: Task<Void, Never>?
    /// The "Ask Margin to…" sheet on iPhone and iPad.
    public var isAgentPromptOpen = false
    /// Bumped when the provider for actions, saved providers or what they support change.
    public var actionSettingsRevision = 0
    /// Sent conversations no longer tracked as waiting for a reply (by LabelStore key).
    var dismissedWaiting: Set<String>?

    var providers: [UUID: any MailProvider] = [:]
    var pendingChange: PendingChange?
    /// Refreshes begun before a local move cannot replace its optimistic result.
    @ObservationIgnored var mutationRevision = 0
    @ObservationIgnored var committingChanges: [UUID: Int] = [:]
    let credentials: KeychainCredentials

    /// Set before the model is made in a process with no window (the core AI apps start while
    /// Margin is closed). Nothing app-only is set up then: no last screen, no What's New, no
    /// crash check, and nothing from AppKit's application object, which would register the
    /// process with macOS as a running Margin (a Dock icon, and Margin then won't open).
    nonisolated(unsafe) public static var hasNoWindow = false

    public init(environment: MailEnvironment) {
        if !environment.isPreview { Self.noteLaunch("model made") }
        // The steps of each check (connecting, signing in, syncing) go to the system log too.
        if !environment.isPreview, StepTimes.report == nil {
            StepTimes.report = { Self.refreshLog.notice("\($0, privacy: .public)") }
        }
        self.environment = environment
        // The sample mailboxes only stand in until there's a real one; leftovers go.
        let stored = environment.accounts.load()
        var loaded = stored.filter { $0.calendarOnly != true }
        let calendarOnly = stored.filter { $0.calendarOnly == true }
        if loaded.contains(where: { $0.connection != .sample }) && loaded.contains(where: { $0.connection == .sample }) {
            loaded.removeAll { $0.connection == .sample }
            try? environment.accounts.save(loaded + calendarOnly)
        }
        accounts = loaded
        calendarAccounts = calendarOnly
        credentials = KeychainCredentials(keychain: environment.keychain, oauth: environment.oauth)
        labelStore = environment.labels
        prefersPlainText = environment.defaults.bool(forKey: "prefersPlainText")
        trustedPictureSenders = Set(environment.defaults.stringArray(forKey: "trustedPictureSenders") ?? [])
        appearance = AppAppearance(rawValue: environment.defaults.string(forKey: "appearance") ?? "") ?? .system
        accentIndex = environment.defaults.object(forKey: "accentIndex") as? Int ?? 0
        appIcon = AppIconChoice(rawValue: environment.defaults.string(forKey: "appIcon") ?? "") ?? .blue
        appIconDark = environment.defaults.bool(forKey: "appIconDark")
        compactRows = environment.defaults.bool(forKey: "compactRows")
        density = Density(rawValue: environment.defaults.string(forKey: "density") ?? "") ?? .roomy
        buttonNames = environment.defaults.object(forKey: "buttonNames") as? Bool ?? true
        layout = ListLayout(rawValue: environment.defaults.string(forKey: "layout") ?? "") ?? .panels
        insetPanel = environment.defaults.bool(forKey: "insetPanel")
        showsNextUp = environment.defaults.object(forKey: "showsNextUp") as? Bool ?? true
        showsDeviceCalendar = environment.defaults.bool(forKey: "calendar.device")
        showsReminders = environment.defaults.bool(forKey: "calendar.reminders")
        hiddenCalendars = Set(environment.defaults.stringArray(forKey: "calendar.hidden") ?? [])
        comparedPeople = (environment.defaults.data(forKey: "calendar.compare")).flatMap { try? JSONDecoder().decode([ComparedPerson].self, from: $0) } ?? []
        calendarHourHeight = environment.defaults.object(forKey: "calendar.hourHeight") as? Double ?? Self.defaultHourHeight
        calendarSidebarHidden = environment.defaults.bool(forKey: "calendar.sidebarHidden")
        singleKeyShortcuts = environment.defaults.object(forKey: "singleKeyShortcuts") as? Bool ?? true
        colorBlindSafe = environment.defaults.bool(forKey: "colorBlindSafe")
        increaseContrast = environment.defaults.bool(forKey: "increaseContrast")
        underlineLinks = environment.defaults.bool(forKey: "underlineLinks")
        darkensMail = environment.defaults.object(forKey: "darkensMail") as? Bool ?? true
        offersTranslation = environment.defaults.object(forKey: "offersTranslation") as? Bool ?? true
        reduceMotion = environment.defaults.bool(forKey: "reduceMotion")
        keepMail = KeepMail(rawValue: environment.defaults.string(forKey: "keepMail") ?? "") ?? .deviceDefault
        keepText = KeepText(rawValue: environment.defaults.string(forKey: "keepText") ?? "") ?? .deviceDefault
        keyOverrides = environment.defaults.dictionary(forKey: "keyOverrides") as? [String: String] ?? [:]
        let scale = environment.defaults.double(forKey: "textScale")
        textScale = scale == 0 ? 1 : scale
        let appScale = environment.defaults.double(forKey: "appScale")
        appScaleOverride = appScale == 0 ? nil : AppScale.clamp(appScale)
        newMailAlerts = NewMailAlerts(rawValue: environment.defaults.string(forKey: "newMailAlerts") ?? "") ?? .people
        let delay = environment.defaults.object(forKey: "undoSendDelay") as? Int
        undoSendDelay = delay ?? 5
        let days = environment.defaults.object(forKey: "followUpDays") as? Int
        followUpDays = days ?? 3
        snoozes = JSONFile<[String: Date]>(url: environment.folder.appending(path: "snoozes.json")).load() ?? [:]
        receipts = JSONFile<[String: ReceiptStatus]>(url: environment.folder.appending(path: Self.receiptsFile)).load() ?? [:]
        answeredReceiptRequests = JSONFile<Set<String>>(url: environment.folder.appending(path: Self.answeredReceiptsFile)).load() ?? []
        readReceiptAnswers = ReadReceiptAnswers(rawValue: environment.defaults.string(forKey: "readReceiptAnswers") ?? "") ?? .ask
        let answers = JSONFile<[String: SentAnswer]>(url: environment.folder.appending(path: "sent-answers.json")).load() ?? [:]
        sentAnswers = answers
        rsvps = answers.mapValues(\.response)
        snoozedCopies = Self.loadSnoozedCopies(from: environment.folder)
        outbox = JSONFile<[ScheduledMessage]>(url: environment.folder.appending(path: "outbox.json")).load() ?? []
        templates = JSONFile<[MailTemplate]>(url: environment.folder.appending(path: "templates.json")).load() ?? MailTemplate.examples
        let saved = environment.defaults.data(forKey: "assistantSettings")
            .flatMap { try? JSONDecoder().decode(AssistantSettings.self, from: $0) }
        assistantSettings = saved ?? .initial
        connectionSettings = environment.defaults.data(forKey: "connectionSettings")
            .flatMap { try? JSONDecoder().decode(ConnectionSettings.self, from: $0) } ?? ConnectionSettings()
        rebuildIntelligence()
        SafeHTMLCache.blocksTrackers = environment.defaults.object(forKey: "blocksTrackers") as? Bool ?? true
        if layout == .minimal { place = .home(group: nil) }
        restoreLastScreen()
        if !environment.isPreview && !Self.hasNoWindow {
            Self.noteLaunch("last screen restored")
            saveLastScreenWhenLeaving()
        }
    }

    // MARK: Reading

    public func account(_ id: UUID?) -> MailAccount? {
        accounts.first { $0.id == id } ?? calendarAccounts.first { $0.id == id }
    }

    /// The account new mail is written from: the one in view, or the first.
    public var currentAccount: MailAccount {
        account(place.accountID) ?? account(selectedThread?.accountID) ?? accounts.first ?? calendarAccounts.first ?? .sample
    }

    public var title: String {
        switch place {
        case .inbox: String(localized: "Inbox")
        case .starred: String(localized: "Starred")
        case .mailbox(_, let mailbox): mailbox.name
        case .combined(let role): role.title
        case .snoozed: String(localized: "Snoozed")
        case .waiting: String(localized: "Waiting for reply")
        case .scheduled: String(localized: "Scheduled")
        case .subscriptions: String(localized: "Subscriptions")
        case .calendar: String(localized: "Calendar")
        case .home(let group): group ?? String(localized: "Home")
        case .vips: String(localized: "VIPs")
        case .search(let text): String(localized: "“\(text)”")
        }
    }

    /// The inbox part shown by the list's tabs, when the place is an inbox.
    public var split: InboxSplit?? {
        if case .inbox(_, let split) = place { return .some(split) }
        return nil
    }

    /// An account's folders other than its inbox, in a familiar order.
    public func folders(of accountID: UUID) -> [Mailbox] {
        let order: [MailboxRole] = [.drafts, .sent, .archive, .all, .junk, .trash, .other]
        return (mailboxes[accountID] ?? []).filter { $0.role != .inbox && $0.role != .flagged }
            .sorted { (order.firstIndex(of: $0.role) ?? 9, $0.name) < (order.firstIndex(of: $1.role) ?? 9, $1.name) }
    }

    public func body(of message: MailMessage, in thread: MailThread) -> MessageBody? {
        bodies[Self.bodyKey(thread.accountID, message.id)]
    }

    static func bodyKey(_ accountID: UUID?, _ messageID: String) -> String {
        "\(accountID?.uuidString ?? "-")|\(messageID)"
    }

    /// Keeps `bodies` bounded in memory, preserving the open conversation's messages.
    private func trimBodiesIfNeeded() {
        guard !isTrimmingBodies, bodies.count > Self.maxCachedBodies else { return }
        isTrimmingBodies = true
        defer { isTrimmingBodies = false }
        let keep: Set<String> = if let thread = selectedThread {
            Set(conversation(thread).messages.map { Self.bodyKey(thread.accountID, $0.id) })
        } else {
            []
        }
        let target = Self.maxCachedBodies / 2
        var toDrop = bodies.count - target
        for key in bodies.keys where !keep.contains(key) {
            bodies.removeValue(forKey: key)
            toDrop -= 1
            if toDrop <= 0 { break }
        }
    }

    public func start() async {
        // Avatars everywhere ask this model for people's pictures.
        ContactPictures.shared.load = { [weak self] address in await self?.pictureData(for: address) }
        // The first build with pictures noted "no picture" for people it simply failed to ask
        // about (sign-in was being refused). Those notes are dropped once.
        if !environment.defaults.bool(forKey: "pictureNotesReset") {
            environment.defaults.set(true, forKey: "pictureNotesReset")
            pictureStore.forgetMissing()
        }
        if !hasOnboarded && !environment.isPreview && !Self.hasNoWindow { isShowingOnboarding = true }
        if !environment.isPreview && !Self.hasNoWindow {
            showChangelogIfUpdated()
            // After What's New when that opens (MailRootView), else now.
            if !isShowingWhatsNew { offerAssistantSetupIfNeeded() }
        }
        #if os(macOS)
        if !environment.isPreview && !Self.hasNoWindow { checkForCrash() }
        #endif
        Self.noteLaunch("start")
        await forgetRemovedAccounts()
        pruneLearnedAliases()
        upgradeFormattedSignatures()
        Self.noteLaunch("before saved mail")
        loadVerdicts()
        await loadSavedMail()
        Self.noteLaunch("saved mail shown")
        // The conversation that's open shows its saved text now. It used to wait for everything
        // below (the sync, then every mailbox answering from its server), so the mail on screen
        // sat at "Loading…" for as long as the slowest mailbox took, though it was on this device.
        Task { await loadBodies() }
        // Your Sent mail, so Home knows what you've already answered (from any app).
        for account in accounts { await loadSavedSentMail(for: account) }
        fillPlaceholderNames()
        await loadAPIAccess()
        if !environment.isPreview { prepareSync(); await recoverUnsent() }
        await syncNow()
        await reload()
        // Meetings from invitations anywhere in saved mail, without holding up the rest.
        Task { await findInvites() }
        await refreshCalendar()
        await refreshContacts()
        await learnProviderAliases()
        await refreshNewsletterHistory()
        await learnFromSentMailIfNew()
    }

    /// What one account's refresh came back with.
    struct LoadedAccount: Sendable {
        var id: UUID
        var mutationRevision = 0
        var mailboxes: [Mailbox] = []
        var threads: [MailThread] = []
        /// The inbox ready for the model, when it was built away from the main thread.
        var shelf: InboxShelf?
        /// The inbox came back exactly as the model already has it.
        var isUnchanged = false
        /// How many conversations were asked for, and whether the server had fewer: then
        /// there's no older mail to scroll to.
        var limit = MailModel.listPage
        var isWhole = false
        var error: String?
        /// The failure was the network (no connection, a timeout), not the account.
        var offline = false
        /// The provider refused the sign-in.
        var refused = false
    }

    /// One account's folders and the newest `limit` conversations of its inbox, or why they
    /// couldn't be read. `previous` is what the model shows now: an answer that's the same
    /// changes nothing, so nothing on screen is worked out again for it.
    nonisolated static func load(_ id: UUID, from provider: any MailProvider, limit: Int = MailModel.listPage,
                                 previous: [MailThread]? = nil, mutationRevision: Int = 0) async -> LoadedAccount {
        let started = ContinuousClock.now
        defer {
            let took = ContinuousClock.now - started
            refreshLog.notice("Checked mailbox \(id.uuidString.prefix(8), privacy: .public) in \(Int(took / .milliseconds(1)), privacy: .public) ms")
        }
        do {
            let boxes = try await provider.mailboxes()
            guard let inbox = boxes.first(where: { $0.role == .inbox }) else {
                return LoadedAccount(id: id, mutationRevision: mutationRevision, mailboxes: boxes, error: String(localized: "This account has no inbox."))
            }
            let threads = try await provider.threads(in: inbox, limit: limit)
            let tagged = threads.map { tag($0, account: id) }
            var loaded = LoadedAccount(id: id, mutationRevision: mutationRevision, mailboxes: boxes, threads: threads, limit: limit)
            if tagged == previous { loaded.isUnchanged = true } else { loaded.shelf = InboxShelf(tagged) }
            loaded.isWhole = threads.count < limit && threads.reduce(0, { $0 + $1.messages.count }) < limit
            return loaded
        } catch {
            return LoadedAccount(id: id, mutationRevision: mutationRevision, error: error.localizedDescription, offline: isNetworkFailure(error), refused: isSignInRefusal(error))
        }
    }

    /// Takes in one account's refresh. A failure keeps the saved mail on screen and touches no
    /// other account.
    func apply(_ result: LoadedAccount) async {
        let taken = take(result)
        if taken.changed { inboxesChanged(order: true) }
        await save(result, taken)
    }

    /// Writes what a refresh brought to saved mail.
    func save(_ result: LoadedAccount, _ taken: (changed: Bool, folders: Bool, mail: Bool)) async {
        if taken.folders { await environment.cache.saveMailboxes(result.mailboxes, account: result.id) }
        if taken.mail, let inbox = result.mailboxes.first(where: { $0.role == .inbox }) {
            await environment.cache.saveThreads(result.threads, account: result.id, mailbox: inbox.id, limit: result.limit)
        }
    }

    /// The part of `apply` that changes the model, without telling the views yet (the caller
    /// does, once, with `inboxesChanged`, before anything else runs): several mailboxes'
    /// answers can be taken in together and shown in one redraw. Says what changed and what
    /// is to be saved.
    func take(_ result: LoadedAccount) -> (changed: Bool, folders: Bool, mail: Bool) {
        guard result.mutationRevision == mutationRevision,
              committingChanges[result.id] == nil,
              pendingChange?.threads.contains(where: { $0.accountID == result.id }) != true else {
            return (false, false, false)
        }
        loadErrors[result.id] = result.error
        if result.offline { unreachable.insert(result.id) } else { unreachable.remove(result.id) }
        if result.refused { signInRefused.insert(result.id) } else { signInRefused.remove(result.id) }
        if result.offline {
            let failures = (retries[result.id]?.failures ?? 0) + 1
            retries[result.id] = (failures, Date().addingTimeInterval(Self.retryDelay(after: failures)))
        } else {
            retries[result.id] = nil
        }
        // Offline or failing: keep showing saved mail instead of an empty inbox.
        guard result.error == nil else { return (false, false, false) }
        let folders = mailboxes[result.id] != result.mailboxes
        if folders { mailboxes[result.id] = result.mailboxes }
        let knewWhole = reachedOldest.contains(result.id)
        if result.isWhole { reachedOldest.insert(result.id) } else { reachedOldest.remove(result.id) }
        // The same mail as before: nothing to show again and nothing to save again.
        guard !result.isUnchanged else { return (knewWhole != result.isWhole, folders, false) }
        shelves[result.id] = result.shelf ?? InboxShelf(result.threads.map { Self.tag($0, account: result.id) })
        return (true, folders, true)
    }

    /// How many conversations a mailbox's inbox is asked for right now.
    func inboxLimit(_ id: UUID) -> Int { inboxLimits[id] ?? Self.listPage }

    /// How long to wait before trying an unreachable account again: 20 seconds, then 40, 80,
    /// and from there every three minutes with the regular refresh.
    nonisolated static func retryDelay(after failures: Int) -> TimeInterval {
        min(180, 20 * pow(2, Double(max(failures, 1) - 1)))
    }

    /// The account can't be reached right now (the network, a dropped connection, a slow
    /// server), which passes by itself: said calmly, and tried again without being asked.
    public func isUnreachable(_ id: UUID) -> Bool {
        loadErrors[id] != nil && unreachable.contains(id)
    }

    /// Tries the accounts that couldn't be reached and are due, each by itself.
    func retryUnreachable(now: Date = Date()) async {
        guard !isLoading else { return }
        for account in accounts {
            guard unreachable.contains(account.id), let retry = retries[account.id], retry.next <= now else { continue }
            await reload(only: account)
        }
    }

    /// The network came back or changed, or the computer woke up: connections made before are
    /// gone whether they know it or not. They're closed, and everything is fetched fresh.
    public func reconnect() async {
        // Waking up and the network changing often come together: once is enough.
        if let last = lastReconnect, Date().timeIntervalSince(last) < 5 { return }
        lastReconnect = Date()
        for provider in providers.values { await provider.disconnect() }
        retries = [:]
        if clock != nil {
            stopWatching()
            startWatching()
        }
        if !isLoading { await reload() }
    }

    /// Refreshes one account by itself: for new mail that arrives while a refresh of everything
    /// is still waiting on another, slower account.
    func reload(only account: MailAccount) async {
        guard let provider = try? provider(for: account) else { return }
        await apply(await Self.load(account.id, from: provider, limit: inboxLimit(account.id), previous: shelves[account.id]?.threads, mutationRevision: mutationRevision))
        lastUpdated = Date()
        applyInboxRules()
        judgeThenNotify()
        handleArrivedMail()
        // What just arrived is read ahead, so it opens at once.
        startReadingAhead()
        if selectedThread == nil { selectedThreadID = firstConversation }
    }

    /// Fetches every account's folders and inbox at once. Each account shows its mail as soon
    /// as it answers: one that fails, or takes its time, never holds the others back.
    public func reload() async {
        isLoading = true
        let started = ContinuousClock.now
        var jobs: [(UUID, any MailProvider, Int, [MailThread]?)] = []
        for account in accounts {
            do {
                jobs.append((account.id, try provider(for: account), inboxLimit(account.id), shelves[account.id]?.threads))
            } catch { loadErrors[account.id] = error.localizedDescription }
        }
        let revision = mutationRevision
        await withTaskGroup(of: LoadedAccount.self) { group in
            for (id, provider, limit, previous) in jobs {
                group.addTask { await Self.load(id, from: provider, limit: limit, previous: previous, mutationRevision: revision) }
            }
            for await result in group {
                await apply(result)
                lastUpdated = Date()
            }
        }
        lastUpdated = Date()
        applyInboxRules()
        correspondents = await environment.cache.correspondents(of: Set(accounts.flatMap(\.sendAddresses).map { $0.address.lowercased() }))
        judgeThenNotify()
        handleArrivedMail()
        // The top of the list is read ahead, so those conversations open instantly.
        startReadingAhead()
        #if os(iOS) && canImport(WatchConnectivity)
        WatchBridge.shared.push()
        #endif
        if #available(iOS 18.0, macOS 15.0, *) {
            SiriBridge.model = self
            // Only when the conversations it lists have changed: handing the system 300 of them
            // again after every refresh, with nothing new, was work for nothing.
            let listed = newestInInboxes(300).map { "\($0.id)|\($0.isUnread)|\($0.messages.count)" }.hashValue
            if listed != systemIndexed {
                systemIndexed = listed
                Task { await SiriBridge.index(self) }
            }
        }
        if place.isFolder { await loadFolder(for: place) }
        if selectedThread == nil { selectedThreadID = firstConversation }
        restoreSummariesIfNeeded()
        // The check is done once the mail is in. The open conversation picking up what arrived
        // in it (downloads, the Sent check, marking it read) used to keep "Checking…" up too,
        // and kept the three-minute check and a reconnect from starting meanwhile.
        isLoading = false
        saveLastScreen()
        Self.refreshLog.notice("Checked \(self.accounts.count, privacy: .public) mailboxes in \(Int((ContinuousClock.now - started) / .milliseconds(1)), privacy: .public) ms")
        await loadBodies()
    }

    /// Launch steps in the system log (category refresh), in ms since the process started.
    public static func noteLaunch(_ step: String) {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return }
        let started = info.kp_proc.p_un.__p_starttime
        let since = Date().timeIntervalSince1970 - (Double(started.tv_sec) + Double(started.tv_usec) / 1e6)
        refreshLog.notice("Launch: \(step, privacy: .public) at \(Int(since * 1000), privacy: .public) ms")
    }

    /// How long checks take, in the system log (Console, subsystem app.relevate.margin,
    /// category refresh): `/usr/bin/log stream --predicate 'subsystem == "app.relevate.margin"'`.
    nonisolated static let refreshLog = Logger(subsystem: "app.relevate.margin", category: "refresh")

    /// Thread ids are only unique within one account, so they carry the account's id.
    nonisolated static func tag(_ thread: MailThread, account: UUID) -> MailThread {
        var copy = thread
        copy.accountID = account
        copy.id = "\(account.uuidString)|\(thread.id)"
        return copy
    }

    /// `selecting`: that conversation is opened in the new place instead of its first one
    /// (Next up opens a snoozed or waiting conversation this way).
    public func go(to place: Place, selecting thread: MailThread.ID? = nil) {
        // Older mail that was scrolled to in the list being left isn't kept: every list starts
        // from its newest page, so memory and the work per refresh follow where you are.
        forgetOlderMail()
        self.place = place
        // A folder still loading for the place left behind doesn't count here.
        isLoadingFolder = false
        searchText = ""
        reply = nil
        if place.isFolder {
            folder = folderMemory[place] ?? []
            selectedThreadID = thread
            Task {
                await loadFolder(for: place)
                guard self.place == place else { return }
                if selectedThreadID == nil || selectedThreadID == thread {
                    selectedThreadID = thread ?? firstConversation
                }
                await loadBodies()
            }
        } else {
            selectedThreadID = thread ?? firstConversation
            Task { await loadBodies() }
        }
        focusRequest += 1
    }

    /// Fetches one account's folder, or the same kind of folder from every account at once.
    func loadFolder(for place: Place) async {
        let revision = mutationRevision
        func canReplaceFolder() -> Bool {
            revision == mutationRevision && pendingChange == nil && committingChanges.isEmpty
        }
        guard canReplaceFolder() else { return }
        isLoadingFolder = true
        defer { if self.place == place { isLoadingFolder = false } }
        if case .waiting(let account) = place {
            // What's saved here shows at once (and is kept for the next visit); then the
            // server's Sent, when it wasn't checked in the last two minutes.
            let saved = await waitingThreads(account, refresh: false)
            if self.place == place, canReplaceFolder() { folder = saved; folderMemory[place] = saved }
            let waiting = await waitingThreads(account)
            if self.place == place, canReplaceFolder() { folder = waiting; folderMemory[place] = waiting }
            return
        }
        var jobs: [(UUID, any MailProvider, Mailbox)] = []
        switch place {
        case .mailbox(let accountID, let mailbox):
            if let account = account(accountID), let provider = try? provider(for: account) {
                jobs.append((accountID, provider, mailbox))
            }
        case .combined(let role):
            for account in accounts {
                guard let mailbox = combinedMailbox(role, of: account.id), let provider = try? provider(for: account) else { continue }
                jobs.append((account.id, provider, mailbox))
            }
        default:
            return
        }
        // What was downloaded last time shows at once; the server's answer replaces it.
        var saved: [MailThread] = []
        for (accountID, _, mailbox) in jobs {
            saved += await environment.cache.threads(account: accountID, mailbox: mailbox.id, limit: folderLimit, bodies: false).map { Self.tag($0, account: accountID) }
        }
        if !saved.isEmpty, self.place == place, canReplaceFolder() {
            if folder.isEmpty {
                folder = saved.sorted { $0.date > $1.date }
                folderMemory[place] = folder
            } else if saved.count > folder.count {
                // The next page while scrolling: what's saved further down shows at once, after
                // what's on screen, instead of waiting for the server's whole list again.
                let shown = Set(folder.map(\.id))
                let floor = folder.map(\.date).min() ?? .distantFuture
                folder += saved.filter { !shown.contains($0.id) && $0.date <= floor }.sorted { $0.date > $1.date }
                folderMemory[place] = folder
                showOlderMail(in: place)
            }
        }
        let limit = folderLimit
        let answers = await withTaskGroup(of: (UUID, Result<[MailThread], Error>).self) { group in
            for (accountID, provider, mailbox) in jobs {
                group.addTask {
                    do {
                        return (accountID, .success(try await provider.threads(in: mailbox, limit: limit).map { Self.tag($0, account: accountID) }))
                    } catch {
                        return (accountID, .failure(error))
                    }
                }
            }
            var all: [(UUID, Result<[MailThread], Error>)] = []
            for await answer in group { all.append(answer) }
            return all
        }
        let results = answers.map(\.1)
        guard self.place == place, canReplaceFolder() else { return } // the person moved on or changed mail while this loaded
        // Every mailbox answered with fewer than asked for: there's no older mail in this folder.
        let isWhole = results.allSatisfy { result in
            guard let threads = try? result.get() else { return true }
            return threads.count < limit && threads.reduce(0, { $0 + $1.messages.count }) < limit
        }
        if isWhole { reachedOldest.insert(nil) } else { reachedOldest.remove(nil) }
        // A mailbox that couldn't be reached keeps what was saved for it.
        let unreachable = Set(answers.compactMap { answer -> UUID? in if case .failure = answer.1 { answer.0 } else { nil } })
        let fresh = (results.flatMap { (try? $0.get()) ?? [] } + saved.filter { unreachable.contains($0.accountID ?? UUID()) })
            .sorted { $0.date > $1.date }
        // New conversations slide in at the top; the rest stay where they are.
        if fresh.map(\.id) != folder.map(\.id) || fresh != folder {
            withAnimation(reduceMotion || folder.isEmpty ? nil : .easeOut(duration: 0.25)) { folder = fresh }
        }
        folderMemory[place] = fresh
        for (accountID, _, mailbox) in jobs {
            let fetched = folder.filter { $0.accountID == accountID && $0.messages.first?.mailboxID == mailbox.id }
            if !fetched.isEmpty {
                await environment.cache.saveThreads(fetched.map { Self.untagged($0) }, account: accountID, mailbox: mailbox.id, limit: limit)
            }
        }
        if let (accountID, error) = answers.lazy.compactMap({ answer -> (UUID, Error)? in
            if case .failure(let error) = answer.1 { (answer.0, error) } else { nil } }).first {
            show(error, account: accountID)
        }
    }

    /// The account's folder of that kind. Archive falls back to all mail, which is how
    /// some providers archive.
    func combinedMailbox(_ role: MailboxRole, of accountID: UUID) -> Mailbox? {
        let boxes = mailboxes[accountID] ?? []
        return boxes.first { $0.role == role } ?? (role == .archive ? boxes.first { $0.role == .all } : nil)
    }

    /// Kinds of folder at least one mailbox has, for the combined sidebar.
    public var combinedRoles: [MailboxRole] {
        Place.combinedRoles.filter { role in accounts.contains { combinedMailbox(role, of: $0.id) != nil } }
    }

    public func select(_ id: MailThread.ID?) {
        guard id != selectedThreadID else { return }
        selectedThreadID = id
        reply = nil
        Task { await loadBodies() }
    }

    /// Moves the selection by one row (j/k).
    public func moveSelection(_ delta: Int) {
        // In the order on screen: sectioned lists (Home, Tabs) differ from the plain order.
        let threads = listSections(visibleThreads)?.flatMap(\.threads) ?? visibleThreads
        guard !threads.isEmpty else { return }
        let index = threads.firstIndex { $0.id == selectedThreadID } ?? -1
        select(threads[min(max(index + delta, 0), threads.count - 1)].id)
        // Stepping down towards the last row brings the next ones in, as scrolling there does.
        if delta > 0, index + delta >= threads.count - 5, canShowMore { listReachedEnd() }
    }

    /// Fetches bodies for the selected thread and marks it read once it's on screen.
    /// One message's text from the server, tried a second time after a moment: a dropped
    /// connection shouldn't leave the message blank until you open it again.
    /// The opened message, tried once more after a moment if the first try fails.
    private func openedBody(of message: MailMessage, from provider: any MailProvider) async -> (body: MessageBody, isComplete: Bool)? {
        if let opened = try? await provider.openedBody(of: message) { return opened }
        try? await Task.sleep(for: .milliseconds(800))
        return try? await provider.openedBody(of: message)
    }

    private func fetchBody(of message: MailMessage, from provider: any MailProvider) async -> MessageBody? {
        if let body = try? await provider.body(of: message) { return body }
        try? await Task.sleep(for: .milliseconds(800))
        return try? await provider.body(of: message)
    }

    func loadBodies() async {
        guard let thread = selectedThread, let account = account(thread.accountID),
              let provider = try? provider(for: account) else { return }
        noteNewsletterOpened(thread)
        // Your replies from Sent are stitched in from saved mail at once; the refresh from the
        // server runs alongside instead of holding up the message.
        let shown = conversation(thread).messages.count
        Task {
            // Neither holds up the message: saved Sent first (quick), then the server's.
            if sentMail[account.id] == nil {
                await loadSavedSentMail(for: account)
                if selectedThreadID == thread.id, conversation(thread).messages.count != shown { await loadBodies() }
            }
            // The server's Sent waits for the first check: at launch it took the connection
            // first, and the inbox waited for a whole download of Sent (10 s on Outlook.com).
            // The check ends by calling this again.
            guard lastUpdated != nil else { return }
            await loadSentMail(for: account)
            // Replies that just came in from Sent need their text too.
            if selectedThreadID == thread.id, conversation(thread).messages.count != shown { await loadBodies() }
        }
        // Resolve the newest message before looking through the rest of a long conversation.
        // Even local cache reads can queue behind disk work; the open message comes first.
        var wanted: [MailMessage] = []
        for (index, message) in conversation(thread).messages.reversed().enumerated() {
            guard selectedThreadID == thread.id, !Task.isCancelled else { return }
            let key = Self.bodyKey(thread.accountID, message.id)
            if let known = bodies[key] {
                // Text that came ahead of its files: shown already, the files still to come.
                if known.isPartial == true { wanted.append(message) }
                continue
            }
            if let body = message.body {
                bodies[key] = body
            } else if let saved = await environment.cache.body(of: message.id, account: account.id) {
                bodies[key] = saved
                if saved.isPartial == true { wanted.append(message) }
            } else if index == 0, let opened = await openedBody(of: message, from: provider) {
                bodies[key] = opened.body
                if opened.isComplete {
                    await environment.cache.saveBody(opened.body, of: message, account: account.id)
                } else {
                    wanted.append(message)
                }
            } else {
                wanted.append(message)
            }
        }
        defer { forgetNote(of: thread.id) }
        // Bounded batches show history progressively and stop obsolete work between batches
        // when another conversation is selected.
        for offset in stride(from: 0, to: wanted.count, by: 8) {
            guard selectedThreadID == thread.id, !Task.isCancelled else { return }
            let batch = Array(wanted[offset..<min(offset + 8, wanted.count)])
            let fetched = (try? await provider.bodies(of: batch)) ?? [:]
            for message in batch {
                let key = Self.bodyKey(thread.accountID, message.id)
                if let body = fetched[message.id] {
                    bodies[key] = body
                    await environment.cache.saveBody(body, of: message, account: account.id)
                } else if selectedThreadID == thread.id, !Task.isCancelled,
                          bodies[key]?.isPartial == true || bodies[key] == nil,
                          let body = await fetchBody(of: message, from: provider) {
                    bodies[key] = body
                    await environment.cache.saveBody(body, of: message, account: account.id)
                }
            }
        }
        guard selectedThreadID == thread.id, !Task.isCancelled else { return }
        readAhead(around: thread)
        noteInvites(in: thread)
        if thread.isUnread, selectedThreadID == thread.id {
            await apply(.markRead, to: [thread], announce: false)
        }
    }

    // MARK: Accounts

    /// Saves the secret, proves the connection works, then keeps the account. `extras`: what
    /// the same provider sign-in also asked for (the calendar…); what was granted of it is kept
    /// beside the mail sign-in and remembered on the account. Nil leaves those alone.
    public func add(_ account: MailAccount, secret: String?, extras: Set<APIAccess>? = nil) async throws {
        var account = account
        let used = Set((accounts + calendarAccounts).map(\.colorIndex))
        account.colorIndex = (0..<12).first { !used.contains($0) } ?? accounts.count
        if let secret {
            let kind: String = switch account.auth {
            case .password: "password"
            case .oauth: "oauth"
            case .token: "token"
            }
            try environment.keychain.save(secret, account: account.id, kind: kind)
            await credentials.forgetPauses(for: account.id)
        }
        do {
            let provider = try ProviderFactory.make(for: account, credentials: credentials, imapSync: environment.imapSync)
            _ = try await provider.mailboxes()
            providers[account.id] = provider
        } catch {
            environment.keychain.deleteAll(account: account.id)
            throw error
        }
        // Your first real mailbox replaces the sample ones, mail and all.
        if account.connection != .sample {
            for sample in accounts where sample.connection == .sample {
                providers[sample.id] = nil
                mailboxes[sample.id] = nil
                shelves[sample.id] = nil
                loadErrors[sample.id] = nil
            }
            inboxesChanged(order: true)
            accounts.removeAll { $0.connection == .sample }
        }
        accounts.append(account)
        saveAccounts()
        if clock != nil { startWatching() }
        go(to: .inbox(account: account.id, split: nil))
        // The same account was here for its calendar only: the new mailbox takes it over.
        let twin = calendarAccounts.first {
            oauthProvider(of: $0) != nil && oauthProvider(of: $0) == oauthProvider(of: account)
                && $0.address.address.lowercased() == account.address.address.lowercased()
        }
        if let twin, extras?.contains(.calendar) != true {
            // Not asked again this time: the calendar's sign-in moves over as it is.
            if let api = environment.keychain.read(account: twin.id, kind: "api") {
                try? environment.keychain.save(api, account: account.id, kind: "api")
                let access = apiAccess[twin.id] ?? []
                apiAccess[account.id] = access.isEmpty ? nil : access
                recordExtras(access, for: account.id)
            }
            removeCalendarAccount(twin.id)
            Task { await refreshCalendar(force: true) }
        } else {
            if let twin { removeCalendarAccount(twin.id) }
            if case .oauth = account.auth, let extras, let secret,
               let tokens = try? JSONDecoder().decode(OAuthTokens.self, from: Data(secret.utf8)) {
                await keepExtras(tokens, asked: extras, for: account)
            }
        }
        // Access is confirmed; the mail itself comes in the background, so adding is quick.
        Task {
            await forgetRemovedAccounts()
            await reload()
            await loadSavedSentMail(for: account)
        }
    }

    public func remove(_ id: UUID) {
        // Shared mailboxes opened with this one's sign-in go with it.
        if let owner = accounts.first(where: { $0.id == id }), owner.sharedMailbox == nil {
            for shared in sharedMailboxes(of: owner) { remove(shared.id) }
        }
        if let provider = providers.removeValue(forKey: id) {
            Task { await provider.disconnect() }
        }
        environment.keychain.deleteAll(account: id)
        watchers.removeValue(forKey: id)?.cancel()
        pushingAccounts.remove(id)
        accounts.removeAll { $0.id == id }
        mailboxes[id] = nil
        shelves[id] = nil
        inboxesChanged(order: true)
        loadErrors[id] = nil
        if accounts.isEmpty {
            accounts = [.sample, .samplePersonal]
            Task { await reload() }
        }
        saveAccounts()
        if place.accountID == id { go(to: .allInboxes) }
    }

    public func trustsPictures(from sender: EmailAddress) -> Bool {
        trustedPictureSenders.contains(sender.address.lowercased())
    }

    public func trustPictures(from sender: EmailAddress) {
        trustedPictureSenders.insert(sender.address.lowercased())
        environment.defaults.set(Array(trustedPictureSenders).sorted(), forKey: "trustedPictureSenders")
    }

    public func toggleCollapsed(_ id: UUID) {
        if collapsedAccounts.contains(id) { collapsedAccounts.remove(id) } else { collapsedAccounts.insert(id) }
    }

    // MARK: Helpers

    func provider(for account: MailAccount) throws -> any MailProvider {
        if let provider = providers[account.id] { return provider }
        // A calendar-only account has no mail to connect to.
        if account.calendarOnly == true { throw MailError.missingCredentials }
        let provider = try ProviderFactory.make(for: account, credentials: credentials, imapSync: environment.imapSync)
        providers[account.id] = provider
        return provider
    }

    public func show(_ error: Error) {
        notice = Notice(text: error.localizedDescription, isError: true)
    }

    /// An error from one mailbox: with more than one, it says which ("Work: Sign-in was refused").
    public func show(_ error: Error, account id: UUID?) {
        guard accounts.count > 1, let account = id.flatMap(account) else { return show(error) }
        let name = account.label.isEmpty ? account.address.address : account.label
        notice = Notice(text: String(localized: "\(name): \(error.localizedDescription)"), isError: true)
    }
}

extension MailboxRole {
    public var title: String {
        switch self {
        case .inbox: String(localized: "Inbox")
        case .sent: String(localized: "Sent")
        case .drafts: String(localized: "Drafts")
        case .archive: String(localized: "Archive")
        case .trash: String(localized: "Trash")
        case .junk: String(localized: "Junk")
        case .all: String(localized: "All mail")
        case .flagged: String(localized: "Starred")
        case .other: String(localized: "Folder")
        }
    }
}

public enum AppAppearance: String, CaseIterable, Sendable {
    case system, light, dark, deepDark, white, developer
    public var title: String {
        switch self {
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        case .deepDark: return String(localized: "Deep dark")
        case .white: return String(localized: "White")
        case .developer: return String(localized: "Developer")
        case .system:
            #if os(macOS)
            return String(localized: "Match the Mac")
            #else
            return String(localized: "Match the system")
            #endif
        }
    }

    /// The light or dark mode this look needs; nil follows the system.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light, .white: .light
        case .dark, .deepDark, .developer: .dark
        }
    }
}

public enum ListLayout: String, CaseIterable, Sendable {
    /// List and reader side by side.
    case panels
    /// The list takes the whole width; a conversation opens over it.
    case wide
    /// Side by side, with tabs above the list for the inbox, unread mail and each label,
    /// and today's meetings.
    case spark
    /// Home first, without the sidebar; a conversation opens over the list.
    case minimal

    public var title: String {
        switch self {
        case .panels: String(localized: "Side by side")
        case .wide: String(localized: "Wide list")
        case .spark: String(localized: "Tabs")
        case .minimal: String(localized: "Minimal")
        }
    }

    /// Whether a conversation opens over the list instead of beside it.
    public var opensOverList: Bool { self != .panels }

    /// Spark and Minimal keep the list in a calm, centred column.
    public var isCalm: Bool { self == .spark || self == .minimal }
}

/// What the kept mailing lists were worked out from.
struct MailingListsKey: Equatable {
    var order: Int
    var history: Int
    var newest: String?
}

/// The model's kept lists (see `Derived`).
@MainActor final class DerivedValues {
    let merged = Derived<[MailThread]>()
    let allInboxes = Derived<[MailThread]>()
    let visible = Derived<MailModel.ListWindow>()
    let placeIndex = Derived<MailModel.PlaceIndex>()
    let selected = Derived<MailThread?>()
    let needingYou = Derived<[MailModel.Needing]>()
    let snoozed = Derived<[MailModel.Located]>()
    let vips = Derived<[MailModel.Located]>()
    let labelled = Derived<[(place: MailModel.Located, labels: [String])]>()
    let unreadByLabel = Derived<[String: Int]>()
    let homeGroups = Derived<[(group: EmailGroup, count: Int)]>()
    let senderCounts = DerivedByKey<UUID, [String: Int]>()
    let noteCandidates = Derived<[(id: String, date: Date)]>()
    let newsletters = Derived<[NewsletterSender]>()
    let homeSummary = Derived<String>()
    var newsletterSave: Task<Void, Never>?
    nonisolated init() {}
}

extension MailModel {
    /// ⌘+ (1), ⌘− (-1) and ⌘0 (0) for the whole app. A step starts from the size on screen,
    /// so the first press from the system's size goes one step from there; ⌘0 follows the
    /// system again.
    public func zoomApp(_ direction: Int) {
        guard direction != 0 else { appScaleOverride = nil; return }
        let current = appScaleOverride ?? Double(Look.scale)
        appScaleOverride = AppScale.clamp(current + Double(direction) * AppScale.step)
    }
}

