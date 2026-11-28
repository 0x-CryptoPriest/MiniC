import Foundation

/// Where provider API keys live: the Keychain in the app, memory in tests.
struct AgentKeyStore: Sendable {
    var load: @Sendable (String) -> String?
    var save: @Sendable (_ value: String, _ account: String) -> Void

    static let keychain = AgentKeyStore(load: KeychainStore.load, save: { KeychainStore.save($0, for: $1) })
}

/// One saved conversation.
struct AgentChat: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Symbol the chat is about; opening it selects that symbol.
    var coinID: String?
    var customTitle = ""
    var messages: [AgentMessage] = []
    var updatedAt = Date()

    var title: String {
        if !customTitle.isEmpty { return customTitle }
        if let first = messages.first(where: { $0.role == .user }) { return String(first.text.prefix(40)) }
        return "New chat"
    }
}

/// State for the agent panel: provider settings (keys in Keychain) and the chat.
@MainActor
final class AgentViewModel: ObservableObject {
    @Published var provider: AgentProvider {
        didSet { if provider != oldValue { applyProvider() } }
    }
    /// Only user-chosen for `.custom`; presets fix it.
    @Published var format: AgentAPIFormat { didSet { save() } }
    @Published var baseURL: String { didSet { save() } }
    @Published var model: String { didSet { save() } }
    @Published var apiKey: String {
        didSet { if apiKey != oldValue, !isApplyingProvider { keys.save(apiKey, Self.keyAccount(provider)) } }
    }
    /// Model IDs for the dropdown: suggestions first, then the provider's live list.
    @Published private(set) var availableModels: [String] = []
    @Published private(set) var isLoadingModels = false
    @Published private(set) var modelsError: String?
    @Published private(set) var messages: [AgentMessage] = [] { didSet { if !isStreaming { saveChat() } } }
    /// Offer tools to this provider's models (off for models that misuse them).
    @Published var toolsEnabled: Bool { didSet { defaults.set(toolsEnabled, forKey: "agent.tools.\(provider.rawValue)") } }
    /// Stop using the agent for the day after this many tokens (0 = no limit).
    @Published var dailyTokenLimit: Int { didSet { defaults.set(dailyTokenLimit, forKey: "agent.dailyTokenLimit") } }
    @Published private(set) var tokensToday = 0
    @Published private(set) var isStreaming = false { didSet { if !isStreaming { saveChat() } } }
    @Published private(set) var errorMessage: String?
    /// A tool call waiting for the user's Allow/Deny in the chat panel.
    @Published private(set) var pendingApproval: ToolApproval?

    struct ToolApproval: Identifiable {
        let id = UUID()
        let call: AgentToolCall
        let displayName: String
        /// "Always allow server" applies (MCP tools only).
        let canAlwaysAllow: Bool
        fileprivate let continuation: CheckedContinuation<Bool, Never>
    }

    /// The app as the agent sees it (market data, alerts, levels, wallet).
    private(set) weak var host: AgentHost?
    private var memory: AgentMemoryStore?
    private var registry: AgentToolRegistry?

    /// Connects the agent to the app. Tool order is collision priority.
    func attach(host: AgentHost, memory: AgentMemoryStore, mcp: MCPManager) {
        self.host = host
        self.memory = memory
        registry = AgentToolRegistry(sources: [memory, AgentAppTools(host: host), mcp])
    }

    private let client: AgentClient
    private let defaults: UserDefaults
    private let keys: AgentKeyStore
    private var streamTask: Task<Void, Never>?
    /// While a provider's settings are being loaded, the field observers must
    /// not save (they would write the old provider's values under the new name).
    private var isApplyingProvider = false

    /// Only the most recent turns are resent, to bound request size.
    private static let maxHistory = 20
    /// Saved chat length; older messages drop off.
    private static let maxSaved = 60
    static let maxChats = 200

    /// The `limit` most recently used chats, always including the open one, in their original order.
    nonisolated static func pruned(_ chats: [AgentChat], current: UUID, limit: Int) -> [AgentChat] {
        let keep = Set(chats.filter { $0.id != current }.sorted { $0.updatedAt > $1.updatedAt }
            .prefix(max(limit - 1, 0)).map(\.id) + [current])
        return chats.filter { keep.contains($0.id) }
    }
    private static let legacyChatKey = "agent.chat"
    private static let chatsKey = "agent.chats"
    private static let currentChatKey = "agent.currentChat"

    /// Saved conversations, newest first. `messages` is the open one's live copy.
    @Published private(set) var chats: [AgentChat] = []
    @Published private(set) var currentChatID = UUID()
    var currentChat: AgentChat? { chats.first { $0.id == currentChatID } }
    /// Each provider keeps its own key, so switching never loses one.
    private static func keyAccount(_ provider: AgentProvider) -> String { "apiKey.\(provider.rawValue)" }

    init(client: AgentClient = AgentClient(), defaults: UserDefaults = .standard, keys: AgentKeyStore = .keychain) {
        self.client = client
        self.defaults = defaults
        self.keys = keys
        let legacyFormat = defaults.string(forKey: "agent.format").flatMap(AgentAPIFormat.init(rawValue:)) ?? .anthropic
        let legacyURL = defaults.string(forKey: "agent.baseURL")

        // Settings saved before presets existed map to the preset with that URL, else Custom.
        let provider = defaults.string(forKey: "agent.provider").flatMap(AgentProvider.init(rawValue:))
            ?? legacyURL.map { AgentProvider.matching(baseURL: $0, format: legacyFormat) ?? .custom }
            ?? .anthropic
        self.provider = provider
        self.format = provider == .custom ? legacyFormat : provider.format
        self.baseURL = defaults.string(forKey: "agent.baseURL.\(provider.rawValue)")
            ?? provider.baseURL ?? legacyURL ?? ""
        self.model = defaults.string(forKey: "agent.model.\(provider.rawValue)")
            ?? defaults.string(forKey: "agent.model") ?? provider.suggestedModels.first ?? ""
        if let key = keys.load(Self.keyAccount(provider)) {
            self.apiKey = key
        } else {
            // One-time move of the single pre-preset key to this provider's slot.
            let legacy = keys.load("apiKey") ?? ""
            self.apiKey = legacy
            if !legacy.isEmpty { keys.save(legacy, Self.keyAccount(provider)) }
        }
        availableModels = provider.suggestedModels
        toolsEnabled = defaults.object(forKey: "agent.tools.\(provider.rawValue)") as? Bool ?? true
        dailyTokenLimit = defaults.integer(forKey: "agent.dailyTokenLimit")
        tokensToday = defaults.integer(forKey: Self.usageKey())
        chats = defaults.data(forKey: Self.chatsKey)
            .flatMap { try? JSONDecoder().decode([AgentChat].self, from: $0) } ?? []
        if chats.isEmpty {
            // One-time move of the single saved chat from the previous version.
            let legacy = defaults.data(forKey: Self.legacyChatKey)
                .flatMap { try? JSONDecoder().decode([AgentMessage].self, from: $0) } ?? []
            chats = [AgentChat(messages: legacy)]
        }
        let saved = defaults.string(forKey: Self.currentChatKey).flatMap(UUID.init(uuidString:))
        let current = chats.first { $0.id == saved } ?? chats[0]
        currentChatID = current.id
        messages = current.messages
    }

    private func saveChat() {
        let finished = Array(messages.suffix(Self.maxSaved).filter { !$0.text.isEmpty || !$0.tools.isEmpty || $0.error != nil })
        if let index = chats.firstIndex(where: { $0.id == currentChatID }) {
            if chats[index].messages != finished {
                chats[index].messages = finished
                chats[index].updatedAt = Date()
            }
        } else {
            chats.insert(AgentChat(id: currentChatID, messages: finished), at: 0)
        }
        // Every chat is re-encoded on each save, so keep the count bounded: drop the least recently used.
        if chats.count > Self.maxChats { chats = Self.pruned(chats, current: currentChatID, limit: Self.maxChats) }
        if let data = try? JSONEncoder().encode(chats) { defaults.set(data, forKey: Self.chatsKey) }
        defaults.set(currentChatID.uuidString, forKey: Self.currentChatKey)
    }

    /// Starts an empty chat, optionally about one symbol (selected when opened).
    func newChat(coinID: String? = nil, title: String = "") {
        stop()
        isStreaming = false
        // Reuse the open chat when it is still empty.
        if messages.isEmpty, let index = chats.firstIndex(where: { $0.id == currentChatID }) {
            chats[index].coinID = coinID
            chats[index].customTitle = title
        } else {
            let chat = AgentChat(coinID: coinID, customTitle: title)
            chats.insert(chat, at: 0)
            currentChatID = chat.id
            messages = []
        }
        errorMessage = nil
        saveChat()
    }

    func openChat(_ id: UUID) {
        guard id != currentChatID, let chat = chats.first(where: { $0.id == id }) else { return }
        stop()
        isStreaming = false
        currentChatID = id
        messages = chat.messages
        errorMessage = nil
    }

    func deleteChat(_ id: UUID) {
        if id == currentChatID {
            stop()
            chats.removeAll { $0.id == id }
            let next = chats.first ?? AgentChat()
            if chats.isEmpty { chats = [next] }
            currentChatID = next.id
            messages = next.messages
            isStreaming = false
        } else {
            chats.removeAll { $0.id == id }
        }
        saveChat()
    }

    /// Tokens used by the saved chat, for the panel header.
    var chatTokens: (input: Int, output: Int) {
        messages.reduce((0, 0)) { ($0.0 + $1.inputTokens, $0.1 + $1.outputTokens) }
    }

    var config: AgentConfig {
        AgentConfig(format: format, baseURL: baseURL, apiKey: apiKey, model: model,
                    requiresKey: provider.needsKey && provider != .custom)
    }

    /// Loads that provider's saved URL, key and model (or its defaults).
    private func applyProvider() {
        // Read everything first, then assign with saving paused, then save once.
        let newFormat = provider == .custom
            ? defaults.string(forKey: "agent.format.custom").flatMap(AgentAPIFormat.init(rawValue:)) ?? .openAI
            : provider.format
        let newURL = defaults.string(forKey: "agent.baseURL.\(provider.rawValue)") ?? provider.baseURL ?? ""
        let newKey = keys.load(Self.keyAccount(provider)) ?? ""
        let newModel = defaults.string(forKey: "agent.model.\(provider.rawValue)") ?? provider.suggestedModels.first ?? ""

        isApplyingProvider = true
        format = newFormat
        baseURL = newURL
        apiKey = newKey
        model = newModel
        isApplyingProvider = false
        toolsEnabled = defaults.object(forKey: "agent.tools.\(provider.rawValue)") as? Bool ?? true
        save()
        availableModels = provider.suggestedModels
        modelsError = nil
    }

    /// Restores the preset URL after the user edited it (e.g. removed a proxy).
    func resetBaseURL() {
        if let url = provider.baseURL { baseURL = url }
    }

    /// Aggregators list hundreds of "vendor/model" IDs; put the major labs'
    /// models first (newest-first order kept within each group).
    static func majorLabsFirst(_ ids: [String]) -> [String] {
        let labs = ["anthropic", "openai", "google", "deepseek", "z-ai", "zai-org", "thudm", "minimax",
                    "moonshotai", "qwen", "x-ai", "mistralai"]
        func rank(_ id: String) -> Int {
            let vendor = id.split(separator: "/").first.map { $0.lowercased() } ?? ""
            return labs.firstIndex(of: vendor) ?? labs.count
        }
        return ids.enumerated()
            .sorted { rank($0.element) != rank($1.element) ? rank($0.element) < rank($1.element) : $0.offset < $1.offset }
            .map(\.element)
    }

    /// Fetches the provider's model list; suggestions stay on top.
    func refreshModels() async {
        guard !baseURL.trimmed.isEmpty, !apiKey.trimmed.isEmpty || !provider.needsKey else {
            availableModels = provider.suggestedModels
            modelsError = nil
            return
        }
        let requested = provider
        isLoadingModels = true
        defer { isLoadingModels = false }
        do {
            var live = try await client.models(config: config)
            if provider.group == .hubs { live = Self.majorLabsFirst(live) }
            guard provider == requested, !Task.isCancelled else { return }
            let suggested = provider.suggestedModels
            availableModels = suggested + live.filter { !suggested.contains($0) }
            modelsError = live.isEmpty ? "The provider returned no models; type the model name." : nil
        } catch is CancellationError {
        } catch {
            guard provider == requested, !Task.isCancelled else { return }
            availableModels = provider.suggestedModels
            modelsError = error.localizedDescription
        }
    }

    private static func usageKey(_ date: Date = Date()) -> String {
        "agent.usage." + date.formatted(.iso8601.year().month().day())
    }

    private func recordUsage(_ tokens: Int) {
        let key = Self.usageKey()
        tokensToday = defaults.integer(forKey: key) + tokens
        defaults.set(tokensToday, forKey: key)
    }

    /// Refreshes today's count (it rolls over at midnight); nil while under the limit.
    private func checkLimit() -> String? {
        tokensToday = defaults.integer(forKey: Self.usageKey())
        guard dailyTokenLimit > 0, tokensToday >= dailyTokenLimit else { return nil }
        return "Today's token limit (\(dailyTokenLimit.formatted())) is used up. Raise it in Settings or wait until tomorrow."
    }

    private static let notConfigured = "Set the agent's URL, key and model in Settings first."

    /// The system prompt for a chat question: the selected market, live.
    private var chatContext: String {
        guard let host else { return "" }
        return host.liveSnapshot().prompt(intro: MarketSnapshot.chatIntro(symbol: host.selectedCoin.symbol))
            + "\n\n" + ScheduledTask.chatInstructions
    }

    /// The one path every model request takes: config and limit checks, the
    /// tool loop under the registry's policy, and usage accounting.
    private func runAgent(system: String, messages: [AgentMessage], unattended: Bool, offerTools: Bool = true,
                          run: AgentToolRegistry.Run, onOutput: (AgentOutput) -> Void) async throws {
        guard config.isComplete else { throw AgentError.api(Self.notConfigured) }
        if let message = checkLimit() { throw AgentError.api(message) }
        let registry = offerTools && toolsEnabled ? registry : nil
        let interactive = !unattended
        var callTool: (@Sendable (AgentToolCall) async -> AgentToolResult)?
        if let registry {
            callTool = { @MainActor [weak self] call in
                await registry.run(call, interactive: interactive, run: run) { request in
                    await self?.askApproval(request) ?? false
                }
            }
        }
        let stream = client.stream(config: config, system: system, messages: messages,
                                   tools: registry?.tools(unattended: unattended) ?? [], callTool: callTool)
        for try await event in stream {
            if case .usage(let input, let outputTokens) = event { recordUsage(input + outputTokens) }
            onOutput(event)
        }
    }

    func send(_ text: String) {
        let question = text.trimmed
        guard !question.isEmpty, !isStreaming else { return }
        guard config.isComplete else {
            errorMessage = Self.notConfigured
            return
        }
        if let message = checkLimit() {
            errorMessage = message
            return
        }
        errorMessage = nil
        messages.append(AgentMessage(role: .user, text: question))
        let history = Array(messages.suffix(Self.maxHistory))
        messages.append(AgentMessage(role: .assistant, text: ""))
        let replyIndex = messages.count - 1
        isStreaming = true
        let run = AgentToolRegistry.Run()
        let chatID = currentChatID
        let system = systemPrompt(chatContext)

        streamTask = Task { [weak self] in
            do {
                try await self?.runAgent(system: system, messages: history, unattended: false, run: run) { output in
                    guard let self, self.currentChatID == chatID, self.messages.indices.contains(replyIndex) else { return }
                    switch output {
                    case .text(let chunk):
                        self.messages[replyIndex].text += chunk
                    case .toolStarted(let id, let name):
                        self.messages[replyIndex].tools.append(.init(id: id, name: self.registry?.label(for: name) ?? name))
                    case .toolFinished(let id, let isError):
                        if let i = self.messages[replyIndex].tools.lastIndex(where: { $0.id == id }) {
                            self.messages[replyIndex].tools[i].state = isError ? .failed : .done
                        }
                        self.messages[replyIndex].toolContext = String(run.log.joined(separator: "\n").suffix(6000))
                    case .usage(let input, let output):
                        self.messages[replyIndex].inputTokens += input
                        self.messages[replyIndex].outputTokens += output
                    }
                }
            } catch is CancellationError {
            } catch {
                // Keep the failed reply in the chat with its error and a Retry button.
                if let self, self.currentChatID == chatID, self.messages.indices.contains(replyIndex) {
                    self.messages[replyIndex].error = error.localizedDescription
                }
            }
            guard let self, self.currentChatID == chatID else { return }
            // Drop an empty reply bubble (cancel before any text).
            if self.messages.indices.contains(replyIndex), self.messages[replyIndex].text.isEmpty,
               self.messages[replyIndex].tools.isEmpty, self.messages[replyIndex].error == nil {
                self.messages.remove(at: replyIndex)
            }
            self.isStreaming = false
        }
    }

    /// Re-asks the question behind the last failed reply.
    func retry() {
        guard !isStreaming, let failed = messages.lastIndex(where: { $0.error != nil }),
              let question = messages[..<failed].lastIndex(where: { $0.role == .user }) else { return }
        let text = messages[question].text
        messages.removeSubrange(question...failed)
        send(text)
    }

    /// One tiny request without tools; returns a line for Settings.
    func testConnection() async -> (ok: Bool, message: String) {
        guard config.isComplete else { return (false, "Fill in the URL, key and model first.") }
        do {
            var reply = ""
            try await runAgent(system: "You are a connection test.", messages: [AgentMessage(role: .user, text: "Reply with the single word OK.")],
                               unattended: true, offerTools: false, run: .init()) { output in
                if case .text(let chunk) = output { reply += chunk }
            }
            return (true, "Connected to \(model.trimmed). It replied: \(reply.trimmed.prefix(40))")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    func stop() {
        streamTask?.cancel()
        resolveApproval(false)
    }

    func resolveApproval(_ allowed: Bool, alwaysAllowServer: Bool = false) {
        guard let approval = pendingApproval else { return }
        pendingApproval = nil
        if alwaysAllowServer { registry?.alwaysAllow(approval.call.name) }
        approval.continuation.resume(returning: allowed)
    }

    // MARK: Tools

    private func systemPrompt(_ context: String) -> String {
        guard let section = memory?.promptSection, !section.isEmpty else { return context }
        return context + "\n\n" + section
    }

    /// Shows the Allow/Deny card and waits for the answer.
    private func askApproval(_ request: ToolApprovalRequest) async -> Bool {
        resolveApproval(false) // only one prompt at a time
        return await withCheckedContinuation { continuation in
            pendingApproval = ToolApproval(call: request.call, displayName: request.label,
                                           canAlwaysAllow: request.canAlwaysAllow, continuation: continuation)
        }
    }

    /// One-shot answer for a scheduled task (no chat history, not shown in the chat).
    func complete(_ task: ScheduledTask) async throws -> String {
        let snapshot = await host?.snapshot(for: task.coinID)
        let system = snapshot?.prompt(intro: task.promptIntro) ?? ""
        var text = ""
        try await runAgent(system: systemPrompt(system), messages: [AgentMessage(role: .user, text: task.prompt)],
                           unattended: true, run: .init()) { output in
            if case .text(let chunk) = output { text += chunk }
        }
        return text
    }

    /// Deletes the open chat (an empty one stays open).
    func clear() {
        deleteChat(currentChatID)
        errorMessage = nil
    }

    private func save() {
        guard !isApplyingProvider else { return }
        defaults.set(provider.rawValue, forKey: "agent.provider")
        if provider == .custom { defaults.set(format.rawValue, forKey: "agent.format.custom") }
        // Store a URL only when it differs from the preset, so preset updates still apply.
        if baseURL.trimmed == provider.baseURL {
            defaults.removeObject(forKey: "agent.baseURL.\(provider.rawValue)")
        } else {
            defaults.set(baseURL, forKey: "agent.baseURL.\(provider.rawValue)")
        }
        defaults.set(model, forKey: "agent.model.\(provider.rawValue)")
    }
}
