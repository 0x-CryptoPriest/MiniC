import Foundation

/// How a tool call must be cleared before it runs.
enum ToolClearance: Equatable {
    case none
    /// Ask the user in the chat. `canAlwaysAllow` offers "Always allow server".
    case ask(label: String, canAlwaysAllow: Bool)
}

/// A family of tools the agent can call (memory, the app itself, MCP servers).
@MainActor
protocol AgentToolSource: AnyObject {
    /// Tools to offer. Unattended runs (scheduled tasks) must only get tools that never ask.
    func tools(unattended: Bool) -> [AgentTool]
    func label(for name: String) -> String?
    /// `tainted`: this reply already read outside content that could carry instructions.
    func clearance(for call: AgentToolCall, tainted: Bool) -> ToolClearance
    /// Results are outside content (web pages, third-party servers).
    var returnsExternalContent: Bool { get }
    /// Results are worth resending with later turns (memory edits aren't).
    var keepsResultsInContext: Bool { get }
    func call(_ call: AgentToolCall, arguments: ToolArguments) async -> AgentToolResult
    /// "Always allow" from the approval card.
    func alwaysAllow(_ name: String)
}

extension AgentToolSource {
    var returnsExternalContent: Bool { false }
    var keepsResultsInContext: Bool { true }
    func alwaysAllow(_ name: String) {}
}

/// A tool call's JSON arguments, decoded once with lenient rules
/// (numbers may arrive as strings; blank strings count as missing).
struct ToolArguments {
    let values: [String: Any]

    init(_ json: String) {
        let data = Data((json.trimmed.isEmpty ? "{}" : json).utf8)
        values = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func string(_ key: String) -> String? {
        (values[key] as? String)?.trimmed.nilIfEmpty
    }

    func decimal(_ key: String) -> Decimal? {
        if let number = values[key] as? NSNumber, !(values[key] is Bool) { return number.decimalValue }
        return string(key).flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
    }

    func bool(_ key: String) -> Bool? { values[key] as? Bool }
}


/// A call waiting for the user's Allow/Deny.
struct ToolApprovalRequest {
    let call: AgentToolCall
    let label: String
    let canAlwaysAllow: Bool
}

/// Every tool the agent can call, in one place: which tools are offered,
/// who handles a call, and whether it needs the user's OK first.
///
/// Policy: a source's own clearance applies; unattended runs decline anything
/// that would ask; and once a reply has read outside content, sources can
/// demand approval for writes (memory saves do).
@MainActor
final class AgentToolRegistry {
    private let sources: [AgentToolSource]

    /// Per-reply state shared by that reply's tool calls.
    @MainActor final class Run {
        /// An earlier call in this reply returned outside content.
        var tainted = false
        /// Trimmed results to resend with this reply on later turns.
        var log: [String] = []
    }

    init(sources: [AgentToolSource]) { self.sources = sources }

    /// Offered tools; on a name collision the earlier source wins.
    func tools(unattended: Bool) -> [AgentTool] {
        var seen = Set<String>()
        return sources.flatMap { $0.tools(unattended: unattended) }.filter { seen.insert($0.name).inserted }
    }

    func label(for name: String) -> String {
        owner(of: name)?.label(for: name) ?? name
    }

    func alwaysAllow(_ name: String) { owner(of: name)?.alwaysAllow(name) }

    /// Runs one call under the approval policy. `approve` shows the card and
    /// returns the user's answer (only called for interactive runs).
    func run(_ call: AgentToolCall, interactive: Bool, run: Run,
             approve: @MainActor (ToolApprovalRequest) async -> Bool) async -> AgentToolResult {
        guard let source = owner(of: call.name) else {
            return AgentToolResult(content: "Unknown tool \(call.name).", isError: true)
        }
        if case .ask(let label, let canAlwaysAllow) = source.clearance(for: call, tainted: run.tainted) {
            guard interactive else {
                return AgentToolResult(content: "This tool needs the user's approval, and nobody is here to give it.", isError: true)
            }
            guard await approve(ToolApprovalRequest(call: call, label: label, canAlwaysAllow: canAlwaysAllow)) else {
                return AgentToolResult(content: "The user declined this tool call.", isError: true)
            }
        }
        let result = await source.call(call, arguments: ToolArguments(call.arguments))
        if source.returnsExternalContent { run.tainted = true }
        if !result.isError, source.keepsResultsInContext {
            run.log.append("\(label(for: call.name)) \(call.arguments): \(result.content.prefix(2000))")
        }
        return result
    }

    /// The first source that offers this name (matches `tools`' collision rule).
    private func owner(of name: String) -> AgentToolSource? {
        sources.first { source in
            source.tools(unattended: false).contains { $0.name == name }
        }
    }
}

// MARK: Memory

extension AgentMemoryStore: AgentToolSource {
    func tools(unattended: Bool) -> [AgentTool] { tools }
    var keepsResultsInContext: Bool { false }

    func label(for name: String) -> String? {
        switch name {
        case Self.saveTool: "Memory · save"
        case Self.forgetTool: "Memory · forget"
        default: nil
        }
    }

    /// A save after outside content needs the user's OK, so a fetched page
    /// can't plant a note.
    func clearance(for call: AgentToolCall, tainted: Bool) -> ToolClearance {
        call.name == Self.saveTool && tainted ? .ask(label: "saving this note to memory", canAlwaysAllow: false) : .none
    }

    func call(_ call: AgentToolCall, arguments: ToolArguments) async -> AgentToolResult {
        handle(call, arguments: arguments)
    }
}

// MARK: MCP

extension MCPManager: AgentToolSource {
    func tools(unattended: Bool) -> [AgentTool] { availableTools(autoApprovedOnly: unattended) }
    var returnsExternalContent: Bool { true }
    func label(for name: String) -> String? { displayName(name) }

    func clearance(for call: AgentToolCall, tainted: Bool) -> ToolClearance {
        needsApproval(call.name) ? .ask(label: displayName(call.name), canAlwaysAllow: true) : .none
    }

    func call(_ call: AgentToolCall, arguments: ToolArguments) async -> AgentToolResult {
        await self.call(call)
    }

    func alwaysAllow(_ name: String) {
        if let server = serverID(for: name) { setAutoApprove(true, for: server) }
    }
}
