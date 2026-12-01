import MailCore
import SwiftUI

/// Onboarding's assistant step: what this device already has, each with a + to add it.
/// Apple's model, when there is one, is already in; Claude Code and Codex use the person's own
/// sign-in on this Mac, so adding them needs no key. Everything else is in Settings → AI.
struct OnboardingAssistants: View {
    let model: MailModel
    /// Found by the onboarding as it opened (`isAvailableHere` runs a shell).
    let found: [AssistantProvider]

    private var shown: [AssistantProvider] {
        (OnDeviceModel.isAvailable ? [.onDevice] : []) + found
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(shown, id: \.self) { provider in row(provider) }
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
    }

    private func isAdded(_ provider: AssistantProvider) -> Bool {
        model.assistantSettings.provider == provider || model.assistantProfiles[provider] != nil
    }

    private func row(_ provider: AssistantProvider) -> some View {
        let added = isAdded(provider)
        let main = model.assistantSettings.provider == provider
        return HStack(spacing: Space.m) {
            ProviderIcon(provider: provider, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: provider.shortName).font(TypeScale.rowStrong).foregroundStyle(Ink.primary)
                Text(verbatim: Self.detail(provider)).font(TypeScale.label).foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.s)
            if added {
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
        case .codex: String(localized: "Your ChatGPT subscription, signed in on this Mac.")
        default: String(localized: "Apple's model, on this device. Mail never leaves it.")
        }
    }
}
