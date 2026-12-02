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
                    picturesColumn(card).frame(width: 250)
                    Rectangle().fill(Line.hairline).frame(width: 1)
                    LiveCardDetail(model: model, card: card, inWindow: true)
                    Rectangle().fill(Line.hairline).frame(width: 1)
                    mailColumn(card).frame(width: 290)
                }
            } else {
                Text("This card isn't on your calendar anymore.", tableName: "Calendar")
                    .foregroundStyle(Ink.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 250 + LiveCardDetail.width + 290 + 2, height: 600)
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
                        VStack(alignment: .leading, spacing: 6) {
                            productImage(picture, allowed: allowsPictures(card))
                            Text(verbatim: picture.name)
                                .font(TypeScale.caption)
                                .foregroundStyle(Ink.secondary)
                                .lineLimit(2)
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
                ForEach(threads.sorted { $0.date > $1.date }) { thread in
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
                let history = model.liveCardHistory(of: card)
                if !history.isEmpty {
                    Text("History", tableName: "Calendar").font(TypeScale.label.weight(.semibold)).foregroundStyle(Ink.tertiary).padding(.top, 14)
                    ForEach(history) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(event.mailDate, format: .dateTime.day().month(.abbreviated).hour().minute())
                                .font(TypeScale.caption.monospacedDigit()).foregroundStyle(Ink.tertiary)
                                .frame(width: 96, alignment: .leading)
                            Text(verbatim: Self.describe(event)).font(TypeScale.caption).foregroundStyle(Ink.secondary)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    /// One line for what an event did: the status it set when it set one.
    static func describe(_ event: LiveCardEvent) -> String {
        let input: [String: MCPValue] = if case .object(let fields) = event.input { fields } else { [:] }
        switch event.action {
        case .put:
            return String(localized: "Added", table: "Calendar")
        case .remove:
            return String(localized: "Removed", table: "Calendar")
        case .edit:
            if let status = input["status"]?.string { return status }
            if input["finished"]?.bool == true { return String(localized: "Delivered", table: "Calendar") }
            if !(input["remove_items"].map { if case .array(let values) = $0 { values } else { [] } } ?? []).isEmpty {
                return String(localized: "Items cancelled", table: "Calendar")
            }
            return String(localized: "Updated", table: "Calendar")
        }
    }

    private func load() async {
        guard let card else { return }
        var found: [MailThread] = []
        for id in model.liveCardConversationIDs(card) {
            if let thread = await model.invitationThread(id) { found.append(thread) }
        }
        threads = found
        for thread in found { await model.loadAllBodies(of: thread) }
        let htmls = found.flatMap { thread in thread.messages.compactMap { model.body(of: $0, in: thread)?.html } }
        pictures = LiveCardPictures.pictures(for: card.itemNames, in: htmls)
    }
}
