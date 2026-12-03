import Foundation

/// A model to pick: its id, the name people know it by, and what it's good at.
public struct ModelChoice: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var detail: String

    public init(id: String, name: String, detail: String = "") {
        self.id = id
        self.name = name
        self.detail = detail
    }
}

/// Claude Code and Codex, the coding tools people already have on their Mac, used as the
/// assistant: Margin runs the tool for each request, so it answers with the person's own
/// subscription and their sign-in stays with the tool. Mac only: iPhone and iPad can't run
/// other programs. Each request starts the tool afresh, so it takes a few seconds.
public enum CommandLineTool: String, CaseIterable, Sendable {
    case claude, codex

    var executableName: String { rawValue }

    /// Places the tools install themselves, then the person's shell, which knows the rest.
    func candidates(home: String = NSHomeDirectory()) -> [String] {
        let name = executableName
        var paths = ["\(home)/.local/bin/\(name)", "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)",
                     "\(home)/.npm-global/bin/\(name)", "\(home)/.bun/bin/\(name)", "\(home)/.volta/bin/\(name)"]
        if self == .claude { paths.insert("\(home)/.claude/local/claude", at: 1) }
        if self == .codex {
            // The ChatGPT app carries Codex inside it, signed in with the same account.
            paths.insert(contentsOf: ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                                      "\(home)/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                                      "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex"], at: 0)
            paths.append("\(home)/.cargo/bin/codex")
        }
        return paths
    }

    /// Model names Claude Code takes, newest of each; Codex's come from `models()`.
    public var modelChoices: [String] { models().map(\.id) }

    /// The models to pick from, quickest and cheapest first for Claude Code; for Codex the ones
    /// the ChatGPT app lists (from the list Codex keeps, `~/.codex/models_cache.json`).
    public func models(home: String = NSHomeDirectory()) -> [ModelChoice] {
        switch self {
        case .claude:
            return [ModelChoice(id: "haiku", name: "Haiku", detail: String(localized: "Fastest and cheapest")),
                    ModelChoice(id: "sonnet", name: "Sonnet", detail: String(localized: "Balanced")),
                    ModelChoice(id: "opus", name: "Opus", detail: String(localized: "Most capable, slowest"))]
        case .codex:
            let url = URL(fileURLWithPath: home).appending(path: ".codex/models_cache.json")
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = object["models"] as? [[String: Any]] else { return [] }
            return list
                .filter { ($0["visibility"] as? String ?? "list") == "list" }
                .sorted { ($0["priority"] as? Int ?? 99) < ($1["priority"] as? Int ?? 99) }
                .compactMap { model in
                    guard let id = model["slug"] as? String else { return nil }
                    return ModelChoice(id: id, name: model["display_name"] as? String ?? id, detail: model["description"] as? String ?? "")
                }
        }
    }

    /// The quickest, cheapest model Codex offers (its description says "fast" and
    /// "affordable" or "cheap"), for mail; nil to leave it to Codex.
    public func fastestModel(home: String = NSHomeDirectory()) -> String? {
        switch self {
        case .claude: return "haiku"
        case .codex:
            return models(home: home).first { choice in
                let text = choice.detail.lowercased()
                return text.contains("fast") && (text.contains("affordable") || text.contains("cheap")) && !text.contains("coding")
            }?.id
        }
    }

    #if os(macOS)
    private static let found = FoundPaths()

    /// Where the tool is on this Mac, or nil when it isn't installed. Remembered, so starting
    /// Margin never waits on it; `refresh` looks again (after installing one, say).
    public func locate(refresh: Bool = false) -> String? {
        if !refresh, let known = Self.found.get(self) { return known }
        let path = search()
        Self.found.set(self, path)
        return path
    }

    private final class FoundPaths: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [CommandLineTool: String?] = [:]
        func get(_ tool: CommandLineTool) -> String?? { lock.withLock { paths[tool] } }
        func set(_ tool: CommandLineTool, _ path: String?) { lock.withLock { paths[tool] = .some(path) } }
    }

    private func search() -> String? {
        let manager = FileManager.default
        if let found = candidates().first(where: { manager.isExecutableFile(atPath: $0) }) { return found }
        guard let output = try? CommandLineRunner.run(executable: "/bin/zsh", arguments: ["-lc", "command -v \(executableName)"],
                                                       input: nil, timeout: 5).output else { return nil }
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") && manager.isExecutableFile(atPath: path) ? path : nil
    }
    #endif
}

#if os(macOS)
/// Runs a program and gives back what it wrote, with a time limit.
enum CommandLineRunner {
    struct Result { var output: String; var errors: String; var status: Int32 }

    /// The usual places programs live, ahead of what a Mac app is given: tools started from
    /// Terminal find their helpers (node, git) there.
    static var searchPath: String {
        let home = NSHomeDirectory()
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin",
                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        var seen = Set<String>()
        return (extra + current).filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    /// What the tools run with: the usual places for their helpers, and nothing they'd do on
    /// their own beside the answer (update checks, telemetry), which took most of their start.
    static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchPath
        environment["NO_COLOR"] = "1"
        environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        environment["DISABLE_AUTOUPDATER"] = "1"
        return environment
    }

    /// Runs a program and hands over each line it writes as it comes, for answers shown while
    /// they're written. Ends with what went wrong, in the program's words, when it fails.
    static func lines(executable: String, arguments: [String], input: String?, timeout: TimeInterval,
                      directory: URL? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = environment
            if let directory { process.currentDirectoryURL = directory }
            let output = Pipe(), errors = Pipe(), inputPipe = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = inputPipe
            let buffer = LineBuffer()
            let collected = Collected()
            output.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                collected.add(out: data)
                for line in buffer.add(data) { continuation.yield(line) }
            }
            errors.fileHandleForReading.readabilityHandler = { collected.add(err: $0.availableData) }
            process.terminationHandler = { finished in
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                let rest = output.fileHandleForReading.readDataToEndOfFile()
                collected.add(out: rest)
                for line in buffer.add(rest) + buffer.flush() { continuation.yield(line) }
                collected.add(err: errors.fileHandleForReading.readDataToEndOfFile())
                if finished.terminationStatus == 0 {
                    continuation.finish()
                } else {
                    continuation.finish(throwing: AssistantError.badResponse(String(
                        ([collected.err, collected.out].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
                         ?? String(localized: "It stopped without an answer.")).suffix(300))))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.finish(throwing: error)
                return
            }
            if let input { inputPipe.fileHandleForWriting.write(Data(input.utf8)) }
            try? inputPipe.fileHandleForWriting.close()
            nonisolated(unsafe) let running = process
            nonisolated(unsafe) let timer = DispatchWorkItem { if running.isRunning { running.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            continuation.onTermination = { _ in
                timer.cancel()
                if running.isRunning { running.terminate() }
            }
        }
    }

    /// Splits what arrives into whole lines.
    private final class LineBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = Data()
        func add(_ data: Data) -> [String] {
            lock.withLock {
                pending.append(data)
                var lines: [String] = []
                while let end = pending.firstIndex(of: 0x0A) {
                    lines.append(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                    pending.removeSubrange(pending.startIndex...end)
                }
                return lines
            }
        }
        func flush() -> [String] {
            lock.withLock {
                defer { pending = Data() }
                return pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)]
            }
        }
    }

    static func run(executable: String, arguments: [String], input: String?, timeout: TimeInterval,
                    directory: URL? = nil) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = directory }
        let output = Pipe(), errors = Pipe(), inputPipe = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = inputPipe
        // Read both pipes while it runs, so a long answer can't fill one and stall the tool.
        let collected = Collected()
        output.fileHandleForReading.readabilityHandler = { collected.add(out: $0.availableData) }
        errors.fileHandleForReading.readabilityHandler = { collected.add(err: $0.availableData) }
        try process.run()
        if let input { inputPipe.fileHandleForWriting.write(Data(input.utf8)) }
        try? inputPipe.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            // Whoever asked stopped waiting (an attachment check past its limit): stop the tool too.
            if Task.isCancelled {
                process.terminate()
                throw CancellationError()
            }
            if Date() > deadline {
                process.terminate()
                throw AssistantError.badResponse(String(localized: "It took too long to answer."))
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        collected.add(out: output.fileHandleForReading.readDataToEndOfFile())
        collected.add(err: errors.fileHandleForReading.readDataToEndOfFile())
        return Result(output: collected.out, errors: collected.err, status: process.terminationStatus)
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var outData = Data(), errData = Data()
        func add(out data: Data) { lock.withLock { outData.append(data) } }
        func add(err data: Data) { lock.withLock { errData.append(data) } }
        var out: String { lock.withLock { String(decoding: outData, as: UTF8.self) } }
        var err: String { lock.withLock { String(decoding: errData, as: UTF8.self) } }
    }
}

/// The assistant answered by Claude Code or Codex. Every answer is asked for as JSON in the
/// same shapes the hosted models use, then read with the same decoders.
public struct CommandLineModel: MailLanguageModel {
    public let tool: CommandLineTool
    public let executable: String
    /// A model the tool knows ("sonnet", "opus", "haiku" for Claude Code); empty for its default.
    public let model: String

    public init(tool: CommandLineTool, executable: String, model: String) {
        self.tool = tool
        self.executable = executable
        self.model = model
    }

    public var attribution: String {
        switch tool {
        case .claude: String(localized: "by Claude Code", comment: "Who wrote an assistant answer")
        case .codex: String(localized: "by ChatGPT", comment: "Who wrote an assistant answer")
        }
    }

    /// Less than the hosted models get: the tool reads every word before it starts answering,
    /// and mail rarely needs more.
    public var transcriptBudget: Int { 24_000 }

    public func summary(_ request: ModelRequest) async throws -> ThreadSummary { try AnswerSchema.decodeSummary(try await json(request)) }
    public func labels(_ request: ModelRequest) async throws -> [String] { try AnswerSchema.decodeLabels(try await json(request)) }
    public func reply(_ request: ModelRequest) async throws -> String { try AnswerSchema.decodeReply(try await json(request)) }
    public func answer(_ request: ModelRequest) async throws -> MailAnswer { try AnswerSchema.decodeAnswer(try await json(request)) }

    /// Claude Code's answer shown as it's written; Codex hands it over whole.
    public func answer(_ request: ModelRequest, partial: @escaping @Sendable (String) async -> Void) async throws -> MailAnswer {
        try AnswerSchema.decodeAnswer(Data(try await streamed(request, key: "answer", partial: partial).utf8))
    }

    public func reply(_ request: ModelRequest, partial: @escaping @Sendable (String) async -> Void) async throws -> String {
        try AnswerSchema.decodeReply(Data(try await streamed(request, key: "body", partial: partial).utf8))
    }

    /// The JSON answer, with the text of `key` handed over as Claude Code writes it.
    private func streamed(_ request: ModelRequest, key: String, partial: @escaping @Sendable (String) async -> Void) async throws -> String {
        let (system, prompt) = try Self.asJSON(request)
        guard tool == .claude else { return try await run(system: system, prompt: prompt) }
        var reader = StreamedAnswer(partial: partial, key: key)
        var final: String?
        let arguments = Self.claudeArguments(system: system, model: model, streaming: true)
        for try await line in CommandLineRunner.lines(executable: executable, arguments: arguments, input: prompt,
                                                      timeout: 240, directory: Self.workFolder) {
            guard let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "stream_event":
                let inner = event["event"] as? [String: Any]
                let delta = inner?["delta"] as? [String: Any]
                if inner?["type"] as? String == "content_block_delta", delta?["type"] as? String == "text_delta",
                   let text = delta?["text"] as? String {
                    await reader.add(text)
                }
            case "result":
                if event["is_error"] as? Bool == true {
                    throw AssistantError.badResponse(String((event["result"] as? String ?? String(localized: "It stopped without an answer.")).suffix(300)))
                }
                final = event["result"] as? String
            default:
                break
            }
        }
        return final ?? reader.text
    }

    /// A rule's parts are their own JSON, asked for in the instructions.
    public func ruleParts(_ request: ModelRequest) async throws -> RuleParts {
        try RuleParts.parse(try await run(system: request.instructions, prompt: request.prompt))
    }

    /// The answer as JSON in the task's shape.
    private func json(_ request: ModelRequest) async throws -> Data {
        let (system, prompt) = try Self.asJSON(request)
        return Data(try await run(system: system, prompt: prompt).utf8)
    }

    /// The request with the task's JSON shape spelled out in the instructions.
    static func asJSON(_ request: ModelRequest) throws -> (system: String, prompt: String) {
        let schema = AnswerSchema.schema(for: request.task)
        let schemaText = String(decoding: try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]), as: UTF8.self)
        return (request.instructions + "\n\nAnswer with one JSON object that matches this JSON Schema and nothing else:\n" + schemaText,
                request.prompt)
    }

    /// An empty folder to run in, so no project's instructions are picked up.
    static var workFolder: URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Margin Assistant", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Print mode with nothing extra: no tools, no connectors or MCP servers (they took most of
    /// its start), nothing saved.
    static func claudeArguments(system: String, model: String, streaming: Bool) -> [String] {
        var arguments = ["-p", "--tools", "", "--strict-mcp-config", "--no-session-persistence", "--system-prompt", system]
        arguments += streaming ? ["--output-format", "stream-json", "--include-partial-messages", "--verbose"] : ["--output-format", "text"]
        if !model.isEmpty { arguments += ["--model", model] }
        return arguments
    }

    /// Runs the tool once, with no tools of its own and nothing saved, in an empty folder so
    /// it picks up no project's instructions.
    func run(system: String, prompt: String) async throws -> String {
        let tool = tool, executable = executable, model = model
        // Detached, so the wait for the tool blocks no shared thread; cancelling the caller is
        // passed on, and the tool is stopped (`CommandLineRunner.run`).
        let work = Task.detached(priority: .userInitiated) {
            let folder = Self.workFolder
            switch tool {
            case .claude:
                let arguments = Self.claudeArguments(system: system, model: model, streaming: false)
                let result = try CommandLineRunner.run(executable: executable, arguments: arguments, input: prompt, timeout: 240, directory: folder)
                return try Self.answer(result)
            case .codex:
                let last = folder.appending(path: "codex-\(UUID().uuidString).txt")
                defer { try? FileManager.default.removeItem(at: last) }
                // Nothing saved, nothing run, a quick answer, and none of the tool servers in its
                // settings (one of which can be Margin itself).
                var arguments = ["exec", "--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only",
                                 "-c", "model_reasoning_effort=low", "-c", "mcp_servers={}", "--output-last-message", last.path]
                if !model.isEmpty { arguments += ["--model", model] }
                arguments.append(system + "\n\n---\n\n" + prompt)
                let result = try CommandLineRunner.run(executable: executable, arguments: arguments, input: nil, timeout: 240, directory: folder)
                if let text = try? String(contentsOf: last, encoding: .utf8), !text.isEmpty { return text }
                return try Self.answer(result)
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// What the tool answered, or what went wrong in its own words (a usage limit, a sign-in).
    static func answer(_ result: CommandLineRunner.Result) throws -> String {
        let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status == 0, !text.isEmpty { return text }
        let problem = [result.errors, result.output].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? String(localized: "It stopped without an answer.")
        throw AssistantError.badResponse(String(problem.suffix(300)))
    }
}
/// Claude Code taking actions. Its own tools stay off (no shell, no files, no MCP servers):
/// each step it's sent the conversation so far and Margin's tools as text, and answers with
/// the calls it wants as JSON in a fixed shape (`--json-schema`). Margin runs them with the
/// same handlers and permission switches as for every other provider. Each step starts the
/// tool afresh, so a run takes a few seconds a step.
public struct CommandLineAgent: AgentStepModel {
    /// Claude Code, or Codex (ChatGPT with the person's subscription), which works the same
    /// way: its answer held to the shape below (`--output-schema`), its own shell sandboxed
    /// read-only and its tool servers off.
    public let tool: CommandLineTool
    public let executable: String
    /// "haiku", "sonnet", "opus" or a Codex model; empty for its default.
    public let model: String

    public init(tool: CommandLineTool = .claude, executable: String, model: String) {
        self.tool = tool
        self.executable = executable
        self.model = model
    }

    public var attribution: String {
        switch tool {
        case .claude: String(localized: "by Claude Code", comment: "Who wrote an assistant answer")
        case .codex: String(localized: "by ChatGPT", comment: "Who wrote an assistant answer")
        }
    }
    /// The whole conversation is sent again each step, so results are kept shorter than for
    /// the hosted providers.
    public var resultBudget: Int { 20_000 }

    public func next(instructions: String, entries: [AgentEntry], tools: [MCPTool]) async throws -> AgentTurn {
        if tool == .codex { return try await codexNext(instructions: instructions, entries: entries, tools: tools) }
        let arguments = Self.arguments(system: Self.system(instructions, tools: tools), model: model)
        var lines: [String] = []
        // Lines, not a blocking run: stopping the run ends the stream, which ends the tool.
        for try await line in CommandLineRunner.lines(executable: executable, arguments: arguments, input: Self.transcript(entries),
                                                      timeout: 300, directory: CommandLineModel.workFolder) {
            lines.append(line)
        }
        try Task.checkCancellation()
        return try Self.turn(from: lines.joined(separator: "\n"), step: entries.count)
    }

    /// What every answer must look like: words, and the calls to make (none when done). Closed
    /// to other fields, as OpenAI's structured output requires.
    static let answerSchema = #"{"type":"object","properties":{"say":{"type":"string"},"calls":{"type":"array","items":{"type":"object","properties":{"name":{"type":"string"},"arguments_json":{"type":"string"}},"required":["name","arguments_json"],"additionalProperties":false}}},"required":["say","calls"],"additionalProperties":false}"#

    /// One step with Codex: the instructions and tools as its prompt, the conversation so far
    /// on stdin, and the answer read from the file it writes its last message to.
    private func codexNext(instructions: String, entries: [AgentEntry], tools: [MCPTool]) async throws -> AgentTurn {
        let folder = CommandLineModel.workFolder
        let run = UUID().uuidString
        let schema = folder.appending(path: "codex-schema-\(run).json")
        let last = folder.appending(path: "codex-answer-\(run).txt")
        defer {
            try? FileManager.default.removeItem(at: schema)
            try? FileManager.default.removeItem(at: last)
        }
        try Data(Self.answerSchema.utf8).write(to: schema)
        let arguments = Self.codexArguments(system: Self.system(instructions, tools: tools), model: model, schema: schema.path, last: last.path)
        var lines: [String] = []
        for try await line in CommandLineRunner.lines(executable: executable, arguments: arguments, input: Self.transcript(entries),
                                                      timeout: 300, directory: folder) {
            lines.append(line)
        }
        try Task.checkCancellation()
        guard let text = try? String(contentsOf: last, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let said = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            throw AssistantError.badResponse(String((said.isEmpty ? String(localized: "It stopped without an answer.") : said).suffix(300)))
        }
        return Self.turn(answer: (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], step: entries.count)
    }

    /// Codex once, with nothing saved, its shell read-only, none of its tool servers (one of
    /// which can be Margin itself), and the answer held to `schema`.
    static func codexArguments(system: String, model: String, schema: String, last: String) -> [String] {
        var arguments = ["exec", "--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only",
                         "-c", "model_reasoning_effort=low", "-c", "mcp_servers={}",
                         "--output-schema", schema, "--output-last-message", last]
        if !model.isEmpty { arguments += ["--model", model] }
        arguments.append(system + "\n\nYour own shell and tools aren't needed: everything goes through the \"calls\" field. The conversation so far follows.")
        return arguments
    }

    /// Print mode with no tools of its own, no MCP servers, nothing saved, and the answer in
    /// the shape above.
    static func arguments(system: String, model: String) -> [String] {
        var arguments = ["-p", "--tools", "", "--strict-mcp-config", "--no-session-persistence", "--system-prompt", system,
                         "--output-format", "json", "--json-schema", answerSchema]
        if !model.isEmpty { arguments += ["--model", model] }
        return arguments
    }

    static func system(_ instructions: String, tools: [MCPTool]) -> String {
        let list = tools.map { tool -> String in
            let schema = (try? JSONSerialization.data(withJSONObject: AgentLoop.schema(tool), options: [.sortedKeys]))
                .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "- \(tool.name): \(tool.description)\n  Arguments (JSON Schema): \(schema)"
        }.joined(separator: "\n")
        return instructions + """


        How you use tools here: Margin's tools below are not tools in this session, so don't look for them among \
        yours. You use one by writing it in the "calls" field of your structured answer, with its name and its \
        arguments as the text of a JSON object in "arguments_json" ("{}" when it takes none). Margin reads that \
        field, runs each call, and starts you again with the results added to the conversation ("Result of …"). So \
        every tool listed here is available: writing it in "calls" is how it's called. Put several calls in one \
        answer when they don't depend on each other. When the work is done, answer with "calls" empty and your \
        closing words in "say".

        Margin's tools:
        \(list)
        """
    }

    /// The conversation so far as text: the request, then each answer and what its calls returned.
    static func transcript(_ entries: [AgentEntry]) -> String {
        entries.map { entry -> String in
            switch entry {
            case .request(let text):
                return "Request:\n" + text
            case .turn(let turn):
                var parts = turn.text.isEmpty ? [] : ["You said: " + turn.text]
                for call in turn.calls {
                    let arguments = (try? JSONSerialization.data(withJSONObject: call.arguments.mapValues(\.any), options: [.sortedKeys]))
                        .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                    parts.append("You wrote in calls: \(call.name) [\(call.id)] with \(arguments)")
                }
                return parts.joined(separator: "\n")
            case .results(let results):
                return results.map { result in
                    (result.isError ? "Error from" : "Result of") + " \(result.name) [\(result.callID)]:\n" + result.text
                }.joined(separator: "\n\n")
            }
        }.joined(separator: "\n\n")
    }

    /// The tool's JSON output read as a turn. An answer not in the shape asked for comes back
    /// as a call the loop doesn't run, so the model is told and answers again rather than the
    /// run ending on it.
    static func turn(from output: String, step: Int) throws -> AgentTurn {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] else {
            throw AssistantError.badResponse(String(output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)))
        }
        if object["is_error"] as? Bool == true {
            throw AssistantError.badResponse(String((object["result"] as? String ?? String(localized: "It stopped without an answer.")).suffix(300)))
        }
        let answer = object["structured_output"] as? [String: Any]
            ?? (object["result"] as? String).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        return turn(answer: answer, step: step)
    }

    /// An answer object (`say` and `calls`) as a turn.
    static func turn(answer: [String: Any]?, step: Int) -> AgentTurn {
        guard let answer, let rawCalls = answer["calls"] as? [[String: Any]] else {
            return AgentTurn(text: "", calls: [AgentToolCall(
                id: "s\(step)-0", name: "", arguments: [:],
                problem: #"Your answer wasn't a JSON object with "say" and "calls". Answer again in that shape."#
            )])
        }
        let calls = rawCalls.enumerated().map { index, raw -> AgentToolCall in
            let name = raw["name"] as? String ?? ""
            let text = raw["arguments_json"] as? String ?? "{}"
            let arguments = AgentLoop.arguments(fromJSON: text)
            return AgentToolCall(id: "s\(step)-\(index + 1)", name: name, arguments: arguments ?? [:],
                                 problem: arguments == nil ? "arguments_json wasn't the text of a JSON object. Make the call again." : nil)
        }
        return AgentTurn(text: answer["say"] as? String ?? "", calls: calls)
    }
}

#endif
