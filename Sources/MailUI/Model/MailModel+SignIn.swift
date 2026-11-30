import Foundation
import MailCore

/// Signing in to a mailbox that's already set up, without removing it: only the sign-in kept in
/// the Keychain is replaced. Saved mail, labels, rules, settings and the mailbox's place in the
/// list all stay as they are.
extension MailModel {
    /// The mailbox signs in on the provider's own page (Google, Microsoft) instead of with a password.
    public func signsInOnTheWeb(_ account: MailAccount) -> Bool {
        if case .oauth = account.auth { true } else { false }
    }

    /// Sample mailboxes have nothing to sign in to.
    public func canSignInAgain(_ account: MailAccount) -> Bool {
        account.connection != .sample
    }

    /// Signing in again is what helps: the provider refused the sign-in, or the mailbox still
    /// waits to move to the connection Margin uses for it now.
    public func needsSignIn(_ id: UUID) -> Bool {
        if loadErrors[id] != nil && signInRefused.contains(id) { return true }
        return account(id).map(movesOnSignIn) ?? false
    }

    /// A Microsoft mailbox set up over IMAP before mail went through Graph. Signing in again
    /// moves it (`signInAgain`); Margin no longer asks for IMAP access, so it can't stay.
    public func movesOnSignIn(_ account: MailAccount) -> Bool {
        guard case .oauth(.microsoft, _) = account.auth, case .imap = account.connection else { return false }
        return true
    }

    /// The first mailbox in view whose sign-in was refused, for the "Sign in again" next to the
    /// status line. Mailboxes of a workspace that isn't showing stay quiet until it is.
    public var accountNeedingSignIn: MailAccount? {
        workspaceAccounts.first { needsSignIn($0.id) && canSignInAgain($0) }
    }

    /// Google and Microsoft: opens the provider's sign-in (`authenticate` is the view's web
    /// authentication session and returns the callback URL) and keeps the new sign-in. The same
    /// page asks for what the account uses beside mail (`extras`, by default what it used
    /// before), so its calendar and contacts come back with the mail and never need a second
    /// sign-in. Leaving one out stops using it.
    public func signInAgain(_ account: MailAccount, extras: Set<APIAccess>? = nil,
                            authenticate: (URL, String) async throws -> URL) async throws {
        guard case .oauth(let provider, let username) = account.auth else { throw MailError.missingCredentials }
        var account = account
        let wanted = account.sharedMailbox == nil ? (extras ?? extrasInUse(account)) : []
        guard let client = environment.oauth.client(for: account, alsoAskingFor: wanted) else {
            throw MailError.missingCredentials
        }
        // Mail goes through Graph now: a mailbox set up over IMAP moves with this sign-in.
        if provider == .microsoft, movesOnSignIn(account) { account.connection = .graph() }
        // A shared mailbox opens with its owner's sign-in, so the owner signs in.
        let request = client.authorizationRequest(loginHint: account.sharedMailbox == nil ? account.address.address : username)
        let callback = try await authenticate(request.url, client.callbackScheme)
        let tokens = try await client.exchange(callback: callback, verifier: request.verifier, state: request.state)
        // Whether it's the right account is proved by the mail server taking the new sign-in for
        // this mailbox (`useSignIn`), not by comparing names: the name a provider signs people in
        // under is often not the mailbox's address (an alias, a work sign-in name on another
        // domain), and turning those away made signing in again fail for good mailboxes.
        try await useSignIn(String(decoding: try JSONEncoder().encode(tokens), as: UTF8.self), for: account, signedInAs: tokens.signedInAs)
        if account.sharedMailbox == nil { await keepExtras(tokens, asked: wanted, for: account) }
    }

    /// What signing in to the account asks for beside mail: what it was set to use, else (for
    /// accounts from before that was kept) what it has been granted.
    public func extrasInUse(_ account: MailAccount) -> Set<APIAccess> {
        account.extras ?? apiAccess[account.id] ?? []
    }

    /// Whether the account's own sign-in can bring its calendar too: Google and Microsoft
    /// mailboxes of the person's own (not a shared one) in a build with a client id.
    public func signInCanIncludeCalendar(_ account: MailAccount) -> Bool {
        account.sharedMailbox == nil && canAskForAccess(account)
    }

    /// After a sign-in that also asked for `asked`: keeps what the provider granted (people can
    /// untick a permission on its page) for the extras, and remembers it on the account so the
    /// next sign-in asks for the same.
    func keepExtras(_ tokens: OAuthTokens, asked: Set<APIAccess>, for account: MailAccount) async {
        guard let provider = oauthProvider(of: account), account.sharedMailbox == nil else { return }
        let had = apiAccess[account.id] ?? []
        let granted = tokens.covers(asked, on: provider)
        try? await credentials.useSignIn(tokens, forAPIs: granted, of: account)
        apiAccess[account.id] = granted.isEmpty ? nil : granted
        recordExtras(granted, for: account.id)
        if had.contains(.calendar), !granted.contains(.calendar) { forgetCalendar(of: account.id) }
        // Read in the background, so the sign-in finishes at once.
        Task {
            if had.contains(.contacts) || granted.contains(.contacts) { await refreshContacts() }
            if granted.contains(.calendar) { await refreshCalendar(force: true) }
        }
    }

    /// Remembers on the account what it uses beside mail.
    func recordExtras(_ extras: Set<APIAccess>, for id: UUID) {
        if let index = accounts.firstIndex(where: { $0.id == id }) {
            guard accounts[index].extras != extras else { return }
            accounts[index].extras = extras
        } else if let index = calendarAccounts.firstIndex(where: { $0.id == id }) {
            guard calendarAccounts[index].extras != extras else { return }
            calendarAccounts[index].extras = extras
        } else { return }
        saveAccounts()
    }

    /// Password and token mailboxes: tries the new password, and keeps it only if it works.
    public func signInAgain(_ account: MailAccount, secret: String) async throws {
        try await useSignIn(secret, for: account)
    }

    /// Swaps the saved sign-in and proves it against the server. `prove` is the check (tests
    /// stand in for the server). When the server refuses the new sign-in (a wrong password,
    /// another account chosen on the provider's page), it's thrown away and the old one put
    /// back. When the server just couldn't be reached, a new password is put back too, but a new
    /// provider sign-in is kept: it's good, and the old one is spent.
    func useSignIn(_ secret: String, for account: MailAccount, signedInAs: String? = nil,
                   prove: ((any MailProvider) async throws -> Void)? = nil) async throws {
        let kind: String = switch account.auth {
        case .password: "password"
        case .oauth: "oauth"
        case .token: "token"
        }
        let previous = environment.keychain.read(account: account.id, kind: kind)
        try environment.keychain.save(secret, account: account.id, kind: kind)
        await credentials.forgetPauses(for: account.id)
        // The open connection was made with the old sign-in.
        if let old = providers.removeValue(forKey: account.id) { await old.disconnect() }
        do {
            let provider = try ProviderFactory.make(for: account, credentials: credentials, imapSync: environment.imapSync)
            if let prove { try await prove(provider) } else { _ = try await provider.mailboxes() }
            providers[account.id] = provider
        } catch {
            let refused = Self.isSignInRefusal(error)
            if refused || !signsInOnTheWeb(account), let previous {
                try? environment.keychain.save(previous, account: account.id, kind: kind)
                await credentials.forgetPauses(for: account.id)
            }
            // Refused, and the provider says someone else signed in: say that, it's the likely cause.
            let mine = Set(([account.address] + (account.aliases ?? [])).map { $0.address.lowercased() })
            if refused, let who = signedInAs, !mine.contains(who.lowercased()) {
                throw MailError.authenticationFailed(String(localized: "You signed in as \(who). Sign in again and choose \(account.address.address)."))
            }
            throw error
        }
        await adoptConnection(of: account)
        loadErrors[account.id] = nil
        unreachable.remove(account.id)
        signInRefused.remove(account.id)
        notice = Notice(text: String(localized: "Signed in to \(account.label) again."), isError: false)
        // Whatever was waiting for new mail did so with the old sign-in: it starts over.
        watchers.removeValue(forKey: account.id)?.cancel()
        Task {
            await reload()
            if clock != nil { startWatching() }
        }
    }

    /// After a sign-in that moved the mailbox to another connection: keeps the new one, and
    /// drops the mail saved through the old one (its ids mean nothing to the new server), which
    /// then loads again. Settings, rules and the mailbox's place in the list stay.
    func adoptConnection(of account: MailAccount) async {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }),
              accounts[index].connection != account.connection else { return }
        accounts[index].connection = account.connection
        saveAccounts()
        mailboxes[account.id] = nil
        shelves[account.id] = nil
        if place.accountID == account.id { go(to: .allInboxes) }
        guard !environment.isPreview else { return }
        await environment.cache.removeAccount(account.id)
        await environment.imapSync?.keepOnly(Set(accounts.map(\.id)).subtracting([account.id]))
    }
}
