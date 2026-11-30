import Foundation
import MailCore

/// Accounts used for their calendar alone (`MailAccount.calendarOnly`): a Google or Microsoft
/// account whose mail stays elsewhere but whose meetings belong in Margin's calendar. They sign in
/// for the calendar (and contacts, which meetings use) only, never for mail.
extension MailModel {
    /// Saves the mailboxes and the calendar-only accounts together, in the one accounts file
    /// that's synced and backed up.
    func saveAccounts() {
        try? environment.accounts.save(accounts + calendarAccounts)
    }

    /// Every account whose calendar Margin can show: the mailboxes, then calendar-only ones.
    public var calendarSources: [MailAccount] { accounts + calendarAccounts }

    /// What a calendar-only account asks its provider for.
    static let calendarOnlyAccess: Set<APIAccess> = [.calendar, .contacts]

    /// Adds an account for its calendar only. `authenticate` opens the provider's page (the
    /// view's web authentication session) and returns the callback URL. An address that's
    /// already a mailbox here gets its calendar turned on instead of a second account.
    public func addCalendarOnly(provider: OAuthProviderID, address: String, name: String?, providerID: String?,
                                authenticate: (URL, String) async throws -> URL) async throws {
        guard let client = environment.oauth.client(for: provider, access: Self.calendarOnlyAccess) else {
            throw MailError.missingCredentials
        }
        let request = client.authorizationRequest(loginHint: address)
        let callback = try await authenticate(request.url, client.callbackScheme)
        let tokens = try await client.exchange(callback: callback, verifier: request.verifier, state: request.state)
        try await keepCalendarOnly(tokens, provider: provider, address: tokens.signedInAs ?? address.lowercased(),
                                   name: name ?? tokens.signedInName, providerID: providerID)
    }

    /// Keeps a calendar-only sign-in: as its own account, or on the mailbox with that address.
    func keepCalendarOnly(_ tokens: OAuthTokens, provider: OAuthProviderID, address: String, name: String?,
                          providerID: String?) async throws {
        let granted = tokens.covers(Self.calendarOnlyAccess, on: provider)
        guard granted.contains(.calendar) else {
            throw MailError.authenticationFailed(String(localized: "Margin wasn't allowed to see this calendar. Try again and allow the calendar."))
        }
        let matches = { (account: MailAccount) in
            account.sendAddresses.contains { $0.address.lowercased() == address.lowercased() }
                && self.oauthProvider(of: account) == provider
        }
        if let mailbox = accounts.first(where: { matches($0) && $0.sharedMailbox == nil }) {
            let access = extrasInUse(mailbox).union(granted)
            try await credentials.saveAPITokens(APITokens(tokens: tokens, access: access), for: mailbox)
            apiAccess[mailbox.id] = access
            recordExtras(access, for: mailbox.id)
        } else {
            var account = calendarAccounts.first(where: matches) ?? MailAccount(
                label: address, address: EmailAddress(name: name, address: address),
                // Never used for mail; the provider's usual one, so nothing takes it for a sample.
                connection: provider == .microsoft ? .graph() : (ProviderCatalog.preset(id: "google")?.connection ?? .graph()),
                auth: .oauth(provider: provider, username: address), providerID: providerID)
            account.calendarOnly = true
            account.extras = granted
            if !calendarAccounts.contains(where: { $0.id == account.id }) {
                let used = Set((accounts + calendarAccounts).map(\.colorIndex))
                account.colorIndex = (0..<12).first { !used.contains($0) } ?? accounts.count + calendarAccounts.count
                calendarAccounts.append(account)
            }
            try await credentials.saveAPITokens(APITokens(tokens: tokens, access: granted), for: account)
            apiAccess[account.id] = granted
            if let index = calendarAccounts.firstIndex(where: { $0.id == account.id }) { calendarAccounts[index] = account }
            saveAccounts()
        }
        Task {
            await refreshContacts()
            await refreshCalendar(force: true)
        }
    }

    /// Whether a mailbox can drop its mail and keep only its calendar: a person's own Google or
    /// Microsoft mailbox, in a build that can sign in to it.
    public func canKeepOnlyCalendar(_ account: MailAccount) -> Bool {
        account.calendarOnly != true && account.sharedMailbox == nil && account.connection != .sample
            && canAskForAccess(account)
    }

    /// Turns a mailbox into a calendar-only account: its mail leaves Margin (it stays on the
    /// server), its calendar stays, with the same colour and settings. When its calendar isn't
    /// connected yet, `authenticate` first signs in for the calendar alone.
    public func keepOnlyCalendar(_ account: MailAccount, authenticate: (URL, String) async throws -> URL) async throws {
        guard canKeepOnlyCalendar(account) else { return }
        if apiAccess[account.id]?.contains(.calendar) != true {
            try await requestAccess(Self.calendarOnlyAccess, for: account, authenticate: authenticate)
        }
        guard let access = apiAccess[account.id], access.contains(.calendar) else {
            throw MailError.authenticationFailed(String(localized: "Margin wasn't allowed to see this calendar. Try again and allow the calendar."))
        }
        let id = account.id
        var kept = self.account(id) ?? account
        // Shared mailboxes opened with this one's sign-in were mail; they go.
        for shared in sharedMailboxes(of: kept) { remove(shared.id) }
        // Mail leaves: its connection, its sign-in (the calendar has its own), what's on screen.
        if let provider = providers.removeValue(forKey: id) { Task { await provider.disconnect() } }
        for kind in ["password", "oauth", "token"] { environment.keychain.delete(key: "\(id.uuidString).\(kind)") }
        watchers.removeValue(forKey: id)?.cancel()
        pushingAccounts.remove(id)
        accounts.removeAll { $0.id == id }
        mailboxes[id] = nil
        shelves[id] = nil
        loadErrors[id] = nil
        signInRefused.remove(id)
        inboxesChanged(order: true)
        kept.calendarOnly = true
        kept.extras = access
        calendarAccounts.append(kept)
        if accounts.isEmpty {
            accounts = [.sample, .samplePersonal]
            Task { await reload() }
        }
        saveAccounts()
        if place.accountID == id { go(to: .allInboxes) }
        Task {
            await forgetRemovedAccounts()
            await refreshCalendar(force: true)
        }
    }

    /// Stops showing a mailbox's calendar. What else it was connected for (contacts, rules,
    /// the automatic reply) stays, and so does its mail; the next sign-in leaves the calendar out.
    public func stopUsingCalendar(_ account: MailAccount) async {
        let access = (apiAccess[account.id] ?? []).subtracting([.calendar])
        try? await credentials.setAPIAccess(access, for: account)
        apiAccess[account.id] = access.isEmpty ? nil : access
        recordExtras(extrasInUse(account).subtracting([.calendar]), for: account.id)
        forgetCalendar(of: account.id)
    }

    /// Starts showing a mailbox's calendar: the provider's page asks for it (with contacts,
    /// which meetings use), keeping what was allowed before.
    public func useCalendar(_ account: MailAccount, authenticate: (URL, String) async throws -> URL) async throws {
        try await requestAccess(Self.calendarOnlyAccess, for: account, authenticate: authenticate)
        await refreshCalendar(force: true)
    }

    /// Removes a calendar-only account: its calendar leaves Margin and its sign-in is forgotten.
    public func removeCalendarAccount(_ id: UUID) {
        guard calendarAccounts.contains(where: { $0.id == id }) else { return }
        environment.keychain.deleteAll(account: id)
        calendarAccounts.removeAll { $0.id == id }
        apiAccess[id] = nil
        forgetCalendar(of: id)
        saveAccounts()
        Task { await refreshContacts() }
    }
}
