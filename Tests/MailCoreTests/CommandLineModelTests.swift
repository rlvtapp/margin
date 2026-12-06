#if os(macOS)
import Foundation
import Testing
@testable import MailCore

/// Claude Code and Codex as the assistant, with a stand-in script where the real tool would be,
/// so the tests don't need either installed (or a subscription).
@Suite struct CommandLineModelTests {
    /// A fake tool: records its arguments and what it was given, then prints `answer`.
    func fakeTool(answer: String, status: Int32 = 0, errors: String = "") throws -> (tool: URL, log: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fake-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appending(path: "log.txt")
        let script = folder.appending(path: "claude")
        let answerFile = folder.appending(path: "answer.txt")
        try Data(answer.utf8).write(to: answerFile)
        try """
        #!/bin/sh
        for a in "$@"; do printf '%s\\n' "ARG:$a" >> "\(log.path)"; done
        printf 'PWD:%s\\n' "$PWD" >> "\(log.path)"
        printf 'STDIN:%s\\n' "$(cat)" >> "\(log.path)"
        printf '%s' "\(errors)" >&2
        cat "\(answerFile.path)"
        exit \(status)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script, log)
    }

    @Test func claudeCodeAnswersInTheSameShapesAsTheOtherModels() async throws {
        let fake = try fakeTool(answer: #"Here it is: {"headline":"Trip booked","points":["May 14"],"action":""}"#)
        let model = CommandLineModel(tool: .claude, executable: fake.tool.path, model: "sonnet")
        let summary = try await model.summary(ModelRequest(task: .summary, instructions: "Summarize.", prompt: "The conversation"))
        #expect(summary.headline == "Trip booked" && summary.points == ["May 14"])

        let log = try String(contentsOf: fake.log, encoding: .utf8)
        // Print mode, no tools, nothing saved, the chosen model, the schema in the system prompt,
        // the mail on standard input, run in an empty folder (no project's instructions).
        #expect(log.contains("ARG:-p") && log.contains("ARG:--no-session-persistence") && log.contains("ARG:--strict-mcp-config"))
        #expect(log.contains("ARG:--tools\nARG:\n"))
        #expect(log.contains("ARG:--model\nARG:sonnet"))
        #expect(log.contains("JSON Schema") && log.contains("headline"))
        #expect(log.contains("STDIN:The conversation"))
        #expect(log.contains("PWD:") && log.contains("Margin Assistant"))
    }

    @Test func claudeCodeStreamsWhatItWrites() async throws {
        let events = [
            #"{"type":"system","subtype":"init"}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"{\"body\":\"Thanks, "}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"see you Friday.\"}"}}}"#,
            #"{"type":"result","is_error":false,"result":"{\"body\":\"Thanks, see you Friday.\"}"}"#,
        ].joined(separator: "\n")
        let fake = try fakeTool(answer: events)
        let model = CommandLineModel(tool: .claude, executable: fake.tool.path, model: "haiku")
        let seen = Seen()
        let draft = try await model.reply(ModelRequest(task: .reply, instructions: "Write.", prompt: "x")) { await seen.add($0) }
        #expect(draft == "Thanks, see you Friday.")
        #expect(await seen.all == ["Thanks, ", "Thanks, see you Friday."])
        let log = try String(contentsOf: fake.log, encoding: .utf8)
        #expect(log.contains("ARG:stream-json") && log.contains("ARG:--include-partial-messages"))
    }

    @Test func aStreamedFailureSaysWhy() async throws {
        let fake = try fakeTool(answer: #"{"type":"result","is_error":true,"result":"You've reached your Haiku limit."}"#)
        let model = CommandLineModel(tool: .claude, executable: fake.tool.path, model: "haiku")
        await #expect(throws: AssistantError.self) {
            _ = try await model.answer(ModelRequest(task: .answer, instructions: "x", prompt: "y")) { _ in }
        }
    }

    actor Seen {
        var all: [String] = []
        func add(_ text: String) { all.append(text) }
    }

    @Test func itsOwnMessageComesBackWhenItFails() async throws {
        let fake = try fakeTool(answer: "", status: 1, errors: "You've reached your usage limit.")
        let model = CommandLineModel(tool: .claude, executable: fake.tool.path, model: "")
        do {
            _ = try await model.reply(ModelRequest(task: .reply, instructions: "Write.", prompt: "x"))
            Issue.record("A failing tool should throw.")
        } catch {
            #expect(error.localizedDescription.contains("usage limit"))
        }
        let log = try String(contentsOf: fake.log, encoding: .utf8)
        #expect(!log.contains("ARG:--model"))   // no model named: the tool's own default
    }

    @Test func rulesAreReadFromTheToolsOwnJSON() async throws {
        let fake = try fakeTool(answer: #"{"field":"from","contains":"@bank.example","action":"star","target":"","mailbox":"all"}"#)
        let model = CommandLineModel(tool: .claude, executable: fake.tool.path, model: "haiku")
        let parts = try await MailIntelligence(model: model).writeRule("star my bank", context: RuleContext(mailboxes: [], folders: [:], labels: [], groups: [], people: []))
        #expect(parts.action == "star" && parts.contains == "@bank.example")
    }

    /// The real Claude Code with the real sign-in: MARGIN_LIVE_CLAUDE=1 swift test --filter liveClaudeCode
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARGIN_LIVE_CLAUDE"] == "1"))
    func liveClaudeCode() async throws {
        let path = try #require(CommandLineTool.claude.locate(refresh: true))
        let model = CommandLineModel(tool: .claude, executable: path, model: "haiku")
        let summary = try await model.summary(ModelRequest(task: .summary, instructions: "You summarize email conversations.",
            prompt: "From: Noor\nSubject: Lisbon in May?\n\nFlights are cheap. Shall we book the 14th to the 17th? Let me know by Friday."))
        #expect(!summary.headline.isEmpty)
        print("LIVE:", summary.headline, summary.points, summary.action ?? "")
        let fast = CommandLineModel(tool: .claude, executable: path, model: "haiku")
        let seen = Seen()
        let started = Date()
        let draft = try await fast.reply(ModelRequest(task: .reply, instructions: "Write a short, friendly email reply. About 60 words.",
                                                      prompt: "Noor asks: shall we book Lisbon for May 14 to 17?")) { await seen.add($0) }
        print("LIVE STREAM:", await seen.all.count, "updates in", Date().timeIntervalSince(started), "s:", draft)
        #expect(await seen.all.count > 1)
    }

    @Test func chatGPTsModelsComeFromCodexsOwnList() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "home-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: ".codex"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(#"""
        {"models":[
          {"slug":"big","display_name":"Big","description":"Frontier intelligence for the most demanding work.","visibility":"list","priority":2},
          {"slug":"work","display_name":"Work","description":"Latest workhorse model.","visibility":"list","priority":1},
          {"slug":"hidden","display_name":"Hidden","description":"Fast and affordable agentic coding model.","visibility":"hide","priority":3},
          {"slug":"small","display_name":"Small","description":"Fast and affordable model for easier tasks.","visibility":"list","priority":4}]}
        """#.utf8).write(to: home.appending(path: ".codex/models_cache.json"))
        let models = CommandLineTool.codex.models(home: home.path)
        #expect(models.map(\.id) == ["work", "big", "small"])        // in its own order, hidden ones left out
        #expect(models.first?.name == "Work")
        #expect(CommandLineTool.codex.fastestModel(home: home.path) == "small")
        #expect(CommandLineTool.claude.models().map(\.id) == ["haiku", "sonnet", "opus"])
    }

    @Test func claudeCodeTakesActionsByNamingMarginsTools() async throws {
        let answer = #"{"type":"result","is_error":false,"result":"","structured_output":{"say":"Archiving it.","calls":[{"name":"archive","arguments_json":"{\"id\":\"t1\"}"},{"name":"archive","arguments_json":"not json"}]}}"#
        let fake = try fakeTool(answer: answer)
        let agent = CommandLineAgent(executable: fake.tool.path, model: "haiku")
        let tool = MCPTool(name: "archive", description: "Archives a conversation.",
                           inputSchema: #"{"type":"object","properties":{"id":{"type":"string"}}}"#)
        let turn = try await agent.next(instructions: "Be brief.", entries: [.request("Archive t1")], tools: [tool])
        #expect(turn.text == "Archiving it.")
        #expect(turn.calls.count == 2 && turn.calls[0].name == "archive" && turn.calls[0].arguments == ["id": .string("t1")])
        #expect(turn.calls[0].problem == nil && turn.calls[1].problem != nil)   // a bad call goes back, not run

        let log = try String(contentsOf: fake.log, encoding: .utf8)
        // Its own tools and MCP servers stay off; Margin's are listed for it, the answer's shape fixed.
        #expect(log.contains("ARG:--tools\nARG:\n") && log.contains("ARG:--strict-mcp-config"))
        #expect(log.contains("ARG:--json-schema") && log.contains("ARG:--model\nARG:haiku"))
        #expect(log.contains("- archive: Archives a conversation.") && log.contains("STDIN:Request:\nArchive t1"))

        // An answer in another shape is sent back to answer again rather than ending the run.
        let prose = try fakeTool(answer: #"{"type":"result","is_error":false,"result":"Done, I archived it."}"#)
        let retry = try await CommandLineAgent(executable: prose.tool.path, model: "").next(instructions: "", entries: [.request("x")], tools: [tool])
        #expect(retry.calls.count == 1 && retry.calls[0].problem != nil)

    }

    /// Codex the same way: the answer's shape in a file (`--output-schema`), its shell
    /// read-only, its tool servers off, and the answer read from the last message it writes.
    @Test func codexTakesActionsTheSameWay() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fake-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appending(path: "log.txt")
        let script = folder.appending(path: "codex")
        let answer = #"{"say":"Archiving it.","calls":[{"name":"archive","arguments_json":"{\"id\":\"t1\"}"}]}"#
        try """
        #!/bin/sh
        for a in "$@"; do printf '%s\\n' "ARG:$a" >> "\(log.path)"; done
        printf 'STDIN:%s\\n' "$(cat)" >> "\(log.path)"
        last=""; schema=""
        while [ $# -gt 0 ]; do
          case "$1" in --output-last-message) last="$2";; --output-schema) schema="$2";; esac
          shift
        done
        cat "$schema" >> "\(log.path)"
        printf '%s' '\(answer)' > "$last"
        echo "working"
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let tool = MCPTool(name: "archive", description: "Archives a conversation.",
                           inputSchema: #"{"type":"object","properties":{"id":{"type":"string"}}}"#)
        let agent = CommandLineAgent(tool: .codex, executable: script.path, model: "small")
        let turn = try await agent.next(instructions: "Be brief.", entries: [.request("Archive t1")], tools: [tool])
        #expect(turn.text == "Archiving it.")
        #expect(turn.calls.count == 1 && turn.calls[0].arguments == ["id": .string("t1")] && turn.calls[0].problem == nil)
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.contains("ARG:--sandbox\nARG:read-only") && text.contains("ARG:mcp_servers={}") && text.contains("ARG:--ephemeral"))
        #expect(text.contains("ARG:--model\nARG:small") && text.contains("- archive: Archives a conversation."))
        #expect(text.contains("STDIN:Request:\nArchive t1") && text.contains(#""additionalProperties":false"#))
        #expect(agent.attribution == String(localized: "by ChatGPT", comment: "Who wrote an assistant answer"))
    }

    @Test func theToolsAreLookedForWhereTheyInstallThemselves() {
        let claude = CommandLineTool.claude.candidates(home: "/Users/x")
        #expect(claude.contains("/Users/x/.local/bin/claude") && claude.contains("/opt/homebrew/bin/claude") && claude.contains("/Users/x/.claude/local/claude"))
        #expect(CommandLineTool.codex.candidates(home: "/Users/x").contains("/opt/homebrew/bin/codex"))
        #expect(AssistantProvider.claudeCode.usesCommandLine && AssistantProvider.claudeCode.actionSupport == .yes)
        #expect(AssistantProvider.codex.actionSupport == .yes)
        #expect(AssistantSettings(provider: .claudeCode).model == "haiku")   // the fastest, for mail
        #expect(AssistantSettings(provider: .claude).model == "claude-haiku-5-5")
        #expect(CommandLineTool.codex.candidates(home: "/Users/x").first == "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex")
        #expect(AssistantProvider.codex.title == "ChatGPT (your subscription)" && AssistantProvider.codex.name == "ChatGPT")
    }

    /// A non-zero exit carrying Claude Code's JSON error extracts `result` cleanly instead of
    /// slicing raw JSON, and turns "Not logged in" into `AssistantError.needsSignIn`.
    @Test func claudeJSONErrorsAreParsedCleanlyOnNonZeroExit() async throws {
        let padding = String(repeating: "x", count: 400)
        let notLoggedIn = #"{"padding":"\#(padding)","is_error":true,"num_turns":1,"subtype":"success","result":"Not logged in · Please run /login","type":"result"}"#
        let fakeLogin = try fakeTool(answer: notLoggedIn, status: 1)
        let tool = MCPTool(name: "archive", description: "Archives.", inputSchema: #"{"type":"object","properties":{}}"#)
        await #expect(throws: AssistantError.needsSignIn("Claude Code")) {
            _ = try await CommandLineAgent(tool: .claude, executable: fakeLogin.tool.path, model: "haiku")
                .next(instructions: "", entries: [.request("x")], tools: [tool])
        }
        await #expect(throws: AssistantError.needsSignIn("Claude Code")) {
            _ = try await CommandLineModel(tool: .claude, executable: fakeLogin.tool.path, model: "haiku")
                .reply(ModelRequest(task: .reply, instructions: "Write.", prompt: "x"))
        }
        #expect(AssistantError.needsSignIn("Claude Code").localizedDescription == "Claude Code isn't signed in. Sign in from Settings → AI.")

        let rateLimit = #"{"padding":"\#(padding)","is_error":true,"result":"You've reached your Haiku limit.","type":"result"}"#
        let fakeLimit = try fakeTool(answer: rateLimit, status: 1)
        await #expect(throws: AssistantError.badResponse("You've reached your Haiku limit.")) {
            _ = try await CommandLineAgent(tool: .claude, executable: fakeLimit.tool.path, model: "haiku")
                .next(instructions: "", entries: [.request("x")], tools: [tool])
        }
    }

    /// Claude Desktop's downloaded Claude Code binary is picked up newest version first.
    @Test func claudeDesktopExecutablesAreFoundNewestFirst() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "home-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let older = home.appending(path: "Library/Application Support/Claude/claude-code/2.1.9/claude")
        let newer = home.appending(path: "Library/Application Support/Claude/claude-code/2.1.330/4262a127/claude.app/Contents/MacOS/claude")
        for binary in [older, newer] {
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\n".write(to: binary, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        }
        let found = CommandLineTool.claudeDesktopExecutables(home: home.path).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        #expect(found == [newer.resolvingSymlinksInPath().path, older.resolvingSymlinksInPath().path])
        #expect(CommandLineTool.claude.candidates(home: home.path).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }.contains(newer.resolvingSymlinksInPath().path))
    }

    /// Sign-in status checks and one-click browser sign-in (`claude auth login`, `codex login`).
    @Test func signInStatusAndSignInFlowWorkForBothTools() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "auth-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let claudeFlag = folder.appending(path: "claude-ok")
        let claude = folder.appending(path: "claude")
        try """
        #!/bin/sh
        if [ "$1" = "auth" ] && [ "$2" = "status" ]; then
          if [ -f "\(claudeFlag.path)" ]; then echo '{"loggedIn":true}'; else echo '{"loggedIn":false}'; fi
          exit 0
        fi
        if [ "$1" = "auth" ] && [ "$2" = "login" ]; then
          touch "\(claudeFlag.path)"
          exit 0
        fi
        exit 1
        """.write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)

        #expect(CommandLineTool.claude.isSignedIn(executable: claude.path) == false)
        #expect(try await CommandLineTool.claude.signIn(executable: claude.path) == true)
        #expect(CommandLineTool.claude.isSignedIn(executable: claude.path) == true)

        let codexFlag = folder.appending(path: "codex-ok")
        let codex = folder.appending(path: "codex")
        try """
        #!/bin/sh
        if [ "$1" = "login" ] && [ "$2" = "status" ]; then
          if [ -f "\(codexFlag.path)" ]; then echo "Logged in"; exit 0; else echo "Not logged in"; exit 1; fi
        fi
        if [ "$1" = "login" ]; then
          touch "\(codexFlag.path)"
          exit 0
        fi
        exit 1
        """.write(to: codex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)

        #expect(CommandLineTool.codex.isSignedIn(executable: codex.path) == false)
        #expect(try await CommandLineTool.codex.signIn(executable: codex.path) == true)
        #expect(CommandLineTool.codex.isSignedIn(executable: codex.path) == true)
    }

    /// Google Antigravity (`agy`) and Grok Build (`grok`) both run in headless JSON mode and parse
    /// their model lists cleanly.
    @Test func agyAndGrokTakeActionsAndParseModels() async throws {
        let agyModels = CommandLineTool.parseAgyModels("Fetching available models...\ngemini-4-neon-low\tGemini 4 Neon (Low)\nclaude-sonnet-5-5-low\tClaude Sonnet 5.5 (Low)\n")
        #expect(agyModels.map(\.id) == ["gemini-4-neon-low", "claude-sonnet-5-5-low"])
        #expect(agyModels.first?.name == "Gemini 4 Neon (Low)")

        let grokModels = CommandLineTool.parseGrokModels("Available models:\n  * grok-4.7 (default)\n  - grok-4.7-build-fast\n")
        #expect(grokModels.map(\.id) == ["grok-4.7", "grok-4.7-build-fast"])

        let tool = MCPTool(name: "archive", description: "Archives.", inputSchema: #"{"type":"object","properties":{"id":{"type":"string"}}}"#)
        let agyFake = try fakeTool(answer: #"{"status":"SUCCESS","response":"{\"say\":\"Done.\",\"calls\":[]}","structured_output":{"say":"Done.","calls":[{"name":"archive","arguments_json":"{\"id\":\"t1\"}"}]}}"#)
        let agyTurn = try await CommandLineAgent(tool: .agy, executable: agyFake.tool.path, model: "gemini-4-neon-low")
            .next(instructions: "Be brief.", entries: [.request("Archive t1")], tools: [tool])
        #expect(agyTurn.text == "Done." && agyTurn.calls.count == 1 && agyTurn.calls[0].arguments == ["id": .string("t1")])
        let agyLog = try String(contentsOf: agyFake.log, encoding: .utf8)
        #expect(agyLog.contains("ARG:--sandbox") && agyLog.contains("ARG:--mode\nARG:plan"))
        #expect(agyLog.contains("ARG:--disable-slash-commands") && agyLog.contains("ARG:--json-schema") && agyLog.contains("ARG:-p"))

        let grokFake = try fakeTool(answer: #"{"text":"{\"say\":\"Archived.\",\"calls\":[{\"name\":\"archive\",\"arguments_json\":\"{\\\"id\\\":\\\"t2\\\"}\"}]}","stopReason":"end_turn"}"#)
        let grokTurn = try await CommandLineAgent(tool: .grok, executable: grokFake.tool.path, model: "grok-4.7-build-fast")
            .next(instructions: "Be brief.", entries: [.request("Archive t2")], tools: [tool])
        #expect(grokTurn.text == "Archived." && grokTurn.calls.count == 1 && grokTurn.calls[0].arguments == ["id": .string("t2")])
        let grokLog = try String(contentsOf: grokFake.log, encoding: .utf8)
        #expect(grokLog.contains("ARG:--sandbox\nARG:enabled") && grokLog.contains("ARG:--system-prompt-file") && grokLog.contains("ARG:--prompt-file"))
        #expect(grokLog.contains("ARG:--no-memory") && grokLog.contains("ARG:--disable-web-search") && grokLog.contains("ARG:--json-schema"))
    }
}
#endif
