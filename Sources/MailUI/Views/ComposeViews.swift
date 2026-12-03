import MailCore
import SwiftUI
import UniformTypeIdentifiers

/// The closed reply box under a conversation: one click or R opens it.
struct ReplyPrompt: View {
    let model: MailModel
    let thread: MailThread
    @State private var isHovered = false

    var body: some View {
        Button { model.startReply() } label: {
            HStack(spacing: 10) {
                if let account = model.account(thread.accountID) { Avatar(account.address, size: 20) }
                Text(replyTitle)
                    .font(TypeScale.row)
                    .foregroundStyle(Ink.tertiary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: Look.gap(42))
            .background(Paper.sheet, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isHovered ? Line.edge.opacity(1.6) : Line.edge))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    /// "Reply to Noor…": whoever wrote last, other than you.
    private var replyTitle: String {
        // Not someone who only reacted.
        let other = thread.messages.reversed().first { !model.isMine($0) && model.reaction(in: $0, of: thread) == nil }?.from
        let name = other.map { EmailAddress.firstName(of: $0) } ?? ""
        return name.isEmpty || name.contains("@") ? String(localized: "Reply…", table: "Composer") : String(localized: "Reply to \(name)…", table: "Composer")
    }
}

/// The open reply, inline under the conversation so the thread stays readable.
/// The reply being written, in the conversation. This small view is the only one that reads the
/// reply's text, so typing redraws the editor and nothing around it: the conversation above
/// (every message, every formatted mail) used to be worked out again on each keystroke, which
/// made writing stutter in long conversations.
struct ReplyEditorHost: View {
    @Bindable var model: MailModel
    /// How tall the reply is when it fills the reading pane; nil where it can't grow.
    var expandedHeight: CGFloat?

    var body: some View {
        if let reply = Binding(keepingLast: $model.reply) {
            ReplyEditor(model: model, state: reply, expandedHeight: expandedHeight)
        }
    }
}

/// The new message being written, in the reading pane or a sheet; see `ReplyEditorHost`.
struct ComposeHost: View {
    @Bindable var model: MailModel
    var inPane = false

    var body: some View {
        if let compose = Binding(keepingLast: $model.compose) {
            ComposeSheet(model: model, state: compose, inPane: inPane)
        }
    }
}

struct ReplyEditor: View {
    let model: MailModel
    @Binding var state: ComposeState
    var expandedHeight: CGFloat?
    @FocusState private var focused: Bool
    @State private var richText = RichTextController()
    @State private var toInput = RecipientInput()
    @State private var ccInput = RecipientInput()
    @State private var bccInput = RecipientInput()
    /// Cc or Bcc just opened with its button: it takes the keyboard.
    @State private var opened: String?
    /// Its formatting when the message comes back (Undo Send), read once.
    @State private var start = EditorStart()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            // Who it's from, at the top where you'd check it.
            FromPicker(model: model, state: $state)
            HStack(spacing: Space.s) {
                Text("To", tableName: "Composer").font(TypeScale.label).foregroundStyle(Ink.tertiary).frame(width: 26, alignment: .leading)
                RecipientField(model: model, input: toInput, text: $state.to)
                if !state.showsCc {
                    Button(String(localized: "Cc", table: "Composer")) { opened = "cc"; state.showsCc = true }.buttonStyle(.plain).font(TypeScale.label).foregroundStyle(Ink.tertiary)
                }
                if !state.showsBcc {
                    Button(String(localized: "Bcc", table: "Composer")) { opened = "bcc"; state.showsBcc = true }.buttonStyle(.plain).font(TypeScale.label).foregroundStyle(Ink.tertiary)
                }
            }
            RecipientMatches(model: model, input: toInput)
            if state.showsCc {
                HStack(spacing: Space.s) {
                    Text("Cc", tableName: "Composer").font(TypeScale.label).foregroundStyle(Ink.tertiary).frame(width: 26, alignment: .leading)
                    RecipientField(model: model, input: ccInput, text: $state.cc, autofocus: opened == "cc")
                }
                RecipientMatches(model: model, input: ccInput)
            }
            if state.showsBcc {
                HStack(spacing: Space.s) {
                    Text("Bcc", tableName: "Composer").font(TypeScale.label).foregroundStyle(Ink.tertiary).frame(width: 26, alignment: .leading)
                    RecipientField(model: model, input: bccInput, text: $state.bcc, autofocus: opened == "bcc")
                }
                RecipientMatches(model: model, input: bccInput)
            }
            Rectangle().fill(Line.hairline).frame(height: 1)
            #if os(macOS)
            if model.showsFormattingBar {
                ScrollView(.horizontal, showsIndicators: false) { FormattingBar(controller: richText) }
                    .transition(.opacity)
            }
            #endif
            RichTextEditor(text: $state.draft.text, html: $state.draft.html, controller: richText, onEscape: close,
                           linkedLastLine: state.sentFrom?.trimmingCharacters(in: .whitespacesAndNewlines),
                           attachments: $state.draft.attachments, signature: state.signatureInUse,
                           initial: start.text(for: state.draft, in: model))
                // Bigger, the text takes all the room the reply gets.
                .frame(minHeight: 120, maxHeight: isExpanded ? .infinity : nil)
                .focused($focused)
            if let quoted = state.quoted {
                QuotedPreview(quoted: quoted) { state.quoted = nil }
            }
            ComposeAttachments(state: $state)
            ReplyAssistantBar(model: model, hasText: !state.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #if os(iOS)
            // A phone is too narrow for one row: send on the first, the rest under it.
            HStack(spacing: Space.s) {
                SendControls(model: model, state: $state, isReply: true)
                Button(String(localized: "Discard", table: "Composer")) { model.reply = nil }
                    .buttonStyle(.plain).font(TypeScale.label).foregroundStyle(Ink.secondary)
                Spacer(minLength: 0)
                TemplatesMenu(model: model, state: $state)
                SignatureMenu(model: model, state: $state)
                ReplyReminderMenu(state: $state)
                ReceiptsMenu(state: $state)
            }
            #else
            // In a narrow pane the tools slide sideways instead of pushing the reader wider.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s) {
                    tools
                    Spacer(minLength: 0)
                }
                ScrollView(.horizontal, showsIndicators: false) { tools }
            }
            #endif
        }
        .padding(12)
        .frame(height: isExpanded ? expandedHeight : nil, alignment: .top)
        .background(Paper.sheet, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Line.edge))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        .onAppear { focused = true }
        .onKeyPress(.escape) {
            close()
            return .handled
        }
        // Also while the To or Cc field has the keyboard.
        .background { CancelKey(action: close) }
        .dropDestination(for: URL.self) { urls, _ in ComposeAttachments.add(urls, to: &state) }
    }

    #if !os(iOS)
    /// Send, Discard and the writing tools, on the Mac.
    private var tools: some View {
        HStack(spacing: Space.s) {
            SendControls(model: model, state: $state, isReply: true)
            Button(String(localized: "Discard", table: "Composer")) { model.reply = nil; model.focusRequest += 1 }.fixedSize()
            FormattingToggle(model: model)
            TemplatesMenu(model: model, state: $state)
            SignatureMenu(model: model, state: $state)
            ReplyReminderMenu(state: $state)
                ReceiptsMenu(state: $state)
            if expandedHeight != nil { sizeToggle }
            Button(String(localized: "Draft", table: "Composer")) { model.writeReply(.draft(note: nil)) }
                .keyboardShortcut("j", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .buttonStyle(QuietButtonStyle())
        }
        .fixedSize()
    }
    #endif

    private var isExpanded: Bool { model.isReplyExpanded && expandedHeight != nil }

    #if !os(iOS)
    /// Bigger or back to the usual size: one button whose symbol changes in its own frame.
    private var sizeToggle: some View {
        Button {
            withAnimation(Motion.present) { model.toggleReplyExpanded() }
        } label: {
            Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: Look.size(12), weight: .medium))
                .foregroundStyle(Ink.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .help(isExpanded ? Text("Back to the usual size (⇧⌘E or Esc)", tableName: "Composer") : Text("Write in the whole pane, the conversation above (⇧⌘E)", tableName: "Composer"))
        .accessibilityLabel(isExpanded ? Text("Smaller Reply", tableName: "Composer") : Text("Bigger Reply", tableName: "Composer"))
    }
    #endif

    /// Esc makes a bigger reply its usual size again; otherwise it keeps what was written in
    /// Drafts. Discard throws it away.
    private func close() {
        if isExpanded {
            withAnimation(Motion.present) { model.escapeReply(state) }
        } else {
            model.closeComposer(state, isReply: true)
        }
    }
}

/// A new message, in a sheet over the window: who it's from and to at the top, a large
/// subject, room to write, and one quiet bar with Send and the writing tools.
struct ComposeSheet: View {
    let model: MailModel
    @Binding var state: ComposeState
    @FocusState private var field: Field?
    @State private var richText = RichTextController()
    @State private var toInput = RecipientInput()
    @State private var ccInput = RecipientInput()
    @State private var bccInput = RecipientInput()
    /// Cc or Bcc just opened with its button: it takes the keyboard.
    @State private var opened: String?
    /// Its formatting when the message comes back (Undo Send), read once.
    @State private var start = EditorStart()
    /// In the reading pane rather than a sheet: fills it, with the writing kept to a
    /// comfortable width.
    var inPane = false

    enum Field { case subject, body }

    private let inset: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The envelope: From, To and Subject as aligned lines, each with a hairline, and
            // the window's own controls on the From line.
            row {
                label("From")
                FromPicker(model: model, state: $state, showsLabel: false)
                Spacer()
                // Up into the top bar, to search or read other mail; it comes back as it was.
                Button {
                    withAnimation(Motion.quick) { model.isComposePutAway = true }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: Look.size(12), weight: .medium))
                        .foregroundStyle(Ink.tertiary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .tip(Text("Put the message away to look at other mail (⇧⌘M)", tableName: "Composer"))
                .accessibilityLabel(Text("Put Away", tableName: "Composer"))
                CloseKeyCap { model.closeComposer(state, isReply: false) }
            }
            row {
                label("To")
                // A new message starts in To; one that already has someone starts in the text.
                RecipientField(model: model, input: toInput, text: $state.to, autofocus: state.to.isEmpty)
                if !state.showsCc {
                    Button(String(localized: "Cc", table: "Composer")) { opened = "cc"; state.showsCc = true }.buttonStyle(.plain).font(TypeScale.label).foregroundStyle(Ink.tertiary)
                }
                if !state.showsBcc {
                    Button(String(localized: "Bcc", table: "Composer")) { opened = "bcc"; state.showsBcc = true }.buttonStyle(.plain).font(TypeScale.label).foregroundStyle(Ink.tertiary)
                        .tip(Text("Hidden recipients: they get the message, nobody sees them.", tableName: "Composer"))
                }
            }
            RecipientMatches(model: model, input: toInput).padding(.horizontal, inset).padding(.vertical, 4)
            if state.showsCc {
                row {
                    label("Cc")
                    RecipientField(model: model, input: ccInput, text: $state.cc, autofocus: opened == "cc")
                }
                RecipientMatches(model: model, input: ccInput).padding(.horizontal, inset).padding(.vertical, 4)
            }
            if state.showsBcc {
                row {
                    label("Bcc")
                    RecipientField(model: model, input: bccInput, text: $state.bcc, autofocus: opened == "bcc")
                }
                RecipientMatches(model: model, input: bccInput).padding(.horizontal, inset).padding(.vertical, 4)
            }
            row {
                label("Subject")
                TextField("", text: $state.draft.subject).textFieldStyle(.plain).font(TypeScale.rowStrong).focused($field, equals: .subject)
            }
            // The formatting tools on top, over the text they change; Aa below hides or shows them.
            if model.showsFormattingBar {
                ScrollView(.horizontal, showsIndicators: false) {
                    FormattingBar(controller: richText).padding(.horizontal, inset - 6)
                }
                .padding(.top, Space.s)
                .transition(.opacity)
                Rectangle().fill(Line.hairline).frame(height: 1).padding(.horizontal, inset)
            }

            Group {
                RichTextEditor(text: $state.draft.text, html: $state.draft.html, controller: richText,
                               onEscape: { model.closeComposer(state, isReply: false) },
                               linkedLastLine: state.sentFrom?.trimmingCharacters(in: .whitespacesAndNewlines),
                               attachments: $state.draft.attachments, signature: state.signatureInUse,
                               initial: start.text(for: state.draft, in: model))
                .focused($field, equals: .body)
                .padding(.horizontal, inset - 4)
                .padding(.top, Space.l)
                .padding(.bottom, Space.s)
            }
            .frame(maxHeight: .infinity)

            if let forwarded = state.forwarded {
                ForwardedPreview(forwarded: forwarded) { state.forwardAsText() }
                    .padding(.horizontal, inset)
                    .padding(.bottom, Space.s)
            }
            if let quoted = state.quoted {
                QuotedPreview(quoted: quoted) { state.quoted = nil }
                    .padding(.horizontal, inset)
                    .padding(.bottom, Space.s)
            }
            ComposeAttachments(state: $state)
                .padding(.horizontal, inset)
                .padding(.bottom, Space.s)

            // Send first, the tools as quiet icons, Discard out of the way on the right.
            HStack(spacing: Space.xs) {
                SendControls(model: model, state: $state, isReply: false)
                FormattingToggle(model: model)
                Group {
                    TemplatesMenu(model: model, state: $state)
                    SignatureMenu(model: model, state: $state)
                    ReplyReminderMenu(state: $state)
                ReceiptsMenu(state: $state)
                }
                .labelStyle(.iconOnly)
                Spacer()
                IconButton("trash", help: "Discard") { model.compose = nil; model.focusRequest += 1 }
            }
            .padding(.leading, inset)
            .padding(.trailing, Space.m)
            .padding(.vertical, Space.m)
        }
        .frame(maxWidth: inPane ? 760 : nil)
        .frame(maxWidth: inPane ? .infinity : nil, maxHeight: inPane ? .infinity : nil)
        .frame(minWidth: inPane ? 0 : 620, idealWidth: inPane ? nil : 720, minHeight: inPane ? 0 : 500, idealHeight: inPane ? nil : 620)
        .background(inPane ? Paper.panel : Paper.popover)
        .onAppear { if !state.to.isEmpty { field = .body } }
        .background { CancelKey { model.closeComposer(state, isReply: false) } }
        .dropDestination(for: URL.self) { urls, _ in ComposeAttachments.add(urls, to: &state) }
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text).font(TypeScale.label).foregroundStyle(Ink.tertiary).frame(width: 56, alignment: .leading)
    }

    /// One envelope line: at least 44 points tall (taller when its people wrap onto a second
    /// line), with a hairline under it inside the margins.
    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: Space.s) { content() }
            .padding(.leading, inset)
            .padding(.trailing, Space.m)
            .frame(minHeight: Look.gap(44))
            .overlay(alignment: .bottom) {
                Rectangle().fill(Line.hairline).frame(height: 1).padding(.leading, inset).padding(.trailing, inset)
            }
    }
}

/// Esc closes the surface it's in, on every platform, even while a text field has focus.
struct CancelKey: View {
    let action: () -> Void

    var body: some View {
        Button(String(localized: "Close", table: "Composer"), action: action)
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}

/// The "esc" in a sheet's header, which also closes it when clicked.
struct CloseKeyCap: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { KeyCap("esc") }
            .buttonStyle(.plain)
            .tip(Text("Close", tableName: "Composer"))
            .accessibilityLabel(Text("Close", tableName: "Composer"))
    }
}

extension Binding {
    /// Unwraps an optional binding like `Binding(_:)`, but once the value is cleared it keeps
    /// answering with the last one instead of crashing, so a sheet or editor that's closing can
    /// finish without reading a value that's gone. Writes after that are dropped.
    init?(keepingLast source: Binding<Value?>) {
        guard let first = source.wrappedValue else { return nil }
        let last = LastValue(first)
        self.init(
            get: {
                if let value = source.wrappedValue { last.value = value }
                return last.value
            },
            set: { value in
                if source.wrappedValue != nil { source.wrappedValue = value }
            }
        )
    }
}

private final class LastValue<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Which mailbox a message goes out from, in that mailbox's colour.
struct FromPicker: View {
    let model: MailModel
    @Binding var state: ComposeState
    /// Off where the line already says "From" in its own column.
    var showsLabel = true
    @State private var addsAddress = false
    @State private var newAddress = ""

    var body: some View {
        let current = model.account(state.accountID)
        // Every address of every mailbox: a section per mailbox, its own address first.
        let choices = model.accounts.flatMap { account in account.sendAddresses.map { (account, $0) } }
        let current_ = state.draft.from.address.lowercased()
        Menu {
            ForEach(model.accounts) { account in
                Section(account.label) {
                    ForEach(Array(account.sendAddresses.enumerated()), id: \.offset) { _, address in
                        Button {
                            state.send(from: account, previous: model.account(state.accountID), as: address)
                        } label: {
                            if account.id == state.accountID && address.address.lowercased() == current_ {
                                Label(address.address, systemImage: "checkmark")
                            } else {
                                Text(verbatim: address.address)
                            }
                        }
                    }
                }
            }
            Divider()
            Button(String(localized: "Add an Address…", table: "Composer")) { newAddress = ""; addsAddress = true }
        } label: {
            HStack(spacing: 6) {
                if showsLabel { Text("From", tableName: "Composer").foregroundStyle(Ink.tertiary) }
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Palette.account(current?.colorIndex ?? 0))
                    .frame(width: 8, height: 8)
                Text(state.draft.from.address).foregroundStyle(Ink.secondary)
                if choices.count > 0 {
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: Look.size(8), weight: .semibold)).foregroundStyle(Ink.tertiary)
                }
            }
            .font(TypeScale.label)
            .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        // Another address this mailbox may send as (sales@, one at your own domain): it's added
        // to the mailbox's Send as list and used for this message.
        .alert(String(localized: "Add an address to send from", table: "Composer"), isPresented: $addsAddress) {
            TextField(String(localized: "name@example.com", table: "Composer"), text: $newAddress)
            Button(String(localized: "Cancel", table: "Composer"), role: .cancel) {}
            Button(String(localized: "Add", table: "Composer")) { addAddress() }
        } message: {
            Text("Your provider has to allow sending from it. It's added to this mailbox's Send as list.", tableName: "Composer")
        }
    }

    private func addAddress() {
        let typed = newAddress.trimmingCharacters(in: .whitespaces)
        guard EmailAddress.isValid(typed), var account = model.account(state.accountID) else { return }
        let address = EmailAddress(address: typed)
        if !account.sendAddresses.contains(where: { $0.address.caseInsensitiveCompare(typed) == .orderedSame }) {
            account.aliases = (account.aliases ?? []) + [address]
            model.update(account)
        }
        state.send(from: account, previous: model.account(state.accountID), as: address)
    }
}

/// Send (with Undo), Send later, and Attach. Sending checks for a forgotten attachment.
struct SendControls: View {
    let model: MailModel
    @Binding var state: ComposeState
    let isReply: Bool
    @State private var warnsAboutAttachment = false
    @State private var picksFiles = false
    @State private var picksDate = false

    var body: some View {
        HStack(spacing: Space.s) {
            Button {
                model.sendChecking(state, isReply: isReply) { warnsAboutAttachment = true }
            } label: {
                HStack(spacing: 6) {
                    Text("Send", tableName: "Composer")
                    #if os(macOS)
                    Text(verbatim: "⌘↩").opacity(0.6)
                    #endif
                }
            }
            .buttonStyle(InkButtonStyle())
            .keyboardShortcut(.return, modifiers: .command)
            // Never squeezed: the rest of the bar gives way first.
            .fixedSize()
            .layoutPriority(1)
            Menu {
                Button(String(localized: "Tomorrow · \(SnoozePreset.tomorrow.date().formatted(.dateTime.weekday(.abbreviated).hour().minute()))", table: "Composer")) {
                    model.schedule(state, at: SnoozePreset.tomorrow.date(), isReply: isReply)
                }
                Button(String(localized: "Monday · \(SnoozePreset.nextWeek.date().formatted(.dateTime.weekday(.abbreviated).hour().minute()))", table: "Composer")) {
                    model.schedule(state, at: SnoozePreset.nextWeek.date(), isReply: isReply)
                }
                Divider()
                Button(String(localized: "Pick a date…", table: "Composer")) { picksDate = true }
            } label: {
                Image(systemName: "clock").font(.system(size: Look.size(12))).foregroundStyle(Ink.secondary).frame(width: 26, height: 28)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .tip(String(localized: "Send later", table: "Composer"))
            IconButton("paperclip", help: "Attach files") { picksFiles = true }
        }
        // When typing pauses, the attachment check starts, so Send doesn't wait for it.
        .task(id: state.draft.text) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            model.checkAttachmentAhead(state)
        }
        .alert(String(localized: "Did you mean to attach a file?", table: "Composer"), isPresented: $warnsAboutAttachment) {
            Button(String(localized: "Attach a file", table: "Composer")) { picksFiles = true }
            Button(String(localized: "Send anyway", table: "Composer")) { model.queueSend(state, isReply: isReply) }
            Button(String(localized: "Cancel", table: "Composer"), role: .cancel) {}
        } message: {
            Text("The message mentions an attachment, but nothing is attached.", tableName: "Composer")
        }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { ComposeAttachments.add(urls, to: &state) }
        }
        .sheet(isPresented: $picksDate) {
            DateChoiceSheet(title: "Send later", action: "Schedule") { date in model.schedule(state, at: date, isReply: isReply) }
        }
    }
}

/// Files attached to the message being written, each with a remove button.
struct ComposeAttachments: View {
    @Binding var state: ComposeState

    var body: some View {
        // Pictures shown inside the message aren't listed; they're in the text.
        let files = state.draft.attachments.filter { $0.contentID == nil }
        if let problem = state.attachmentProblem {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle").font(.system(size: Look.size(11))).foregroundStyle(Status.danger)
                Text(verbatim: problem).font(TypeScale.label).foregroundStyle(Status.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Button { state.attachmentProblem = nil } label: {
                    Image(systemName: "xmark").font(.system(size: Look.size(8), weight: .bold)).foregroundStyle(Ink.tertiary)
                }
                .buttonStyle(.plain)
                .tip(String(localized: "Dismiss", table: "Composer"))
            }
        }
        if !files.isEmpty {
            FlowRow(spacing: 6) {
                ForEach(files) { file in
                    HStack(spacing: 6) {
                        Image(systemName: AttachmentChip.symbol(file.mimeType)).font(.system(size: Look.size(11))).foregroundStyle(Ink.tertiary)
                        Text(file.filename).font(TypeScale.label).foregroundStyle(Ink.secondary).lineLimit(1)
                        Text(file.data.count.formatted(.byteCount(style: .file))).font(TypeScale.label).foregroundStyle(Ink.tertiary)
                        Button { state.draft.attachments.removeAll { $0.id == file.id } } label: {
                            Image(systemName: "xmark").font(.system(size: Look.size(8), weight: .bold)).foregroundStyle(Ink.tertiary)
                        }
                        .buttonStyle(.plain)
                        .tip(String(localized: "Remove", table: "Composer"))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: Look.gap(26))
                    .background(Fill.one, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
    }

    /// Most providers refuse messages over about 25 MB in all.
    static let sizeLimit = 25 * 1024 * 1024

    /// Reads chosen or dropped files, up to `sizeLimit` in all. Files that don't fit or can't be
    /// read are named under the attachments, never dropped without a word.
    @discardableResult
    static func add(_ urls: [URL], to state: inout ComposeState) -> Bool {
        var total = state.draft.attachments.reduce(0) { $0 + $1.data.count }
        var added = false
        var tooBig: [String] = [], unreadable: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                unreadable.append(url.lastPathComponent)
                continue
            }
            guard total + data.count <= sizeLimit else {
                tooBig.append(url.lastPathComponent)
                continue
            }
            total += data.count
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            state.draft.attachments.append(OutgoingAttachment(filename: url.lastPathComponent, mimeType: type, data: data))
            added = true
        }
        state.attachmentProblem = problem(tooBig: tooBig, unreadable: unreadable)
        return added
    }

    /// "“film.mov” is too big: mail can carry about 25 MB in all. Share it by link instead."
    static func problem(tooBig: [String], unreadable: [String]) -> String? {
        var lines: [String] = []
        let limit = sizeLimit.formatted(.byteCount(style: .file))
        if !tooBig.isEmpty {
            let names = tooBig.map { "“\($0)”" }.formatted(.list(type: .and))
            lines.append(String(localized: "\(names) didn't fit: mail can carry about \(limit) in all. Share big files by link instead.", table: "Composer"))
        }
        if !unreadable.isEmpty {
            let names = unreadable.map { "“\($0)”" }.formatted(.list(type: .and))
            lines.append(String(localized: "\(names) couldn't be read.", table: "Composer"))
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}

/// Insert a saved template, filled in for the first recipient.
struct TemplatesMenu: View {
    let model: MailModel
    @Binding var state: ComposeState

    var body: some View {
        Menu {
            ForEach(model.templates) { template in
                Button(template.name) { model.insert(template, into: &state) }
            }
            if model.templates.isEmpty { Text("No templates yet", tableName: "Composer") }
            Divider()
            Button(String(localized: "Save as template", table: "Composer")) { model.saveTemplate(from: state) }
        } label: {
            Image(systemName: "doc.on.doc").font(.system(size: Look.size(12.5))).foregroundStyle(Ink.tertiary).frame(width: 28, height: 28)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .tip(String(localized: "Templates", table: "Composer"))
    }
}

/// The email being forwarded, under the message as it'll be sent: its own colours, tables and
/// pictures. Edit as Text makes it quoted text in the message instead, to trim it.
struct ForwardedPreview: View {
    let forwarded: ForwardedOriginal
    let editAsText: () -> Void
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Button { withAnimation(Motion.quick) { isOpen.toggle() } } label: {
                    Label(String(localized: "Forwarded email", table: "Composer"), systemImage: isOpen ? "chevron.down" : "chevron.right")
                        .font(TypeScale.label.weight(.medium))
                        .foregroundStyle(Ink.secondary)
                }
                .buttonStyle(.plain)
                Text("Goes out with its own formatting", tableName: "Composer")
                    .font(TypeScale.caption).foregroundStyle(Ink.tertiary)
                Spacer(minLength: 0)
                Button(String(localized: "Edit as Text", table: "Composer"), action: editAsText)
                    .buttonStyle(.borderless)
                    .font(TypeScale.label)
                    .help(Text("Put the forwarded email in the message as text, to trim it", tableName: "Composer"))
            }
            if isOpen {
                ScrollView {
                    HTMLMessageView(html: HTMLSanitizer.sanitize(forwarded.html, blockTrackers: true), allowsRemote: false)
                }
                .frame(maxHeight: 260)
                .background(Paper.panel, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Line.edge))
            }
        }
    }
}

/// The earlier mail a reply carries underneath, folded behind "···" as other mail apps do.
/// Opened, it shows as it'll go out, with a way to leave it off.
struct QuotedPreview: View {
    let quoted: QuotedOriginal
    let remove: () -> Void
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Button { withAnimation(Motion.quick) { isOpen.toggle() } } label: {
                    Text(verbatim: "•••")
                        .font(.system(size: Look.size(9), weight: .bold))
                        .foregroundStyle(Ink.secondary)
                        .padding(.horizontal, 7)
                        .frame(height: 16)
                        .background(isOpen ? Fill.two : Fill.one, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tip(isOpen ? String(localized: "Hide the earlier mail", table: "Composer")
                            : String(localized: "Show the earlier mail sent along with this reply", table: "Composer"))
                .accessibilityLabel(Text("Earlier mail", tableName: "Composer"))
                if isOpen {
                    Spacer(minLength: 0)
                    Button(String(localized: "Leave Out", table: "Composer"), action: remove)
                        .buttonStyle(.borderless)
                        .font(TypeScale.label)
                        .help(Text("Send the reply without the earlier mail", tableName: "Composer"))
                }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: quoted.attribution).font(TypeScale.label).foregroundStyle(Ink.tertiary)
                    ScrollView {
                        HTMLMessageView(html: HTMLSanitizer.sanitize(quoted.html, blockTrackers: true), allowsRemote: false)
                    }
                    .frame(maxHeight: 260)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) { Rectangle().fill(Line.edge).frame(width: 2) }
                }
            }
        }
    }
}

/// Aa: shows or hides the formatting tools above the text, remembered for the next message.
struct FormattingToggle: View {
    @Bindable var model: MailModel

    var body: some View {
        let on = model.showsFormattingBar
        Button { withAnimation(Motion.quick) { model.showsFormattingBar.toggle() } } label: {
            Text(verbatim: "Aa")
                .font(.system(size: Look.size(13), weight: .semibold))
                .foregroundStyle(on ? Ink.primary : Ink.tertiary)
                .frame(width: 28, height: 28)
                .background(on ? Fill.two : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(Text(on ? "Hide formatting" : "Show formatting"))
        .accessibilityLabel(Text("Formatting", tableName: "Composer"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
