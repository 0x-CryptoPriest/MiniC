import Foundation

/// A user-configured MCP server. Its secret (env vars for a command, or the
/// Authorization header for a URL) lives in the Keychain, not here.
struct MCPServerConfig: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case command, url
        var label: String { self == .command ? "Command" : "URL" }
    }

    var id = UUID()
    var name: String
    var kind: Kind = .command
    /// Shell command line for `.command`, e.g. `npx -y @modelcontextprotocol/server-filesystem ~/Documents`.
    var command = ""
    /// Streamable HTTP endpoint for `.url`.
    var url = ""
    var isEnabled = true
    /// Run this server's tools without asking. Scheduled tasks only get these.
    var autoApprove = false

    var secretAccount: String { "mcp.\(id.uuidString)" }

    /// Free servers that suit a market app. Command presets need `uv` (brew install uv).
    static let suggestions: [MCPServerConfig] = [
        // Read-only public market data, so it may run unattended (scheduled tasks).
        MCPServerConfig(name: "CoinGecko", kind: .url, url: "https://mcp.api.coingecko.com/mcp", autoApprove: true),
        MCPServerConfig(name: "Web search", command: "uvx duckduckgo-mcp-server"),
        MCPServerConfig(name: "Web fetch", command: "uvx mcp-server-fetch"),
        // Free key from alphavantage.co; replace YOUR_KEY in the URL.
        MCPServerConfig(name: "Alpha Vantage", kind: .url, url: "https://mcp.alphavantage.co/mcp?apikey=YOUR_KEY"),
    ]
}

struct MCPToolInfo: Sendable {
    var name: String
    var description: String
    var inputSchema: Data
}

enum MCPError: LocalizedError {
    case server(String)
    case closed(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .server(let message): message
        case .closed(let detail): detail.isEmpty ? "The server stopped." : "The server stopped: \(detail)"
        case .timeout: "The server didn't answer in time."
        }
    }
}

/// One JSON-RPC session with an MCP server over stdio or Streamable HTTP.
actor MCPConnection {
    enum Transport: Sendable {
        /// Shell command line plus extra environment variables.
        case stdio(command: String, environment: [String: String])
        case http(url: URL, authorization: String?)
    }

    private let transport: Transport
    private var nextID = 1
    // stdio
    private var process: Process?
    private var input: FileHandle?
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var stderrTail = ""
    private var stopping = false
    /// Called when the server process exits on its own (not via `stop()`).
    private var onExit: (@Sendable () -> Void)?

    func setOnExit(_ handler: @escaping @Sendable () -> Void) { onExit = handler }

    private func processExited() {
        failAll(nil)
        if !stopping { onExit?() }
    }
    // http
    private var sessionID: String?
    private var protocolVersion = "2025-06-18"

    private static let timeout: Duration = .seconds(120)
    private static let maxResultCharacters = 20_000

    init(_ transport: Transport) {
        self.transport = transport
    }

    /// Starts the server, performs the MCP handshake and lists its tools.
    func start() async throws -> [MCPToolInfo] {
        if case .stdio(let command, let environment) = transport {
            try await launch(command: command, environment: environment)
        }
        let result = try await request("initialize", [
            "protocolVersion": protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "MiniC", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"],
        ])
        if let version = result["protocolVersion"] as? String { protocolVersion = version }
        try await notify("notifications/initialized")

        var tools: [MCPToolInfo] = []
        var cursor: String?
        repeat {
            let page = try await request("tools/list", cursor.map { ["cursor": $0] } ?? [:])
            for tool in page["tools"] as? [[String: Any]] ?? [] {
                guard let name = tool["name"] as? String else { continue }
                let schema = tool["inputSchema"].flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                tools.append(MCPToolInfo(name: name, description: tool["description"] as? String ?? "",
                                         inputSchema: schema ?? Data(#"{"type":"object"}"#.utf8)))
            }
            cursor = page["nextCursor"] as? String
        } while cursor != nil && tools.count < 500
        return tools
    }

    func call(tool: String, arguments: String) async -> AgentToolResult {
        let args = (try? JSONSerialization.jsonObject(with: Data((arguments.isEmpty ? "{}" : arguments).utf8))) as? [String: Any] ?? [:]
        do {
            let result = try await request("tools/call", ["name": tool, "arguments": args])
            return AgentToolResult(content: Self.text(of: result), isError: result["isError"] as? Bool ?? false)
        } catch {
            return AgentToolResult(content: "Tool call failed: \(error.localizedDescription)", isError: true)
        }
    }

    func stop() {
        stopping = true
        process?.terminate()
        process = nil
        failAll(MCPError.closed(""))
    }

    /// Joins a `tools/call` result's content blocks into text for the model.
    static func text(of result: [String: Any]) -> String {
        var parts: [String] = []
        for block in result["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text": parts.append(block["text"] as? String ?? "")
            case "resource":
                let resource = block["resource"] as? [String: Any]
                parts.append(resource?["text"] as? String ?? "[resource \(resource?["uri"] as? String ?? "")]")
            case let type?: parts.append("[\(type) content omitted]")
            case nil: break
            }
        }
        if parts.isEmpty, let structured = result["structuredContent"],
           let data = try? JSONSerialization.data(withJSONObject: structured) {
            parts.append(String(decoding: data, as: UTF8.self))
        }
        let text = parts.joined(separator: "\n")
        return text.count > maxResultCharacters ? String(text.prefix(maxResultCharacters)) + "\n[truncated]" : text
    }

    // MARK: JSON-RPC

    private func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let id = nextID
        nextID += 1
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let data: Data
        switch transport {
        case .http(let url, let authorization):
            data = try await post(body, to: url, authorization: authorization, expecting: id)
        case .stdio:
            data = try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                do {
                    try input?.write(contentsOf: body + Data("\n".utf8))
                } catch {
                    pending.removeValue(forKey: id)?.resume(throwing: MCPError.closed(stderrTail))
                }
            }
            if pending[id] != nil { pending.removeValue(forKey: id) }
        }
        let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let error = message["error"] as? [String: Any] {
            throw MCPError.server(error["message"] as? String ?? "MCP error")
        }
        return message["result"] as? [String: Any] ?? [:]
    }

    private func notify(_ method: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": method])
        switch transport {
        case .http(let url, let authorization):
            _ = try await post(body, to: url, authorization: authorization, expecting: nil)
        case .stdio:
            try input?.write(contentsOf: body + Data("\n".utf8))
        }
    }

    // MARK: stdio

    private func launch(command: String, environment: [String: String]) async throws {
        let process = Process()
        // A menu-bar app gets launchd's bare PATH; use the login shell's so
        // npx/uvx/docker resolve as they do in Terminal.
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", command]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = await ShellPath.value
        env.merge(environment) { $1 }
        process.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        process.terminationHandler = { [weak self] _ in
            guard let connection = self else { return }
            Task { await connection.processExited() }
        }
        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting

        // ponytail: readabilityHandler, not FileHandle.bytes.lines, which stalled
        // on pipes in testing. Lines are split here and handed to the actor in order.
        let lines = LineSplitter()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let connection = self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                Task { await connection.failAll(nil) }
                return
            }
            for line in lines.append(data) {
                Task { await connection.receive(line) }
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let connection = self else { return }
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { await connection.appendStderr(text) }
        }
    }

    private func receive(_ line: String) {
        guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return }
        if let method = message["method"] as? String, let id = message["id"] {
            // Server → client request (ping, roots/list, sampling…): answer ping, decline the rest.
            let reply: [String: Any] = method == "ping"
                ? ["jsonrpc": "2.0", "id": id, "result": [String: Any]()]
                : ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Not supported by MiniC"]]
            if let data = try? JSONSerialization.data(withJSONObject: reply) {
                try? input?.write(contentsOf: data + Data("\n".utf8))
            }
            return
        }
        guard let id = (message["id"] as? NSNumber)?.intValue, let continuation = pending.removeValue(forKey: id),
              let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        continuation.resume(returning: data)
    }

    private func appendStderr(_ text: String) {
        stderrTail = String((stderrTail + text).suffix(600)).trimmed
    }

    /// Fails every waiting request (server exited or was stopped).
    private func failAll(_ error: Error?) {
        let error = error ?? MCPError.closed(stderrTail)
        for continuation in pending.values { continuation.resume(throwing: error) }
        pending.removeAll()
    }

    // MARK: Streamable HTTP

    private func post(_ body: Data, to url: URL, authorization: String?, expecting id: Int?) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let authorization, !authorization.isEmpty {
            // A bare token gets the Bearer scheme; a full header value is sent as is.
            request.setValue(authorization.contains(" ") ? authorization : "Bearer \(authorization)", forHTTPHeaderField: "Authorization")
        }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let http = response as? HTTPURLResponse
        if let session = http?.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = session }
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var text = ""
            for try await line in bytes.lines { text += line; if text.count > 2000 { break } }
            throw MCPError.server("HTTP \(status): \(AgentClient.errorMessage(fromBody: text))")
        }
        guard let id else { return Data() }
        if http?.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true {
            for try await line in bytes.lines where line.hasPrefix("data:") {
                let data = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
                if let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   (message["id"] as? NSNumber)?.intValue == id {
                    return data
                }
            }
            throw MCPError.closed("the response stream ended without an answer")
        }
        var data = Data()
        for try await byte in bytes { data.append(byte) }
        return data
    }
}

/// Splits a byte stream into newline-terminated lines (thread-safe).
private final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()

    func append(_ data: Data) -> [String] {
        lock.withLock {
            buffer.append(data)
            var lines: [String] = []
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
            }
            return lines
        }
    }
}

/// The user's login-shell PATH, resolved once.
enum ShellPath {
    static var value: String {
        get async { await resolver.value }
    }

    private static let resolver = Task.detached { () -> String in
        let fallback = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        // Interactive login so nvm/asdf setups in .zshrc apply; markers skip any banner output.
        process.arguments = ["-ilc", "printf '__PATH__%s__PATH__' \"$PATH\""]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return fallback }
        let timer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timer)
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        timer.cancel()
        let parts = output.components(separatedBy: "__PATH__")
        return parts.count >= 3 && !parts[1].isEmpty ? parts[1] : fallback
    }
}

/// Connects the enabled servers and routes the model's tool calls to them.
@MainActor
final class MCPManager: ObservableObject {
    enum Status: Equatable {
        case off, connecting, ready(tools: Int), failed(String)
    }

    @Published private(set) var servers: [MCPServerConfig] {
        didSet { save() }
    }
    @Published private(set) var status: [UUID: Status] = [:]

    private let defaults: UserDefaults
    private let keys: AgentKeyStore
    private var connections: [UUID: MCPConnection] = [:]
    /// Exposed tool name → (server, the server's own tool name).
    private var routes: [String: (server: UUID, tool: String)] = [:]
    private var tools: [UUID: [AgentTool]] = [:]
    private static let key = "agent.mcpServers"

    init(defaults: UserDefaults = .standard, keys: AgentKeyStore = .keychain) {
        self.defaults = defaults
        self.keys = keys
        servers = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([MCPServerConfig].self, from: $0) } ?? []
    }

    func secret(for server: MCPServerConfig) -> String { keys.load(server.secretAccount) ?? "" }

    func connectAll() {
        for server in servers { connect(server) }
    }

    /// Automatic restarts since the user last connected each server; capped so a server that
    /// crashes on start doesn't loop forever.
    private var restarts: [UUID: Int] = [:]
    static let maxRestarts = 3
    static let restartDelay: Duration = .seconds(10)

    private func serverExited(_ id: UUID, _ connection: MCPConnection) {
        guard connections[id] === connection else { return }
        disconnect(id)
        let attempt = (restarts[id] ?? 0) + 1
        guard attempt <= Self.maxRestarts else {
            status[id] = .failed("The server stopped. Reconnect it to try again.")
            return
        }
        restarts[id] = attempt
        status[id] = .connecting
        Task { [weak self] in
            try? await Task.sleep(for: Self.restartDelay)
            guard let self, self.connections[id] == nil,
                  let current = self.servers.first(where: { $0.id == id }), current.isEnabled else { return }
            self.connect(current, automatic: true)
        }
    }

    func save(_ server: MCPServerConfig, secret: String) {
        keys.save(secret.trimmed, server.secretAccount)
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        connect(server)
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[index].isEnabled = enabled
        connect(servers[index])
    }

    func setAutoApprove(_ value: Bool, for id: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[index].autoApprove = value
    }

    func delete(_ id: UUID) {
        disconnect(id)
        if let server = servers.first(where: { $0.id == id }) { keys.save("", server.secretAccount) }
        servers.removeAll { $0.id == id }
        status[id] = nil
    }

    /// (Re)connects one server, replacing any previous session.
    func connect(_ server: MCPServerConfig, automatic: Bool = false) {
        if !automatic { restarts[server.id] = 0 }
        disconnect(server.id)
        guard server.isEnabled else {
            status[server.id] = .off
            return
        }
        let transport: MCPConnection.Transport
        switch server.kind {
        case .command:
            guard !server.command.trimmed.isEmpty else { status[server.id] = .failed("No command set."); return }
            transport = .stdio(command: server.command, environment: Self.environment(from: secret(for: server)))
        case .url:
            guard let url = URL(string: server.url.trimmed), url.scheme?.hasPrefix("http") == true else {
                status[server.id] = .failed("Not a valid http(s) URL.")
                return
            }
            transport = .http(url: url, authorization: secret(for: server))
        }
        let connection = MCPConnection(transport)
        connections[server.id] = connection
        status[server.id] = .connecting
        Task {
            // Weak: the connection stores this closure, so a strong capture would leak it.
            await connection.setOnExit { [weak self, weak connection] in
                Task { @MainActor in
                    guard let connection else { return }
                    self?.serverExited(server.id, connection)
                }
            }
            do {
                let infos = try await connection.start()
                guard connections[server.id] === connection else { return }
                let prefix = Self.sanitize(server.name)
                tools[server.id] = infos.map { info in
                    // Names are cut to 64 characters, so two tools can collide; number the later one.
                    let base = String((prefix + "__" + Self.sanitize(info.name)).prefix(64))
                    var exposed = base, n = 2
                    while let taken = routes[exposed], taken.server != server.id || taken.tool != info.name {
                        exposed = String(base.prefix(60)) + "_\(n)"
                        n += 1
                    }
                    routes[exposed] = (server.id, info.name)
                    return AgentTool(name: exposed, description: info.description, inputSchema: info.inputSchema)
                }
                status[server.id] = .ready(tools: infos.count)
            } catch {
                guard connections[server.id] === connection else { return }
                await connection.stop()
                connections[server.id] = nil
                status[server.id] = .failed(error.localizedDescription)
            }
        }
    }

    private func disconnect(_ id: UUID) {
        if let connection = connections.removeValue(forKey: id) {
            Task { await connection.stop() }
        }
        tools[id] = nil
        routes = routes.filter { $0.value.server != id }
    }

    /// Tools from ready servers; `autoApprovedOnly` for unattended runs.
    func availableTools(autoApprovedOnly: Bool = false) -> [AgentTool] {
        servers.filter { $0.isEnabled && (!autoApprovedOnly || $0.autoApprove) }
            .flatMap { tools[$0.id] ?? [] }
    }

    func needsApproval(_ toolName: String) -> Bool {
        guard let route = routes[toolName] else { return true }
        return servers.first { $0.id == route.server }?.autoApprove != true
    }

    /// "Server · tool" for display.
    func displayName(_ toolName: String) -> String {
        guard let route = routes[toolName], let server = servers.first(where: { $0.id == route.server }) else { return toolName }
        return "\(server.name) · \(route.tool)"
    }

    func serverID(for toolName: String) -> UUID? { routes[toolName]?.server }

    func call(_ call: AgentToolCall) async -> AgentToolResult {
        guard let route = routes[call.name], let connection = connections[route.server] else {
            return AgentToolResult(content: "Unknown or disconnected tool \(call.name).", isError: true)
        }
        return await connection.call(tool: route.tool, arguments: call.arguments)
    }

    /// `KEY=value` lines (blank lines and `#` comments ignored).
    nonisolated static func environment(from text: String) -> [String: String] {
        var env: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { env[key] = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces) }
        }
        return env
    }

    /// Tool names must match `^[a-zA-Z0-9_-]{1,64}$` for both API formats.
    nonisolated static func sanitize(_ name: String) -> String {
        let cleaned = String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" ? Character($0) : "_" })
        return cleaned.isEmpty ? "mcp" : cleaned
    }

    private func save() {
        if let data = try? JSONEncoder().encode(servers) { defaults.set(data, forKey: Self.key) }
    }
}
