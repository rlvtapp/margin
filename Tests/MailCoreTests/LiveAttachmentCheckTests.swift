import Foundation
import Testing
@testable import MailCore

/// The forgotten-attachment check against Apple's on-device model, old setup next to new:
/// MARGIN_LIVE_ONDEVICE=1 swift test --filter LiveAttachmentCheckTests
@Suite struct LiveAttachmentCheckTests {
    static let oldInstructions = """
    You check an email before it's sent. Say whether the writer says they are sending a file, document or \
    picture with this email (attached, enclosed, included, in any language). A file someone else sent \
    earlier doesn't count. Answer with JSON only: {"answer": true} or {"answer": false}.
    """

    static let disclaimer = """
    Alex Rivera
    Account Manager, Northwind BV
    +31 20 123 4567

    This email and any attachments are confidential and intended solely for the addressee. If you have \
    received this email in error, please notify the sender and delete it.
    """

    /// (what was written, whether a file should be coming along)
    static let cases: [(String, Bool)] = [
        ("See you at 8.", false),
        ("Sounds good, talk soon!", false),
        ("Thanks for sending the contract, I'll read it tonight.", false),
        ("I'll send the slides tomorrow morning.", false),
        ("Did you get the file I sent last week?", false),
        ("Can you send me the invoice when you get a chance?", false),
        ("Here's the link to the folder: https://drive.example.com/abc", false),
        ("Let's meet Tuesday to go over the budget document.", false),
        ("Bedankt voor de bijlage, ik kijk er morgen naar.", false),
        ("Please find the contract attached.", true),
        ("Attached are the slides for tomorrow.", true),
        ("I've enclosed my CV for the role.", true),
        ("Here's the photo from Saturday!", true),
        ("Hierbij de offerte, zie bijlage.", true),
        ("Ci-joint la facture du mois.", true),
        ("Anbei die unterschriebene Vereinbarung.", true),
    ]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARGIN_LIVE_ONDEVICE"] == "1"))
    func compareOldAndNew() async throws {
        let model = try #require(OnDeviceModel.make(), "Apple Intelligence isn't available: \(OnDeviceModel.unavailableReason ?? "")")
        let intelligence = MailIntelligence(model: model)
        func old(_ text: String) async -> Bool? {
            try? await model.yesOrNo(ModelRequest(task: .reply, instructions: Self.oldInstructions, prompt: String(text.prefix(4_000))))
        }
        let signed = { (text: String) in text + "\n\n" + Self.disclaimer + "\n\nSent from Margin" }

        var wrong = (oldPlain: 0, oldSigned: 0, new: 0)
        print("LIVE | expected | old prompt | old prompt + signature (what was sent before) | new (fixed) | text")
        for (text, expected) in Self.cases {
            let a = await old(text)
            let b = await old(signed(text))
            let c = try? await intelligence.mentionsAttachment(text)
            if a != expected { wrong.oldPlain += 1 }
            if b != expected { wrong.oldSigned += 1 }
            if c != expected { wrong.new += 1 }
            func mark(_ v: Bool?) -> String { v.map { ($0 == expected ? "ok " : "XX ") + ($0 ? "yes" : "no ") } ?? "err" }
            print("LIVE | \(expected ? "yes" : "no ") | \(mark(a)) | \(mark(b)) | \(mark(c)) | \(text)")
        }
        print("LIVE wrong out of \(Self.cases.count): old \(wrong.oldPlain), old with signature \(wrong.oldSigned), new \(wrong.new)")
    }

    /// Claude Code and Codex, which go through the same JSON-schema path as the API-key assistants:
    /// MARGIN_LIVE_CLI=claude (or codex) swift test --filter LiveAttachmentCheckTests
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARGIN_LIVE_CLI"] != nil))
    func commandLineAssistant() async throws {
        let which = ProcessInfo.processInfo.environment["MARGIN_LIVE_CLI"] == "codex" ? CommandLineTool.codex : .claude
        let path = try #require(which.locate(refresh: true))
        let quick = AssistantSettings(provider: which == .claude ? .claudeCode : .codex).onQuickestModel.model
        let model = CommandLineModel(tool: which, executable: path, model: quick)
        let signed = { (text: String) in text + "\n\n" + Self.disclaimer + "\n\nSent from Margin" }
        var wrong = (old: 0, new: 0)
        print("LIVE \(which) \(quick) | expected | old (raw) | new (raw) | text")
        for (text, expected) in Self.cases {
            let oldRaw = (try? await model.reply(ModelRequest(task: .reply, instructions: Self.oldInstructions, prompt: signed(text)))) ?? "ERROR"
            let newRaw = (try? await model.reply(ModelRequest(task: .reply, instructions: Self.oldInstructions, prompt: text))) ?? "ERROR"
            let a = MailIntelligence.parseAnswer(oldRaw), b = MailIntelligence.parseAnswer(newRaw)
            if a != expected { wrong.old += 1 }
            if b != expected { wrong.new += 1 }
            func show(_ v: Bool, _ raw: String) -> String { (v == expected ? "ok " : "XX ") + (v ? "yes" : "no ") + " (" + raw.prefix(60).replacingOccurrences(of: "\n", with: " ") + ")" }
            print("LIVE | \(expected ? "yes" : "no ") | \(show(a, oldRaw)) | \(show(b, newRaw)) | \(text)")
        }
        print("LIVE wrong out of \(Self.cases.count): with signature \(wrong.old), without \(wrong.new)")
    }
}
