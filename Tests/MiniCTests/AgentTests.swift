import Foundation
import Testing
@testable import MiniC

@Suite("Agent")
struct AgentTests {
    private func config(_ format: AgentAPIFormat, _ url: String, model: String = "m", key: String = "k") -> AgentConfig {
        AgentConfig(format: format, baseURL: url, apiKey: key, model: model)
    }

    @Test("endpoint accepts a bare host, a /v1 base, or the full path")
    func endpoints() {
        #expect(config(.anthropic, "https://api.anthropic.com").endpoint?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(config(.anthropic, "https://api.anthropic.com/v1/").endpoint?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(config(.anthropic, "https://proxy.test/v1/messages").endpoint?.absoluteString == "https://proxy.test/v1/messages")
        #expect(config(.openAI, "https://api.openai.com/v1").endpoint?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(config(.openAI, "http://localhost:11434/v1/chat/completions").endpoint?.absoluteString == "http://localhost:11434/v1/chat/completions")
    }

    @Test("a local OpenAI-compatible server needs no key; Anthropic does")
    func completeness() {
        #expect(config(.openAI, "http://localhost:11434/v1", key: "").isComplete)
        #expect(!config(.anthropic, "https://api.anthropic.com", key: "").isComplete)
        #expect(!config(.anthropic, "https://api.anthropic.com", model: " ").isComplete)
    }

    @Test("Anthropic requests use x-api-key, the API version, a system field, and fallbacks on current models")
    func anthropicRequest() throws {
        let messages = [AgentMessage(role: .user, text: "hi")]
        let request = try AgentClient.request(config: config(.anthropic, "https://api.anthropic.com", model: "claude-opus-5-5"), system: "ctx", messages: messages)
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "k")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        #expect((body["system"] as? [[String: Any]])?.first?["text"] as? String == "ctx")
        #expect(body["stream"] as? Bool == true)
        #expect(body["fallbacks"] as? String == "default")

        let older = try AgentClient.request(config: config(.anthropic, "https://api.anthropic.com", model: "claude-haiku-4-5"), system: "ctx", messages: messages)
        #expect(older.value(forHTTPHeaderField: "anthropic-beta") == nil)
    }

    @Test("OpenAI-compatible requests use a Bearer token and a leading system message")
    func openAIRequest() throws {
        let request = try AgentClient.request(config: config(.openAI, "https://api.openai.com/v1"), system: "ctx", messages: [AgentMessage(role: .user, text: "hi")])
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["system", "user"])
    }

    @Test("stream parsing for both formats")
    func parsing() throws {
        #expect(try AnthropicWire().parse(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}"#) == [.text("Hi")])
        #expect(try AnthropicWire().parse(#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}"#).isEmpty)
        #expect(try AnthropicWire().parse(#"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#) == [.refusal])
        #expect(try AnthropicWire().parse(#"{"type":"message_stop"}"#) == [.done])
        #expect(throws: AgentError.self) {
            try AnthropicWire().parse(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        }
        #expect(try OpenAIWire().parse(#"{"choices":[{"delta":{"content":"Yo"}}]}"#) == [.text("Yo")])
        #expect(try OpenAIWire().parse("[DONE]") == [.done])
        #expect(AgentClient.errorMessage(fromBody: #"{"type":"error","error":{"message":"invalid x-api-key"}}"#) == "invalid x-api-key")
    }

    @MainActor
    @Test("the live snapshot prompt carries the selected symbol's data")
    func context() {
        let viewModel = makeTicker(streamProvider: MockTickerStreamProvider(), candleService: StubCandleService(), catalogService: StubCatalogService())
        let context = viewModel.liveSnapshot().prompt(intro: MarketSnapshot.chatIntro(symbol: "BTC"))
        #expect(context.contains("Symbol: BTC"))
        #expect(context.contains("not personalized financial advice"))
    }
}

@Suite("Agent providers")
struct AgentProviderTests {
    @Test("hosted presets need a key on the OpenAI format; local ones don't")
    func keyRequirement() {
        let hosted = AgentConfig(format: .openAI, baseURL: "https://api.deepseek.com", apiKey: "", model: "m", requiresKey: true)
        #expect(!hosted.isComplete)
        let local = AgentConfig(format: .openAI, baseURL: "http://localhost:11434/v1", apiKey: "", model: "m", requiresKey: false)
        #expect(local.isComplete)
    }

    @Test("models endpoint is derived from the chat base for both formats")
    func modelsEndpoint() {
        #expect(AgentConfig(format: .anthropic, baseURL: "https://api.anthropic.com/", apiKey: "k", model: "m").modelsEndpoint?.absoluteString == "https://api.anthropic.com/v1/models")
        #expect(AgentConfig(format: .openAI, baseURL: "https://open.bigmodel.cn/api/paas/v4", apiKey: "k", model: "m").modelsEndpoint?.absoluteString == "https://open.bigmodel.cn/api/paas/v4/models")
        #expect(AgentConfig(format: .openAI, baseURL: "https://x.test/v1/chat/completions", apiKey: "k", model: "m").modelsEndpoint?.absoluteString == "https://x.test/v1/models")
    }

    @Test("model list: drops non-chat models, strips Gemini prefixes, newest first")
    func parseModels() {
        let json = """
        {"data":[
          {"id":"old-chat","created":100},
          {"id":"text-embedding-3","created":300},
          {"id":"new-chat","created":200},
          {"id":"models/gemini-pro"},
          {"id":"claude-x","created_at":"2026-01-01T00:00:00Z"}
        ]}
        """
        #expect(AgentClient.parseModels(Data(json.utf8)) == ["claude-x", "new-chat", "old-chat", "gemini-pro"])
    }

    @Test("old saved URLs map to their preset")
    func matching() {
        #expect(AgentProvider.matching(baseURL: "https://api.anthropic.com/", format: .anthropic) == .anthropic)
        #expect(AgentProvider.matching(baseURL: "https://api.deepseek.com", format: .openAI) == .deepseek)
        #expect(AgentProvider.matching(baseURL: "https://api.deepseek.com/v1", format: .openAI) == .deepseek)
        #expect(AgentProvider.matching(baseURL: "https://api.openai.com/v1/", format: .openAI) == .openAI)
        #expect(AgentProvider.matching(baseURL: "https://my-proxy.test/v1", format: .openAI) == nil)
    }

    @Test("every preset except Custom has a URL")
    func presets() {
        for provider in AgentProvider.allCases where provider != .custom {
            #expect(provider.baseURL.flatMap(URL.init(string:)) != nil, "\(provider)")
        }
    }
}

@MainActor
@Test("aggregator lists put the major labs first, keeping order within a lab")
func majorLabsFirst() {
    let ids = ["obscure/new", "openai/b", "anthropic/a2", "x/y", "anthropic/a1"]
    #expect(AgentViewModel.majorLabsFirst(ids) == ["anthropic/a2", "anthropic/a1", "openai/b", "obscure/new", "x/y"])
}

/// In-memory key store so tests never touch the real Keychain.
final class MemoryKeys: @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()
    var store: AgentKeyStore {
        AgentKeyStore(
            load: { account in self.lock.withLock { self.values[account] } },
            save: { value, account in self.lock.withLock { self.values[account] = value.isEmpty ? nil : value } }
        )
    }
    subscript(account: String) -> String? { lock.withLock { values[account] } }
}

@MainActor
@Suite("Agent provider switching")
struct AgentSwitchingTests {
    private func isolatedDefaults() -> UserDefaults {
        let name = "MiniCTests.agent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("switching provider loads that provider's URL, key and model, not the previous ones")
    func switchingLoadsNewProvider() {
        let defaults = isolatedDefaults()
        let keys = MemoryKeys()
        let agent = AgentViewModel(defaults: defaults, keys: keys.store)
        agent.provider = .deepseek
        agent.apiKey = "deepseek-key"
        agent.model = "deepseek-chat"

        agent.provider = .zhipu
        #expect(agent.baseURL == AgentProvider.zhipu.baseURL)
        #expect(agent.apiKey == "")
        #expect(agent.model == "")
        #expect(defaults.string(forKey: "agent.baseURL.zhipu") == nil)   // preset URL isn't stored
        #expect(defaults.string(forKey: "agent.model.zhipu") == "")

        agent.provider = .deepseek
        #expect(agent.baseURL == AgentProvider.deepseek.baseURL)
        #expect(agent.apiKey == "deepseek-key")
        #expect(agent.model == "deepseek-chat")
        #expect(keys["apiKey.zhipu"] == nil)
    }

    @Test("a custom URL for a provider is kept across switches")
    func customURLKept() {
        let agent = AgentViewModel(defaults: isolatedDefaults(), keys: MemoryKeys().store)
        agent.provider = .openAI
        agent.baseURL = "https://my-proxy.test/v1"
        agent.provider = .anthropic
        #expect(agent.baseURL == AgentProvider.anthropic.baseURL)
        agent.provider = .openAI
        #expect(agent.baseURL == "https://my-proxy.test/v1")
    }

    @Test("settings from before presets migrate to the matching provider and its key slot")
    func legacyMigration() {
        let defaults = isolatedDefaults()
        defaults.set("https://api.deepseek.com/v1", forKey: "agent.baseURL")
        defaults.set("openAI", forKey: "agent.format")
        defaults.set("deepseek-chat", forKey: "agent.model")
        let keys = MemoryKeys()
        keys.store.save("legacy-key", "apiKey")

        let agent = AgentViewModel(defaults: defaults, keys: keys.store)
        #expect(agent.provider == .deepseek)
        #expect(agent.model == "deepseek-chat")
        #expect(agent.apiKey == "legacy-key")
        #expect(keys["apiKey.deepseek"] == "legacy-key")
    }
}

@Suite("Scheduled tasks")
struct ScheduledTaskTests {
    private let coins = [CoinInfo.hyperliquid("BTC"), CoinInfo.hyperliquid("xyz:NVDA")]

    @Test("a reply's task block is hidden from the text and parsed")
    func proposalParsing() throws {
        let reply = """
        Sure, here's a daily brief.
        ```minic-task
        {"title": "NVDA brief", "prompt": "Summarize NVDA", "symbol": "nvda", "daily_at": "09:30"}
        ```
        """
        let parsed = ScheduledTask.proposal(in: reply, coins: coins, fallbackCoinID: "BTC")
        #expect(parsed.text == "Sure, here's a daily brief.")
        let task = try #require(parsed.task)
        #expect(task.coinID == "xyz:NVDA")
        #expect(task.schedule == .daily(hour: 9, minute: 30))

        let fast = ScheduledTask.proposal(in: "x\n```minic-task\n{\"prompt\":\"p\",\"every_minutes\":1}\n```", coins: coins, fallbackCoinID: "BTC")
        #expect(fast.task?.schedule == .every(minutes: ScheduledTask.Schedule.minimumMinutes))
        #expect(fast.task?.coinID == "BTC")

        // Mid-stream (no closing fence): raw block hidden, nothing proposed yet.
        let partial = ScheduledTask.proposal(in: "Ok\n```minic-task\n{\"prompt\":", coins: coins, fallbackCoinID: "BTC")
        #expect(partial.text == "Ok" && partial.task == nil)
        #expect(ScheduledTask.proposal(in: "plain", coins: coins, fallbackCoinID: "BTC").text == "plain")
    }

    @Test("next run: intervals add up, daily picks the next matching time")
    func nextRun() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let base = Date(timeIntervalSince1970: 1_700_000_000) // 22:13:20 UTC
        #expect(ScheduledTask.Schedule.every(minutes: 30).next(after: base, calendar: calendar) == base.addingTimeInterval(1800))
        let next = ScheduledTask.Schedule.daily(hour: 9, minute: 0).next(after: base, calendar: calendar)
        let parts = calendar.dateComponents([.day, .hour, .minute], from: base, to: next)
        #expect(next > base && parts.day == 0 && calendar.component(.hour, from: next) == 9)
    }

    @MainActor
    @Test("tasks persist across store instances")
    func persistence() {
        let name = "MiniCTests.tasks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ScheduledTaskStore(defaults: defaults)
        store.add(ScheduledTask(title: "t", prompt: "p", coinID: "BTC", schedule: .every(minutes: 60)))
        #expect(ScheduledTaskStore(defaults: defaults).tasks.map(\.title) == ["t"])
    }
}
