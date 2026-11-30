import Foundation
import MailCore
import Testing
@testable import MailUI

/// Accounts added for their calendar alone: kept and saved with the mailboxes, but never seen by
/// anything that reads or sends mail.
@MainActor @Suite struct CalendarOnlyAccountTests {
    private func setUp() throws -> (MailModel, MailEnvironment, MailAccount) {
        let environment = MailEnvironment.preview()
        let mailbox = MailAccount(label: "Work", address: EmailAddress(address: "me@work.example"),
                                  connection: .graph(), auth: .oauth(provider: .microsoft, username: "me@work.example"))
        try environment.accounts.save([mailbox])
        return (MailModel(environment: environment), environment, mailbox)
    }

    private func calendarTokens(_ provider: OAuthProviderID = .google) -> OAuthTokens {
        var tokens = OAuthTokens(accessToken: "a", refreshToken: "r", expiresAt: Date())
        tokens.grantedScopes = provider == .google
            ? ["https://www.googleapis.com/auth/calendar.events", "https://www.googleapis.com/auth/contacts.readonly"]
            : ["Calendars.ReadWrite", "Contacts.Read"]
        return tokens
    }

    @Test func aCalendarOnlyAccountStaysOutOfMail() async throws {
        let (model, environment, mailbox) = try setUp()
        try await model.keepCalendarOnly(calendarTokens(), provider: .google, address: "me@gmail.com",
                                         name: nil, providerID: "google")
        #expect(model.accounts.map(\.id) == [mailbox.id])
        let added = try #require(model.calendarAccounts.first)
        #expect(added.calendarOnly == true)
        #expect(added.address.address == "me@gmail.com")
        #expect(added.colorIndex != mailbox.colorIndex)
        #expect(model.apiAccess[added.id] == [.calendar, .contacts])
        #expect(model.calendarSources.map(\.id) == [mailbox.id, added.id])
        #expect(model.account(added.id)?.id == added.id)
        #expect(environment.keychain.read(account: added.id, kind: "api") != nil)
        #expect(environment.keychain.read(account: added.id, kind: "oauth") == nil)
        #expect(throws: MailError.self) { try model.provider(for: added) }
    }

    /// Saved in the same file as the mailboxes, so sync and backups carry it; read back apart.
    @Test func itIsSavedWithTheMailboxesAndReadBackApart() async throws {
        let (model, environment, mailbox) = try setUp()
        try await model.keepCalendarOnly(calendarTokens(), provider: .google, address: "me@gmail.com",
                                         name: nil, providerID: "google")
        #expect(environment.accounts.load().count == 2)
        let again = MailModel(environment: environment)
        #expect(again.accounts.map(\.id) == [mailbox.id])
        #expect(again.calendarAccounts.map(\.address.address) == ["me@gmail.com"])
    }

    /// The address is already a mailbox here: its calendar is turned on, no second account.
    @Test func aMailboxWithTheSameAddressGetsItsCalendarInstead() async throws {
        let (model, _, mailbox) = try setUp()
        try await model.keepCalendarOnly(calendarTokens(.microsoft), provider: .microsoft, address: "ME@work.example",
                                         name: nil, providerID: "microsoft")
        #expect(model.calendarAccounts.isEmpty)
        #expect(model.apiAccess[mailbox.id] == [.calendar, .contacts])
        #expect(model.account(mailbox.id)?.extras == [.calendar, .contacts])
    }

    @Test func aDeclinedCalendarAddsNothing() async throws {
        let (model, _, _) = try setUp()
        var tokens = calendarTokens()
        tokens.grantedScopes = ["https://www.googleapis.com/auth/contacts.readonly"]
        await #expect(throws: MailError.self) {
            try await model.keepCalendarOnly(tokens, provider: .google, address: "me@gmail.com", name: nil, providerID: "google")
        }
        #expect(model.calendarAccounts.isEmpty)
    }

    @Test func removingItForgetsItsSignIn() async throws {
        let (model, environment, mailbox) = try setUp()
        try await model.keepCalendarOnly(calendarTokens(), provider: .google, address: "me@gmail.com",
                                         name: nil, providerID: "google")
        let added = try #require(model.calendarAccounts.first)
        model.removeCalendarAccount(added.id)
        #expect(model.calendarAccounts.isEmpty)
        #expect(model.apiAccess[added.id] == nil)
        #expect(environment.keychain.read(account: added.id, kind: "api") == nil)
        #expect(environment.accounts.load().map(\.id) == [mailbox.id])
    }

    /// Adding the same account as a mailbox later takes the calendar-only one over: one
    /// account, its calendar sign-in kept.
    @Test func addingItAsAMailboxTakesItOver() async throws {
        let (model, environment, _) = try setUp()
        try await model.keepCalendarOnly(calendarTokens(), provider: .google, address: "me@gmail.com",
                                         name: nil, providerID: "google")
        let twin = try #require(model.calendarAccounts.first)
        let mailbox = MailAccount(label: "Personal", address: EmailAddress(address: "me@gmail.com"),
                                  connection: .sample, auth: .oauth(provider: .google, username: "me@gmail.com"))
        try await model.add(mailbox, secret: nil)
        #expect(model.calendarAccounts.isEmpty)
        #expect(model.apiAccess[mailbox.id] == [.calendar, .contacts])
        #expect(model.account(mailbox.id)?.extras == [.calendar, .contacts])
        #expect(environment.keychain.read(account: mailbox.id, kind: "api") != nil)
        #expect(environment.keychain.read(account: twin.id, kind: "api") == nil)
    }

    /// A backup carries it with its calendar sign-in; restoring puts it back apart, and undoing
    /// the restore takes it away again.
    @Test func aBackupCarriesItAndUndoTakesItAway() async throws {
        let (model, environment, _) = try setUp()
        try await model.keepCalendarOnly(calendarTokens(), provider: .google, address: "me@gmail.com",
                                         name: nil, providerID: "google")
        let added = try #require(model.calendarAccounts.first)
        let data = try model.makeBackup(password: "pw", includeSecrets: true)
        model.removeCalendarAccount(added.id)
        _ = try model.restore(data, password: "pw")
        #expect(model.calendarAccounts.map(\.id) == [added.id])
        #expect(!model.accounts.contains { $0.id == added.id })
        #expect(environment.keychain.read(account: added.id, kind: "api") != nil)
        model.undoRestore()
        #expect(model.calendarAccounts.isEmpty)
        #expect(environment.keychain.read(account: added.id, kind: "api") == nil)
    }

    // MARK: Keeping only a mailbox's calendar

    private struct Cancelled: Error {}

    /// A Gmail mailbox in a build that can sign in to Google.
    private func gmailMailbox() throws -> (MailModel, MailEnvironment, MailAccount) {
        var environment = MailEnvironment.preview()
        environment.oauth = OAuthClientRegistry(googleClientID: "123-abc.apps.googleusercontent.com", microsoftClientID: "client")
        let gmail = try #require(ProviderCatalog.preset(id: "google"))
        var mailbox = MailAccount(label: "Personal", address: EmailAddress(address: "me@gmail.com"),
                                  connection: gmail.connection, auth: .oauth(provider: .google, username: "me@gmail.com"),
                                  providerID: "google")
        mailbox.colorIndex = 4
        try environment.accounts.save([mailbox])
        try environment.keychain.save("mail tokens", account: mailbox.id, kind: "oauth")
        return (MailModel(environment: environment), environment, mailbox)
    }

    /// Its calendar is connected already: no sign-in, the mail goes, the calendar stays with
    /// the same id and colour.
    @Test func aMailboxCanKeepOnlyItsCalendar() async throws {
        let (model, environment, mailbox) = try gmailMailbox()
        #expect(model.canKeepOnlyCalendar(mailbox))
        await model.keepExtras(calendarTokens(), asked: [.calendar, .contacts], for: mailbox)
        try await model.keepOnlyCalendar(mailbox) { _, _ in
            Issue.record("A connected calendar needs no sign-in.")
            throw Cancelled()
        }
        #expect(!model.accounts.contains { $0.id == mailbox.id })
        let kept = try #require(model.calendarAccounts.first)
        #expect(kept.id == mailbox.id)
        #expect(kept.calendarOnly == true)
        #expect(kept.colorIndex == 4)
        #expect(model.apiAccess[mailbox.id]?.contains(.calendar) == true)
        #expect(environment.keychain.read(account: mailbox.id, kind: "oauth") == nil)
        #expect(environment.keychain.read(account: mailbox.id, kind: "api") != nil)
        #expect(environment.accounts.load().first { $0.id == mailbox.id }?.calendarOnly == true)
        // The last mailbox went: the sample mail stands in again.
        #expect(model.accounts.allSatisfy { $0.connection == .sample })
    }

    /// Its calendar isn't connected and the sign-in is cancelled: nothing changes.
    @Test func aCancelledSignInLeavesTheMailboxAsItWas() async throws {
        let (model, environment, mailbox) = try gmailMailbox()
        await #expect(throws: Cancelled.self) {
            try await model.keepOnlyCalendar(mailbox) { _, _ in throw Cancelled() }
        }
        #expect(model.accounts.map(\.id) == [mailbox.id])
        #expect(model.calendarAccounts.isEmpty)
        #expect(environment.keychain.read(account: mailbox.id, kind: "oauth") == "mail tokens")
    }

    @Test func onlyOwnProviderMailboxesCanKeepOnlyTheirCalendar() throws {
        let (model, _, mailbox) = try gmailMailbox()
        var shared = mailbox
        shared.connection = .graph(sharedMailbox: "sales@example.com")
        #expect(!model.canKeepOnlyCalendar(shared))
        var password = mailbox
        password.auth = .password(username: "me@gmail.com")
        #expect(!model.canKeepOnlyCalendar(password))
        #expect(!model.canKeepOnlyCalendar(.sample))
    }

    // MARK: The calendar on a mailbox's settings

    /// Turning the calendar off keeps the mail and what else was connected (here, rules).
    @Test func stoppingTheCalendarKeepsTheRest() async throws {
        let (model, environment, mailbox) = try gmailMailbox()
        var tokens = calendarTokens()
        tokens.grantedScopes = (tokens.grantedScopes ?? []) + ["https://www.googleapis.com/auth/gmail.settings.basic"]
        await model.keepExtras(tokens, asked: [.calendar, .contacts, .rules], for: mailbox)
        #expect(model.usesAccountCalendar(mailbox))
        await model.stopUsingCalendar(mailbox)
        #expect(!model.usesAccountCalendar(mailbox))
        #expect(model.apiAccess[mailbox.id] == [.contacts, .rules])
        #expect(model.account(mailbox.id)?.extras == [.contacts, .rules])
        #expect(model.accounts.map(\.id) == [mailbox.id])
        #expect(environment.keychain.read(account: mailbox.id, kind: "api") != nil)
    }

    /// The settings page saves its own copy of the mailbox: it can't undo a calendar turned on
    /// or off while it was open.
    @Test func savingTheMailboxSettingsKeepsItsCalendarChoice() async throws {
        let (model, _, mailbox) = try gmailMailbox()
        let editorCopy = try #require(model.account(mailbox.id))
        await model.keepExtras(calendarTokens(), asked: [.calendar, .contacts], for: mailbox)
        var edited = editorCopy
        edited.label = "Home"
        model.update(edited)
        #expect(model.account(mailbox.id)?.label == "Home")
        #expect(model.account(mailbox.id)?.extras == [.calendar, .contacts])
    }
}
