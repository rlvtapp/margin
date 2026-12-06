import Foundation
import Security

/// Where providers get the secret for an account: a password, an app password, or a
/// fresh OAuth access token.
public protocol CredentialSource: Sendable {
    func secret(for account: MailAccount) async throws -> String
}

/// Secrets in the system Keychain, one item per account and kind. With Sync with iCloud on,
/// they're iCloud Keychain items, end-to-end encrypted by Apple and on every device signed in to
/// the same Apple Account; otherwise they never leave this device.
public struct Keychain: Sendable {
    public let service: String

    /// Set when Sync with iCloud is on (standard defaults, so every part of the app agrees).
    public static let syncKey = "syncsSecretsWithICloud"

    public init(service: String) { self.service = service }

    var synchronizes: Bool { UserDefaults.standard.bool(forKey: Self.syncKey) }

    public func save(_ value: String, account: UUID, kind: String) throws {
        try save(value, key: "\(account.uuidString).\(kind)")
    }

    public func read(account: UUID, kind: String) -> String? {
        read(key: "\(account.uuidString).\(kind)")
    }

    /// Secrets that belong to the app rather than an account (assistant API keys, the MCP token).
    /// Secrets already read this launch. Each Keychain read of an item can ask for the Mac's
    /// password (when the item was made by another build), so each is read once, then kept.
    private static let memory = Memory()

    final class Memory: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func get(_ key: String) -> String? { lock.withLock { values[key] } }
        func set(_ key: String, _ value: String?) { lock.withLock { values[key] = value } }
    }

    private func memoryKey(_ key: String) -> String { service + "|" + key }

    public func save(_ value: String, key: String) throws {
        let data = Data(value.utf8)
        if synchronizes {
            // iCloud Keychain lives in the data protection keychain. A build that isn't signed
            // for it can't write there; the secret then stays on this device.
            if upsert(key: key, data: data, synchronizable: true) == errSecSuccess {
                deleteCopy(key: key, synchronizable: false)
                Self.memory.set(memoryKey(key), value)
                return
            }
        }
        let status = upsert(key: key, data: data, synchronizable: false)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        if !synchronizes { deleteCopy(key: key, synchronizable: true) }
        Self.memory.set(memoryKey(key), value)
    }

    private func upsert(key: String, data: Data, synchronizable: Bool) -> OSStatus {
        var query = base(key)
        query[kSecAttrSynchronizable as String] = synchronizable
        if synchronizable { query[kSecUseDataProtectionKeychain as String] = true }
        let accessible = synchronizable ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let updates: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessible,
        ]
        let updated = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if updated != errSecItemNotFound { return updated }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessible
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func deleteCopy(key: String, synchronizable: Bool) {
        var query = base(key)
        query[kSecAttrSynchronizable as String] = synchronizable
        if synchronizable { query[kSecUseDataProtectionKeychain as String] = true }
        SecItemDelete(query as CFDictionary)
    }

    public func read(key: String) -> String? {
        if let known = Self.memory.get(memoryKey(key)) { return known }
        let value = readFromKeychain(key: key)
        if let value { Self.memory.set(memoryKey(key), value) }
        return value
    }

    private func readFromKeychain(key: String) -> String? {
        // Synced items first, then ones kept on this device.
        for dataProtection in [true, false] {
            var query = base(key)
            query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
            if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
                return String(data: data, encoding: .utf8)
            }
        }
        return nil
    }

    public func delete(key: String) {
        Self.memory.set(memoryKey(key), nil)
        for dataProtection in [true, false] {
            var query = base(key)
            query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
            if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
            SecItemDelete(query as CFDictionary)
        }
    }

    public func deleteAll(account: UUID) {
        for kind in ["password", "oauth", "token", "api"] {
            delete(key: "\(account.uuidString).\(kind)")
        }
    }

    /// Saves each secret again, so it moves into or out of iCloud Keychain after the switch changed.
    public func resave(keys: [String]) {
        for key in keys {
            if let value = read(key: key) { try? save(value, key: key) }
        }
    }

    private func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }
}

public struct KeychainError: LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? {
        (SecCopyErrorMessageString(status, nil) as String?) ?? String(localized: "Keychain error \(status).")
    }
}

/// The app's credential source: passwords and tokens from the Keychain, OAuth tokens
/// refreshed against the provider when they're about to expire.
public actor KeychainCredentials: CredentialSource {
    private let keychain: Keychain
    private let oauth: OAuthClientRegistry

    public init(keychain: Keychain, oauth: OAuthClientRegistry) {
        self.keychain = keychain
        self.oauth = oauth
        self.now = Date.init
        self.refresh = { client, tokens in try await client.refresh(tokens) }
    }

    private var pushTokens: [UUID: OAuthTokens] = [:]

    // MARK: Refreshing without flooding the provider

    /// Refreshes under way, by account and kind: everyone who needs the same new token waits
    /// for the one request instead of each sending their own.
    private var refreshing: [String: Task<OAuthTokens, Error>] = [:]
    /// Serializes Microsoft token refreshes per account across `oauth`/`push`/`profile`/`api` so
    /// concurrent calls cannot race rotating refresh tokens.
    private var microsoftRefreshActive: Set<UUID> = []
    private var microsoftRefreshWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    /// Refreshes that failed, and until when not to try again. Asking over and over is what
    /// makes Microsoft answer "client request loop" (AADSTS50196) and refuse every sign-in.
    private var paused: [String: (error: Error, until: Date)] = [:]

    private func acquireMicrosoftRefreshLock(for accountID: UUID) async {
        while microsoftRefreshActive.contains(accountID) {
            await withCheckedContinuation { continuation in
                microsoftRefreshWaiters[accountID, default: []].append(continuation)
            }
        }
        microsoftRefreshActive.insert(accountID)
    }

    private func releaseMicrosoftRefreshLock(for accountID: UUID) {
        microsoftRefreshActive.remove(accountID)
        if var queue = microsoftRefreshWaiters[accountID], !queue.isEmpty {
            let next = queue.removeFirst()
            microsoftRefreshWaiters[accountID] = queue.isEmpty ? nil : queue
            next.resume()
        }
    }
    private let refresh: @Sendable (OAuthClient, OAuthTokens) async throws -> OAuthTokens
    private let now: @Sendable () -> Date

    /// For tests: a stand-in for the provider's token endpoint, and a clock.
    init(keychain: Keychain, oauth: OAuthClientRegistry, now: @escaping @Sendable () -> Date = Date.init,
         refresh: @escaping @Sendable (OAuthClient, OAuthTokens) async throws -> OAuthTokens) {
        self.keychain = keychain
        self.oauth = oauth
        self.now = now
        self.refresh = refresh
    }

    /// A new token from the provider: one request however many callers want it at once, and
    /// after a failure, none at all for a while (the same error is given back instead).
    func refreshed(_ tokens: OAuthTokens, key: String, with client: OAuthClient) async throws -> OAuthTokens {
        if let pause = paused[key] {
            if pause.until > now() { throw pause.error }
            paused[key] = nil
        }
        if let running = refreshing[key] { return try await running.value }
        let task = Task { [refresh] in try await refresh(client, tokens) }
        refreshing[key] = task
        do {
            let fresh = try await task.value
            refreshing[key] = nil
            return fresh
        } catch {
            refreshing[key] = nil
            let (shown, wait) = Self.pause(after: error)
            paused[key] = (shown, now().addingTimeInterval(wait))
            throw shown
        }
    }

    /// How long to leave the provider alone after a failed refresh, and what to say meanwhile.
    static func pause(after error: Error) -> (error: Error, seconds: TimeInterval) {
        if error is URLError { return (error, 15) }
        let text = error.localizedDescription
        // Microsoft has seen too many requests: it needs a few quiet minutes to let go.
        if text.contains("AADSTS50196") || text.lowercased().contains("request loop") || text.contains("AADSTS90055") {
            return (MailError.connectionFailed(String(localized: "Microsoft asked Margin to wait a few minutes before signing in again. It will try again by itself.")), 6 * 60)
        }
        // The sign-in itself is no longer good: only signing in again helps, so stop asking.
        if text.contains("invalid_grant") || text.contains("AADSTS7000") || text.contains("AADSTS50173") || text.contains("AADSTS65001") {
            return (error, 15 * 60)
        }
        return (error, 60)
    }

    /// A new sign-in wipes the slate: nothing is paused for that account any more.
    public func forgetPauses(for account: UUID) {
        for key in paused.keys where key.hasPrefix(account.uuidString) { paused[key] = nil }
        pushTokens[account] = nil
    }

    /// After a sign-in that also asked for the account's extras (contacts, the calendar…): the
    /// same sign-in stands for them, so they don't need connecting on their own. Its access token
    /// was handed out for mail, so it's marked used up and the first call redeems one for them.
    /// Nothing granted beside mail: the extras' tokens are forgotten.
    public func useSignIn(_ tokens: OAuthTokens, forAPIs access: Set<APIAccess>, of account: MailAccount) throws {
        guard !access.isEmpty else { removeAPITokens(for: account); return }
        var seed = tokens
        seed.expiresAt = .distantPast
        try saveAPITokens(APITokens(tokens: seed, access: access), for: account)
    }

    /// A token for asking the provider to report new mail: the mail sign-in itself for Google,
    /// and for Microsoft, a Graph token redeemed from the same sign-in.
    public func pushToken(for account: MailAccount) async throws -> String {
        guard case .oauth(let provider, _) = account.auth else { return try await secret(for: account) }
        if provider == .google { return try await secret(for: account) }
        if let cached = pushTokens[account.id], !cached.isExpiring { return cached.accessToken }
        await acquireMicrosoftRefreshLock(for: account.id)
        defer { releaseMicrosoftRefreshLock(for: account.id) }
        if let cached = pushTokens[account.id], !cached.isExpiring { return cached.accessToken }
        guard let stored = keychain.read(account: account.id, kind: "oauth"),
              let tokens = try? JSONDecoder().decode(OAuthTokens.self, from: Data(stored.utf8)),
              var client = oauth.client(for: .microsoft) else { throw MailError.missingCredentials }
        client.scopes = ["https://graph.microsoft.com/Mail.ReadBasic", "offline_access"]
        let fresh = try await refreshed(tokens, key: "\(account.id.uuidString).push", with: client)
        pushTokens[account.id] = fresh
        keepNewestRefreshToken(from: fresh, for: account)
        return fresh.accessToken
    }

    /// Microsoft gives a new refresh token with every token it hands out, whichever service the
    /// token was for, and may stop honouring the older one. The mail sign-in always keeps the
    /// newest, so a token fetched for notifications or the profile can't leave the mailbox
    /// holding a refresh token that no longer works ("scopes … unauthorized or expired").
    private func keepNewestRefreshToken(from fresh: OAuthTokens, for account: MailAccount) {
        guard let newest = fresh.refreshToken,
              let stored = keychain.read(account: account.id, kind: "oauth"),
              var tokens = try? JSONDecoder().decode(OAuthTokens.self, from: Data(stored.utf8)) else { return }
        let old = tokens.refreshToken
        if old != newest {
            tokens.refreshToken = newest
            if let encoded = try? JSONEncoder().encode(tokens) {
                try? keychain.save(String(decoding: encoded, as: UTF8.self), account: account.id, kind: "oauth")
            }
        }
        if let old, newest != old,
           var api = storedAPITokens(account), api.tokens.refreshToken == old {
            api.tokens.refreshToken = newest
            try? saveAPITokens(api, for: account)
        }
    }

    /// The addresses a Microsoft 365 mailbox also receives at (its aliases), from the account's
    /// own profile; empty when Microsoft won't say (personal accounts, or no consent to read it).
    public func microsoftAliases(for account: MailAccount) async -> [String] {
        guard case .oauth(.microsoft, _) = account.auth else { return [] }
        let fresh: OAuthTokens?
        do {
            await acquireMicrosoftRefreshLock(for: account.id)
            defer { releaseMicrosoftRefreshLock(for: account.id) }
            guard let stored = keychain.read(account: account.id, kind: "oauth"),
                  let tokens = try? JSONDecoder().decode(OAuthTokens.self, from: Data(stored.utf8)),
                  var client = oauth.client(for: .microsoft) else { return [] }
            client.scopes = ["https://graph.microsoft.com/User.Read", "offline_access"]
            if let renewed = try? await refreshed(tokens, key: "\(account.id.uuidString).profile", with: client) {
                keepNewestRefreshToken(from: renewed, for: account)
                fresh = renewed
            } else {
                fresh = nil
            }
        }
        guard let fresh else { return [] }
        guard var request = Optional(URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me?$select=proxyAddresses")!)) else { return [] }
        request.setValue("Bearer \(fresh.accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let addresses = object["proxyAddresses"] as? [String] else { return [] }
        // "SMTP:" is the primary address, "smtp:" the others.
        return addresses.filter { $0.hasPrefix("smtp:") }.map { String($0.dropFirst(5)) }
    }

    /// What the account's API tokens were granted for, if any.
    public func apiAccess(for account: MailAccount) -> Set<APIAccess> {
        storedAPITokens(account)?.access ?? []
    }

    public func saveAPITokens(_ tokens: APITokens, for account: MailAccount) throws {
        paused["\(account.id.uuidString).api"] = nil
        try keychain.save(String(decoding: try JSONEncoder().encode(tokens), as: UTF8.self), account: account.id, kind: "api")
    }

    /// Narrows what the account's API tokens are used for (the next refresh asks only for that).
    /// Nothing left: the tokens are forgotten.
    public func setAPIAccess(_ access: Set<APIAccess>, for account: MailAccount) throws {
        guard let stored = storedAPITokens(account) else { return }
        if access.isEmpty { removeAPITokens(for: account); return }
        try saveAPITokens(APITokens(tokens: stored.tokens, access: access), for: account)
    }

    public func removeAPITokens(for account: MailAccount) {
        keychain.delete(key: "\(account.id.uuidString).api")
    }

    /// A fresh access token for the account's contacts, calendar and rooms APIs.
    public func apiToken(for account: MailAccount) async throws -> String {
        guard case .oauth(let provider, _) = account.auth, let initial = storedAPITokens(account) else {
            throw MailError.missingCredentials
        }
        if !initial.tokens.isExpiring { return initial.tokens.accessToken }
        if provider == .microsoft { await acquireMicrosoftRefreshLock(for: account.id) }
        defer { if provider == .microsoft { releaseMicrosoftRefreshLock(for: account.id) } }
        guard let stored = storedAPITokens(account) else { throw MailError.missingCredentials }
        if !stored.tokens.isExpiring { return stored.tokens.accessToken }
        guard let client = oauth.client(for: provider, access: stored.access) else { throw MailError.missingCredentials }
        let key = "\(account.id.uuidString).api"
        let fresh = APITokens(tokens: try await refreshed(stored.tokens, key: key, with: client), access: stored.access)
        // Whoever was waiting for the same refresh got the same tokens: saving once is enough.
        if storedAPITokens(account)?.tokens.accessToken != fresh.tokens.accessToken {
            try keychain.save(String(decoding: try JSONEncoder().encode(fresh), as: UTF8.self), account: account.id, kind: "api")
        }
        // Microsoft hands out a new refresh token with each token; the mail sign-in keeps the
        // newest, as it does for notifications and the profile.
        if provider == .microsoft { keepNewestRefreshToken(from: fresh.tokens, for: account) }
        return fresh.tokens.accessToken
    }

    private func storedAPITokens(_ account: MailAccount) -> APITokens? {
        keychain.read(account: account.id, kind: "api").flatMap { try? JSONDecoder().decode(APITokens.self, from: Data($0.utf8)) }
    }

    public func secret(for account: MailAccount) async throws -> String {
        switch account.auth {
        case .password:
            guard let password = keychain.read(account: account.id, kind: "password") else { throw MailError.missingCredentials }
            return password
        case .token:
            guard let token = keychain.read(account: account.id, kind: "token") else { throw MailError.missingCredentials }
            return token
        case .oauth(let provider, _):
            guard let initialStored = keychain.read(account: account.id, kind: "oauth"),
                  let initialTokens = try? JSONDecoder().decode(OAuthTokens.self, from: Data(initialStored.utf8)) else {
                throw MailError.missingCredentials
            }
            if !initialTokens.isExpiring { return initialTokens.accessToken }
            if provider == .microsoft { await acquireMicrosoftRefreshLock(for: account.id) }
            defer { if provider == .microsoft { releaseMicrosoftRefreshLock(for: account.id) } }
            guard let stored = keychain.read(account: account.id, kind: "oauth"),
                  let tokens = try? JSONDecoder().decode(OAuthTokens.self, from: Data(stored.utf8)) else {
                throw MailError.missingCredentials
            }
            if !tokens.isExpiring { return tokens.accessToken }
            guard let client = oauth.client(for: account) else { throw MailError.missingCredentials }
            let fresh = try await refreshed(tokens, key: "\(account.id.uuidString).oauth", with: client)
            // Whoever was waiting for the same refresh got the same tokens: saving once is enough.
            let saved = keychain.read(account: account.id, kind: "oauth").flatMap { try? JSONDecoder().decode(OAuthTokens.self, from: Data($0.utf8)) }
            if saved?.accessToken != fresh.accessToken {
                try keychain.save(String(decoding: try JSONEncoder().encode(fresh), as: UTF8.self), account: account.id, kind: "oauth")
            }
            // The calendar may run on the same sign-in (`useSignIn(_:forAPIs:of:)`): it gets the
            // newest refresh token too.
            if let old = tokens.refreshToken, let newest = fresh.refreshToken, newest != old,
               var api = storedAPITokens(account), api.tokens.refreshToken == old {
                api.tokens.refreshToken = newest
                try? saveAPITokens(api, for: account)
            }
            return fresh.accessToken
        }
    }
}
