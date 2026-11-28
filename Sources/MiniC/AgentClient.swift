import Foundation
import Security

/// Wire format of the user's model endpoint.
enum AgentAPIFormat: String, CaseIterable, Codable, Sendable {
    /// Anthropic Messages API (`POST /v1/messages`, `x-api-key`).
    case anthropic
    /// OpenAI-style `POST /chat/completions` (OpenAI, DeepSeek, OpenRouter, Ollama, ...).
    case openAI

    var label: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI-compatible"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .anthropic: "https://api.anthropic.com"
        case .openAI: "https://api.openai.com/v1"
        }
    }

    var modelPlaceholder: String {
        switch self {
        case .anthropic: "claude-opus-5-5"
        case .openAI: "model name"
        }
    }
}

/// Preset model providers. Each fixes the wire format and base URL; the model
/// list is fetched live from the provider (see `AgentClient.models`).
enum AgentProvider: String, CaseIterable, Identifiable, Sendable {
    case anthropic, openAI, gemini, deepseek
    case zhipu, zai, minimax, minimaxIntl, moonshot, qwen
    case xai, mistral
    case openRouter, groq, siliconFlow
    case ollama, lmStudio
    case custom

    var id: String { rawValue }

    var name: String {
        switch self {
        case .anthropic: "Anthropic (Claude)"
        case .openAI: "OpenAI"
        case .gemini: "Google Gemini"
        case .deepseek: "DeepSeek"
        case .zhipu: "GLM · Zhipu (China)"
        case .zai: "GLM · Z.ai (International)"
        case .minimax: "MiniMax (China)"
        case .minimaxIntl: "MiniMax (International)"
        case .moonshot: "Kimi · Moonshot"
        case .qwen: "Qwen · Alibaba"
        case .xai: "xAI (Grok)"
        case .mistral: "Mistral"
        case .openRouter: "OpenRouter"
        case .groq: "Groq"
        case .siliconFlow: "SiliconFlow"
        case .ollama: "Ollama (local)"
        case .lmStudio: "LM Studio (local)"
        case .custom: "Custom…"
        }
    }

    /// Menu grouping in Settings.
    enum Group: String, CaseIterable { case makers = "Model makers", hubs = "Aggregators", local = "Local", other = "Other" }
    var group: Group {
        switch self {
        case .openRouter, .groq, .siliconFlow: .hubs
        case .ollama, .lmStudio: .local
        case .custom: .other
        default: .makers
        }
    }

    var format: AgentAPIFormat { self == .anthropic ? .anthropic : .openAI }

    /// nil for `.custom`, where the user types the URL.
    var baseURL: String? {
        switch self {
        case .anthropic: "https://api.anthropic.com"
        case .openAI: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .deepseek: "https://api.deepseek.com"
        case .zhipu: "https://open.bigmodel.cn/api/paas/v4"
        case .zai: "https://api.z.ai/api/paas/v4"
        case .minimax: "https://api.minimaxi.com/v1"
        case .minimaxIntl: "https://api.minimax.io/v1"
        case .moonshot: "https://api.moonshot.cn/v1"
        case .qwen: "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .xai: "https://api.x.ai/v1"
        case .mistral: "https://api.mistral.ai/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .groq: "https://api.groq.com/openai/v1"
        case .siliconFlow: "https://api.siliconflow.cn/v1"
        case .ollama: "http://localhost:11434/v1"
        case .lmStudio: "http://localhost:1234/v1"
        case .custom: nil
        }
    }

    var needsKey: Bool { self != .ollama && self != .lmStudio }

    /// Strongest current models, listed first before the live list loads.
    // ponytail: only Anthropic is pre-filled (known-current IDs); other
    // providers rename models often, so their list always comes from /models.
    var suggestedModels: [String] {
        switch self {
        case .anthropic: ["claude-opus-5-5", "claude-fable-5-2", "claude-sonnet-5-5", "claude-haiku-5-5"]
        default: []
        }
    }

    /// The preset whose URL matches, for settings saved before presets existed.
    static func matching(baseURL: String, format: AgentAPIFormat) -> AgentProvider? {
        func key(_ url: String) -> String {
            var url = url.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if url.hasSuffix("/v1") { url.removeLast(3) } // "api.deepseek.com/v1" == "api.deepseek.com"
            return url.lowercased()
        }
        return allCases.first { $0.format == format && $0.baseURL.map(key) == key(baseURL) }
    }
}

struct AgentConfig: Equatable, Sendable {
    var format: AgentAPIFormat
    var baseURL: String
    var apiKey: String
    var model: String
    /// Hosted presets need a key even on the OpenAI format.
    var requiresKey = false

    var isComplete: Bool {
        !baseURL.trimmed.isEmpty && !model.trimmed.isEmpty
            // Local OpenAI-compatible servers (Ollama, LM Studio) often need no key.
            && (!apiKey.trimmed.isEmpty || (format == .openAI && !requiresKey))
    }

    /// The provider's model-list URL, derived from the same base.
    var modelsEndpoint: URL? {
        var base = baseURL.trimmed
        while base.hasSuffix("/") { base.removeLast() }
        switch format {
        case .anthropic:
            if base.hasSuffix("/messages") { base.removeLast("/messages".count) }
            base += base.hasSuffix("/v1") ? "/models" : "/v1/models"
        case .openAI:
            if base.hasSuffix("/chat/completions") { base.removeLast("/chat/completions".count) }
            base += "/models"
        }
        return URL(string: base)
    }

    /// Full endpoint URL. Accepts a bare host, a `/v1` base, or the full path.
    var endpoint: URL? {
        var base = baseURL.trimmed
        while base.hasSuffix("/") { base.removeLast() }
        switch format {
        case .anthropic:
            if base.hasSuffix("/messages") { break }
            base += base.hasSuffix("/v1") ? "/messages" : "/v1/messages"
        case .openAI:
            if !base.hasSuffix("/chat/completions") { base += "/chat/completions" }
        }
        return URL(string: base)
    }
}

struct AgentMessage: Identifiable, Equatable, Sendable, Codable {
    enum Role: String, Sendable, Codable { case user, assistant }
    var id = UUID()
    let role: Role
    var text: String
    /// Tool calls made while producing this reply, shown above its text.
    var tools: [ToolActivity] = []
    /// What the tools returned (trimmed), resent with this reply on later
    /// turns so follow-up questions keep that data. Not shown.
    var toolContext = ""
    /// Tokens this reply used across all its rounds (when the provider reports them).
    var inputTokens = 0
    var outputTokens = 0
    /// Why this reply failed; shown in the bubble with a Retry button.
    var error: String?

    init(role: Role, text: String) {
        self.role = role
        self.text = text
    }

    struct ToolActivity: Identifiable, Equatable, Sendable, Codable {
        enum State: Sendable, Codable { case running, done, failed }
        let id: String
        let name: String
        var state: State = .running
    }
}

/// A tool the model may call (from an MCP server). `inputSchema` is JSON Schema as JSON data.
struct AgentTool: Sendable, Equatable {
    var name: String
    var description: String
    var inputSchema: Data
}

struct AgentToolCall: Sendable, Equatable {
    var id: String
    var name: String
    /// JSON object text, as streamed by the model.
    var arguments: String
}

struct AgentToolResult: Sendable, Equatable {
    var content: String
    var isError = false
}

/// What the UI sees from a run: reply text and tool-call progress.
enum AgentOutput: Sendable, Equatable {
    case text(String)
    case toolStarted(id: String, name: String)
    case toolFinished(id: String, isError: Bool)
    case usage(input: Int, output: Int)
}

enum AgentError: LocalizedError {
    case badURL
    case http(Int, String)
    case api(String)

    var errorDescription: String? {
        switch self {
        case .badURL: "The agent URL is not valid."
        case .http(let status, let message): "HTTP \(status): \(message)"
        case .api(let message): message
        }
    }
}

/// One parsed server-sent event from either wire format.
enum AgentStreamEvent: Equatable {
    case text(String)
    /// DeepSeek-style `reasoning_content`; sent back with tool calls, never shown.
    case reasoning(String)
    case toolStart(index: Int, id: String, name: String)
    case toolInput(index: Int, json: String)
    case refusal
    case usage(input: Int, output: Int)
    case done
}

/// Streams a chat reply from the user's configured endpoint.
struct AgentClient: Sendable {
    var session: URLSession = .shared
    /// Chat requests go through this; defaults to `session`.
    var transport: AgentTransport?

    init(session: URLSession = .shared, transport: AgentTransport? = nil) {
        self.session = session
        self.transport = transport
    }

    /// Upper bound on model → tools → model rounds per question.
    static let maxToolRounds = 12

    /// Streams a reply. With `callTool`, the model may call `tools`; each call is
    /// run through `callTool` and the results sent back until it answers in text.
    func stream(
        config: AgentConfig, system: String, messages: [AgentMessage],
        tools: [AgentTool] = [], callTool: (@Sendable (AgentToolCall) async -> AgentToolResult)? = nil
    ) -> AsyncThrowingStream<AgentOutput, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let wire = config.format.wire
                    let transport = transport ?? .urlSession(session)
                    var turns = Self.wireTurns(messages)
                    var offered = callTool == nil ? [] : tools
                    for _ in 0..<Self.maxToolRounds {
                        let request = try wire.request(config: config, system: system, turns: turns, tools: offered)
                        let (status, lines) = try await transport.send(request)
                        guard status == 200 else {
                            var body = ""
                            for try await line in lines {
                                body += line
                                if body.count > 4000 { break }
                            }
                            let message = Self.errorMessage(fromBody: body)
                            // Models without tool support (common on local servers) reject
                            // the request; answer without tools instead of failing.
                            if !offered.isEmpty, (400..<500).contains(status), message.lowercased().contains("tool") {
                                offered = []
                                continue
                            }
                            throw AgentError.http(status, message)
                        }
                        var text = "", reasoning = ""
                        var calls: [Int: AgentToolCall] = [:]
                        events: for try await line in lines {
                            guard line.hasPrefix("data:") else { continue }
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            for event in try wire.parse(payload) {
                                switch event {
                                case .text(let chunk):
                                    text += chunk
                                    continuation.yield(.text(chunk))
                                case .reasoning(let chunk):
                                    reasoning += chunk
                                case .toolStart(let index, let id, let name):
                                    var call = calls[index] ?? AgentToolCall(id: "", name: "", arguments: "")
                                    if !id.isEmpty { call.id = id }
                                    if !name.isEmpty { call.name = name }
                                    calls[index] = call
                                case .toolInput(let index, let json):
                                    calls[index, default: AgentToolCall(id: "", name: "", arguments: "")].arguments += json
                                case .refusal:
                                    continuation.yield(.text("\n\n_The model declined to answer this request._"))
                                case .usage(let input, let output):
                                    continuation.yield(.usage(input: input, output: output))
                                case .done:
                                    break events
                                }
                            }
                        }
                        let ordered = calls.sorted { $0.key < $1.key }.map(\.value).filter { !$0.name.isEmpty }
                        guard let callTool, !ordered.isEmpty else {
                            continuation.finish()
                            return
                        }
                        turns.append(wire.assistantTurn(text: text, reasoning: reasoning, calls: ordered))
                        var results: [(AgentToolCall, AgentToolResult)] = []
                        for call in ordered {
                            continuation.yield(.toolStarted(id: call.id, name: call.name))
                            let result = await callTool(call)
                            try Task.checkCancellation()
                            continuation.yield(.toolFinished(id: call.id, isError: result.isError))
                            results.append((call, result))
                        }
                        turns += wire.toolResultTurns(results)
                        if !text.isEmpty { continuation.yield(.text("\n\n")) }
                    }
                    throw AgentError.api("Stopped after \(Self.maxToolRounds) rounds of tool calls.")
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func wireTurns(_ messages: [AgentMessage]) -> [[String: Any]] {
        // ponytail: earlier turns resend text only; their tool calls/results are dropped.
        messages.map { message in
            let content = message.toolContext.isEmpty ? message.text
                : message.text + "\n\n[Tool results behind this answer]\n" + message.toolContext
            return ["role": message.role.rawValue, "content": content]
        }
    }

    /// Chat-capable model IDs from the provider's model list, newest first when dated.
    func models(config: AgentConfig) async throws -> [String] {
        guard let url = config.modelsEndpoint else { throw AgentError.badURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        switch config.format {
        case .anthropic:
            request.url = URL(string: url.absoluteString + "?limit=100")
            request.setValue(config.apiKey.trimmed, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        case .openAI:
            if !config.apiKey.trimmed.isEmpty {
                request.setValue("Bearer \(config.apiKey.trimmed)", forHTTPHeaderField: "Authorization")
            }
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw AgentError.http(status, Self.errorMessage(fromBody: String(decoding: data, as: UTF8.self)))
        }
        return Self.parseModels(data)
    }

    /// Reads `{"data": [{"id": ..., "created" | "created_at": ...}]}` (both formats).
    static func parseModels(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else { return [] }
        // ponytail: keyword filter for non-chat models; a provider-specific
        // capability field would be exact but differs per provider.
        let nonChat = ["embed", "whisper", "tts", "dall-e", "moderation", "image", "audio",
                       "realtime", "transcribe", "rerank", "speech", "video"]
        let iso = ISO8601DateFormatter()
        let models: [(id: String, created: Double)] = items.compactMap { item in
            guard var id = item["id"] as? String else { return nil }
            if id.hasPrefix("models/") { id.removeFirst("models/".count) } // Gemini
            let lower = id.lowercased()
            guard !nonChat.contains(where: lower.contains) else { return nil }
            let created = (item["created"] as? Double)
                ?? (item["created_at"] as? String).flatMap { iso.date(from: $0)?.timeIntervalSince1970 }
                ?? 0
            return (id, created)
        }
        // Stable sort: dated models newest first; undated keep the server's order.
        return models.enumerated()
            .sorted { $0.element.created != $1.element.created ? $0.element.created > $1.element.created : $0.offset < $1.offset }
            .map(\.element.id)
    }

    /// A tools-free request for `messages` (used by tests and the connection check).
    static func request(config: AgentConfig, system: String, messages: [AgentMessage]) throws -> URLRequest {
        try config.format.wire.request(config: config, system: system, turns: wireTurns(messages), tools: [])
    }

    static func errorMessage(fromBody body: String) -> String {
        if let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let message = json["error"] as? String { return message }
            if let message = json["message"] as? String { return message }
        }
        return body.isEmpty ? "No response body" : String(body.prefix(300))
    }
}

