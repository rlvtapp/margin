import MailCore
import SwiftUI

/// Live cards on the calendar (docs/calendar.md, "Live cards"). On the grid a card is a thin
/// striped bar down the side of its day, so meetings keep their room; clicking it opens the card
/// the assistant built. Its colour is the mailbox the mail came to, like a meeting's.
struct LiveCardBar: View {
    let model: MailModel
    let card: LiveCard
    @AppStorage(LiveCardTitles.key) private var titles = LiveCardTitles.standard
    let height: CGFloat
    @State private var showsCard = false

    static let width: CGFloat = 16

    private var tint: Color { Palette.account(model.account(card.accountID)?.colorIndex ?? 0) }
    private var parcels: Int { card.trackingNumbers.count }

    var body: some View {
        RoundedRectangle(cornerRadius: Self.width / 2, style: .continuous)
            .fill(tint.opacity(card.isCollapsed() ? 0.35 : 0.9))
            .overlay {
                Stripes(spacing: 5).stroke(Paper.panel.opacity(0.22), lineWidth: 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: Self.width / 2, style: .continuous))
            }
            .overlay(alignment: .top) {
                VStack(spacing: 2) {
                    LiveCardMark(card: card, size: Self.width - 3, tint: tint, round: true)
                    // Two parcels on one card (an order's, or two boxes on one van): how many.
                    if parcels > 1 {
                        Text(verbatim: "\(parcels)")
                            .font(.system(size: Look.size(8.5), weight: .bold).monospacedDigit())
                            .foregroundStyle(Paper.panel)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 1.5)
            }
            .frame(width: Self.width, height: max(height, parcels > 1 ? Self.width * 2 + 4 : Self.width + 4))
            .contentShape(Rectangle())
            .onTapGesture { showsCard = true }
            .contextMenu { LiveCardMenu(model: model, card: card) }
            .popover(isPresented: $showsCard, arrowEdge: .trailing) { LiveCardDetail(model: model, card: card) }
            .help(card.shownTitle(titles))
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "\(card.shownTitle(titles)), \(LiveCardDetail.when(card))"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showsCard = true }
    }
}

/// Several cards at the same time (one shop's parcels, or more than fit side by side): one
/// bar with the shop's logo and how many, and the list of them when clicked.
struct LiveCardStackBar: View {
    let model: MailModel
    let cards: [LiveCard]
    let height: CGFloat
    @AppStorage(LiveCardTitles.key) private var titles = LiveCardTitles.standard
    @State private var showsCards = false

    private var tint: Color { Palette.account(model.account(cards.first?.accountID)?.colorIndex ?? 0) }

    var body: some View {
        RoundedRectangle(cornerRadius: LiveCardBar.width / 2, style: .continuous)
            .fill(tint.opacity(cards.allSatisfy { $0.isCollapsed() } ? 0.35 : 0.9))
            .overlay {
                Stripes(spacing: 5).stroke(Paper.panel.opacity(0.22), lineWidth: 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: LiveCardBar.width / 2, style: .continuous))
            }
            .overlay(alignment: .top) {
                VStack(spacing: 2) {
                    if let first = cards.first, Set(cards.map { $0.logoDomain ?? "" }).count == 1 {
                        LiveCardMark(card: first, size: LiveCardBar.width - 3, tint: tint, round: true)
                    }
                    Text(verbatim: "\(cards.count)")
                        .font(.system(size: Look.size(8.5), weight: .bold).monospacedDigit())
                        .foregroundStyle(Paper.panel)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
                .padding(.top, 1.5)
            }
            .frame(width: LiveCardBar.width, height: max(height, LiveCardBar.width * 2 + 4))
            .contentShape(Rectangle())
            .onTapGesture { showsCards = true }
            .popover(isPresented: $showsCards, arrowEdge: .trailing) {
                // They share the day and window the calendar already shows: each says where it is instead.
                ScrollView {
                    VStack(spacing: 0) { ForEach(cards) { LiveCardStateRow(model: model, card: $0) } }.padding(.vertical, 8)
                }
                .frame(width: 300)
                .frame(maxHeight: 420)
            }
            .help(cards.map { $0.shownTitle(titles) }.joined(separator: "\n"))
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: cards.map { $0.shownTitle(titles) }.joined(separator: ", ")))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showsCards = true }
    }
}

/// A card without a time (a parcel "arriving Tuesday"), in the all-day strip.
struct LiveCardChip: View {
    let model: MailModel
    let card: LiveCard
    @AppStorage(LiveCardTitles.key) private var titles = LiveCardTitles.standard
    @State private var showsCard = false

    var body: some View {
        Button { showsCard = true } label: {
            Label { Text(verbatim: card.shownTitle(titles)) } icon: {
                // Done with: a tick instead of the logo, the card faded, out of the way.
                if card.isCollapsed() {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: Look.size(12))).foregroundStyle(Ink.tertiary)
                } else {
                    LiveCardMark(card: card, size: Look.size(14), tint: Ink.primary, plain: true)
                }
            }
                .font(.system(size: Look.size(11.5), weight: card.isCollapsed() ? .medium : .semibold))
                .foregroundStyle(card.isCollapsed() ? Ink.tertiary : Ink.primary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: Look.gap(19), alignment: .leading)
                .background(Palette.account(model.account(card.accountID)?.colorIndex ?? 0).opacity(card.isCollapsed() ? 0.07 : 0.17),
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
    @AppStorage(LiveCardTitles.key) private var titles = LiveCardTitles.standard
    @State private var showsCard = false

    var body: some View {
        HStack(spacing: 12) {
            LiveCardMark(card: card, size: 18, tint: Palette.account(model.account(card.accountID)?.colorIndex ?? 0), plain: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: card.shownTitle(titles)).font(.system(size: Look.size(13), weight: .medium)).foregroundStyle(Ink.primary)
                Text(verbatim: LiveCardDetail.when(card)).font(TypeScale.caption).foregroundStyle(Ink.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .opacity(card.isCollapsed() ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture { showsCard = true }
        .contextMenu { LiveCardMenu(model: model, card: card) }
        .popover(isPresented: $showsCard, arrowEdge: .trailing) { LiveCardDetail(model: model, card: card) }
    }
}

/// One of several cards in the same window: what it is, where it has got to, and its steps as
/// a bar of segments, filled up to the one reached. No day or time: they all share it.
struct LiveCardStateRow: View {
    let model: MailModel
    let card: LiveCard
    @State private var showsCard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: card.shownTitle(.contents))
                    .font(.system(size: Look.size(13), weight: .medium))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let state = card.state {
                    Text(verbatim: state)
                        .font(TypeScale.caption)
                        .foregroundStyle(card.isFinished ? Ink.tertiary : Ink.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            if let progress = card.progress, progress.steps.count > 1 {
                HStack(spacing: 3) {
                    ForEach(progress.steps.indices, id: \.self) { step in
                        Capsule()
                            .fill(step <= progress.current ? Ink.primary : Fill.two)
                            .frame(height: 3)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .opacity(card.isCollapsed() ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture { showsCard = true }
        .contextMenu { LiveCardMenu(model: model, card: card) }
        .popover(isPresented: $showsCard, arrowEdge: .trailing) { LiveCardDetail(model: model, card: card) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

extension LiveCard {
    /// Its steps and the last one reached, from its progress block: the last when it's done,
    /// whoever said so.
    var progress: (steps: [String], current: Int)? {
        for block in blocks {
            if case .progress(let steps, let current) = block { return (steps, isFinished ? steps.count - 1 : current) }
        }
        return nil
    }

    /// Where it has got to, in the card's own words: the step reached, or the header's status.
    var state: String? {
        if let progress, progress.steps.indices.contains(progress.current) { return progress.steps[progress.current] }
        for block in blocks { if case .header(_, let status, _) = block, let status, !status.isEmpty { return status } }
        return nil
    }
}

/// What a card is from: the company's logo when its site has one and cards show logos (the
/// same lookup a mailbox's avatar uses, asked of that domain only and kept on the device),
/// otherwise the card's symbol.
/// `plain` draws the symbol bare, for rows and chips; otherwise it sits on a soft tile.
struct LiveCardMark: View {
    let card: LiveCard
    let size: CGFloat
    let tint: Color
    var round = false
    var plain = false

    var body: some View {
        let shape = round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        Group {
            if let logo = AccountLogos.shared.image(for: card) {
                logo.resizable().scaledToFill()
                    .frame(width: size, height: size)
                    .background(Paper.logo)
                    .clipShape(shape)
                    .overlay(shape.stroke(Line.hairline, lineWidth: 1))
            } else if plain {
                Image(systemName: card.symbol)
                    .font(.system(size: size * 0.68, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: card.symbol)
                    .font(.system(size: size * (round ? 0.62 : 0.4), weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: size, height: size)
                    .background(round ? Paper.panel : tint.opacity(0.14), in: shape)
            }
        }
        .accessibilityHidden(true)
        .task(id: AccountLogos.shared.showsCardLogos ? card.logoDomain : nil) {
            if AccountLogos.shared.showsCardLogos, let domain = card.logoDomain { await AccountLogos.shared.load(domain) }
        }
    }
}

extension LiveCard {
    /// The title on the calendar: what's coming, with the logo beside it saying who. A card
    /// whose company has no logo (none found, or not loaded yet) shows who and what kind instead,
    /// so the shop isn't lost.
    @MainActor func shownTitle(_ style: LiveCardTitles) -> String {
        guard style == .contents, generalTitle != nil else { return title(style) }
        let hasLogo = AccountLogos.shared.image(for: self) != nil
        return title(hasLogo ? .contents : .general)
    }
}

/// What "done" is for a card, as the person ticks it off: a parcel delivered, something
/// collected, anything else (a flight, a table, an appointment) done.
enum LiveCardDone {
    case delivered, collected, done

    var mark: String {
        switch self {
        case .delivered: String(localized: "Mark as Delivered", table: "Calendar")
        case .collected: String(localized: "Mark as Collected", table: "Calendar")
        case .done: String(localized: "Mark as Done", table: "Calendar")
        }
    }

    var unmark: String {
        switch self {
        case .delivered: String(localized: "Mark as Not Delivered", table: "Calendar")
        case .collected: String(localized: "Mark as Not Collected", table: "Calendar")
        case .done: String(localized: "Mark as Not Done", table: "Calendar")
        }
    }

    /// The word for done, when the card has no bar to name it: "Delivered".
    var word: String {
        switch self {
        case .delivered: String(localized: "Delivered", table: "Calendar")
        case .collected: String(localized: "Collected", table: "Calendar")
        case .done: String(localized: "Done", table: "Calendar")
        }
    }
}

extension LiveCard {
    var doneWord: LiveCardDone {
        switch kind.flatMap(LiveCardKind.init(rawValue:)) {
        case .delivery?: .delivered
        case .pickup?: .collected
        case nil where !trackingNumbers.isEmpty || ["shippingbox", "box.truck"].contains(symbol): .delivered
        default: .done
        }
    }
}

struct LiveCardMenu: View {
    let model: MailModel
    let card: LiveCard
    @Environment(\.openURL) private var openURL

    var body: some View {
        // Tracking first: what's most often wanted, without opening the card.
        if let track = card.trackingLink {
            Button(String(localized: "Track Package", table: "Calendar")) { openURL(track.url) }
            Divider()
        }
        Text("Updated \(card.updated.formatted(.relative(presentation: .named)))", tableName: "Calendar")
        Divider()
        if !card.conversations.isEmpty {
            Button(String(localized: "Show Email", table: "Calendar")) { model.openLiveCardMail(card) }
        }
        Button(String(localized: "Details", table: "Calendar")) { model.openLiveCardDetails(card) }
        Divider()
        if !card.isFinished {
            Button(card.doneWord.mark) { model.markLiveCard(card, done: true) }
        } else if model.isLiveCardMarkedByYou(card) {
            Button(card.doneWord.unmark) { model.markLiveCard(card, done: false) }
        }
        // Joined by a guess (the day's only order and parcel from the shop): it can be wrong.
        if card.guessedParcels?.isEmpty == false {
            Button(String(localized: "Unjoin Parcel", table: "Calendar")) { model.unjoinLiveCard(card) }
        } else if model.isLiveCardUnjoinedByYou(card) {
            Button(String(localized: "Join Parcel Again", table: "Calendar")) { model.joinLiveCardAgain(card) }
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
    /// In its own window (`LiveCardPage`): no Details button, and Show Email leaves the window.
    var inWindow = false
    /// Items' pages, by name, found in the card's mail (`LiveCardPictures.productLinks`): those
    /// items open their page.
    var productLinks: [String: URL] = [:]
    @State private var openLists: Set<Int> = []
    /// A ticket's poster, in place of the logo (`MailModel.liveCardPoster`).
    @State private var poster: URL?

    static let width: CGFloat = 340
    private static let maxHeight: CGFloat = 560
    private var current: LiveCard { model.liveCards.first { $0.id == card.id } ?? card }
    private var tint: Color { Palette.account(model.account(current.accountID)?.colorIndex ?? 0) }

    @Environment(\.dismiss) private var dismiss
    /// The card's own height, measured: the popover is exactly that tall, up to `maxHeight`,
    /// past which it scrolls. (Offering a scrolling version as well made every popover take the
    /// taller one, with the card floating in the middle.)
    @State private var contentHeight: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight ?? Self.maxHeight, Self.maxHeight))
            actions
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Self.width)
        .contextMenu { LiveCardMenu(model: model, card: current) }
        .task(id: card.id + card.title) {
            guard !inWindow else { return }
            poster = await model.liveCardPoster(current)
        }
    }

    /// The card's links and its mail, as buttons along the bottom: always in reach, however
    /// long the card. The first link is the one the assistant thought most useful.
    @ViewBuilder
    private var actions: some View {
        let card = current
        // The tracking link leads, whatever order the assistant put them in.
        let track = card.trackingLink
        let links = (track.map { [$0] } ?? []) + card.blocks.compactMap { block -> (label: String, url: URL)? in
            if case .link(let label, let url) = block, url != track?.url { (label, url) } else { nil }
        }
        if !links.isEmpty || !card.conversations.isEmpty || !inWindow {
            VStack(spacing: 8) {
                ForEach(Array(links.enumerated()), id: \.offset) { index, link in
                    Link(destination: link.url) {
                        Self.button(link.label, symbol: "arrow.up.right", primary: index == 0)
                    }
                    .buttonStyle(.plain)
                    .help(link.url.absoluteString)
                    .contextMenu { CopyLinkButton(model: model, url: link.url) }
                }
                HStack(spacing: 8) {
                    if !card.conversations.isEmpty {
                        Button {
                            dismiss()
                            model.openLiveCardMail(card)
                        } label: {
                            Self.button(String(localized: "Show Email", table: "Calendar"), symbol: "envelope", primary: links.isEmpty)
                        }
                        .buttonStyle(.plain)
                    }
                    if !inWindow {
                        Button {
                            dismiss()
                            model.openLiveCardDetails(card)
                        } label: {
                            Self.button(String(localized: "Details", table: "Calendar"), symbol: "rectangle.split.3x1", primary: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .overlay(alignment: .top) { Rectangle().fill(Line.hairline).frame(height: 1) }
        }
    }

    private static func button(_ title: String, symbol: String, primary: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: Look.size(11), weight: .semibold))
                .accessibilityHidden(true)
            Text(verbatim: title).lineLimit(1)
        }
        .font(.system(size: Look.size(13), weight: .medium))
        .foregroundStyle(primary ? Ink.inverse : Ink.primary)
        .frame(maxWidth: .infinity)
        .frame(height: Look.gap(34))
        .background(primary ? Ink.primary : Fill.one, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .contentShape(Rectangle())
    }

    private var content: some View {
        let card = current
        // Links are the buttons at the bottom, not part of the card's flow.
        let blocks = card.blocks.enumerated().filter {
            switch $0.element {
            case .unknown, .link: false
            default: true
            }
        }.reversed().drop { if case .divider = $0.element { true } else { false } }.reversed()
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(blocks, id: \.offset) { index, block in
                self.block(block, index: index, mark: index == blocks.first?.offset ? card : nil)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .frame(width: Self.width, alignment: .leading)
    }

    @ViewBuilder
    private func block(_ block: LiveBlock, index: Int, mark: LiveCard?) -> some View {
        switch block {
        case .header(let title, let status, let subtitle):
            HStack(alignment: .center, spacing: 12) {
                if let mark {
                    if let poster {
                        AsyncImage(url: poster) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            } else {
                                LiveCardMark(card: mark, size: 34, tint: tint)
                            }
                        }
                        .frame(width: 48, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Line.hairline))
                        .accessibilityHidden(true)
                    } else {
                        LiveCardMark(card: mark, size: 34, tint: tint)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    // What it is ("Avengers: Doomsday") over who and what happened, once: the
                    // header doesn't always say it, and the calendar's bar is cut short.
                    if mark != nil, let what = Self.what(current, besides: title, status, subtitle) {
                        Text(verbatim: what)
                            .font(.system(size: Look.size(15), weight: .semibold))
                            .foregroundStyle(Ink.primary)
                    }
                    // "**Amazon** has dispatched your order": who in bold, what happened after it.
                    (Text(verbatim: LiveCardInput.brand(title)).fontWeight(.semibold)
                        + Text(verbatim: status.map { " " + $0 } ?? "").foregroundStyle(Ink.secondary))
                        .font(.system(size: Look.size(13.5)))
                        .foregroundStyle(Ink.primary)
                    if let subtitle { Text(verbatim: subtitle).font(TypeScale.label).foregroundStyle(Ink.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        case .progress(let steps, let reached):
            let card = current
            // Done shows as done, whoever said so: the bar ends on its last step.
            let shown = card.isFinished ? steps.count - 1 : reached
            // Its last step ticks the card off by hand (the carrier said so on WhatsApp), and
            // takes back the person's own tick; what the mail said isn't undone here.
            let toggle: (() -> Void)? = !card.isFinished ? { model.markLiveCard(card, done: true) }
                : model.isLiveCardMarkedByYou(card) ? { model.markLiveCard(card, done: false) } : nil
            let help = card.isFinished ? card.doneWord.unmark : card.doneWord.mark
            LiveProgress(steps: steps, reached: shown, onLastStep: toggle, lastStepHelp: help)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: steps[shown]))
                .accessibilityActions {
                    if let toggle { Button(help, action: toggle) }
                }
        case .row(let row):
            linked(row)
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
            // "Show 1 more" takes the room of the row it hides: four show as four.
            let few = rows.count <= 4 ? rows.count : 3
            VStack(alignment: .leading, spacing: 14) {
                if let title {
                    Text(verbatim: title).font(.system(size: Look.size(11), weight: .medium)).foregroundStyle(Ink.tertiary)
                }
                ForEach(Array(rows.prefix(open ? rows.count : few).enumerated()), id: \.offset) { _, row in linked(row) }
                if rows.count > few {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { if open { openLists.remove(index) } else { openLists.insert(index) } }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: Look.size(9), weight: .bold))
                                .rotationEffect(.degrees(open ? 180 : 0))
                            Text(verbatim: open ? String(localized: "Show fewer", table: "Calendar")
                                                : String(localized: "Show \(rows.count - few) more", table: "Calendar"))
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
        case .link, .unknown:
            // Links are the buttons at the bottom.
            EmptyView()
        }
    }

    /// The card's title for the top of its header, or nil when the header says it already.
    static func what(_ card: LiveCard, besides parts: String?...) -> String? {
        let title = card.title(.contents)
        let plain = LiveCard.normalized(title)
        guard !plain.isEmpty, !parts.compactMap({ $0 }).contains(where: { LiveCard.normalized($0).contains(plain) }) else { return nil }
        return title
    }

    /// A row that opens its product's page when the mail links one.
    @ViewBuilder
    private func linked(_ row: LiveRow) -> some View {
        if let url = productLinks[row.label] {
            Link(destination: url) { Self.row(row, opens: true) }
                .buttonStyle(.plain)
                .help(url.absoluteString)
                .contextMenu { CopyLinkButton(model: model, url: url) }
        } else {
            Self.row(row)
        }
    }

    private static func row(_ row: LiveRow, opens: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: row.label).lineLimit(1).truncationMode(.tail)
                    if opens {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: Look.size(9), weight: .semibold))
                            .foregroundStyle(Ink.tertiary)
                            .accessibilityHidden(true)
                    }
                }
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

/// Stages on a line, a dot each. From three stages on, the names take turns above and below
/// the line, so each has the room of two stages and long ones ("Out for delivery") don't run
/// into each other. The first lines up with the left edge, the last with the right.
struct LiveProgress: View {
    let steps: [String]
    let reached: Int
    /// Tapping the last step (its dot and name): ticks a card off by hand, or back.
    var onLastStep: (() -> Void)? = nil
    var lastStepHelp: String? = nil
    @State private var hoversLast = false

    var body: some View {
        let count = steps.count
        let alternate = count >= 3
        let label = Look.size(15)
        let dot: CGFloat = 7
        let gap: CGFloat = 6
        let lineY = (alternate ? label + gap : 0) + dot / 2
        GeometryReader { proxy in
            let width = proxy.size.width
            let x = { (step: Int) in count > 1 ? width * CGFloat(step) / CGFloat(count - 1) : 0 }
            // Alternating: neighbours on the same side are two stages apart.
            let slot = min(width, (alternate ? 2 : 1) * width / CGFloat(max(count - 1, 1)) - 8)
            ZStack(alignment: .topLeading) {
                // The line runs between the dots, never under them: the colours are see-through,
                // and overlapping would darken where they meet.
                let dotX = { (step: Int) in min(max(x(step), dot / 2), width - dot / 2) }
                ForEach(0..<max(count - 1, 0), id: \.self) { step in
                    let from = dotX(step) + dot / 2 + (step == reached ? 4 : 2)
                    let to = dotX(step + 1) - dot / 2 - (step + 1 == reached ? 4 : 2)
                    Capsule().fill(step < reached ? Ink.primary : Fill.two)
                        .frame(width: max(to - from, 0), height: 2)
                        .position(x: (from + to) / 2, y: lineY)
                }
                ForEach(Array(steps.enumerated()), id: \.offset) { step, name in
                    Circle()
                        .fill(step <= reached ? Ink.primary : Fill.two)
                        .frame(width: dot, height: dot)
                        .overlay {
                            if step == reached || (hoversLast && step == count - 1) {
                                Circle().stroke(Ink.primary.opacity(0.25), lineWidth: 2).frame(width: dot + 5, height: dot + 5)
                            }
                        }
                        .position(x: dotX(step), y: lineY)
                    let edge: Alignment = step == 0 ? .leading : step == count - 1 ? .trailing : .center
                    let centre = step == 0 ? slot / 2 : step == count - 1 ? width - slot / 2
                        : min(max(x(step), slot / 2), width - slot / 2)
                    let above = alternate && step % 2 == 1
                    let invites = hoversLast && step == count - 1
                    Text(verbatim: name)
                        .font(.system(size: Look.size(11.5), weight: step == reached ? .semibold : .regular))
                        .foregroundStyle(step <= reached || invites ? Ink.primary : Ink.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: max(slot, 0), height: label, alignment: edge)
                        .position(x: centre, y: above ? label / 2 : lineY + dot / 2 + gap + label / 2)
                }
                if let onLastStep, count > 1 {
                    // The last step's dot and name, as one target.
                    let height = (alternate ? label + gap : 0) + dot + gap + label
                    Color.clear
                        .frame(width: max(slot, 44), height: height)
                        .contentShape(Rectangle())
                        .position(x: width - max(slot, 44) / 2, y: height / 2)
                        .onTapGesture(perform: onLastStep)
                        .onHover { hoversLast = $0 }
                        .help(lastStepHelp ?? "")
                }
            }
        }
        .frame(height: (alternate ? label + gap : 0) + dot + gap + label)
    }
}

/// "Copy Link" in a card's link's menu: a product, a tracking page.
struct CopyLinkButton: View {
    let model: MailModel
    let url: URL

    var body: some View {
        Button(String(localized: "Copy Link", table: "Calendar")) {
            MailModel.putOnPasteboard(url.absoluteString)
            model.notice = Notice(text: String(localized: "Link copied", table: "Calendar"))
        }
    }
}
