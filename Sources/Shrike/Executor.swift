import Foundation

/// Events an executor reports while a task runs.
enum ExecutorEvent {
    case started(sessionID: String, model: String)
    case step(String)
    case finished(answer: String, isError: Bool, costUSD: Double, tokens: Int)
}

struct ExecutorRequest {
    var prompt: String            // full built context + task
    var lane: Lane
    var systemPrompt: String      // light: replaces Claude Code's prompt; full: appended to it
    var model: String?            // nil = Claude Code default
    var permissionMode: String
    var workingDirectory: URL
    var rawLog: URL
}

protocol Executor {
    func run(_ request: ExecutorRequest, onEvent: @escaping (ExecutorEvent) -> Void) async throws
    func cancel()
}

/// v0.x executor: the user's own Claude Code CLI in headless mode (`claude -p`),
/// running on their own subscription. Personal use only.
final class ClaudeCLIExecutor: Executor {
    private var process: Process?

    // MARK: Locating the CLI

    static func locate() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = [
            ProcessInfo.processInfo.environment["SHRIKE_CLAUDE"],
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ].compactMap { $0 }
        // Fallback: the copy bundled with the Claude desktop app (newest version first)
        let bundled = "\(home)/Library/Application Support/Claude/claude-code"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: bundled) {
            for v in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
                for hash in (try? FileManager.default.contentsOfDirectory(atPath: "\(bundled)/\(v)")) ?? [] {
                    candidates.append("\(bundled)/\(v)/\(hash)/claude.app/Contents/MacOS/claude")
                }
            }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = (extra + (env["PATH"]?.split(separator: ":").map(String.init) ?? [])).joined(separator: ":")
        return env
    }

    /// Returns nil when logged in, otherwise a human-readable problem.
    static func checkLogin() async -> String? {
        guard let bin = locate() else {
            return "Claude Code CLI not found. Install it, then run `claude` once and log in."
        }
        let p = Process()
        p.executableURL = bin
        p.arguments = ["auth", "status"]
        p.environment = environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return "Could not start \(bin.path): \(error.localizedDescription)" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           json["loggedIn"] as? Bool == true { return nil }
        return "Claude Code is not logged in. Run `claude` in Terminal and log in with your Claude account."
    }

    // MARK: Running

    func run(_ request: ExecutorRequest, onEvent: @escaping (ExecutorEvent) -> Void) async throws {
        guard let bin = Self.locate() else { throw ShrikeError.message("Claude Code CLI not found") }
        let p = Process()
        p.executableURL = bin
        var args = ["-p", "--output-format", "stream-json", "--verbose"]
        switch request.lane {
        case .full:
            args += ["--permission-mode", request.permissionMode,
                     "--append-system-prompt", request.systemPrompt]
        case .light:
            // Per-call only: the user's own Claude Code settings stay untouched.
            args += ["--system-prompt", request.systemPrompt,
                     "--tools", "",
                     "--strict-mcp-config",
                     "--disable-slash-commands",
                     "--setting-sources", ""]
        }
        if let model = request.model { args += ["--model", model] }
        p.arguments = args
        p.currentDirectoryURL = request.workingDirectory
        p.environment = Self.environment

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr
        try p.run()
        process = p
        stdin.fileHandleForWriting.write(Data(request.prompt.utf8))
        try? stdin.fileHandleForWriting.close()

        if !FileManager.default.fileExists(atPath: request.rawLog.path) {
            FileManager.default.createFile(atPath: request.rawLog.path, contents: nil)
        }
        let raw = try? FileHandle(forWritingTo: request.rawLog)
        raw?.seekToEndOfFile()
        defer { try? raw?.close() }

        var gotResult = false
        for try await line in stdout.fileHandleForReading.bytes.lines {
            raw?.write(Data((line + "\n").utf8))
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            switch obj["type"] as? String {
            case "system" where obj["subtype"] as? String == "init":
                onEvent(.started(sessionID: obj["session_id"] as? String ?? "", model: obj["model"] as? String ?? ""))
            case "assistant":
                let content = ((obj["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
                for block in content where block["type"] as? String == "tool_use" {
                    onEvent(.step(Self.describe(tool: block["name"] as? String ?? "tool",
                                                input: block["input"] as? [String: Any] ?? [:])))
                }
            case "result":
                gotResult = true
                let u = obj["usage"] as? [String: Any] ?? [:]
                let tokens = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
                    .reduce(0) { $0 + (u[$1] as? Int ?? 0) }
                onEvent(.finished(answer: obj["result"] as? String ?? "",
                                  isError: obj["is_error"] as? Bool ?? false,
                                  costUSD: obj["total_cost_usd"] as? Double ?? 0,
                                  tokens: tokens))
            default: break
            }
        }
        p.waitUntilExit()
        process = nil
        if !gotResult {
            let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            onEvent(.finished(answer: err.isEmpty ? "Claude Code exited without a result (code \(p.terminationStatus))." : err,
                              isError: true, costUSD: 0, tokens: 0))
        }
    }

    func cancel() { process?.terminate() }

    static func describe(tool: String, input: [String: Any]) -> String {
        let detail = (input["description"] ?? input["file_path"] ?? input["pattern"] ?? input["command"]
                      ?? input["url"] ?? input["query"] ?? input["prompt"]) as? String ?? ""
        let short = detail.replacingOccurrences(of: "\n", with: " ").prefix(120)
        return short.isEmpty ? tool : "\(tool): \(short)"
    }
}

enum ShrikeError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}
