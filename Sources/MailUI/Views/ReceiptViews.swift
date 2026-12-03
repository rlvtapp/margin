import MailCore
import SwiftUI

/// Under a message sent from here, quietly: what reports confirmed. One line, like a
/// messaging app's "Read 14:32": "Delivered" until someone has read it, then "Read"; names only
/// when the message went to more than one person, every time on hover. Problems get their own
/// line. Nothing is ever shown as "not read": no receipt doesn't mean unread.
struct ReceiptLine: View {
    let status: ReceiptStatus
    let message: MailMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let main {
                HStack(spacing: 5) {
                    Image(systemName: main.read ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: Look.size(11), weight: .medium))
                        .foregroundStyle(main.read ? Ink.secondary : Ink.tertiary)
                    Text(verbatim: main.text).font(TypeScale.caption).foregroundStyle(Ink.tertiary)
                }
                .help(main.detail)
            }
            ForEach(problems, id: \.self) { line in
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: Look.size(11)))
                    Text(verbatim: line).font(TypeScale.caption)
                }
                .foregroundStyle(Status.danger)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var recipients: [EmailAddress] { message.to + message.cc }

    /// The name of whoever a report is about: as the message addressed them.
    private func name(_ address: String) -> String {
        recipients.first { $0.address.lowercased() == address }?.displayName ?? address
    }

    private func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    private struct Main { let read: Bool; let text: String; let detail: String }

    private var main: Main? {
        let many = recipients.count > 1
        func names(_ dates: [String: Date]) -> String {
            dates.keys.filter { !$0.isEmpty }.map(name).sorted().formatted(.list(type: .and))
        }
        func detail(_ dates: [String: Date], read: Bool) -> String {
            dates.sorted { $0.value < $1.value }.map { address, date in
                let who = address.isEmpty ? "" : name(address) + " "
                return read ? String(localized: "\(who)read it \(when(date))") : String(localized: "\(who)received it \(when(date))")
            }.joined(separator: "\n")
        }
        if let latest = status.read.values.max() {
            let text = many && !names(status.read).isEmpty ? String(localized: "Read by \(names(status.read)) · \(when(latest))")
                                                          : String(localized: "Read · \(when(latest))")
            return Main(read: true, text: text, detail: detail(status.read, read: true))
        }
        if let latest = status.delivered.values.max() {
            let text = many && !names(status.delivered).isEmpty ? String(localized: "Delivered to \(names(status.delivered)) · \(when(latest))")
                                                               : String(localized: "Delivered · \(when(latest))")
            return Main(read: false, text: text, detail: detail(status.delivered, read: false))
        }
        if let latest = status.delayed.values.max() {
            return Main(read: false, text: String(localized: "Not delivered yet, still trying · \(when(latest))"), detail: "")
        }
        return nil
    }

    private var problems: [String] {
        status.failed.sorted { $0.value < $1.value }.map { address, date in
            address.isEmpty ? String(localized: "Couldn't be delivered · \(when(date))")
                : String(localized: "Couldn't be delivered to \(name(address)) · \(when(date))")
        }
    }
}

/// A read receipt or delivery report shown as what it means, not as the email it came in:
/// who read (or got) which of your messages, and when. "Show message" shows what it says.
struct ReportCard: View {
    let report: MailReport
    let message: MailMessage
    /// The subject of the message it's about, when that message is known here.
    let about: String?
    let showText: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.m) {
                Image(systemName: symbol)
                    .font(.system(size: Look.size(15), weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 32, height: 32)
                    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(TypeScale.rowStrong).foregroundStyle(Ink.primary).lineLimit(2)
                    Text(verbatim: line).font(TypeScale.label).foregroundStyle(Ink.tertiary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            Button(String(localized: "Show message", table: "Calendar"), action: showText)
                .buttonStyle(.plain)
                .font(TypeScale.label)
                .foregroundStyle(Ink.tertiary)
        }
        .padding(Space.m)
        .background(Fill.one, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
    }

    /// Whoever it's about: the reader (who sent the receipt), or the recipient a server named.
    private var who: String {
        if report.kind == .read { return message.from.displayName }
        return report.recipient ?? message.from.displayName
    }

    private var title: String {
        switch report.kind {
        case .read: String(localized: "Read by \(who)")
        case .delivered: String(localized: "Delivered to \(who)")
        case .delayed: String(localized: "Not delivered to \(who) yet")
        case .failed: String(localized: "Couldn't be delivered to \(who)")
        }
    }

    private var line: String {
        let time = message.date.formatted(date: .abbreviated, time: .shortened)
        guard let about else { return time }
        return "\u{201C}\(about)\u{201D} · \(time)"
    }

    private var symbol: String {
        switch report.kind {
        case .read: "checkmark.circle.fill"
        case .delivered: "checkmark"
        case .delayed: "clock"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch report.kind {
        case .read, .delivered: Status.done
        case .delayed: Ink.secondary
        case .failed: Status.danger
        }
    }
}

/// On an email that asks for a read receipt: send one, or don't. Asked once per email.
struct ReadReceiptBanner: View {
    let model: MailModel
    let message: MailMessage
    let thread: MailThread
    let to: EmailAddress
    @State private var isAnswering = false

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "eye").font(.system(size: Look.size(12))).foregroundStyle(Ink.tertiary)
            Text(String(localized: "\(message.from.displayName) asked to know when you've read this."))
                .font(TypeScale.label).foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            Button(String(localized: "Send Receipt")) { answer(true) }
                .buttonStyle(.plain).font(TypeScale.label.weight(.medium)).foregroundStyle(Ink.primary)
            Button(String(localized: "Don't Send")) { answer(false) }
                .buttonStyle(.plain).font(TypeScale.label).foregroundStyle(Ink.tertiary)
        }
        .disabled(isAnswering)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Fill.one, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(to.address)
    }

    private func answer(_ send: Bool) {
        isAnswering = true
        Task {
            await model.answerReadReceipt(for: message, in: thread, send: send)
            isAnswering = false
        }
    }
}

/// While writing: ask for a read receipt and/or a delivery report.
struct ReceiptsMenu: View {
    @Binding var state: ComposeState

    private var request: ReceiptRequest { state.draft.receipts ?? ReceiptRequest() }

    var body: some View {
        Menu {
            Toggle(String(localized: "Ask for a Read Receipt", table: "Composer"), isOn: binding(\.read))
            Toggle(String(localized: "Ask for a Delivery Report", table: "Composer"), isOn: binding(\.delivery))
            Divider()
            Text("Their mail app or server decides whether to answer.", tableName: "Composer")
        } label: {
            Image(systemName: request.isEmpty ? "envelope.badge" : "envelope.badge.fill")
                .font(.system(size: Look.size(12.5)))
                .foregroundStyle(request.isEmpty ? Ink.tertiary : Ink.primary)
                .frame(width: 28, height: 28)
                .accessibilityLabel(Text("Receipts", tableName: "Composer"))
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .tip(String(localized: "Read receipt and delivery report", table: "Composer"))
    }

    private func binding(_ keyPath: WritableKeyPath<ReceiptRequest, Bool>) -> Binding<Bool> {
        Binding(get: { request[keyPath: keyPath] }, set: { value in
            var next = request
            next[keyPath: keyPath] = value
            state.draft.receipts = next.isEmpty ? nil : next
        })
    }
}
