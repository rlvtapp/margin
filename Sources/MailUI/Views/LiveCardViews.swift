import MailCore
import SwiftUI

/// Live cards on the calendar (docs/calendar.md, "Live cards"). On the grid a card is a thin
/// striped bar down the side of its day, so meetings keep their room; clicking it opens the card
/// the assistant built. Its colour is the mailbox the mail came to, like a meeting's.
struct LiveCardBar: View {
    let model: MailModel
    let card: LiveCard
    let height: CGFloat
    @State private var showsCard = false

    static let width: CGFloat = 16

    private var tint: Color { Palette.account(model.account(card.accountID)?.colorIndex ?? 0) }

    var body: some View {
        RoundedRectangle(cornerRadius: Self.width / 2, style: .continuous)
            .fill(tint.opacity(card.isFinished ? 0.35 : 0.9))
            .overlay {
                Stripes(spacing: 5).stroke(Paper.panel.opacity(0.22), lineWidth: 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: Self.width / 2, style: .continuous))
            }
            .overlay(alignment: .top) {
                Image(systemName: card.symbol)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: Self.width - 3, height: Self.width - 3)
                    .background(Paper.panel, in: Circle())
                    .padding(.top, 1.5)
            }
            .frame(width: Self.width, height: max(height, Self.width + 4))
            .contentShape(Rectangle())
            .onTapGesture { showsCard = true }
            .contextMenu { LiveCardMenu(model: model, card: card) }
            .popover(isPresented: $showsCard, arrowEdge: .trailing) { LiveCardDetail(model: model, card: card) }
            .help(card.title)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "\(card.title), \(LiveCardDetail.when(card))"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showsCard = true }
    }
}

/// A card without a time (a parcel "arriving Tuesday"), in the all-day strip.
struct LiveCardChip: View {
    let model: MailModel
    let card: LiveCard
    @State private var showsCard = false

    var body: some View {
        Button { showsCard = true } label: {
            Label { Text(verbatim: card.title) } icon: { Image(systemName: card.symbol) }
                .font(.system(size: Look.size(11.5), weight: .semibold))
                .foregroundStyle(Ink.primary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: Look.gap(19), alignment: .leading)
                .background(Palette.account(model.account(card.accountID)?.colorIndex ?? 0).opacity(0.17),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { LiveCardMenu(model: model, card: card) }
        .popover(isPresented: $showsCard) { LiveCardDetail(model: model, card: card) }
    }
}

/// A card in the Agenda: its symbol, title and the header's second line.
struct LiveCardRow: View {
    let model: MailModel
    let card: LiveCard
    @State private var showsCard = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: card.symbol)
                .font(.system(size: Look.size(12), weight: .semibold))
                .foregroundStyle(Palette.account(model.account(card.accountID)?.colorIndex ?? 0))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: card.title).font(.system(size: Look.size(13), weight: .medium)).foregroundStyle(Ink.primary)
                Text(verbatim: LiveCardDetail.when(card)).font(TypeScale.caption).foregroundStyle(Ink.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { showsCard = true }
        .contextMenu { LiveCardMenu(model: model, card: card) }
        .popover(isPresented: $showsCard, arrowEdge: .trailing) { LiveCardDetail(model: model, card: card) }
    }
}

struct LiveCardMenu: View {
    let model: MailModel
    let card: LiveCard

    var body: some View {
        Text("Updated \(card.updated.formatted(.relative(presentation: .named)))", tableName: "Calendar")
        Divider()
        if !card.conversations.isEmpty {
            Button(String(localized: "Show Email", table: "Calendar")) { model.openLiveCardMail(card) }
        }
        Button(String(localized: "Remove from Calendar", table: "Calendar"), role: .destructive) { model.removeLiveCard(card) }
    }
}

/// The card itself: the blocks the assistant chose, drawn in Margin's own type and colours.
/// It reads the card from the model each time, so an update while it's open shows at once.
/// Dividers come from the blocks; the space between them is the card's, so every card has the
/// same rhythm whatever the assistant picked. A long card scrolls inside its popover.
struct LiveCardDetail: View {
    let model: MailModel
    let card: LiveCard
    @State private var openLists: Set<Int> = []

    static let width: CGFloat = 340
    private static let maxHeight: CGFloat = 560
    private var current: LiveCard { model.liveCards.first { $0.id == card.id } ?? card }
    private var tint: Color { Palette.account(model.account(current.accountID)?.colorIndex ?? 0) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.frame(height: Self.maxHeight)
        }
        .frame(width: Self.width)
        .contextMenu { LiveCardMenu(model: model, card: current) }
    }

    private var content: some View {
        let card = current
        let blocks = card.blocks.enumerated().filter { if case .unknown = $0.element { false } else { true } }
        return VStack(alignment: .leading, spacing: 20) {
            ForEach(blocks, id: \.offset) { index, block in
                self.block(block, index: index, symbol: index == blocks.first?.offset ? card.symbol : nil)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: Self.width, alignment: .leading)
    }

    @ViewBuilder
    private func block(_ block: LiveBlock, index: Int, symbol: String?) -> some View {
        switch block {
        case .header(let title, let subtitle):
            HStack(alignment: .center, spacing: 12) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: Look.size(13), weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 34, height: 34)
                        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(.system(size: Look.size(13.5), weight: .semibold)).foregroundStyle(Ink.primary)
                    if let subtitle { Text(verbatim: subtitle).font(TypeScale.label).foregroundStyle(Ink.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        case .progress(let steps, let reached):
            VStack(spacing: 10) {
                GeometryReader { proxy in
                    Capsule().fill(Fill.two)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Ink.primary).frame(width: proxy.size.width * CGFloat(reached + 1) / CGFloat(steps.count))
                        }
                }
                .frame(height: 4)
                HStack(spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { step, label in
                        Text(verbatim: label)
                            .font(.system(size: Look.size(11.5), weight: step == reached ? .semibold : .regular))
                            .foregroundStyle(step <= reached ? Ink.primary : Ink.tertiary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, alignment: step == 0 ? .leading : step == steps.count - 1 ? .trailing : .center)
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: steps[reached]))
        case .row(let row):
            Self.row(row)
        case .facts(let rows):
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: row.label).font(.system(size: Look.size(11))).foregroundStyle(Ink.tertiary).lineLimit(1)
                        Text(verbatim: row.value ?? "").font(.system(size: Look.size(15), weight: .semibold).monospacedDigit())
                            .foregroundStyle(Ink.primary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
        case .list(let title, let rows):
            let open = openLists.contains(index)
            VStack(alignment: .leading, spacing: 14) {
                if let title {
                    Text(verbatim: title).font(.system(size: Look.size(11), weight: .medium)).foregroundStyle(Ink.tertiary)
                }
                ForEach(Array(rows.prefix(open ? rows.count : 3).enumerated()), id: \.offset) { _, row in Self.row(row) }
                if rows.count > 3 {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { if open { openLists.remove(index) } else { openLists.insert(index) } }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: Look.size(9), weight: .bold))
                                .rotationEffect(.degrees(open ? 180 : 0))
                            Text(verbatim: open ? String(localized: "Show fewer", table: "Calendar")
                                                : String(localized: "Show \(rows.count - 3) more", table: "Calendar"))
                        }
                        .font(.system(size: Look.size(12), weight: .medium))
                        .foregroundStyle(Ink.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        case .total(let label, let value):
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: label)
                Spacer(minLength: 8)
                Text(verbatim: value).monospacedDigit()
            }
            .font(.system(size: Look.size(13.5), weight: .semibold))
            .foregroundStyle(Ink.primary)
        case .text(let text):
            Text(verbatim: text).font(TypeScale.label).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
        case .divider:
            Rectangle().fill(Line.hairline).frame(height: 1)
        case .link(let label, let url):
            Link(destination: url) {
                HStack(spacing: 6) {
                    Text(verbatim: label).lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: Look.size(9.5), weight: .bold))
                        .foregroundStyle(Ink.tertiary)
                }
                .font(.system(size: Look.size(12.5), weight: .medium))
                .foregroundStyle(Ink.primary)
                .padding(.horizontal, 12)
                .frame(height: Look.gap(34))
                .background(Fill.one, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(url.absoluteString)
        case .unknown:
            EmptyView()
        }
    }

    private static func row(_ row: LiveRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(verbatim: row.label).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if let value = row.value { Text(verbatim: value).monospacedDigit().layoutPriority(1) }
            }
            .font(.system(size: Look.size(13)))
            .foregroundStyle(Ink.primary)
            if let detail = row.detail {
                Text(verbatim: detail).font(.system(size: Look.size(11.5))).foregroundStyle(Ink.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "Monday 30 November · 18:00 – 20:00".
    static func when(_ card: LiveCard) -> String {
        let day = card.start.formatted(.dateTime.weekday(.wide).day().month(.wide))
        if card.isAllDay { return day }
        return day + " · " + card.start.formatted(date: .omitted, time: .shortened) + " – " + card.end.formatted(date: .omitted, time: .shortened)
    }
}
