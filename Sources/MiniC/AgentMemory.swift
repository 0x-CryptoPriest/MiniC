import Foundation

/// Long-term notes the agent keeps about the user across conversations.
/// The agent reads them from its system prompt and edits them through two
/// built-in tools; the user can review and edit them in Settings.
struct AgentMemory: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var text: String
    var createdAt = Date()

    /// Short id the model uses to refer to a note.
    var shortID: String { id.shortID }
}

@MainActor
final class AgentMemoryStore: ObservableObject {
    @Published private(set) var items: [AgentMemory] { didSet { save() } }
    @Published var isEnabled: Bool { didSet { defaults.set(isEnabled, forKey: Self.enabledKey) } }

    private let defaults: UserDefaults
    private static let key = "agent.memories"
    private static let enabledKey = "agent.memoryEnabled"
    /// Bounds the system prompt; the oldest notes drop off first.
    static let limit = 60
    static let maxLength = 500

    static let saveTool = "memory_save"
    static let forgetTool = "memory_forget"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([AgentMemory].self, from: $0) } ?? []
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func add(_ text: String) {
        let text = String(text.trimmed.prefix(Self.maxLength))
        guard !text.isEmpty, !items.contains(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) else { return }
        items.append(AgentMemory(text: text))
        if items.count > Self.limit { items.removeFirst(items.count - Self.limit) }
    }

    func update(_ id: UUID, text: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let text = String(text.trimmed.prefix(Self.maxLength))
        if text.isEmpty { items.remove(at: index) } else { items[index].text = text }
    }

    func delete(_ id: UUID) { items.removeAll { $0.id == id } }
    func clear() { items = [] }

    // MARK: Agent integration

    var tools: [AgentTool] {
        guard isEnabled else { return [] }
        return [
            AgentTool(name: Self.saveTool,
                      description: "Save a short, durable note about the user for future conversations: preferences, positions or holdings they mention, risk tolerance, levels they watch, how they like answers. Not market data or one-off questions.",
                      inputSchema: Data(#"{"type":"object","properties":{"text":{"type":"string","description":"One self-contained fact, under 300 characters."}},"required":["text"]}"#.utf8)),
            AgentTool(name: Self.forgetTool,
                      description: "Delete a saved note that is wrong or outdated, by its id from the Memory section.",
                      inputSchema: Data(#"{"type":"object","properties":{"id":{"type":"string"}},"required":["id"]}"#.utf8)),
        ]
    }

    /// The system-prompt section listing what is remembered.
    var promptSection: String {
        guard isEnabled else { return "" }
        let notes = items.isEmpty ? "(nothing saved yet)" : items.map { "- [\($0.shortID)] \($0.text)" }.joined(separator: "\n")
        return """
        ## Memory
        Notes saved about the user in earlier conversations. Use them to tailor answers; don't recite them. \
        When the user shares something durable about themselves (or asks you to remember something), call \
        \(Self.saveTool). If a note is contradicted or the user asks you to forget it, call \(Self.forgetTool). \
        Tell the user briefly when you save or delete a note.
        \(notes)
        """
    }

    func handle(_ call: AgentToolCall, arguments args: ToolArguments) -> AgentToolResult {
        switch call.name {
        case Self.saveTool:
            guard let text = args.string("text") else {
                return AgentToolResult(content: "Missing text.", isError: true)
            }
            add(text)
            return AgentToolResult(content: "Saved.")
        case Self.forgetTool:
            let id = args.string("id") ?? ""
            guard let note = items.first(where: { $0.id.matches(shortOrFull: id) }) else {
                return AgentToolResult(content: "No note with id \(id).", isError: true)
            }
            delete(note.id)
            return AgentToolResult(content: "Deleted.")
        default:
            return AgentToolResult(content: "Unknown memory tool.", isError: true)
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
    }
}
