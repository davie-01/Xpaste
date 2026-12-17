import AppKit
import ImageIO
import PasteCore
import UniformTypeIdentifiers

// 用本机已登录的 Claude Code、Codex CLI 识别目标窗口（技术设计“智能剪贴板”的识别方式）。
// 做法沿用 XPlayer 的订阅 CLI：以子进程运行官方命令行，不读取、不复制任何登录凭据；
// 关掉全部工具、不留会话记录、不加载用户的设置和 MCP，每次在新建的私有临时空目录里运行，用完即删。
// 截图会发到 Anthropic 或 OpenAI：设置里切换到这两种方式时先确认（见 `IntelligenceSettingsView`）。

/// 建议用哪种方式识别窗口。
enum SuggestionProvider: String, CaseIterable, Identifiable, Sendable {
    case appleIntelligence, claude, codex

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appleIntelligence: String(localized: "Apple Intelligence（本机）")
        case .claude: String(localized: "Claude Code（订阅，云端）")
        case .codex: String(localized: "Codex CLI（订阅，云端，较慢）")
        }
    }

    /// 出现在提示里的服务名。
    var serviceName: String {
        switch self {
        case .appleIntelligence: "Apple Intelligence"
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        }
    }

    /// 截图会离开这台 Mac。
    var isCloud: Bool { self != .appleIntelligence }

    /// 命令名；本机模型为 nil。
    var command: String? {
        switch self {
        case .appleIntelligence: nil
        case .claude: "claude"
        case .codex: "codex"
        }
    }

    func makeClassifier() -> ContextClassifying {
        switch self {
        case .appleIntelligence: FoundationModelClassifier()
        case .claude: ClaudeCodeClassifier()
        case .codex: CodexCLIClassifier()
        }
    }
}

struct CLIRunResult: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: String
}

enum CLILoginStatus: Equatable, Sendable {
    case missing
    case loggedIn(String)
    case notLoggedIn
    case unknown
}

enum SubscriptionCLI {
    /// 图形界面启动的进程 PATH 很短，按常见安装位置找命令（与 XPlayer 相同）。
    private static let searchPaths: [String: [String]] = [
        "claude": ["~/.local/bin/claude", "~/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"],
        "codex": ["~/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                  "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"],
    ]

    static func find(_ name: String) -> URL? {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/\(name)" }
        for path in paths + (searchPaths[name] ?? []) {
            let expanded = (path as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: expanded) { return URL(fileURLWithPath: expanded) }
        }
        return nil
    }

    /// 新建一个只有自己能读写的临时空目录，调用方负责删除。
    static func makeWorkDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xpaste-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// 运行一次命令：`stdin` 写进标准输入，读完标准输出和标准错误。超过 `timeout` 秒抛 `.timedOut`，所在任务被取消时抛取消；
    /// 两种情况都先发 SIGTERM，2 秒后还没退出再 SIGKILL。
    static func run(_ executable: URL, arguments: [String], stdin: Data, directory: URL, timeout: Double) async throws -> CLIRunResult {
        // 子进程先退出时写标准输入会收到 SIGPIPE，默认处理会结束整个应用。
        signal(SIGPIPE, SIG_IGN)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        // 命令本身可能是脚本，要找得到同目录和 Homebrew 里的解释器。
        environment["PATH"] = ([executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            + (environment["PATH"].map { [$0] } ?? [])).joined(separator: ":")
        process.environment = environment
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let running = RunningProcess(process)
        let timedOut = Flag()
        let deadline = Task.detached {
            try await Task.sleep(for: .seconds(timeout))
            timedOut.set()
            running.stop()
        }
        defer { deadline.cancel() }
        let collected = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { running.collect(writing: stdin, input: input, output: output, errors: errors) }.value
        } onCancel: {
            running.stop()
        }
        try Task.checkCancellation()
        if timedOut.isSet { throw SuggestionError(problem: .timedOut) }
        return CLIRunResult(status: collected.status, stdout: collected.stdout, stderr: String(decoding: collected.stderr, as: UTF8.self))
    }

    /// 登录状态：用不消耗额度的命令查（`claude auth status --json`、`codex login status`）。
    static func loginStatus(for provider: SuggestionProvider) async -> CLILoginStatus {
        guard let command = provider.command else { return .unknown }
        guard let binary = find(command) else { return .missing }
        guard let directory = try? makeWorkDirectory() else { return .unknown }
        defer { try? FileManager.default.removeItem(at: directory) }
        let arguments = provider == .claude ? ["auth", "status", "--json"] : ["login", "status"]
        guard let result = try? await run(binary, arguments: arguments, stdin: Data(), directory: directory, timeout: 15) else { return .unknown }
        if provider == .claude {
            guard let object = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else { return .unknown }
            guard object["loggedIn"] as? Bool == true else { return .notLoggedIn }
            return .loggedIn((object["subscriptionType"] as? String) ?? (object["authMethod"] as? String) ?? "")
        }
        let text = (String(decoding: result.stdout, as: UTF8.self) + result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard result.status == 0, lower.contains("logged in"), !lower.contains("not logged in") else { return .notLoggedIn }
        return .loggedIn(text.split(separator: "\n").last.map(String.init) ?? "")
    }

    static func problem(for failure: SubscriptionOutput.Failure, provider: SuggestionProvider) -> SuggestionProblem {
        switch failure {
        case .notLoggedIn: .notLoggedIn(provider)
        case .quotaExceeded: .quotaExceeded(provider)
        case .failed: .failed
        }
    }

    static func png(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

/// 子进程和它的读写。只在后台线程里阻塞等待。
private final class RunningProcess: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }

    func collect(writing data: Data, input: Pipe, output: Pipe, errors: Pipe) -> (status: Int32, stdout: Data, stderr: Data) {
        let group = DispatchGroup()
        let out = Box(), err = Box()
        DispatchQueue.global().async(group: group) {
            try? input.fileHandleForWriting.write(contentsOf: data)
            try? input.fileHandleForWriting.close()
        }
        DispatchQueue.global().async(group: group) { out.data = output.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: group) { err.data = errors.fileHandleForReading.readDataToEndOfFile() }
        process.waitUntilExit()
        group.wait()
        return (process.terminationStatus, out.data, err.data)
    }

    func stop() {
        let pid = process.processIdentifier
        guard process.isRunning, pid > 0 else { return }
        kill(pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    private final class Box: @unchecked Sendable { var data = Data() }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

// MARK: 两种 CLI

/// Claude Code：截图以 base64 放在标准输入的消息里，不写文件。用 haiku 模型，实测比默认模型快约 3 秒，场景判断一致。
struct ClaudeCodeClassifier: ContextClassifying {
    let timeout = 25.0

    func status() -> SuggestionModelStatus {
        SubscriptionCLI.find("claude") == nil ? .unavailable(.cliMissing(.claude)) : .ready
    }

    func classify(_ image: CGImage) async throws -> SuggestionContext {
        guard let binary = SubscriptionCLI.find("claude") else { throw SuggestionError(problem: .cliMissing(.claude)) }
        guard let png = SubscriptionCLI.png(image) else { throw SuggestionError(problem: .failed) }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()]],
            ["type": "text", "text": SubscriptionOutput.prompt],
        ]]]
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(0x0A)
        let directory = try SubscriptionCLI.makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--disable-slash-commands",
                         "--setting-sources", "", "--model", "haiku",
                         "--system-prompt", SubscriptionOutput.instructions, "--json-schema", SubscriptionOutput.schema]
        let result = try await SubscriptionCLI.run(binary, arguments: arguments, stdin: line, directory: directory, timeout: timeout)
        switch SubscriptionOutput.claudeContext(stdout: result.stdout, stderr: result.stderr) {
        case .success(let context): return context
        case .failure(let failure): throw SuggestionError(problem: SubscriptionCLI.problem(for: failure, provider: .claude))
        }
    }
}

/// Codex CLI：只能以文件传图，截图写进私有临时目录，调用结束（包括取消、超时）立即连目录一起删除。
struct CodexCLIClassifier: ContextClassifying {
    let timeout = 60.0

    func status() -> SuggestionModelStatus {
        SubscriptionCLI.find("codex") == nil ? .unavailable(.cliMissing(.codex)) : .ready
    }

    func classify(_ image: CGImage) async throws -> SuggestionContext {
        guard let binary = SubscriptionCLI.find("codex") else { throw SuggestionError(problem: .cliMissing(.codex)) }
        guard let png = SubscriptionCLI.png(image) else { throw SuggestionError(problem: .failed) }
        let directory = try SubscriptionCLI.makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("window.png")
        let schemaURL = directory.appendingPathComponent("schema.json")
        let resultURL = directory.appendingPathComponent("result.json")
        try png.write(to: imageURL, options: .withoutOverwriting)
        try Data(SubscriptionOutput.schema.utf8).write(to: schemaURL)
        let arguments = ["exec", "--ephemeral", "--sandbox", "read-only", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules",
                         "--color", "never", "-C", directory.path, "-o", resultURL.path, "-c", #"model_reasoning_effort="low""#,
                         "--output-schema", schemaURL.path, "-i", imageURL.path, "-"]
        let prompt = Data("\(SubscriptionOutput.instructions)\n\n\(SubscriptionOutput.prompt)\n".utf8)
        let result = try await SubscriptionCLI.run(binary, arguments: arguments, stdin: prompt, directory: directory, timeout: timeout)
        switch SubscriptionOutput.codexContext(result: try? Data(contentsOf: resultURL), exitStatus: result.status, stderr: result.stderr) {
        case .success(let context): return context
        case .failure(let failure): throw SuggestionError(problem: SubscriptionCLI.problem(for: failure, provider: .codex))
        }
    }
}
