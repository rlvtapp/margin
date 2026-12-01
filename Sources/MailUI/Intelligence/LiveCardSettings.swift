import MailCore
import SwiftUI

/// Settings → AI → Calendar cards: how the cards the assistant puts on the calendar are named.
/// Every card carries both names, so changing this shows at once, without asking again.
struct LiveCardSettingsSection: View {
    @AppStorage(LiveCardTitles.key) private var titles = LiveCardTitles.standard

    var body: some View {
        Section {
            Picker(String(localized: "Card titles", table: "Settings"), selection: $titles) {
                Text("What's coming", tableName: "Settings").tag(LiveCardTitles.contents)
                Text("Shop and kind", tableName: "Settings").tag(LiveCardTitles.general)
            }
        } header: {
            Text("Calendar cards", tableName: "Settings")
        } footer: {
            Text("Deliveries, trips and appointments the assistant finds in your mail. “What's coming” names the things themselves, like Photo albums; “Shop and kind” says Amazon delivery.", tableName: "Settings")
        }
    }
}
