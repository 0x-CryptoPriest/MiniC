import Foundation

/// One chat API's wire format: how a request is built, how its SSE stream
/// reads, and how a tool round is echoed back. Each format is one adapter,
/// so supporting a format means writing one type, not editing four switches.
protocol AgentWire: Sendable {
    func request(config: AgentConfig, system: String, turns: [[String: Any]], tools: [AgentTool]) throws -> URLRequest
    /// One SSE `data:` payload → zero or more events.
    func parse(_ payload: String) throws -> [AgentStreamEvent]
    /// The model's tool-calling turn, echoed back before the results.
    func assistantTurn(text: String, reasoning: String, calls: [AgentToolCall]) -> [String: Any]
    func toolResultTurns(_ results: [(AgentToolCall, AgentToolResult)]) -> [[String: Any]]
}

extension AgentAPIFormat {
    var wire: any AgentWire {
        switch self {
        case .anthropic: AnthropicWire()
        case .openAI: OpenAIWire()
        }
    }
}

/// Shared pieces of both formats.
private enum Wire {
    static func baseRequest(_ config: AgentConfig) throws -> URLRequest {
        guard let url = config.endpoint else { throw AgentError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    static func schema(_ tool: AgentTool) -> Any {
        (try? JSONSerialization.jsonObject(with: tool.inputSchema)) ?? ["type": "object", "properties": [String: Any]()]
    }

    /// The payload as JSON, or nil for keep-alives; throws for an API error event.
    static func json(_ payload: String) throws -> [String: Any]? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any] {
            throw AgentError.api(error["message"] as? String ?? "The model returned an error.")
        }
        return json
    }
}

struct AnthropicWire: AgentWire {
    /// Claude models that accept the server-side refusal fallback.
    static let fallbackModels: Set<String> = [
        "claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5",
    ]

    func request(config: AgentConfig, system: String, turns: [[String: Any]], tools: [AgentTool]) throws -> URLRequest {
        var request = try Wire.baseRequest(config)
        let model = config.model.trimmed
        request.setValue(config.apiKey.trimmed, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        // Cache breakpoint on the system block caches tools + system, so the
        // tool loop's later rounds (same question) reread them at cache price.
        var body: [String: Any] = ["model": model, "max_tokens": 64000, "stream": true, "messages": turns,
                                   "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]]]
        if !tools.isEmpty {
            body["tools"] = tools.map { ["name": $0.name, "description": $0.description, "input_schema": Wire.schema($0)] }
        }
        // On a safety decline, the API re-runs the request on a fallback model
        // it picks by category, instead of stopping.
        if Self.fallbackModels.contains(model) {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func parse(_ payload: String) throws -> [AgentStreamEvent] {
        if payload == "[DONE]" { return [.done] }
        guard let json = try Wire.json(payload) else { return [] }
        let index = json["index"] as? Int ?? 0
        switch json["type"] as? String {
        case "content_block_start":
            let block = json["content_block"] as? [String: Any]
            guard block?["type"] as? String == "tool_use" else { return [] }
            return [.toolStart(index: index, id: block?["id"] as? String ?? "", name: block?["name"] as? String ?? "")]
        case "content_block_delta":
            let delta = json["delta"] as? [String: Any]
            switch delta?["type"] as? String {
            case "text_delta": return (delta?["text"] as? String).map { [.text($0)] } ?? []
            case "input_json_delta": return (delta?["partial_json"] as? String).map { [.toolInput(index: index, json: $0)] } ?? []
            default: return []
            }
        case "message_start":
            let usage = (json["message"] as? [String: Any])?["usage"] as? [String: Any] ?? [:]
            let input = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                .reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
            return input > 0 ? [.usage(input: input, output: 0)] : []
        case "message_delta":
            let delta = json["delta"] as? [String: Any]
            var events: [AgentStreamEvent] = delta?["stop_reason"] as? String == "refusal" ? [.refusal] : []
            if let output = (json["usage"] as? [String: Any])?["output_tokens"] as? Int, output > 0 {
                events.append(.usage(input: 0, output: output))
            }
            return events
        case "message_stop":
            return [.done]
        default:
            return []
        }
    }

    func assistantTurn(text: String, reasoning: String, calls: [AgentToolCall]) -> [String: Any] {
        var content: [[String: Any]] = text.isEmpty ? [] : [["type": "text", "text": text]]
        for call in calls {
            content.append(["type": "tool_use", "id": call.id, "name": call.name, "input": ToolArguments(call.arguments).values])
        }
        return ["role": "assistant", "content": content]
    }

    func toolResultTurns(_ results: [(AgentToolCall, AgentToolResult)]) -> [[String: Any]] {
        [["role": "user", "content": results.map { call, result in
            ["type": "tool_result", "tool_use_id": call.id, "content": result.content, "is_error": result.isError]
        }]]
    }
}

struct OpenAIWire: AgentWire {
    func request(config: AgentConfig, system: String, turns: [[String: Any]], tools: [AgentTool]) throws -> URLRequest {
        var request = try Wire.baseRequest(config)
        if !config.apiKey.trimmed.isEmpty {
            request.setValue("Bearer \(config.apiKey.trimmed)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = ["model": config.model.trimmed, "stream": true,
                                   "messages": [["role": "system", "content": system]] + turns,
                                   "stream_options": ["include_usage": true]]
        if !tools.isEmpty {
            body["tools"] = tools.map {
                ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": Wire.schema($0)]]
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func parse(_ payload: String) throws -> [AgentStreamEvent] {
        if payload == "[DONE]" { return [.done] }
        guard let json = try Wire.json(payload) else { return [] }
        // With include_usage the last chunk carries usage (usually with no choices).
        var events: [AgentStreamEvent] = []
        if let usage = json["usage"] as? [String: Any],
           let input = usage["prompt_tokens"] as? Int, let output = usage["completion_tokens"] as? Int {
            events.append(.usage(input: input, output: output))
        }
        guard let delta = (json["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any] else { return events }
        if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty { events.append(.reasoning(reasoning)) }
        if let text = delta["content"] as? String, !text.isEmpty { events.append(.text(text)) }
        for (position, call) in ((delta["tool_calls"] as? [[String: Any]]) ?? []).enumerated() {
            let index = call["index"] as? Int ?? position
            let function = call["function"] as? [String: Any]
            let id = call["id"] as? String ?? "", name = function?["name"] as? String ?? ""
            if !id.isEmpty || !name.isEmpty { events.append(.toolStart(index: index, id: id, name: name)) }
            if let args = function?["arguments"] as? String, !args.isEmpty { events.append(.toolInput(index: index, json: args)) }
        }
        return events
    }

    func assistantTurn(text: String, reasoning: String, calls: [AgentToolCall]) -> [String: Any] {
        var turn: [String: Any] = [
            "role": "assistant",
            "content": text.isEmpty ? NSNull() : text,
            "tool_calls": calls.map { call in
                ["id": call.id, "type": "function",
                 "function": ["name": call.name, "arguments": call.arguments.isEmpty ? "{}" : call.arguments]]
            },
        ]
        // DeepSeek's thinking mode requires its reasoning back alongside tool calls.
        if !reasoning.isEmpty { turn["reasoning_content"] = reasoning }
        return turn
    }

    func toolResultTurns(_ results: [(AgentToolCall, AgentToolResult)]) -> [[String: Any]] {
        results.map { call, result in ["role": "tool", "tool_call_id": call.id, "content": result.content] }
    }
}

/// Sends a request and yields the response's lines. URLSession in the app;
/// tests replay canned SSE so the tool loop runs without a network.
struct AgentTransport: Sendable {
    var send: @Sendable (URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>)

    static func urlSession(_ session: URLSession) -> AgentTransport {
        AgentTransport { request in
            let (bytes, response) = try await session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let lines = AsyncThrowingStream<String, Error> { continuation in
                let task = Task {
                    do {
                        for try await line in bytes.lines { continuation.yield(line) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            return (status, lines)
        }
    }
}
