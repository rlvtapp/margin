import Foundation

/// What changed in each version of Margin, newest first, shown in Settings → What's New and once
/// after Margin updates (docs/changelog.md). A version is its release date, `2026.11.19`
/// (`CFBundleShortVersionString`); the build number behind it is only for the updater. Each release uses its own Changelog-<version> translation table,
/// so the notes read in the person's language. A release gets a few entries for what people will notice,
/// not every fix.
public struct ChangelogRelease: Identifiable, Sendable {
    public struct Change: Identifiable, Sendable {
        public var id: String { symbol + title }
        /// An SF Symbol for the change.
        public let symbol: String
        /// Which of the account colours its tile uses.
        public let hue: Int
        public let title: String
        public let detail: String
    }

    public var id: String { version }
    /// The version it shipped in, as `year.month.day` (`2026.11.19`); later versions have it too.
    public let version: String
    /// A bugfix release: its notes are in the update window and in Settings → What's New, but
    /// they never open the sheet after the update.
    public var isFix = false
    public let changes: [Change]
}

public enum Changelog {
    /// Newest first. Add a release at the top when tagging a new version.
    public static var releases: [ChangelogRelease] {
        [
            ChangelogRelease(version: "2026.12.13", isFix: true, changes: [
                .init(symbol: "wrench.and.screwdriver", hue: 0,
                      title: String(localized: "Outlook syncs steadily", table: "Changelog-2026.12.13"),
                      detail: String(localized: "Margin no longer quits when Outlook is busy while your mail syncs in the background.", table: "Changelog-2026.12.13")),
                .init(symbol: "shippingbox", hue: 1,
                      title: String(localized: "One card per box", table: "Changelog-2026.12.13"),
                      detail: String(localized: "Orders that arrive in one box, and a parcel with the order it belongs to, now share one card on your calendar.", table: "Changelog-2026.12.13")),
            ]),
            ChangelogRelease(version: "2026.12.6", isFix: true, changes: [
                .init(symbol: "checkmark.circle", hue: 0,
                      title: String(localized: "Tick off what's done", table: "Changelog-2026.12.6"),
                      detail: String(localized: "Mark a delivery or booking done yourself, from its card's header or its last step.", table: "Changelog-2026.12.6")),
                .init(symbol: "envelope.open", hue: 1,
                      title: String(localized: "Newsletters open in full", table: "Changelog-2026.12.6"),
                      detail: String(localized: "Mail from LinkedIn and some newsletters that opened blank now shows in full, with its pictures in shape.", table: "Changelog-2026.12.6")),
                .init(symbol: "calendar", hue: 2,
                      title: String(localized: "Smoother weeks", table: "Changelog-2026.12.6"),
                      detail: String(localized: "Swiping to the next week and back in the calendar no longer stutters.", table: "Changelog-2026.12.6")),
            ]),
            ChangelogRelease(version: "2026.12.3", changes: [
                .init(symbol: "shippingbox", hue: 0,
                      title: String(localized: "Your orders at a glance", table: "Changelog-2026.12.3"),
                      detail: String(localized: "Orders arriving at the same time share one spot on your calendar, each showing how far it has got. Mail from the carrier joins the shop's card.", table: "Changelog-2026.12.3")),
                .init(symbol: "sparkles", hue: 1,
                      title: String(localized: "Ask knows what's coming", table: "Changelog-2026.12.3"),
                      detail: String(localized: "Ask Margin about deliveries, trips and bookings, and it answers from the cards on your calendar.", table: "Changelog-2026.12.3")),
                .init(symbol: "bolt", hue: 2,
                      title: String(localized: "ChatGPT takes actions", table: "Changelog-2026.12.3"),
                      detail: String(localized: "With your ChatGPT subscription, the assistant can now sort your mail and put deliveries on your calendar.", table: "Changelog-2026.12.3")),
                .init(symbol: "envelope.badge", hue: 3,
                      title: String(localized: "Read receipts", table: "Changelog-2026.12.3"),
                      detail: String(localized: "Ask for a read receipt or a delivery report on a message, and see under it when it was delivered or read.", table: "Changelog-2026.12.3")),
                .init(symbol: "building.2", hue: 4,
                      title: String(localized: "Company logos", table: "Changelog-2026.12.3"),
                      detail: String(localized: "Shops and services show their logo next to their mail, also when it reaches you through Hide My Email.", table: "Changelog-2026.12.3")),
                .init(symbol: "checkmark.circle", hue: 5,
                      title: String(localized: "Done stays done", table: "Changelog-2026.12.3"),
                      detail: String(localized: "Mail you mark done in an Outlook mailbox no longer comes back, even when you clear a lot at once.", table: "Changelog-2026.12.3")),
            ]),
            ChangelogRelease(version: "2026.12.2.1", isFix: true, changes: [
                .init(symbol: "arrowshape.turn.up.left", hue: 0,
                      title: String(localized: "Replies keep the conversation", table: "Changelog-2026.12.2.1"),
                      detail: String(localized: "Your reply now carries the message you're answering underneath, so the other person sees what you mean. You can also leave it out.", table: "Changelog-2026.12.2.1")),
                .init(symbol: "shippingbox", hue: 1,
                      title: String(localized: "Deliveries keep moving", table: "Changelog-2026.12.2.1"),
                      detail: String(localized: "Shipping mails with a tracking number now update the right card, from dispatched to delivered.", table: "Changelog-2026.12.2.1")),
                .init(symbol: "paperplane", hue: 2,
                      title: String(localized: "Sent just once", table: "Changelog-2026.12.2.1"),
                      detail: String(localized: "Pressing Send twice no longer sends your message twice.", table: "Changelog-2026.12.2.1")),
            ]),
            ChangelogRelease(version: "2026.12.2", isFix: true, changes: [
                .init(symbol: "shippingbox", hue: 0,
                      title: String(localized: "Each delivery shows once", table: "Changelog-2026.12.2"),
                      detail: String(localized: "A shop's mails about the same order now update one card on your calendar instead of adding another.", table: "Changelog-2026.12.2")),
                .init(symbol: "rectangle.on.rectangle", hue: 1,
                      title: String(localized: "More from each card", table: "Changelog-2026.12.2"),
                      detail: String(localized: "Open a card in its own window, track a package in one click, copy its links and open the products you ordered.", table: "Changelog-2026.12.2")),
            ]),
            ChangelogRelease(version: "2026.12.1", changes: [
                .init(symbol: "shippingbox", hue: 0,
                      title: String(localized: "Deliveries and bookings on your calendar", table: "Changelog-2026.12.1"),
                      detail: String(localized: "Your assistant finds orders, trips and appointments in your mail and puts them on your calendar, with what's coming and the shop's logo.", table: "Changelog-2026.12.1")),
                .init(symbol: "arrow.triangle.2.circlepath", hue: 1,
                      title: String(localized: "Kept up to date", table: "Changelog-2026.12.1"),
                      detail: String(localized: "When the shop sends news, the card moves on: dispatched, out for delivery, delivered. Cancelled orders leave your calendar.", table: "Changelog-2026.12.1")),
                .init(symbol: "sparkles", hue: 2,
                      title: String(localized: "Set up your assistant in one click", table: "Changelog-2026.12.1"),
                      detail: String(localized: "Margin finds Claude Code and Codex on your Mac, so adding your own subscription takes one click.", table: "Changelog-2026.12.1")),
                .init(symbol: "tray.2", hue: 3,
                      title: String(localized: "Sorting catches up", table: "Changelog-2026.12.1"),
                      detail: String(localized: "Mail that arrives while your Mac sleeps is sorted too, not just the last few hours.", table: "Changelog-2026.12.1")),
            ]),
            ChangelogRelease(version: "2026.11.30", isFix: true, changes: [
                .init(symbol: "calendar", hue: 0,
                      title: String(localized: "Calendars stay connected when you sign in again", table: "Changelog-2026.11.30"),
                      detail: String(localized: "Signing in to Gmail or Outlook again asks for mail and calendar on one page, so your calendar no longer goes missing.", table: "Changelog-2026.11.30")),
                .init(symbol: "person.crop.circle", hue: 1,
                      title: String(localized: "Choose what each account brings", table: "Changelog-2026.11.30"),
                      detail: String(localized: "Add an account for its mail, its calendar or both, and change it later in the mailbox's settings.", table: "Changelog-2026.11.30")),
            ]),
            ChangelogRelease(version: "2026.11.29", isFix: true, changes: [
                .init(symbol: "arrow.uturn.backward", hue: 0,
                      title: String(localized: "Undo no longer crashes after sending", table: "Changelog-2026.11.29"),
                      detail: String(localized: "Undoing in the editor after sending a message works as it should, instead of closing Margin.", table: "Changelog-2026.11.29")),
                .init(symbol: "paperclip", hue: 1,
                      title: String(localized: "Smarter forgotten-attachment reminder", table: "Changelog-2026.11.29"),
                      detail: String(localized: "The reminder only looks at what you wrote, not your signature or quoted and forwarded mail.", table: "Changelog-2026.11.29")),
            ]),
            ChangelogRelease(version: "2026.11.24", isFix: true, changes: [
                .init(symbol: "calendar", hue: 0,
                      title: String(localized: "Gmail calendars connect again", table: "Changelog-2026.11.24"),
                      detail: String(localized: "Connecting a Gmail calendar works again, and every calendar on the account shows, not just the main one.", table: "Changelog-2026.11.24")),
            ]),
            ChangelogRelease(version: "2026.11.22", changes: [
                .init(symbol: "macwindow", hue: 0,
                      title: String(localized: "Opens while AI apps are connected", table: "Changelog-2026.11.22"),
                      detail: String(localized: "Margin opens from the Dock as usual while Codex, Claude or another AI app uses it, with no extra icon bouncing in the Dock.", table: "Changelog-2026.11.22")),
                .init(symbol: "moon", hue: 1,
                      title: String(localized: "Your choice when Margin is closed", table: "Changelog-2026.11.22"),
                      detail: String(localized: "Settings → AI Apps → Answer while Margin is closed: turn it off and AI apps ask you to open Margin instead.", table: "Changelog-2026.11.22")),
                .init(symbol: "arrow.down.to.line", hue: 2,
                      title: String(localized: "Faster at the bottom of the list", table: "Changelog-2026.11.22"),
                      detail: String(localized: "Older mail loads before you reach the end, straight from what's saved on your Mac.", table: "Changelog-2026.11.22")),
            ]),
            ChangelogRelease(version: "2026.11.21.1", changes: [
                .init(symbol: "textformat.size", hue: 0,
                      title: String(localized: "All of Margin, bigger or smaller", table: "Changelog-2026.11.21.1"),
                      detail: String(localized: "Margin follows your Mac's text size, and ⌘+ and ⌘− make everything bigger or smaller. Email text has ⌥⌘+ and ⌥⌘−.", table: "Changelog-2026.11.21.1")),
                .init(symbol: "at", hue: 1,
                      title: String(localized: "Sends from the address you pick", table: "Changelog-2026.11.21.1"),
                      detail: String(localized: "Mail from an Outlook address goes out from that address, not another one on the same account.", table: "Changelog-2026.11.21.1")),
                .init(symbol: "sparkles", hue: 2,
                      title: String(localized: "AI apps while Margin is closed", table: "Changelog-2026.11.21.1"),
                      detail: String(localized: "AI apps can read your mail and calendar and change events without Margin open. Nothing runs until they ask.", table: "Changelog-2026.11.21.1")),
                .init(symbol: "envelope", hue: 3,
                      title: String(localized: "Feedback and crash reports", table: "Changelog-2026.11.21.1"),
                      detail: String(localized: "Send feedback from Help or Settings, and after a crash, review a report before it's sent.", table: "Changelog-2026.11.21.1")),
                .init(symbol: "clock", hue: 4,
                      title: String(localized: "Meeting times from Outlook", table: "Changelog-2026.11.21.1"),
                      detail: String(localized: "Invitations from Outlook and Exchange show at the right hour, whatever time zone they were sent from.", table: "Changelog-2026.11.21.1")),
                .init(symbol: "checkmark.shield", hue: 5,
                      title: String(localized: "Never sent twice", table: "Changelog-2026.11.21.1"),
                      detail: String(localized: "If the connection drops just as a message goes out, it isn't sent again: a copy waits in Drafts in case it didn't arrive.", table: "Changelog-2026.11.21.1")),
                .init(symbol: "paintpalette", hue: 6,
                      title: String(localized: "Readable on every accent colour", table: "Changelog-2026.11.21.1"),
                      detail: String(localized: "Text on buttons and events in your accent colour stays easy to read, whichever colour you pick.", table: "Changelog-2026.11.21.1")),
                .init(symbol: "power", hue: 7,
                      title: String(localized: "Stays closed when you quit", table: "Changelog-2026.11.21.1"),
                      detail: String(localized: "Margin no longer opens again by itself after you quit it, and quitting is quicker.", table: "Changelog-2026.11.21.1")),
            ]),
            ChangelogRelease(version: "2026.11.19", changes: [
                .init(symbol: "calendar", hue: 0,
                      title: String(localized: "A full calendar", table: "Changelog-2026.11.19"),
                      detail: String(localized: "Day, Week and Month next to your invitations, with your Mac's calendars and reminders. Make, move and delete events right there.", table: "Changelog-2026.11.19")),
                .init(symbol: "person.2", hue: 1,
                      title: String(localized: "Compare calendars", table: "Changelog-2026.11.19"),
                      detail: String(localized: "See when colleagues are busy or out of office, and when you're all free together.", table: "Changelog-2026.11.19")),
                .init(symbol: "video", hue: 2,
                      title: String(localized: "Video calls and suggested times", table: "Changelog-2026.11.19"),
                      detail: String(localized: "New meetings get a call link, and Margin suggests times that work for everyone.", table: "Changelog-2026.11.19")),
                .init(symbol: "magnifyingglass", hue: 3,
                      title: String(localized: "Better search", table: "Changelog-2026.11.19"),
                      detail: String(localized: "Search by sender, date or attachment, on the server too, and save searches you use often.", table: "Changelog-2026.11.19")),
                .init(symbol: "tag", hue: 4,
                      title: String(localized: "Labels and rules", table: "Changelog-2026.11.19"),
                      detail: String(localized: "Real labels for Gmail, and rules that keep running on your mail server when your Mac is off.", table: "Changelog-2026.11.19")),
                .init(symbol: "paperclip", hue: 5,
                      title: String(localized: "Attachments", table: "Changelog-2026.11.19"),
                      detail: String(localized: "Quick Look and Save All, and a clear note when a file is too big to send.", table: "Changelog-2026.11.19")),
            ]),
        ]
    }

    /// The version running now.
    public static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// The build number: when it was built, `yyyyMMdd.HHmm`, which the updater compares.
    public static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    /// The newest notes a version has: the latest release at or before it.
    public static func release(_ version: String) -> ChangelogRelease? {
        releases.first { !isNewer($0.version, than: version) }
    }

    /// The day a version came out, written out ("19 November 2026"); nil for one that isn't a date.
    public static func date(of version: String) -> String? {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 3, parts[0] > 2000,
              let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return date.formatted(date: .long, time: .omitted)
    }

    /// Whether `version` is later than `other`, comparing numbers part by part (0.10.0 > 0.9.2).
    public static func isNewer(_ version: String, than other: String) -> Bool {
        version.compare(other, options: .numeric) == .orderedDescending
    }
}

extension MailModel {
    static let changelogSeenKey = "changelog.seen"

    /// After an update that brings new notes, they open once. A fresh install gets the welcome
    /// instead, and either way the version is noted as seen.
    func showChangelogIfUpdated(version: String = Changelog.currentVersion) {
        guard !version.isEmpty else { return }
        let seen = environment.defaults.string(forKey: Self.changelogSeenKey)
        environment.defaults.set(version, forKey: Self.changelogSeenKey)
        // Bugfix notes don't open it: only the newest release with news does.
        guard hasOnboarded,
              let notes = Changelog.releases.first(where: { !$0.isFix && !Changelog.isNewer($0.version, than: version) }) else { return }
        // Notes already there at the version seen last were shown then (or weren't news).
        if let seen, !Changelog.isNewer(notes.version, than: seen) { return }
        isShowingWhatsNew = true
    }
}
