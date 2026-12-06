import Foundation
#if os(macOS)
import Darwin
#endif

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
    case claude, codex, agy, grok

    var executableName: String { rawValue }

    /// The tool's name for messages ("Claude Code", "ChatGPT", "Antigravity", "Grok").
    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "ChatGPT"
        case .agy: "Antigravity"
        case .grok: "Grok"
        }
    }

    /// The tool behind a command-line assistant provider, if any.
    public static func tool(for provider: AssistantProvider) -> CommandLineTool? {
        switch provider {
        case .claudeCode: .claude
        case .codex: .codex
        case .antigravity: .agy
        case .grokCLI: .grok
        default: nil
        }
    }

    /// Places the tools install themselves, then the person's shell, which knows the rest.
    func candidates(home: String = NSHomeDirectory()) -> [String] {
        let name = executableName
        var paths = ["\(home)/.local/bin/\(name)", "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)",
                     "\(home)/.npm-global/bin/\(name)", "\(home)/.bun/bin/\(name)", "\(home)/.volta/bin/\(name)"]
        if self == .claude {
            paths.insert("\(home)/.claude/local/claude", at: 1)
            // Claude Desktop downloads Claude Code into Application Support for its Code tab.
            paths.append(contentsOf: Self.claudeDesktopExecutables(home: home))
        }
        if self == .codex {
            // The ChatGPT app carries Codex inside it, signed in with the same account.
            paths.insert(contentsOf: ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                                      "\(home)/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                                      "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex"], at: 0)
            paths.append("\(home)/.cargo/bin/codex")
        }
        return paths
    }

    /// Claude Code binaries installed by the Claude desktop app, newest version first.
    static func claudeDesktopExecutables(home: String) -> [String] {
        let manager = FileManager.default
        let root = URL(fileURLWithPath: home).appending(path: "Library/Application Support/Claude/claude-code", directoryHint: .isDirectory)
        guard let versions = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var found: [String] = []
        for version in versions.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }) {
            for direct in [version.appending(path: "claude").path, version.appending(path: "claude.app/Contents/MacOS/claude").path]
            where manager.isExecutableFile(atPath: direct) {
                found.append(direct)
            }
            if let children = try? manager.contentsOfDirectory(at: version, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    for nested in [child.appending(path: "claude.app/Contents/MacOS/claude").path, child.appending(path: "claude").path]
                    where manager.isExecutableFile(atPath: nested) {
                        found.append(nested)
                    }
                }
            }
        }
        return found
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
        case .agy, .grok:
            return []
        }
    }

    #if os(macOS)
    /// Fetches live model lists for CLI tools that expose a `models` subcommand (`agy models`, `grok models`).
    public func fetchModels(executable: String? = nil) -> [ModelChoice] {
        switch self {
        case .claude, .codex:
            return models()
        case .agy:
            guard let path = executable ?? locate(),
                  let result = try? CommandLineRunner.run(executable: path, arguments: ["models"], input: nil, timeout: 15,
                                                          directory: CommandLineModel.workFolder),
                  result.status == 0 else { return [] }
            return Self.parseAgyModels(result.output)
        case .grok:
            guard let path = executable ?? locate(),
                  let result = try? CommandLineRunner.run(executable: path, arguments: ["models"], input: nil, timeout: 15,
                                                          directory: CommandLineModel.workFolder),
                  result.status == 0 else { return [] }
            return Self.parseGrokModels(result.output)
        }
    }
    #endif

    /// Parses tab-separated lines from `agy models`: `<id>\t<Display Name>`.
    static func parseAgyModels(_ output: String) -> [ModelChoice] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let id = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let name = String(parts[1]).trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, !name.isEmpty else { return nil }
            return ModelChoice(id: id, name: name)
        }
    }

    /// Parses bullet lines from `grok models`: `  * grok-4.7 (default)` / `  - grok-4.7-build-fast`.
    static func parseGrokModels(_ output: String) -> [ModelChoice] {
        var found: [ModelChoice] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("* ") || trimmed.hasPrefix("- ") else { continue }
            let body = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            let isDefault = body.contains("(default)")
            let id = body.replacingOccurrences(of: "(default)", with: "").trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty else { continue }
            let detail = isDefault ? String(localized: "Default") : (id.lowercased().contains("fast") ? String(localized: "Fastest") : "")
            found.append(ModelChoice(id: id, name: id, detail: detail))
        }
        return found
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
        case .agy, .grok:
            return nil
        }
    }

    #if os(macOS)
    private static let found = FoundPaths()
    private static let authStates = AuthStates()

    /// Where the tool is on this Mac, or nil when it isn't installed. Remembered, so starting
    /// Margin never waits on it; `refresh` looks again (after installing one, say).
    public func locate(refresh: Bool = false) -> String? {
        if !refresh, let known = Self.found.get(self) { return known }
        let path = search()
        Self.found.set(self, path)
        return path
    }

    /// Last known sign-in state without running the tool (`nil` until checked or an error reveals it).
    public var cachedSignedIn: Bool? { Self.authStates.get(self) ?? nil }

    /// Remembers a known sign-in state (after a sign-in or a `needsSignIn` error).
    public func setSignedIn(_ signedIn: Bool?) { Self.authStates.set(self, signedIn) }

    /// Whether the tool is signed in to an account (`nil` when it isn't installed or couldn't be
    /// checked). Remembered once checked; pass `refresh: true` to ask the tool again.
    public func isSignedIn(refresh: Bool = false, executable: String? = nil) -> Bool? {
        if !refresh, executable == nil, let known = Self.authStates.get(self) { return known }
        guard let path = executable ?? locate() else {
            if executable == nil { Self.authStates.set(self, nil) }
            return nil
        }
        let status = checkSignedIn(at: path)
        if executable == nil { Self.authStates.set(self, status) }
        return status
    }

    private func checkSignedIn(at executable: String) -> Bool? {
        switch self {
        case .claude:
            guard let result = try? CommandLineRunner.run(executable: executable, arguments: ["auth", "status", "--json"],
                                                          input: nil, timeout: 8, directory: CommandLineModel.workFolder) else { return nil }
            if let object = (try? JSONSerialization.jsonObject(with: Data(result.output.utf8))) as? [String: Any],
               let loggedIn = object["loggedIn"] as? Bool {
                return loggedIn
            }
            if Self.looksLikeSignInProblem(result.output + "\n" + result.errors) { return false }
            return result.status == 0 ? true : nil
        case .codex:
            guard let result = try? CommandLineRunner.run(executable: executable, arguments: ["login", "status"],
                                                          input: nil, timeout: 8, directory: CommandLineModel.workFolder) else { return nil }
            if Self.looksLikeSignInProblem(result.output + "\n" + result.errors) { return false }
            return result.status == 0 ? true : nil
        case .agy, .grok:
            return nil
        }
    }

    /// Starts the tool's own browser sign-in flow (`claude auth login`, `codex login`, or
    /// `grok login --oauth`) and waits for it to finish. Cancelling the task ends the process cleanly.
    public func signIn(executable: String? = nil) async throws -> Bool {
        guard self != .agy else { return false }
        guard let path = executable ?? locate(refresh: true) else { throw AssistantError.unavailable }
        let arguments: [String] = switch self {
        case .claude: ["auth", "login"]
        case .codex: ["login"]
        case .grok: ["login", "--oauth"]
        case .agy: []
        }
        for try await _ in CommandLineRunner.lines(executable: path, arguments: arguments, input: nil,
                                                   timeout: 300, directory: CommandLineModel.workFolder) {}
        try Task.checkCancellation()
        let signedIn = isSignedIn(refresh: true, executable: executable) ?? true
        if executable == nil { setSignedIn(signedIn) }
        return signedIn
    }

    static func looksLikeSignInProblem(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["not logged in", "please run /login", "please log in", "not signed in", "not authenticated",
                "login required", "authentication required", "run codex login", "logged out"].contains { lower.contains($0) }
    }

    private final class FoundPaths: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [CommandLineTool: String?] = [:]
        func get(_ tool: CommandLineTool) -> String?? { lock.withLock { paths[tool] } }
        func set(_ tool: CommandLineTool, _ path: String?) { lock.withLock { paths[tool] = .some(path) } }
    }

    private final class AuthStates: @unchecked Sendable {
        private let lock = NSLock()
        private var states: [CommandLineTool: Bool?] = [:]
        func get(_ tool: CommandLineTool) -> Bool?? { lock.withLock { states[tool] } }
        func set(_ tool: CommandLineTool, _ signedIn: Bool?) { lock.withLock { states[tool] = .some(signedIn) } }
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

    /// Writes `input` to stdin on a background queue with `F_SETNOSIGPIPE` so a process that
    /// exits early cannot crash Margin with `SIGPIPE` or `NSFileHandleOperationException`, and a
    /// large input cannot deadlock with stdout/stderr draining.
    private static func writeInputAsync(_ input: String?, to handle: FileHandle) {
        let fd = handle.fileDescriptor
        if fd >= 0 {
            _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        }
        guard let input, !input.isEmpty else {
            try? handle.close()
            return
        }
        let data = Data(input.utf8)
        DispatchQueue.global(qos: .userInitiated).async {
            try? handle.write(contentsOf: data)
            try? handle.close()
        }
    }

    /// Serializes pipe draining, termination, cancellation, and timeout state for a running process.
    private final class ProcessState: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var timer: DispatchWorkItem?
        private var closed = false
        private var timedOut = false
        private var outEOF = false
        private var errEOF = false

        init(process: Process) { self.process = process }

        func scheduleTimeout(_ timeout: TimeInterval) {
            let item = DispatchWorkItem { [weak self] in
                self?.markTimedOutAndTerminate()
            }
            let shouldSchedule = lock.withLock { () -> Bool in
                guard !closed else { return false }
                timer = item
                return true
            }
            if shouldSchedule {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: item)
            }
        }

        func cancelTimer() {
            let item: DispatchWorkItem? = lock.withLock {
                defer { timer = nil }
                return timer
            }
            item?.cancel()
        }

        func leaveOut(_ group: DispatchGroup) {
            let shouldLeave = lock.withLock {
                guard !outEOF else { return false }
                outEOF = true
                return true
            }
            if shouldLeave { group.leave() }
        }

        func leaveErr(_ group: DispatchGroup) {
            let shouldLeave = lock.withLock {
                guard !errEOF else { return false }
                errEOF = true
                return true
            }
            if shouldLeave { group.leave() }
        }

        var isOutEOF: Bool { lock.withLock { outEOF } }
        var isErrEOF: Bool { lock.withLock { errEOF } }

        var isOpen: Bool { lock.withLock { !closed } }

        func takeFinish() -> Bool? {
            lock.withLock {
                guard !closed else { return nil }
                closed = true
                process = nil
                timer = nil
                return timedOut
            }
        }

        func markTimedOutAndTerminate() {
            let target: Process? = lock.withLock {
                guard !closed else { return nil }
                timedOut = true
                return process
            }
            if let target, target.isRunning { target.terminate() }
        }

        func cancelAndTerminate() {
            let (target, item): (Process?, DispatchWorkItem?) = lock.withLock {
                closed = true
                let t = timer
                timer = nil
                return (process, t)
            }
            item?.cancel()
            if let target, target.isRunning { target.terminate() }
        }
    }

    /// Runs a program and hands over each line it writes as it comes, for answers shown while
    /// they're written. Ends with what went wrong, in the program's words, when it fails.
    static func lines(executable: String, arguments: [String], input: String?, timeout: TimeInterval,
                      directory: URL? = nil, tool: CommandLineTool? = nil) -> AsyncThrowingStream<String, Error> {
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
            let outRead = output.fileHandleForReading
            let errRead = errors.fileHandleForReading
            let buffer = LineBuffer()
            let collected = Collected()
            let state = ProcessState(process: process)
            let drainGroup = DispatchGroup()
            drainGroup.enter()
            drainGroup.enter()

            outRead.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    state.leaveOut(drainGroup)
                    return
                }
                guard state.isOpen else { return }
                collected.add(out: data)
                for line in buffer.add(data) { continuation.yield(line) }
            }
            errRead.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    state.leaveErr(drainGroup)
                    return
                }
                guard state.isOpen else { return }
                collected.add(err: data)
            }
            process.terminationHandler = { finished in
                state.cancelTimer()
                let status = finished.terminationStatus
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = drainGroup.wait(timeout: .now() + .seconds(2))
                    outRead.readabilityHandler = nil
                    errRead.readabilityHandler = nil
                    state.leaveOut(drainGroup)
                    state.leaveErr(drainGroup)
                    if let timedOut = state.takeFinish() {
                        for line in buffer.flush() { continuation.yield(line) }
                        if timedOut {
                            continuation.finish(throwing: AssistantError.badResponse(String(localized: "It took too long to answer.")))
                        } else if status == 0 {
                            continuation.finish()
                        } else {
                            continuation.finish(throwing: Self.failure(output: collected.out, errors: collected.err, tool: tool))
                        }
                    }
                    try? outRead.close()
                    try? errRead.close()
                }
            }
            do {
                try process.run()
            } catch {
                outRead.readabilityHandler = nil
                errRead.readabilityHandler = nil
                state.leaveOut(drainGroup)
                state.leaveErr(drainGroup)
                try? outRead.close()
                try? output.fileHandleForWriting.close()
                try? errRead.close()
                try? errors.fileHandleForWriting.close()
                try? inputPipe.fileHandleForReading.close()
                try? inputPipe.fileHandleForWriting.close()
                continuation.finish(throwing: error)
                return
            }
            writeInputAsync(input, to: inputPipe.fileHandleForWriting)
            state.scheduleTimeout(timeout)
            continuation.onTermination = { _ in
                state.cancelAndTerminate()
                outRead.readabilityHandler = nil
                errRead.readabilityHandler = nil
                state.leaveOut(drainGroup)
                state.leaveErr(drainGroup)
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
        let outRead = output.fileHandleForReading
        let errRead = errors.fileHandleForReading
        // Read both pipes while it runs, so a long answer can't fill one and stall the tool.
        let collected = Collected()
        let state = ProcessState(process: process)
        let drainGroup = DispatchGroup()
        drainGroup.enter()
        drainGroup.enter()
        outRead.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                state.leaveOut(drainGroup)
                return
            }
            collected.add(out: data)
        }
        errRead.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                state.leaveErr(drainGroup)
                return
            }
            collected.add(err: data)
        }
        defer {
            outRead.readabilityHandler = nil
            errRead.readabilityHandler = nil
            state.leaveOut(drainGroup)
            state.leaveErr(drainGroup)
            try? outRead.close()
            try? errRead.close()
        }
        do {
            try process.run()
        } catch {
            try? output.fileHandleForWriting.close()
            try? errors.fileHandleForWriting.close()
            try? inputPipe.fileHandleForReading.close()
            try? inputPipe.fileHandleForWriting.close()
            throw error
        }
        writeInputAsync(input, to: inputPipe.fileHandleForWriting)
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
        _ = drainGroup.wait(timeout: .now() + .seconds(2))
        outRead.readabilityHandler = nil
        errRead.readabilityHandler = nil
        if !state.isOutEOF, let rest = try? outRead.readToEnd() { collected.add(out: rest) }
        if !state.isErrEOF, let rest = try? errRead.readToEnd() { collected.add(err: rest) }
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

    /// Reads the real error message out of a failing CLI run (Claude Code writes structured JSON
    /// to stdout even when exiting non-zero, e.g. `{"is_error":true,"result":"Not logged in…"}`)
    /// and turns sign-in failures into `AssistantError.needsSignIn`.
    static func failure(output: String, errors: String, tool: CommandLineTool?) -> AssistantError {
        let extracted = jsonErrorMessage(in: output) ?? jsonErrorMessage(in: errors)
        let message = extracted
            ?? [errors, output].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return failure(message: message, tool: tool)
    }

    static func failure(message: String?, tool: CommandLineTool?) -> AssistantError {
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (trimmed?.isEmpty == false ? trimmed : nil) ?? String(localized: "It stopped without an answer.")
        if let tool, CommandLineTool.looksLikeSignInProblem(text) {
            tool.setSignedIn(false)
            return .needsSignIn(tool.displayName)
        }
        return .badResponse(String(text.suffix(300)))
    }

    /// Pulls `"result"` or `"error"` out of a JSON object (or the last JSON line of `stream-json`).
    static func jsonErrorMessage(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        func read(_ chunk: Substring) -> String? {
            guard chunk.first == "{",
                  let object = (try? JSONSerialization.jsonObject(with: Data(chunk.utf8))) as? [String: Any] else { return nil }
            if let result = object["result"] as? String, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               (object["is_error"] as? Bool == true || object["type"] as? String == "result") {
                return result
            }
            if let error = object["error"] as? String, !error.isEmpty { return error }
            if let error = object["error"] as? [String: Any], let msg = error["message"] as? String, !msg.isEmpty { return msg }
            return nil
        }
        if let direct = read(trimmed[...]) { return direct }
        for line in trimmed.split(whereSeparator: \.isNewline).reversed() {
            if let found = read(line.drop(while: \.isWhitespace)) { return found }
        }
        return nil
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
        case .agy: String(localized: "by Antigravity", comment: "Who wrote an assistant answer")
        case .grok: String(localized: "by Grok", comment: "Who wrote an assistant answer")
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
                                                      timeout: 240, directory: Self.workFolder, tool: tool) {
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
                    throw CommandLineRunner.failure(message: event["result"] as? String, tool: tool)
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

    /// Writes a temporary file readable only by the current user (`0600`) inside `folder`.
    static func writePrivateTempFile(_ content: String, prefix: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: "\(prefix)-\(UUID().uuidString).txt")
        guard FileManager.default.createFile(atPath: url.path, contents: Data(content.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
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
                return try Self.answer(result, tool: tool)
            case .codex:
                let last = folder.appending(path: "codex-\(UUID().uuidString).txt")
                defer { try? FileManager.default.removeItem(at: last) }
                // Nothing saved, nothing run, a quick answer, and none of the tool servers in its
                // settings (one of which can be Margin itself). Prompt goes via stdin (`-`) to avoid
                // exposing mail content in process arguments or hitting ARG_MAX.
                var arguments = ["exec", "--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only",
                                 "-c", "model_reasoning_effort=low", "-c", "mcp_servers={}", "--output-last-message", last.path]
                if !model.isEmpty { arguments += ["--model", model] }
                arguments.append("-")
                let result = try CommandLineRunner.run(executable: executable, arguments: arguments,
                                                       input: system + "\n\n---\n\n" + prompt, timeout: 240, directory: folder)
                if let text = try? String(contentsOf: last, encoding: .utf8), !text.isEmpty { return text }
                return try Self.answer(result, tool: tool)
            case .agy:
                var arguments = ["--sandbox", "--mode", "plan", "--disable-slash-commands", "--effort", "low", "--output-format", "json"]
                if !model.isEmpty { arguments += ["--model", model] }
                arguments += ["-p", system + "\n\n---\n\n" + prompt]
                let result = try CommandLineRunner.run(executable: executable, arguments: arguments, input: nil, timeout: 240, directory: folder)
                return try Self.jsonTextAnswer(result, tool: tool)
            case .grok:
                let systemFile = try Self.writePrivateTempFile(system, prefix: "grok-system", in: folder)
                let promptFile = try Self.writePrivateTempFile(prompt, prefix: "grok-prompt", in: folder)
                defer {
                    try? FileManager.default.removeItem(at: systemFile)
                    try? FileManager.default.removeItem(at: promptFile)
                }
                var arguments = ["--tools", "", "--no-memory", "--no-subagents", "--disable-web-search",
                                 "--sandbox", "enabled", "--output-format", "json",
                                 "--system-prompt-file", systemFile.path, "--prompt-file", promptFile.path]
                if !model.isEmpty { arguments += ["--model", model] }
                let result = try CommandLineRunner.run(executable: executable, arguments: arguments, input: nil, timeout: 240, directory: folder)
                return try Self.jsonTextAnswer(result, tool: tool)
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Reads the text payload out of a JSON response from `agy` (`response`) or `grok` (`text`).
    static func jsonTextAnswer(_ result: CommandLineRunner.Result, tool: CommandLineTool) throws -> String {
        let raw = try answer(result, tool: tool)
        guard let object = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return raw }
        if object["is_error"] as? Bool == true || (object["status"] as? String)?.uppercased() == "ERROR" {
            throw CommandLineRunner.failure(output: raw, errors: result.errors, tool: tool)
        }
        if let text = (object["response"] as? String) ?? (object["text"] as? String) ?? (object["result"] as? String),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return raw
    }

    /// What the tool answered, or what went wrong in its own words (a usage limit, a sign-in).
    static func answer(_ result: CommandLineRunner.Result, tool: CommandLineTool? = nil) throws -> String {
        let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status == 0, !text.isEmpty { return text }
        throw CommandLineRunner.failure(output: result.output, errors: result.errors, tool: tool)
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
        case .agy: String(localized: "by Antigravity", comment: "Who wrote an assistant answer")
        case .grok: String(localized: "by Grok", comment: "Who wrote an assistant answer")
        }
    }
    /// The whole conversation is sent again each step, so results are kept shorter than for
    /// the hosted providers.
    public var resultBudget: Int { 20_000 }

    public func next(instructions: String, entries: [AgentEntry], tools: [MCPTool]) async throws -> AgentTurn {
        if tool == .codex { return try await codexNext(instructions: instructions, entries: entries, tools: tools) }
        let system = Self.system(instructions, tools: tools)
        let transcript = Self.transcript(entries)
        let folder = CommandLineModel.workFolder
        var cleanupFiles: [URL] = []
        defer {
            for url in cleanupFiles { try? FileManager.default.removeItem(at: url) }
        }
        let arguments: [String]
        let input: String?
        switch tool {
        case .claude:
            arguments = Self.arguments(system: system, model: model)
            input = transcript
        case .agy:
            arguments = Self.agyArguments(system: system, prompt: transcript, model: model)
            input = nil
        case .grok:
            let systemFile = try CommandLineModel.writePrivateTempFile(system, prefix: "grok-agent-system", in: folder)
            let promptFile = try CommandLineModel.writePrivateTempFile(transcript, prefix: "grok-agent-prompt", in: folder)
            cleanupFiles = [systemFile, promptFile]
            arguments = Self.grokArguments(systemFile: systemFile.path, promptFile: promptFile.path, model: model)
            input = nil
        case .codex:
            return try await codexNext(instructions: instructions, entries: entries, tools: tools)
        }
        var lines: [String] = []
        // Lines, not a blocking run: stopping the run ends the stream, which ends the tool.
        for try await line in CommandLineRunner.lines(executable: executable, arguments: arguments, input: input,
                                                      timeout: 300, directory: folder, tool: tool) {
            lines.append(line)
        }
        try Task.checkCancellation()
        return try Self.turn(from: lines.joined(separator: "\n"), step: entries.count, tool: tool)
    }

    static func agyArguments(system: String, prompt: String, model: String) -> [String] {
        var arguments = ["--sandbox", "--mode", "plan", "--disable-slash-commands", "--effort", "low", "--output-format", "json", "--json-schema", answerSchema]
        if !model.isEmpty { arguments += ["--model", model] }
        arguments += ["-p", system + "\n\n---\n\n" + prompt]
        return arguments
    }

    static func grokArguments(systemFile: String, promptFile: String, model: String) -> [String] {
        var arguments = ["--tools", "", "--no-memory", "--no-subagents", "--disable-web-search",
                         "--sandbox", "enabled", "--system-prompt-file", systemFile, "--prompt-file", promptFile,
                         "--output-format", "json", "--json-schema", answerSchema]
        if !model.isEmpty { arguments += ["--model", model] }
        return arguments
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
                                                      timeout: 300, directory: folder, tool: tool) {
            lines.append(line)
        }
        try Task.checkCancellation()
        guard let text = try? String(contentsOf: last, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CommandLineRunner.failure(output: lines.joined(separator: "\n"), errors: "", tool: tool)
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
    static func turn(from output: String, step: Int, tool: CommandLineTool? = nil) throws -> AgentTurn {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] else {
            throw CommandLineRunner.failure(output: output, errors: "", tool: tool)
        }
        if object["is_error"] as? Bool == true || (object["status"] as? String)?.uppercased() == "ERROR" {
            throw CommandLineRunner.failure(message: (object["result"] as? String) ?? (object["response"] as? String) ?? (object["error"] as? String), tool: tool)
        }
        let textField = (object["result"] as? String) ?? (object["response"] as? String) ?? (object["text"] as? String)
        let answer = object["structured_output"] as? [String: Any]
            ?? (object["calls"] != nil ? object : nil)
            ?? textField.flatMap { Self.jsonObject(in: $0) }
        return turn(answer: answer, step: step)
    }

    private static func jsonObject(in text: String) -> [String: Any]? {
        if let direct = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] { return direct }
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            return (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [String: Any]
        }
        return nil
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
