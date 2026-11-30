import AuthenticationServices
import MailCore
import SwiftUI

/// A mailbox's calendar, on its General settings: whether its meetings show in Margin's
/// Calendar (allowed on the provider's page), and keeping only the calendar, without the mail.
/// Google and Microsoft mailboxes of the person's own.
struct MailboxCalendarSection: View {
    let model: MailModel
    let account: MailAccount
    /// After the mailbox became calendar-only: its mail settings are gone.
    var onKeptOnlyCalendar: () -> Void = {}
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var working = false
    @State private var confirmingKeepOnly = false
    @State private var problem: String?

    private var isOn: Bool { model.usesAccountCalendar(account) }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { isOn }, set: { on in Task { await turn(on) } })) {
                HStack(spacing: Space.s) {
                    Text("Show this mailbox's calendar", tableName: "Settings")
                    if working { ProgressView().controlSize(.small) }
                }
            }
            .disabled(working)
            if isOn, let count = model.accountCalendars[account.id]?.count, count > 0 {
                LabeledContent(String(localized: "Calendars", table: "Settings")) {
                    Text(verbatim: count.formatted())
                }
            }
            if model.canKeepOnlyCalendar(account) {
                Button(String(localized: "Keep Only Calendar…", table: "Settings")) { confirmingKeepOnly = true }
                    .disabled(working)
            }
        } header: {
            Text("Calendar", tableName: "Settings")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(isOn ? "Its meetings show in Margin's Calendar. Signing in again asks for the calendar on the same page as mail."
                          : "Show its meetings in Margin's Calendar. Its provider asks you to allow the calendar.",
                     tableName: "Settings")
                if let problem { Text(verbatim: problem).foregroundStyle(Status.danger) }
            }
        }
        .confirmationDialog(Text("Keep only this account's calendar?", tableName: "Settings"),
                            isPresented: $confirmingKeepOnly) {
            Button(String(localized: "Keep Only Calendar", table: "Settings")) { Task { await keepOnlyCalendar() } }
        } message: {
            Text("Its mail leaves Margin and stays on the server. Its calendar stays in Margin's Calendar.", tableName: "Settings")
        }
    }

    private func signIn(_ url: URL, _ scheme: String) async throws -> URL {
        // A private sign-in with the mailbox's address filled in, so another account signed in
        // to the browser can't be picked by mistake.
        try await webAuthentication.authenticate(using: url, callbackURLScheme: scheme, preferredBrowserSession: .ephemeral)
    }

    private func turn(_ on: Bool) async {
        guard on != isOn, !working else { return }
        working = true
        defer { working = false }
        problem = nil
        do {
            if on { try await model.useCalendar(account, authenticate: signIn) } else { await model.stopUsingCalendar(account) }
        } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
            return
        } catch {
            problem = error.localizedDescription
        }
    }

    private func keepOnlyCalendar() async {
        working = true
        defer { working = false }
        problem = nil
        do {
            try await model.keepOnlyCalendar(account, authenticate: signIn)
            if model.calendarAccounts.contains(where: { $0.id == account.id }) { onKeptOnlyCalendar() }
        } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
            return
        } catch {
            problem = error.localizedDescription
        }
    }
}
