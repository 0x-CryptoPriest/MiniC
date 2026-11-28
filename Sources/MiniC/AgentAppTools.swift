import Foundation

/// Built-in tools that act on the app itself: alerts, chart levels and
/// read-only Hyperliquid positions. Talks to the app only through `AgentHost`.
@MainActor
final class AgentAppTools: AgentToolSource {
    weak var host: AgentHost?

    init(host: AgentHost? = nil) { self.host = host }

    static let createAlert = "price_alert_create"
    static let listAlerts = "price_alert_list"
    static let deleteAlert = "price_alert_delete"
    static let positions = "hyperliquid_positions"
    static let addLevel = "chart_level_add"
    static let clearLevels = "chart_levels_clear"

    func tools(unattended: Bool) -> [AgentTool] { host == nil ? [] : Self.tools }
    func clearance(for call: AgentToolCall, tainted: Bool) -> ToolClearance { .none }
    func label(for name: String) -> String? { Self.label(name) }

    static func label(_ name: String) -> String? {
        switch name {
        case createAlert: "Alerts · create"
        case listAlerts: "Alerts · list"
        case deleteAlert: "Alerts · delete"
        case positions: "Hyperliquid · positions"
        case addLevel: "Chart · draw level"
        case clearLevels: "Chart · clear levels"
        default: nil
        }
    }

    static let tools: [AgentTool] = [
        AgentTool(name: createAlert,
                  description: "Create an alert that notifies the user when a symbol's price, 24h change, funding rate or 1h RSI crosses a level. Use when the user asks to be alerted or notified.",
                  inputSchema: Data(#"{"type":"object","properties":{"symbol":{"type":"string","description":"Ticker as shown in the app, e.g. BTC or NVDA. Defaults to the selected symbol."},"kind":{"type":"string","enum":["price","dayChange","funding","rsi"],"description":"price (USD), dayChange (24h % change, e.g. -5), funding (hourly %, e.g. 0.01) or rsi (RSI 14 on 1h). Default price."},"price":{"type":"number","description":"The level, in the unit of kind."},"direction":{"type":"string","enum":["above","below"]},"repeats":{"type":"boolean","description":"Fire again on every crossing. Default false."},"note":{"type":"string","description":"Short reason shown in the notification."}},"required":["price","direction"]}"#.utf8)),
        AgentTool(name: listAlerts,
                  description: "List all of the user's price alerts with their ids.",
                  inputSchema: Data(#"{"type":"object","properties":{}}"#.utf8)),
        AgentTool(name: deleteAlert,
                  description: "Delete a price alert by its id from price_alert_list.",
                  inputSchema: Data(#"{"type":"object","properties":{"id":{"type":"string"}},"required":["id"]}"#.utf8)),
        AgentTool(name: positions,
                  description: "Read open perpetual positions, margin and unrealized PnL for a Hyperliquid wallet (public data, read-only). Defaults to the user's saved wallet.",
                  inputSchema: Data(#"{"type":"object","properties":{"address":{"type":"string","description":"0x… address; omit for the user's saved wallet."}}}"#.utf8)),
        AgentTool(name: addLevel,
                  description: "Draw a labeled horizontal line on the user's chart, e.g. a support or resistance level you identified.",
                  inputSchema: Data(#"{"type":"object","properties":{"symbol":{"type":"string","description":"Defaults to the selected symbol."},"price":{"type":"number"},"label":{"type":"string","description":"Short, e.g. Support or R1."}},"required":["price"]}"#.utf8)),
        AgentTool(name: clearLevels,
                  description: "Remove the lines you (the agent) drew on a symbol's chart. The user's own lines stay.",
                  inputSchema: Data(#"{"type":"object","properties":{"symbol":{"type":"string"}}}"#.utf8)),
    ]

    func call(_ call: AgentToolCall, arguments args: ToolArguments) async -> AgentToolResult {
        guard let host else { return AgentToolResult(content: "The app isn't available.", isError: true) }
        switch call.name {
        case Self.createAlert:
            guard let price = args.decimal("price"), price > 0,
                  let direction = args.string("direction").flatMap({ PriceAlert.Direction(rawValue: $0.lowercased()) }) else {
                return AgentToolResult(content: "Need a positive price and direction above or below.", isError: true)
            }
            guard let coin = coin(args, host) else { return unknownSymbol(args) }
            let kind = args.string("kind").flatMap(PriceAlert.Kind.init(rawValue:)) ?? .price
            let alert = host.addAlert(PriceAlert(symbol: coin.id, threshold: price, direction: direction, kind: kind,
                                                 repeats: args.bool("repeats") ?? false,
                                                 note: String((args.string("note") ?? "").prefix(200))))
            return AgentToolResult(content: "Created alert \(alert.id.shortID): \(coin.symbol) \(kind.label) \(direction.rawValue) \(kind.format(price))\(alert.repeats ? ", repeating" : "").")
        case Self.listAlerts:
            let alerts = host.alertBook.alerts
            guard !alerts.isEmpty else { return AgentToolResult(content: "No alerts.") }
            return AgentToolResult(content: alerts.map {
                "[\($0.id.shortID)] \(host.directory.displaySymbol($0.symbol)) \($0.kind.label) \($0.direction.rawValue) \($0.kind.format($0.threshold))\($0.repeats ? ", repeating" : "")\($0.isTriggered ? " (triggered)" : "")\($0.note.isEmpty ? "" : " — \($0.note)")"
            }.joined(separator: "\n"))
        case Self.deleteAlert:
            let id = args.string("id") ?? ""
            guard let alert = host.alertBook.alert(matching: id) else {
                return AgentToolResult(content: "No alert with id \(id).", isError: true)
            }
            host.deleteAlert(id: alert.id)
            return AgentToolResult(content: "Deleted.")
        case Self.addLevel:
            guard let price = args.decimal("price"), price > 0 else {
                return AgentToolResult(content: "Need a positive price.", isError: true)
            }
            guard let coin = coin(args, host) else { return unknownSymbol(args) }
            host.addLevel(price, label: String((args.string("label") ?? "").prefix(30)), symbol: coin.id, byAgent: true)
            return AgentToolResult(content: "Drew \(coin.symbol) level at \(PriceAlert.Kind.price.format(price)).")
        case Self.clearLevels:
            guard let coin = coin(args, host) else { return unknownSymbol(args) }
            host.clearLevels(symbol: coin.id, agentOnly: true)
            return AgentToolResult(content: "Cleared your lines on \(coin.symbol).")
        case Self.positions:
            let address = args.string("address") ?? host.walletAddress.trimmed
            guard Self.isAddress(address) else {
                return AgentToolResult(content: address.isEmpty
                    ? "No wallet saved. Ask the user to add their Hyperliquid address in Settings → Agent, or to give one."
                    : "\(address) is not a 0x wallet address.", isError: true)
            }
            do {
                return AgentToolResult(content: try await host.account(address: address).summary)
            } catch {
                return AgentToolResult(content: error.localizedDescription, isError: true)
            }
        default:
            return AgentToolResult(content: "Unknown tool.", isError: true)
        }
    }

    /// The `symbol` argument resolved, or the selected coin when it is omitted.
    private func coin(_ args: ToolArguments, _ host: AgentHost) -> CoinInfo? {
        guard let typed = args.string("symbol") else { return host.selectedCoin }
        return host.directory.resolve(typed)
    }

    private func unknownSymbol(_ args: ToolArguments) -> AgentToolResult {
        AgentToolResult(content: "Unknown symbol \(args.string("symbol") ?? ""). Use a ticker from the app's list.", isError: true)
    }

    nonisolated static func isAddress(_ text: String) -> Bool {
        text.count == 42 && text.hasPrefix("0x") && text.dropFirst(2).allSatisfy(\.isHexDigit)
    }

}
