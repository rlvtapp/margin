import AppKit
import MailCore
import MailUI
import SwiftUI
import UserNotifications

/// Margin starts as the mail app, or, with `--mcp`, as the small bridge that MCP apps
/// launch: it passes their messages to the running app's server on 127.0.0.1.
@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--mcp") {
            if MCPBridge.isCore { MCPBridge.runCore() }
            MCPBridge.run()
        } else {
            MarginApp.main()
        }
    }
}

struct MarginApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Margin", id: "main") {
            MailRootView(model: delegate.model)
                // Small enough to sit beside another app; the columns give way as it narrows.
                .frame(minWidth: 480, minHeight: 440)
                .background(RevealWhenDrawn())
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1480, height: 960)
        .commands {
            UpdateCommands(updates: delegate.updates)
            MarginCommands(model: delegate.model)
        }

        Settings {
            MailSettingsView(model: delegate.model)
        }

        // Sign-in codes and links from the last few minutes, and the newest mail, from the menu bar.
        MenuBarExtra(isInserted: Binding(get: { delegate.model.showsMenuBarItem }, set: { delegate.model.showsMenuBarItem = $0 })) {
            MenuBarMail(model: delegate.model)
        } label: {
            let unread = delegate.model.unreadCount(account: nil)
            Label(unread > 0 ? "\(unread)" : "Margin", systemImage: unread > 0 ? "envelope.badge" : "envelope")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model: MailModel
    /// Nil for builds without an update feed, and in snapshot and benchmark runs.
    let updates: Updates?
    private let snapshot = SnapshotMode.fromArguments()
    private let benchmark = BenchmarkMode.fromArguments()

    override init() {
        // Before anything reads them: mailboxes and settings kept by the sandboxed Margin of
        // earlier versions come over once (the container itself is left as it was).
        let real = snapshot == nil && benchmark == nil && !SampleMode.isOn
        if real { SandboxMigration.runIfNeeded() }
        model = MailModel(environment: SampleMode.isOn ? SampleMode.environment()
                          : snapshot == nil && benchmark == nil ? .standard : (benchmark?.environment ?? .preview()))
        updates = real ? Updates.makeIfConfigured() : nil
        model.updates = updates
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        snapshot?.run(model: model)
        benchmark?.run(model: model)
        if SampleMode.isOn, snapshot == nil, benchmark == nil { SampleMode.start(model) }
        if snapshot == nil, benchmark == nil {
            MailModel.noteLaunch("did finish launching")
            model.applyAppIcon()
            MailModel.noteLaunch("app icon applied")
            model.startConnectionIfEnabled()
            model.startClock()
            MailModel.noteLaunch("launch work done")
            UNUserNotificationCenter.current().delegate = self
            // New windows follow the screen-sharing setting too.
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { MailModel.applyScreenSharing(self?.model.hidesFromScreenSharing ?? false) }
            }
        }
    }

    /// Email links from websites and other apps, and device-link files.
    func application(_ application: NSApplication, open urls: [URL]) {
        NSApp.activate()
        for url in urls { model.open(url) }
    }

    /// Clicking a new-mail notification opens that conversation.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = MailNotifications.handle(response) else { return }
        await MainActor.run {
            NSApp.activate()
            model.reveal(id)
        }
    }

    /// Pending sends, changes still inside their undo window, and unsent drafts are flushed first,
    /// but quitting never waits more than a few seconds for a slow or unreachable server.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if snapshot != nil { return .terminateNow }
        Relaunch.finish({ [model] in await model.flushBeforeClosing() }, atMost: .seconds(3)) {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct MarginCommands: Commands {
    let model: MailModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { model.startCompose() }
                .keyboardShortcut("n")
            Button("New Meeting") { model.isNewMeetingOpen = true }
                .keyboardShortcut("n", modifiers: [.command, .option])
        }
        CommandMenu("Go") {
            Button("Command Palette…") { model.isPaletteOpen = true }
                .keyboardShortcut("k")
            Button("Search") { model.searchRequest += 1 }
                .keyboardShortcut("f")
            Divider()
            Button("Inbox") { model.go(to: .inbox(account: model.place.accountID, split: nil)) }
                .keyboardShortcut("1")
            ForEach(Array(InboxSplit.tabs.enumerated()), id: \.element) { index, split in
                Button(split.tabTitle) { model.go(to: .inbox(account: model.place.accountID, split: split)) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 2)")))
            }
            Button("Starred") { model.go(to: .starred(account: model.place.accountID)) }
            Divider()
            Button("All Inboxes") { model.go(to: .allInboxes) }
                .keyboardShortcut("1", modifiers: .control)
            ForEach(Array(model.accounts.prefix(8).enumerated()), id: \.element.id) { index, account in
                Button(account.label) { model.go(to: .inbox(account: account.id, split: nil)) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 2)")), modifiers: .control)
            }
        }
        CommandGroup(after: .toolbar) {
            // In the Calendar's Day and Week, the same keys make the hours taller or shorter.
            if model.zoomsCalendar {
                Button("Taller Hours") { model.zoomCalendar(1) }
                    .keyboardShortcut("+")
                Button("Shorter Hours") { model.zoomCalendar(-1) }
                    .keyboardShortcut("-")
                Button("Actual Size") { model.zoomCalendar(0) }
                    .keyboardShortcut("0")
            } else {
                // All of Margin; a size picked here overrides the system's until Actual Size.
                Button("Zoom In") { model.zoomApp(1) }
                    .keyboardShortcut("+")
                Button("Zoom Out") { model.zoomApp(-1) }
                    .keyboardShortcut("-")
                Button("Actual Size") { model.zoomApp(0) }
                    .keyboardShortcut("0")
            }
            Divider()
            // The mail being read, on top of the app's size.
            Button("Bigger Email Text") { model.textScale = min(model.textScale + 0.1, 2) }
                .keyboardShortcut("+", modifiers: [.command, .option])
            Button("Smaller Email Text") { model.textScale = max(model.textScale - 0.1, 0.8) }
                .keyboardShortcut("-", modifiers: [.command, .option])
            Button("Email Text at Actual Size") { model.textScale = 1 }
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
        CommandGroup(before: .toolbar) {
            Button((model.place == .calendar ? model.calendarSidebarHidden : model.isSidebarHidden) ? "Show Sidebar" : "Hide Sidebar") { model.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.control, .command])
        }
        CommandMenu("Message") {
            Button("Reply") { model.startReply() }
                .keyboardShortcut("r")
            Button("Reply All") { model.startReply(all: true) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Forward") { model.startForward() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
            // The standard Mac mail keys, always there whichever single-key set is chosen.
            Button("Archive") { model.perform(.done) }
                .keyboardShortcut("a", modifiers: [.command, .control])
            Button("Move to Trash") { model.perform(.trash) }
                .keyboardShortcut(.delete, modifiers: .command)
            Button(model.targetsAreJunk ? "Not Junk" : "Move to Junk") { model.toggleJunk() }
                .keyboardShortcut("j", modifiers: [.command, .shift])
            Button("Mark as Read or Unread") { model.toggleRead() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Star") { model.toggleStar() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Divider()
            Button("Check for New Mail") { Task { await model.reload() } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .help) {
            Button("Welcome to Margin") { model.isShowingOnboarding = true }
            Button("Keyboard Shortcuts") { model.isShowingShortcuts = true }
                .keyboardShortcut("/")
            Divider()
            Button("Margin Help…") { model.isShowingHelp = true }
            Button("Send Feedback…") { model.startFeedback() }
        }
    }
}


/// Keeps the main window out of sight until its first frame is drawn, then shows it whole. The
/// window used to come up as an empty black or white rectangle for a few hundred milliseconds
/// while the sidebar, list and reader were laid out for the first time (from the last screen,
/// so there's no waiting on mail), and a formatted mail's page was still blank. 1.5 s at most.
private struct RevealWhenDrawn: NSViewRepresentable {
    func makeNSView(context: Context) -> RevealView { RevealView() }
    func updateNSView(_ view: RevealView, context: Context) {}

    final class RevealView: NSView {
        private var handled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !handled else { return }
            handled = true
            window.alphaValue = 0
            // The next turns of the main loop come after the first frame is committed; then the
            // open mail's page gets up to 0.8 s to finish loading, so it isn't blank at first.
            DispatchQueue.main.async {
                DispatchQueue.main.async {
                    Task { @MainActor [weak window] in
                        for _ in 0..<50 where MailPages.loading > 0 { try? await Task.sleep(for: .milliseconds(16)) }
                        Self.reveal(window)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak window] in Self.reveal(window) }
        }

        private static func reveal(_ window: NSWindow?) {
            guard let window, window.alphaValue < 1 else { return }
            window.alphaValue = 1
            MailModel.noteLaunch("window shown")
        }
    }
}
