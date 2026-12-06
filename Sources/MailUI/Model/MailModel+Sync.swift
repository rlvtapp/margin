import Foundation
import MailCore

/// Sync with iCloud: mailboxes, settings, templates, workspaces, labels and sorting through Margin's folder in
/// iCloud Drive, passwords and sign-ins through iCloud Keychain. On by default; where iCloud
/// isn't available (signed out, or a build without a container) everything stays on the device.
extension MailModel {
    /// Settings that stay with each device.
    static let deviceOnlySettings: Set<String> = ["backupSchedule"]

    public var syncsWithICloud: Bool {
        get { _ = contactSettingsRevision; return environment.defaults.object(forKey: "syncsWithICloud") as? Bool ?? true }
        set {
            environment.defaults.set(newValue, forKey: "syncsWithICloud")
            // The Keychain reads this from the standard defaults, the same in every part of the app.
            UserDefaults.standard.set(newValue, forKey: Keychain.syncKey)
            environment.keychain.resave(keys: secretKeys)
            contactSettingsRevision += 1
            if newValue { Task { await syncNow() } } else { syncProblem = nil }
        }
    }

    /// Tells the Keychain whether to sync, and the first time, moves secrets saved before into
    /// iCloud Keychain. Runs at launch.
    func prepareSync() {
        let on = syncsWithICloud
        UserDefaults.standard.set(on, forKey: Keychain.syncKey)
        if on && !environment.defaults.bool(forKey: "syncMovedSecrets") {
            environment.keychain.resave(keys: secretKeys)
            environment.defaults.set(true, forKey: "syncMovedSecrets")
        }
    }

    /// Every secret Margin keeps, so they can move into or out of iCloud Keychain.
    var secretKeys: [String] {
        (accounts + calendarAccounts).flatMap { account in ["password", "oauth", "token", "api"].map { "\(account.id.uuidString).\($0)" } }
            + AssistantProvider.allCases.map(\.keychainKey)
            + cardDAVBooks.map(\.keychainKey)
    }

    /// Merges this device with iCloud Drive and applies what changed elsewhere.
    public func syncNow() async {
        guard syncsWithICloud, !environment.isPreview, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        let folderResult: (folder: URL?, reason: String?) = await Task.detached(priority: .utility) {
            if let folder = CloudSync.folder() { return (folder, nil) }
            return (nil, CloudSync.unavailableReason)
        }.value
        guard let folder = folderResult.folder else {
            syncProblem = folderResult.reason
            return
        }
        syncProblem = nil

        let real = accounts.filter { $0.connection != .sample }
        let syncedAccounts = await sync("mailboxes", in: folder, current: keyed(real, by: \.id.uuidString))
        // Calendar-only accounts in a file of their own: an older Margin on another device
        // doesn't know them and would take them for mailboxes.
        let syncedCalendars = await sync("calendarAccounts", in: folder, current: keyed(calendarAccounts, by: \.id.uuidString))
        applySynced(calendarAccounts: syncedCalendars.values.compactMap { CloudSync.decode(MailAccount.self, from: $0) })
        applySynced(accounts: syncedAccounts.values.compactMap { CloudSync.decode(MailAccount.self, from: $0) })

        let syncedTemplates = await sync("templates", in: folder, current: keyed(templates, by: \.id.uuidString))
        let newTemplates = order(syncedTemplates.values.compactMap { CloudSync.decode(MailTemplate.self, from: $0) }, like: templates)
        if newTemplates != templates { templates = newTemplates; saveTemplates() }

        let syncedWorkspaces = await sync("workspaces", in: folder, current: keyed(workspaces, by: \.id.uuidString))
        let newWorkspaces = order(syncedWorkspaces.values.compactMap { CloudSync.decode(Workspace.self, from: $0) }, like: workspaces)
        if newWorkspaces != workspaces { workspaces = newWorkspaces }

        // Labels, which is where sorting puts conversations, and what sorting already looked at,
        // so a Mac and an iPhone share the work instead of each doing it all.
        let labels = keyed(labelStore.labelsByThread)
        let syncedLabels = await sync("labels", in: folder, current: labels)
        if syncedLabels != labels { labelStore.replaceAll(with: syncedLabels.compactMapValues { CloudSync.decode([String].self, from: $0) }) }
        let checked = keyed(sortingChecked)
        let syncedChecked = await sync("sorting", in: folder, current: checked)
        if syncedChecked != checked { sortingChecked = syncedChecked.compactMapValues { CloudSync.decode(String.self, from: $0) } }

        var settings: [String: Data] = [:]
        for key in Self.backedUpSettings where !Self.deviceOnlySettings.contains(key) {
            if let data = Self.encodeSetting(environment.defaults.object(forKey: key)) { settings[key] = data }
        }
        let syncedSettings = await sync("settings", in: folder, current: settings)
        if syncedSettings != settings {
            for key in Set(settings.keys).union(syncedSettings.keys) where syncedSettings[key] != settings[key] {
                if let data = syncedSettings[key] { Self.applySetting(data, key: key, to: environment.defaults) } else { environment.defaults.removeObject(forKey: key) }
            }
            applyStoredSettings()
        }
        lastSync = Date()
    }

    /// One file: merge, write back off the main actor, remember what was synced, and return the merged items.
    private func sync(_ name: String, in folder: URL, current: [String: Data]) async -> [String: Data] {
        let memoryKey = "sync.\(name)"
        let last = environment.defaults.dictionary(forKey: memoryKey) as? [String: Data] ?? [:]
        let items = await Task.detached(priority: .utility) {
            let remote = CloudSync.read(name, in: folder)
            let merged = CloudSync.merge(current: current, lastSynced: last, remote: remote)
            if merged.remote != remote { CloudSync.write(merged.remote, name: name, in: folder) }
            return merged.items
        }.value
        environment.defaults.set(items, forKey: memoryKey)
        return items
    }

    private func keyed<T: Encodable>(_ values: [String: T]) -> [String: Data] {
        values.compactMapValues { CloudSync.encode($0) }
    }

    private func keyed<T: Encodable>(_ items: [T], by key: (T) -> String) -> [String: Data] {
        var result: [String: Data] = [:]
        for item in items { if let data = CloudSync.encode(item) { result[key(item)] = data } }
        return result
    }

    /// Keeps the local order; items new to this device go at the end.
    private func order<T: Identifiable>(_ items: [T], like current: [T]) -> [T] where T.ID == UUID {
        let position = Dictionary(uniqueKeysWithValues: current.enumerated().map { ($1.id, $0) })
        return items.sorted { (position[$0.id] ?? Int.max, $0.id.uuidString) < (position[$1.id] ?? Int.max, $1.id.uuidString) }
    }

    /// Mailboxes added, changed or removed on another device. Their passwords arrive through
    /// iCloud Keychain.
    /// Calendar-only accounts added, changed or removed on another device. Their sign-ins
    /// arrive through iCloud Keychain.
    private func applySynced(calendarAccounts synced: [MailAccount]) {
        let incoming = synced.filter { $0.calendarOnly == true }.sorted { $0.label < $1.label }
        guard Set(incoming) != Set(calendarAccounts) else { return }
        for gone in calendarAccounts where !incoming.contains(where: { $0.id == gone.id }) {
            apiAccess[gone.id] = nil
            forgetCalendar(of: gone.id)
        }
        calendarAccounts = incoming
        saveAccounts()
        Task {
            await loadAPIAccess()
            await refreshCalendar(force: true)
        }
    }

    private func applySynced(accounts all: [MailAccount]) {
        let synced = all.filter { $0.calendarOnly != true }
        let real = accounts.filter { $0.connection != .sample }
        guard synced != real else { return }
        let incoming = Dictionary(uniqueKeysWithValues: synced.map { ($0.id, $0) })
        for gone in real where incoming[gone.id] == nil {
            if let provider = providers.removeValue(forKey: gone.id) {
                Task { await provider.disconnect() }
            }
            watchers.removeValue(forKey: gone.id)?.cancel()
            pushingAccounts.remove(gone.id)
            accounts.removeAll { $0.id == gone.id }
            mailboxes[gone.id] = nil
            inboxes[gone.id] = nil
            loadErrors[gone.id] = nil
            apiAccess[gone.id] = nil
        }
        for account in synced.sorted(by: { $0.label < $1.label }) {
            if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                guard accounts[index] != account else { continue }
                accounts[index] = account
                if let provider = providers.removeValue(forKey: account.id) {
                    Task { await provider.disconnect() }
                }
            } else {
                accounts.append(account)
            }
        }
        if accounts.contains(where: { $0.connection != .sample }) { accounts.removeAll { $0.connection == .sample } }
        if accounts.isEmpty { accounts = [.sample, .samplePersonal] }
        saveAccounts()
        if clock != nil { startWatching() }
        Task {
            await forgetRemovedAccounts()
            await reload()
        }
    }

    /// A setting as bytes, the same way a backup stores it.
    static func encodeSetting(_ value: Any?) -> Data? {
        guard let value else { return nil }
        if let data = value as? Data { return data }
        guard JSONSerialization.isValidJSONObject([value]) else { return nil }
        return try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys])
    }

    static func applySetting(_ data: Data, key: String, to defaults: UserDefaults) {
        if let wrapped = try? JSONSerialization.jsonObject(with: data) as? [Any], let value = wrapped.first {
            defaults.set(value, forKey: key)
        } else {
            defaults.set(data, forKey: key)
        }
    }
}

extension MailModel {
    /// Clears saved mail, meetings and Sent copies of accounts that are no longer here, such as
    /// the sample accounts shown before the first sign-in, so they never turn up in Home or Ask.
    func forgetRemovedAccounts() async {
        guard !environment.isPreview else { return }
        let current = Set(accounts.map(\.id))
        for id in await environment.cache.savedAccounts() where !current.contains(id) {
            await environment.cache.removeAccount(id)
        }
        await environment.imapSync?.keepOnly(current)
        let entries = calendarEntries.filter { $0.accountID.map(current.contains) ?? true }
        if entries.count != calendarEntries.count { saveCalendar(entries) }
        for id in sentMail.keys where !current.contains(id) { sentMail[id] = nil }
    }
}
