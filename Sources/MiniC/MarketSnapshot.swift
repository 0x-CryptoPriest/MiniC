import Foundation

/// Everything the app knows about one market at a moment, as a plain value.
/// The agent's prompt is rendered from it, so prompts are testable without
/// the ticker.
struct MarketSnapshot: Sendable {
    struct Live: Sendable {
        var price: Decimal?
        var time: Date?
        var feedStatus: String
        /// e.g. ("1h", +0.42); nil while the baseline loads.
        var changes: [(label: String, value: Decimal?)]
        var dayHigh: Decimal?
        var dayLow: Decimal?
    }

    var coin: CoinInfo
    /// Set when the snapshot reflects the live stream (the selected coin).
    var live: Live?
    var stats: MarketStats?
    var candles: [PriceCandle] = []
    var interval: ChartInterval = .h1
    var hourly: [PriceCandle] = []
    var alerts: [PriceAlert] = []

    /// Candle rows sent to the agent (the full visible chart window).
    static let candleRows = 120

    static func chatIntro(symbol: String) -> String {
        "The user is looking at \(symbol). Answer questions about it using the data below, which the app refreshes before every question."
    }

    /// The system prompt for this market.
    func prompt(intro: String, now: Date = Date()) -> String {
        var lines: [String] = []
        func add(_ label: String, _ value: String?) {
            if let value { lines.append("- \(label): \(value)") }
        }
        func price(_ value: Decimal?) -> String? { value.map { "$" + DisplayFormatters.priceString($0) } }
        func pct(_ value: Decimal?) -> String? { value.map { DisplayFormatters.percentString($0) + "%" } }
        func pct(_ value: Double?) -> String? { value.map { String(format: "%+.2f%%", $0) } }
        func num(_ value: Double?) -> String? { value.map { String(format: "%.6g", $0) } }

        lines.append("## Market")
        add("Symbol", coin.symbol)
        add("Hyperliquid coin id", coin.id)
        add("Group", coin.market.rawValue)
        add("Venue", coin.dex.map { "Hyperliquid builder DEX \"\($0)\" (perpetual contract, trades 24/7)" } ?? "Hyperliquid main perps (crypto)")
        add("Time now", now.formatted(.iso8601))

        if let live {
            lines.append("\n## Live price")
            add("Last trade price", price(live.price))
            add("Last trade time", live.time.map { $0.formatted(.iso8601) })
            add("Feed status", live.feedStatus)
            for change in live.changes { add("Change \(change.label)", pct(change.value)) }
            add("24h high (hourly candles)", price(live.dayHigh))
            add("24h low (hourly candles)", price(live.dayLow))
        }

        if let stats {
            lines.append("\n## Market stats (Hyperliquid metaAndAssetCtxs)")
            add("Mark price", price(stats.markPrice))
            add("Oracle price", price(stats.oraclePrice))
            add("Mid price", price(stats.midPrice))
            add("Mark vs oracle premium", stats.premiumPercent.map { DisplayFormatters.finePercentString($0) + "%" })
            add("Previous day price", price(stats.prevDayPrice))
            add("24h change vs previous day", pct(stats.dayChangePercent))
            add("24h notional volume", stats.dayVolumeUSD.map(DisplayFormatters.compactUSD))
            add("Open interest (USD)", stats.openInterestUSD.map(DisplayFormatters.compactUSD))
            add("Funding rate per hour", stats.fundingPercentPerHour.map { DisplayFormatters.finePercentString($0) + "% (positive: longs pay shorts)" })
            add("Funding annualized", stats.fundingPercentPerHour.map { DisplayFormatters.percentString($0 * 24 * 365) + "%" })
            add("Max leverage", stats.maxLeverage.map { "\($0)x" })
        }

        if !candles.isEmpty {
            let closes = candles.map { ($0.close as NSDecimalNumber).doubleValue }
            lines.append("\n## Indicators on \(interval.label) candles (latest values)")
            add("MA 20", num(Indicators.sma(closes, period: 20).last ?? nil))
            add("EMA 50", num(Indicators.ema(closes, period: 50).last ?? nil))
            if let band = Indicators.bollinger(closes).last ?? nil {
                add("Bollinger (20, 2)", "upper \(num(band.upper)!), middle \(num(band.middle)!), lower \(num(band.lower)!)")
            }
            add("RSI 14", (Indicators.rsi(closes).last ?? nil).map { String(format: "%.1f", $0) })
            if let macd = Indicators.macd(closes).last ?? nil {
                add("MACD (12, 26, 9)", "macd \(num(macd.macd)!), signal \(num(macd.signal)!), histogram \(num(macd.histogram)!)")
            }

            let visible = Array(candles.suffix(TickerViewModel.proChartVisibleCount))
            if let stats = PriceStatistics(candles: visible, interval: interval) {
                lines.append("\n## Statistics over the last \(visible.count) \(interval.label) candles")
                add("Return", pct(stats.periodReturn))
                add("High", num(stats.high))
                add("Low", num(stats.low))
                add("Max drawdown", pct(stats.maxDrawdown))
                add("Max run-up", pct(stats.maxRunUp))
                add("Annualized volatility", stats.volatility.map { String(format: "%.2f%%", $0) })
                add("ATR 14 (% of price)", stats.atrPercent.map { String(format: "%.2f%%", $0) })
                add("Up candles", String(format: "%.0f%%", stats.upCandlePercent))
                add("Average volume per candle (USD)", DisplayFormatters.compactUSD(Decimal(stats.averageVolumeUSD)))
            }

            lines.append("\n## \(interval.label) candles, oldest first (open time UTC, open, high, low, close, volume in coin units)")
            lines.append("time,open,high,low,close,volume")
            for candle in candles.suffix(Self.candleRows) {
                let open = candle.closeTime.addingTimeInterval(-interval.seconds + 0.001)
                lines.append("\(open.formatted(.iso8601)),\(candle.open),\(candle.high),\(candle.low),\(candle.close),\(candle.volume)")
            }
        }

        if !hourly.isEmpty {
            lines.append("\n## Last 24h hourly closes, oldest first")
            lines.append(hourly.map { "\($0.close)" }.joined(separator: ", "))
        }

        let symbolAlerts = alerts.filter { $0.symbol == coin.id }
        if !symbolAlerts.isEmpty {
            lines.append("\n## The user's price alerts on this symbol")
            for alert in symbolAlerts {
                lines.append("- \(alert.kind.label) \(alert.direction.label.lowercased()) \(alert.kind.format(alert.threshold))\(alert.isTriggered ? " (already triggered)" : "")\(alert.note.isEmpty ? "" : " — \(alert.note)")")
            }
        }

        return """
        You are the market assistant inside MiniC, a macOS menu-bar app showing live Hyperliquid perpetual markets. \
        \(intro) Cite numbers from the data; say so when something isn't in it rather than guessing. \
        Keep answers short and scannable (a few sentences or bullets). This is market information and analysis, not \
        personalized financial advice.

        \(lines.joined(separator: "\n"))
        """
    }
}

/// What the agent may see and change in the app. The ticker is the real
/// host; tests use a fake.
@MainActor
protocol AgentHost: AnyObject {
    var directory: CoinDirectory { get }
    var selectedCoin: CoinInfo { get }
    /// The selected market, live.
    func liveSnapshot() -> MarketSnapshot
    /// Any market: live when it is the selected one with a loaded chart, else fetched.
    func snapshot(for coinID: String) async -> MarketSnapshot

    var alertBook: AlertBook { get }
    @discardableResult func addAlert(_ alert: PriceAlert) -> PriceAlert
    func deleteAlert(id: UUID)

    func addLevel(_ price: Decimal, label: String, symbol: String?, byAgent: Bool)
    func clearLevels(symbol: String?, agentOnly: Bool)

    var walletAddress: String { get }
    func account(address: String) async throws -> HyperliquidAccount
}
