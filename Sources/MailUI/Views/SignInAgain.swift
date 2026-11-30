import AuthenticationServices
import MailCore
import SwiftUI

/// Signs in to a mailbox again when `account` is set: the provider's own sign-in page for
/// Google and Microsoft, a password prompt for the rest. Nothing else about the mailbox changes.
struct SignInAgain: ViewModifier {
    let model: MailModel
    @Binding var account: MailAccount?
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var asking: MailAccount?
    /// A Google or Microsoft mailbox about to sign in: first, with or without its calendar.
    @State private var choosingCalendar: MailAccount?
    @State private var secret = ""
    @State private var isWorking = false
    /// What went wrong, shown in the window the button was pressed in (the app's own notices
    /// appear in the main window, which Settings covers).
    @State private var problem: String?
    /// Says so when it worked, for windows that don't show the app's notices (Settings).
    var confirms = false
    @State private var confirmed: MailAccount?

    func body(content: Content) -> some View {
        content
            .onChange(of: account?.id) { _, _ in
                guard let wanted = account else { return }
                account = nil
                guard !isWorking else { return }
                if model.signsInOnTheWeb(wanted) {
                    if model.signInCanIncludeCalendar(wanted) {
                        choosingCalendar = wanted
                    } else {
                        Task { await signInOnTheWeb(wanted, extras: nil) }
                    }
                } else {
                    secret = ""
                    asking = wanted
                }
            }
            .alert(Text("Sign in to \(asking?.address.address ?? "") again"),
                   isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { account in
                SecureField(account.auth == .token ? String(localized: "Token") : String(localized: "Password"), text: $secret)
                Button("Cancel", role: .cancel) { secret = "" }
                Button("Sign In") {
                    let typed = secret
                    secret = ""
                    Task { await signIn(account, secret: typed) }
                }
            } message: { _ in
                Text("Your mail and settings stay as they are. If your provider uses app passwords, enter one of those.")
            }
            // Mail and calendar on one page: the account's calendar comes along unless it's left
            // out here, and one that doesn't use it can bring it in.
            .alert(Text("Sign in to \(choosingCalendar?.address.address ?? "") again"),
                   isPresented: Binding(get: { choosingCalendar != nil }, set: { if !$0 { choosingCalendar = nil } }),
                   presenting: choosingCalendar) { account in
                let current = model.extrasInUse(account)
                if current.contains(.calendar) {
                    Button("Sign In") { Task { await signInOnTheWeb(account, extras: current) } }
                    Button("Sign In Without Calendar") {
                        Task { await signInOnTheWeb(account, extras: current.subtracting([.calendar])) }
                    }
                } else {
                    Button("Sign In with Calendar") {
                        Task { await signInOnTheWeb(account, extras: current.union([.calendar, .contacts])) }
                    }
                    Button("Sign In") { Task { await signInOnTheWeb(account, extras: current) } }
                }
                // The other way round: no more mail from this account, only its calendar.
                if model.canKeepOnlyCalendar(account) {
                    Button("Keep Only Calendar") { Task { await keepOnlyCalendar(account) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: { account in
                if model.extrasInUse(account).contains(.calendar) {
                    Text("Your mail and calendar are allowed on the same page. Your mail and settings stay as they are.")
                } else {
                    Text("This mailbox's calendar can come along on the same page. Your mail and settings stay as they are.")
                }
            }
            .alert(Text("Couldn't sign in"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: problem ?? "")
            }
            .alert(Text("Signed in to \(confirmed?.label ?? "") again."),
                   isPresented: Binding(get: { confirmed != nil }, set: { if !$0 { confirmed = nil } })) {
                Button("OK", role: .cancel) {}
            }
    }

    private func signInOnTheWeb(_ account: MailAccount, extras: Set<APIAccess>?) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.signInAgain(account, extras: extras) { url, scheme in
                // A private sign-in with the mailbox's address filled in, so an account already
                // signed in to the browser can't be picked by mistake.
                try await webAuthentication.authenticate(using: url, callbackURLScheme: scheme, preferredBrowserSession: .ephemeral)
            }
            if confirms { confirmed = account }
        } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
            return
        } catch {
            problem = error.localizedDescription
        }
    }

    private func keepOnlyCalendar(_ account: MailAccount) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.keepOnlyCalendar(account) { url, scheme in
                try await webAuthentication.authenticate(using: url, callbackURLScheme: scheme, preferredBrowserSession: .ephemeral)
            }
        } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
            return
        } catch {
            problem = error.localizedDescription
        }
    }

    private func signIn(_ account: MailAccount, secret: String) async {
        guard !secret.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.signInAgain(account, secret: secret)
            if confirms { confirmed = account }
        } catch {
            problem = error.localizedDescription
        }
    }
}

extension View {
    /// Setting `account` signs in to that mailbox again (see `SignInAgain`).
    func signsInAgain(model: MailModel, account: Binding<MailAccount?>, confirms: Bool = false) -> some View {
        modifier(SignInAgain(model: model, account: account, confirms: confirms))
    }
}

/// The line at the foot of the list ("Updated just now"). When a mailbox's sign-in was refused it
/// also carries the way out: Sign in again.
struct StatusLine: View {
    let model: MailModel
    var color: Color = Ink.tertiary
    @Environment(\.mailAccent) private var accent

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 6) {
                Text(model.statusLine(now: context.date))
                    .foregroundStyle(color)
                    .lineLimit(1)
                if let account = model.accountNeedingSignIn {
                    Button("Sign in again") { model.signingInAgain = account }
                        .buttonStyle(.plain)
                        .foregroundStyle(accent)
                        .fixedSize()
                        .tip(Text(verbatim: account.address.address))
                }
            }
            .font(TypeScale.caption)
        }
    }
}
