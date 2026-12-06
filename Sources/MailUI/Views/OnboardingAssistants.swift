import MailCore
import SwiftUI

/// Onboarding's assistant step: what this device already has, each with a + to add it.
/// Apple's model, when there is one, is already in; Claude Code and Codex use the person's own
/// sign-in on this Mac, so adding them needs no key. Everything else is in Settings → AI.
struct OnboardingAssistants: View {
    let model: MailModel
    /// Found by the onboarding as it opened (`isAvailableHere` runs a shell).
    let found: [AssistantProvider]
    @State private var signingIn: AssistantProvider?
    @State private var signInTask: Task<Void, Never>?
    @State private var signInError: String?

    private var shown: [AssistantProvider] {
        (OnDeviceModel.isAvailable ? [.onDevice] : []) + found
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(shown, id: \.self) { provider in row(provider) }
            if let signInError {
                Text(verbatim: signInError)
                    .font(TypeScale.label)
                    .foregroundStyle(Status.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            if shown.isEmpty {
                Text("Nothing found on this device. Add an assistant with an API key in Settings → AI whenever you like.")
                    .font(TypeScale.row)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = model.isAssistantOn ? model.assistantSettings.provider.privacyNote : nil {
                Label { Text(verbatim: note) } icon: { Image(systemName: "lock") }
                    .font(TypeScale.label)
                    .foregroundStyle(Ink.tertiary)
                    .padding(.top, 4)
            }
        }
        .onDisappear { signInTask?.cancel() }
    }

    private func isAdded(_ provider: AssistantProvider) -> Bool {
        model.assistantSettings.provider == provider || model.assistantProfiles[provider] != nil
    }

    private func startSignIn(_ provider: AssistantProvider) {
        signInTask?.cancel()
        signInError = nil
        signingIn = provider
        signInTask = Task {
            defer { signingIn = nil }
            do {
                if try await model.signInCommandLineAssistant(provider) {
                    withAnimation(.snappy) { model.addFoundAssistant(provider) }
                }
            } catch is CancellationError {
            } catch {
                signInError = error.localizedDescription
            }
        }
    }

    private func row(_ provider: AssistantProvider) -> some View {
        let added = isAdded(provider)
        let needsSignIn = provider.usesCommandLine && model.cachedSignInState(for: provider) == false
        let main = model.assistantSettings.provider == provider
        return HStack(spacing: Space.m) {
            ProviderIcon(provider: provider, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: provider.shortName).font(TypeScale.rowStrong).foregroundStyle(Ink.primary)
                Text(verbatim: Self.detail(provider)).font(TypeScale.label).foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.s)
            if signingIn == provider {
                HStack(spacing: Space.s) {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { signInTask?.cancel() }
                        .buttonStyle(.borderless)
                        .font(TypeScale.label)
                }
            } else if needsSignIn && provider == .antigravity {
                Text("Sign in via agy in Terminal")
                    .font(TypeScale.caption)
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.trailing)
            } else if needsSignIn {
                Button("Sign In") { startSignIn(provider) }
                    .font(.system(size: Look.size(12), weight: .semibold))
                    .foregroundStyle(Ink.inverse)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Ink.primary, in: Capsule())
                    .buttonStyle(.plain)
            } else if added {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: Look.size(20)))
                    .foregroundStyle(Palette.accent)
                    .accessibilityLabel(Text("Added"))
            } else {
                Button { withAnimation(.snappy) { model.addFoundAssistant(provider) } } label: {
                    Image(systemName: "plus")
                        .font(.system(size: Look.size(13), weight: .semibold))
                        .foregroundStyle(Ink.inverse)
                        .frame(width: 28, height: 28)
                        .background(Ink.primary, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Add \(provider.shortName)"))
            }
        }
        .padding(10)
        .background(main ? Palette.accent.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(main ? Palette.accent.opacity(0.5) : Line.edge))
    }

    static func detail(_ provider: AssistantProvider) -> String {
        switch provider {
        case .claudeCode: String(localized: "Your Claude subscription, signed in on this Mac. Can also put deliveries and bookings on your calendar.")
        case .codex: String(localized: "Your ChatGPT subscription, signed in on this Mac. Can also put deliveries and bookings on your calendar.")
        case .antigravity: String(localized: "Your Google Antigravity CLI (agy), signed in on this Mac. Can also put deliveries and bookings on your calendar.")
        case .grokCLI: String(localized: "Your Grok subscription, signed in on this Mac. Can also put deliveries and bookings on your calendar.")
        default: String(localized: "Apple's model, on this device. Mail never leaves it.")
        }
    }
}
