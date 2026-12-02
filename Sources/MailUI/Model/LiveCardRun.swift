import Foundation

/// Who is making card events, and in which run, for the events they save (`LiveCardEvent.by`,
/// `.run`). Set around Margin's own assistant runs; an AI app over MCP has neither.
enum LiveCardRun {
    @TaskLocal static var by: String?
    @TaskLocal static var id: String?
}
