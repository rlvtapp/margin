import MailCore
import SwiftUI

/// In a conversation that a live card came from, the card it made, like an invitation's card:
/// what's coming and on which days, one row per card when an order arrives in parts. A row
/// opens the card itself.
struct LiveCardsInMail: View {
    let model: MailModel
    let thread: MailThread

    var body: some View {
        let cards = model.shownLiveCards.filter { $0.conversations.contains(thread.id) }
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("On your calendar")
                    .font(.system(size: Look.size(11), weight: .medium))
                    .foregroundStyle(Ink.tertiary)
                ForEach(cards) { card in LiveCardMailRow(model: model, card: card) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Fill.one, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.top, 6)
        }
    }
}

private struct LiveCardMailRow: View {
    let model: MailModel
    let card: LiveCard
    @AppStorage(LiveCardTitles.key) private var titles = LiveCardTitles.standard
    @State private var showsCard = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 8) {
            row
            // Track straight from the mail.
            if let track = card.trackingLink, !card.isCollapsed() {
                Button(String(localized: "Track", table: "Calendar")) { openURL(track.url) }
                    .buttonStyle(.plain)
                    .font(TypeScale.label.weight(.semibold))
                    .foregroundStyle(Ink.primary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Fill.two, in: Capsule())
                    .help(track.url.absoluteString)
                    .contextMenu { CopyLinkButton(model: model, url: track.url) }
            }
        }
    }

    private var row: some View {
        Button { showsCard = true } label: {
            HStack(spacing: 10) {
                LiveCardMark(card: card, size: 22, tint: Palette.account(model.account(card.accountID)?.colorIndex ?? 0))
                Text(verbatim: card.shownTitle(titles))
                    .font(TypeScale.rowStrong)
                    .foregroundStyle(card.isCollapsed() ? Ink.secondary : Ink.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: Self.day(card))
                    .font(TypeScale.label.monospacedDigit())
                    .foregroundStyle(Ink.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: Look.size(9.5), weight: .semibold))
                    .foregroundStyle(Ink.tertiary)
                    .accessibilityHidden(true)
            }
            .opacity(card.isCollapsed() ? 0.6 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showsCard, arrowEdge: .bottom) { LiveCardDetail(model: model, card: card) }
        .contextMenu { LiveCardMenu(model: model, card: card) }
    }

    /// "Sat 5 Dec", or "Sat 5 – Mon 7 Dec" for a card over several days.
    static func day(_ card: LiveCard) -> String {
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        let last = card.isAllDay ? card.end.addingTimeInterval(-1) : card.end
        guard !Calendar.current.isDate(card.start, inSameDayAs: last) else { return card.start.formatted(style) }
        return card.start.formatted(style) + " – " + last.formatted(style)
    }
}
