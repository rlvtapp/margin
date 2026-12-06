import MailCore
import SwiftUI

// One-off for 2026.12.1 (docs/desk.md, "Setting up after an update"): people who had Margin
// before onboarding asked about an assistant and sorting get the same choices once, so live
// cards can work for them. Remove in a later release, with `isShowingAssistantSetup`,
// `assistantSetupOffered` and `offerAssistantSetupIfNeeded`.

extension MailModel {
    private static let assistantSetupKey = "assistantSetup.offered.2026.12.1"

    /// Offered once; onboarding counts as offered.
    public var assistantSetupOffered: Bool {
        get { environment.defaults.bool(forKey: Self.assistantSetupKey) }
        set { environment.defaults.set(newValue, forKey: Self.assistantSetupKey) }
    }

    /// With AI on, but no assistant beyond Apple's model, or sorting off. Someone who chose
    /// "Just mail" isn't asked.
    var needsAssistantSetup: Bool {
        usesAI && ([.off, .onDevice].contains(assistantSettings.provider) || !sortsNewMail)
    }

    func offerAssistantSetupIfNeeded() {
        guard hasOnboarded, !assistantSetupOffered, needsAssistantSetup else { return }
        assistantSetupOffered = true
        isShowingAssistantSetup = true
    }
}

/// The onboarding's assistant step as a sheet: what this Mac has, each a + away, then sorting.
struct AssistantSetupSheet: View {
    let model: MailModel
    @Environment(\.dismiss) private var dismiss
    @State private var found: [AssistantProvider] = []
    /// The choices, applied on Done: Not Now leaves everything as it was. Sorting starts on,
    /// unless the person switched it off before.
    @State private var sorts = true
    @State private var whole = false

    var body: some View {
        #if os(macOS)
        content.frame(width: 460)
        #else
        ScrollView { content }.frame(maxWidth: .infinity)
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Image(systemName: "shippingbox")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Deliveries and bookings on your calendar").font(.title2.weight(.semibold)).foregroundStyle(Ink.primary)
                Text("Your assistant can now find orders, trips and appointments in your mail and keep them on your calendar. It needs an assistant, and sorting on.")
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            OnboardingAssistants(model: model, found: found)
            if model.isAssistantOn {
                Toggle(isOn: $sorts) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sort new mail as it arrives").foregroundStyle(Ink.primary)
                        Text("Your assistant puts new mail in Home's groups, like Orders and Travel, which is also how deliveries and bookings reach your calendar.")
                            .font(.caption).foregroundStyle(Ink.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                if sorts {
                    ChoiceList(options: [false, true],
                               selection: $whole,
                               symbol: { $0 ? "tray.full" : "calendar" },
                               title: { $0 ? String(localized: "My whole inbox") : String(localized: "From yesterday on") },
                               detail: { $0 ? String(localized: "Goes through everything already there, once. With a lot of mail, that's a lot of your assistant's use.")
                                            : String(localized: "Mail from the last day, then everything new, even what arrives while you're away.") })
                }
            }
            HStack(spacing: Space.s) {
                Spacer()
                Button("Not Now") { dismiss() }.buttonStyle(QuietButtonStyle()).fixedSize()
                Button("Done") {
                    if model.isAssistantOn {
                        model.sortsNewMail = sorts
                        if sorts {
                            model.sortWholeInbox(whole)
                            if whole { model.sortNow() }
                        }
                    }
                    dismiss()
                }
                .buttonStyle(InkButtonStyle())
                .keyboardShortcut(.defaultAction)
                .fixedSize()
            }
        }
        .padding(28)
        .background(Paper.popover)
        .animation(.snappy, value: model.isAssistantOn)
        .animation(.snappy, value: sorts)
        .task {
            // On unless switched off before, as in onboarding.
            sorts = model.sortsNewMail || !model.hasChosenSorting
            #if os(macOS)
            found = await Task.detached { [AssistantProvider.claudeCode, .codex, .antigravity, .grokCLI].filter(\.isAvailableHere) }.value
            await model.refreshCommandLineSignInStates()
            #endif
        }
    }
}
