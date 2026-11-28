import Foundation
import Testing
@testable import MiniC

@Suite("Agent tools")
struct ToolsTests {
    @Test("tool calls stream in both wire formats")
    func toolStreaming() throws {
        #expect(try AnthropicWire().parse(#"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"tu1","name":"fs__read","input":{}}}"#)
                == [.toolStart(index: 1, id: "tu1", name: "fs__read")])
        #expect(try AnthropicWire().parse(#"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"p"}}"#)
                == [.toolInput(index: 1, json: #"{"p"#)])
        #expect(try OpenAIWire().parse(#"{"choices":[{"delta":{"reasoning_content":"hm","tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"x","arguments":"{}"}}]}}]}"#)
                == [.reasoning("hm"), .toolStart(index: 0, id: "c1", name: "x"), .toolInput(index: 0, json: "{}")])
    }

    @Test("tool turns are shaped per format")
    func turns() throws {
        let call = AgentToolCall(id: "c1", name: "x", arguments: #"{"a":1}"#)
        let anthropic = AnthropicWire().assistantTurn(text: "", reasoning: "", calls: [call])
        let block = try #require((anthropic["content"] as? [[String: Any]])?.first)
        #expect(block["type"] as? String == "tool_use" && (block["input"] as? [String: Any])?["a"] as? Int == 1)
        let openAI = OpenAIWire().assistantTurn(text: "", reasoning: "r", calls: [call])
        #expect(openAI["reasoning_content"] as? String == "r")
        let results = OpenAIWire().toolResultTurns([(call, AgentToolResult(content: "ok"))])
        #expect(results.first?["role"] as? String == "tool" && results.first?["tool_call_id"] as? String == "c1")
        let request = try OpenAIWire().request(config: AgentConfig(format: .openAI, baseURL: "https://x.test/v1", apiKey: "k", model: "m"),
                                              system: "s", turns: [], tools: [AgentTool(name: "x", description: "d", inputSchema: Data(#"{"type":"object"}"#.utf8))])
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        #expect(((body["tools"] as? [[String: Any]])?.first?["function"] as? [String: Any])?["name"] as? String == "x")
    }

    @Test("names and env parsing for MCP servers")
    func mcpHelpers() {
        #expect(MCPManager.sanitize("My Files!") == "My_Files_")
        #expect(MCPManager.environment(from: "A=1\n# c\n B = two=2 \nbad") == ["A": "1", "B": "two=2"])
        #expect(MCPConnection.text(of: ["content": [["type": "text", "text": "hi"], ["type": "image"]]]) == "hi\n[image content omitted]")
    }

    @MainActor
    @Test("memory tools save, dedupe and forget notes")
    func memory() {
        let name = "MiniCTests.memory.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = AgentMemoryStore(defaults: defaults)
        _ = store.handle(AgentToolCall(id: "1", name: AgentMemoryStore.saveTool, arguments: #"{"text":"Holds 2 ETH"}"#), arguments: ToolArguments(#"{"text":"Holds 2 ETH"}"#))
        _ = store.handle(AgentToolCall(id: "2", name: AgentMemoryStore.saveTool, arguments: #"{"text":"holds 2 eth"}"#), arguments: ToolArguments(#"{"text":"holds 2 eth"}"#))
        #expect(store.items.map(\.text) == ["Holds 2 ETH"])
        #expect(store.promptSection.contains("[\(store.items[0].shortID)] Holds 2 ETH"))
        let forget = store.handle(AgentToolCall(id: "3", name: AgentMemoryStore.forgetTool, arguments: #"{"id":"\#(store.items[0].shortID)"}"#), arguments: ToolArguments(#"{"id":"\#(store.items[0].shortID)"}"#))
        #expect(!forget.isError && store.items.isEmpty)
        #expect(AgentMemoryStore(defaults: defaults).items.isEmpty)
    }

    @Test("stdio MCP server: handshake, list tools, call a tool")
    func stdioServer() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("fake-mcp-\(UUID().uuidString).py")
        try """
        import sys, json
        for line in sys.stdin:
            m = json.loads(line)
            if "id" not in m: continue
            meth = m["method"]
            if meth == "initialize": r = {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "fake", "version": "1"}}
            elif meth == "tools/list": r = {"tools": [{"name": "echo", "description": "Echo", "inputSchema": {"type": "object"}}]}
            elif meth == "tools/call": r = {"content": [{"type": "text", "text": "echo " + json.dumps(m["params"]["arguments"])}]}
            else: r = {}
            print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }

        let connection = MCPConnection(.stdio(command: "python3 '\(script.path)'", environment: [:]))
        let tools = try await connection.start()
        #expect(tools.map(\.name) == ["echo"])
        let result = await connection.call(tool: "echo", arguments: #"{"a": 1}"#)
        #expect(result == AgentToolResult(content: #"echo {"a": 1}"#))
        await connection.stop()
    }

    @Test("a server that exits on its own is reported; stop() is not")
    func serverExit() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("exiting-mcp-\(UUID().uuidString).py")
        try """
        import sys, json
        for line in sys.stdin:
            m = json.loads(line)
            if "id" not in m: continue
            r = {"protocolVersion": "2025-06-18", "capabilities": {}} if m["method"] == "initialize" else {"tools": []}
            print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
            if m["method"] == "tools/list": sys.exit(0)
        """.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }

        let exits = Counter()
        let crashing = MCPConnection(.stdio(command: "python3 '\(script.path)'", environment: [:]))
        await crashing.setOnExit { exits.increment() }
        _ = try await crashing.start()
        for _ in 0..<50 where exits.value == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(exits.value == 1)

        let stopped = MCPConnection(.stdio(command: "sleep 30", environment: [:]))
        let stops = Counter()
        await stopped.setOnExit { stops.increment() }
        // Launch without the handshake (sleep never answers): start() would hang, so race it with stop().
        let starting = Task { try? await stopped.start() }
        try await Task.sleep(for: .milliseconds(300))
        await stopped.stop()
        starting.cancel()
        try await Task.sleep(for: .milliseconds(300))
        #expect(stops.value == 0)
    }

    @Test("chat pruning keeps the open chat and the most recent others")
    func chatPruning() {
        let now = Date()
        let chats = (0..<5).map { AgentChat(customTitle: "\($0)", updatedAt: now.addingTimeInterval(Double($0))) }
        let pruned = AgentViewModel.pruned(chats, current: chats[0].id, limit: 3)
        #expect(pruned.map(\.customTitle) == ["0", "3", "4"])
    }
}

final class Counter: @unchecked Sendable {
    private var count = 0
    private let lock = NSLock()
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite("App tools and agent upkeep")
struct AppToolsTests {
    @Test("usage is read from both wire formats")
    func usage() throws {
        #expect(try AnthropicWire().parse(#"{"type":"message_start","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":90}}}"#)
                == [.usage(input: 100, output: 0)])
        #expect(try AnthropicWire().parse(#"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":7}}"#)
                == [.usage(input: 0, output: 7)])
        #expect(try OpenAIWire().parse(#"{"choices":[],"usage":{"prompt_tokens":5,"completion_tokens":3}}"#)
                == [.usage(input: 5, output: 3)])
    }

    @Test("saved chat round-trips and resends tool data")
    func chatPersistence() throws {
        var reply = AgentMessage(role: .assistant, text: "BTC long is up")
        reply.toolContext = "positions: BTC long 1"
        let decoded = try JSONDecoder().decode([AgentMessage].self, from: JSONEncoder().encode([reply]))
        #expect(decoded == [reply])
        #expect((AgentClient.wireTurns(decoded).first?["content"] as? String)?.contains("positions: BTC long 1") == true)
    }

    @Test("recent candles merge onto history; a gap forces a refetch")
    func candleMerge() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func bar(_ i: Int, _ c: Decimal) -> PriceCandle {
            PriceCandle(closeTime: t0.addingTimeInterval(Double(i) * 60), open: c, high: c, low: c, close: c)
        }
        let history = (0..<5).map { bar($0, 1) }
        let merged = TickerViewModel.mergeCandles(history, [bar(4, 2), bar(5, 3)], interval: .m1, limit: 5)
        #expect(merged?.map(\.close) == [1, 1, 1, 2, 3])
        #expect(TickerViewModel.mergeCandles(history, [bar(9, 2)], interval: .m1, limit: 5) == nil)
    }

    @Test("positions summary and address check")
    func positions() {
        let body = #"{"marginSummary":{"accountValue":"1000.0","totalMarginUsed":"100.0"},"withdrawable":"900.0","assetPositions":[{"position":{"coin":"ETH","szi":"-0.5","entryPx":"3000","positionValue":"1500","unrealizedPnl":"20","returnOnEquity":"0.1","leverage":{"type":"cross","value":10},"liquidationPx":"4000"}}]}"#
        let text = HyperliquidAccount.decode(Data(body.utf8))?.summary ?? ""
        #expect(text.contains("Account value $1,000.00"))
        #expect(text.contains("ETH short 0.5 @ 3,000"))
        #expect(AgentAppTools.isAddress("0x" + String(repeating: "a", count: 40)))
        #expect(!AgentAppTools.isAddress("0x123"))
    }
}

@Suite("Alerts, levels and updates")
struct MoreFeatureTests {
    @Test("repeating alerts re-arm past a margin; one-shot alerts stay fired")
    func repeatingAlert() {
        var alert = PriceAlert(symbol: "BTC", threshold: 100, direction: .above, repeats: true)
        var fired = 0
        for value: Decimal in [99, 101, 100.1, 99.9, 99.7, 102] {
            let (next, fire) = alert.evaluate(value)
            alert = next
            if fire { fired += 1 }
        }
        #expect(fired == 2) // 101, then 102 after dropping below 99.8
        var once = PriceAlert(symbol: "BTC", threshold: 100, direction: .above)
        once = once.evaluate(101).alert
        #expect(once.evaluate(90).alert.isTriggered)
    }

    @Test("old saved alerts decode as one-shot price alerts")
    func legacyAlert() throws {
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","symbol":"BTC","threshold":100,"direction":"below","isTriggered":false}]"#
        let alerts = try JSONDecoder().decode([PriceAlert].self, from: Data(json.utf8))
        #expect(alerts.first?.kind == .price)
        #expect(alerts.first?.repeats == false)
    }

    @Test("version comparison")
    func versions() {
        #expect(UpdateChecker.isNewer("1.10.0", than: "1.9.2"))
        #expect(!UpdateChecker.isNewer("1.2", than: "1.2.0"))
        #expect(!UpdateChecker.isNewer("0.9", than: "1.0"))
    }

    @Test("chat titles fall back to the first question")
    func chatTitle() {
        var chat = AgentChat()
        #expect(chat.title == "New chat")
        chat.messages = [AgentMessage(role: .user, text: "Where is BTC support?")]
        #expect(chat.title == "Where is BTC support?")
    }
}
