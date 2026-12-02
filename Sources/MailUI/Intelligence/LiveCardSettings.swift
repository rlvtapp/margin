import MailCore
import SwiftUI

/// Settings → AI → Calendar cards: how the cards the assistant puts on the calendar are named,
/// and whether they show the shop's logo.
/// Every card carries both names, so changing this shows at once, without asking again.
struct LiveCardSettingsSection: View {
    let model: MailModel
    @AppStorage(LiveCardTitles.key) private var titles = LiveCardTitles.standard

    var body: some View {
        Section {
            Toggle(String(localized: "Put deliveries and bookings on your calendar", table: "Settings"),
                   isOn: Binding(get: { model.makesLiveCards }, set: { model.makesLiveCards = $0 }))
            Picker(String(localized: "Card titles", table: "Settings"), selection: $titles) {
                Text("What's coming", tableName: "Settings").tag(LiveCardTitles.contents)
                Text("Shop and kind", tableName: "Settings").tag(LiveCardTitles.general)
            }
            .disabled(!model.makesLiveCards)
            Toggle(String(localized: "Show company logos", table: "Settings"), isOn: Bindable(AccountLogos.shared).showsCardLogos)
                .disabled(!model.makesLiveCards)
        } header: {
            Text("Calendar cards", tableName: "Settings")
        } footer: {
            Text("Deliveries, trips and appointments the assistant finds in your mail. “What's coming” names the things themselves, like Photo albums; “Shop and kind” says Amazon delivery.", tableName: "Settings")
        }
    }
}
