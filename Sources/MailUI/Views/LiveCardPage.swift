import MailCore
import SwiftUI

/// A live card in its own window (docs/calendar.md, "Live cards"): pictures of what's coming on
/// the left, found in the card's mail by their names (`LiveCardPictures`), the card itself in
/// the middle, and on the right every email about it and what changed, mail by mail, from its
/// events. Pictures load only from senders whose pictures the person allows, or when asked.
struct LiveCardPage: View {
    let model: MailModel
    let cardID: String
    @State private var threads: [MailThread] = []
    @State private var pictures: [LiveCardPictures.Picture] = []
    @State private var loadsPictures = false
    @State private var showsOtherMail = false
    @State private var showsHistory = false
    @State private var ownIDs: Set<String> = []
    @State private var productLinks: [String: URL] = [:]
    @Environment(\.dismiss) private var dismiss

    private var card: LiveCard? { model.liveCards.first { $0.id == cardID } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(String(localized: "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(Line.hairline).frame(height: 1) }
            if let card {
                HStack(alignment: .top, spacing: 0) {
                    // Pictures only when the mail has some: no empty column with a logo in it.
                    if !pictures.isEmpty {
                        picturesColumn(card).frame(width: 250)
                        Rectangle().fill(Line.hairline).frame(width: 1)
                    }
                    LiveCardDetail(model: model, card: card, inWindow: true, productLinks: productLinks)
                    Rectangle().fill(Line.hairline).frame(width: 1)
                    mailColumn(card).frame(width: 290)
                }
            } else {
                Text("This card isn't on your calendar anymore.", tableName: "Calendar")
                    .foregroundStyle(Ink.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: (pictures.isEmpty ? 0 : 251) + LiveCardDetail.width + 290 + 1, height: 600)
        .background(Paper.panel)
        .task(id: cardID) { await load() }
    }

    // MARK: Pictures

    private func allowsPictures(_ card: LiveCard) -> Bool {
        loadsPictures || threads.contains { thread in
            let mine = model.myAddresses(for: thread)
            return thread.messages.contains { !mine.contains($0.from.address.lowercased()) && model.trustsPictures(from: $0.from) }
        }
    }

    @ViewBuilder
    private func picturesColumn(_ card: LiveCard) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if pictures.isEmpty {
                    LiveCardMark(card: card, size: 72, tint: Palette.account(model.account(card.accountID)?.colorIndex ?? 0))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                } else {
                    if !allowsPictures(card) {
                        HStack(spacing: 6) {
                            Image(systemName: "eye.slash").font(.system(size: Look.size(11)))
                            Text("Pictures off").lineLimit(1)
                            Text(verbatim: "·").foregroundStyle(Ink.quaternary)
                            Button(String(localized: "Load")) { loadsPictures = true }
                                .buttonStyle(.plain).fontWeight(.medium).foregroundStyle(Ink.primary)
                        }
                        .font(TypeScale.label)
                        .foregroundStyle(Ink.tertiary)
                        .tip("Loading pictures from the web tells \(card.logoDomain ?? card.title) that you opened this.")
                    }
                    ForEach(pictures, id: \.self) { picture in
                        let tile = VStack(alignment: .leading, spacing: 6) {
                            productImage(picture, allowed: allowsPictures(card))
                            Text(verbatim: picture.name)
                                .font(TypeScale.caption)
                                .foregroundStyle(Ink.secondary)
                                .lineLimit(2)
                        }
                        // The picture opens the product, as it does in the mail.
                        if let link = picture.link {
                            Link(destination: link) { tile.contentShape(Rectangle()) }
                                .buttonStyle(.plain)
                                .help(link.absoluteString)
                                .contextMenu { CopyLinkButton(model: model, url: link) }
                        } else {
                            tile
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func productImage(_ picture: LiveCardPictures.Picture, allowed: Bool) -> some View {
        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            .fill(Color.white)
            .frame(height: 170)
            .overlay {
                if allowed {
                    AsyncImage(url: picture.url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit().padding(10)
                        } else {
                            Image(systemName: phase.error == nil ? "photo" : "exclamationmark.triangle").foregroundStyle(.black.opacity(0.25))
                        }
                    }
                } else {
                    Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(.black.opacity(0.2))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Line.hairline))
    }

    // MARK: Mail and history

    private func mailColumn(_ card: LiveCard) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Emails", tableName: "Calendar").font(TypeScale.label.weight(.semibold)).foregroundStyle(Ink.tertiary)
                // This card's own mail first; the rest of its order (other days, the order as a
                // whole) on asking.
                let sorted = threads.sorted { $0.date > $1.date }
                let own = sorted.filter { ownIDs.contains($0.id) }
                let others = sorted.filter { !ownIDs.contains($0.id) }
                ForEach(own.isEmpty || showsOtherMail ? sorted : own) { thread in
                    Button {
                        dismiss()
                        model.showInvitation(threadID: thread.id, title: thread.subject)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(verbatim: thread.latest.from.displayName).font(.system(size: Look.size(12.5), weight: .semibold)).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(thread.date, format: .dateTime.day().month(.abbreviated)).font(TypeScale.caption).foregroundStyle(Ink.tertiary)
                            }
                            Text(verbatim: thread.subject).font(TypeScale.caption).foregroundStyle(Ink.secondary).lineLimit(2)
                        }
                        .foregroundStyle(Ink.primary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Fill.one, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if !own.isEmpty, !others.isEmpty {
                    Button(showsOtherMail ? String(localized: "Show Less", table: "Calendar")
                                          : String(localized: "Show \(others.count) more", table: "Calendar")) {
                        showsOtherMail.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(TypeScale.caption.weight(.medium))
                    .foregroundStyle(Ink.secondary)
                    .padding(.leading, 2)
                }
                let history = model.liveCardHistory(of: card)
                if !history.isEmpty {
                    Button {
                        withAnimation(.snappy) { showsHistory.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text("History", tableName: "Calendar")
                            Image(systemName: "chevron.right")
                                .font(.system(size: Look.size(9), weight: .semibold))
                                .rotationEffect(.degrees(showsHistory ? 90 : 0))
                        }
                        .font(TypeScale.label.weight(.semibold))
                        .foregroundStyle(Ink.tertiary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 14)
                }
                if showsHistory {
                    ForEach(Array(history.enumerated()), id: \.element.id) { index, event in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(event.mailDate, format: .dateTime.day().month(.abbreviated).hour().minute())
                                .font(TypeScale.caption.monospacedDigit()).foregroundStyle(Ink.tertiary)
                                .frame(width: 96, alignment: .leading)
                            Text(verbatim: Self.describe(event, isFirst: !history[..<index].contains { $0.action == .put }))
                                .font(TypeScale.caption).foregroundStyle(Ink.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    /// One line for what an event did: the status it set, and which items a cancellation took off.
    static func describe(_ event: LiveCardEvent, isFirst: Bool = true) -> String {
        let input: [String: MCPValue] = if case .object(let fields) = event.input { fields } else { [:] }
        let removing: [MCPValue] = if case .array(let values)? = input["remove_items"] { values } else { [] }
        let cancelled = removing.compactMap(\.string)
        switch event.action {
        case .put:
            return isFirst ? String(localized: "Added", table: "Calendar") : String(localized: "Made again from its mail", table: "Calendar")
        case .remove:
            return String(localized: "Removed", table: "Calendar")
        case .edit:
            if let done = event.marksDone {
                return done ? String(localized: "You marked it done", table: "Calendar")
                            : String(localized: "You marked it not done", table: "Calendar")
            }
            if !cancelled.isEmpty {
                return String(localized: "Cancelled: \(cancelled.joined(separator: ", "))", table: "Calendar")
            }
            if let status = input["status"]?.string { return status }
            if input["finished"]?.bool == true { return String(localized: "Delivered", table: "Calendar") }
            return String(localized: "Updated", table: "Calendar")
        }
    }

    private func load() async {
        guard let card else { return }
        ownIDs = Set(model.liveCardOwnConversationIDs(card))
        var found: [MailThread] = []
        for id in model.liveCardConversationIDs(card) {
            if let thread = await model.invitationThread(id) { found.append(thread) }
        }
        threads = found
        for thread in found { await model.loadAllBodies(of: thread) }
        let htmls = found.flatMap { thread in thread.messages.compactMap { model.body(of: $0, in: thread)?.html } }
        pictures = LiveCardPictures.pictures(for: card.itemNames, in: htmls)
        // A ticket's poster, when its mail has one: what's on, as an item's picture is.
        if pictures.isEmpty, let poster = LiveCardPictures.poster(in: htmls) {
            pictures = [LiveCardPictures.Picture(name: card.title(.contents), url: poster, link: nil)]
        } else if pictures.isEmpty, let poster = await model.filmPoster(card) {
            // From Wikipedia, not the sender: loading it tells the sender nothing.
            pictures = [LiveCardPictures.Picture(name: card.title(.contents), url: poster, link: nil)]
            loadsPictures = true
        }
        // By the names the rows show, which can differ a little from the items' own.
        productLinks = LiveCardPictures.productLinks(for: card.rowLabels, in: htmls)
    }
}
