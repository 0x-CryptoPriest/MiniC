import Foundation

// Public Hyperliquid data beyond prices and candles: order book, trades,
// funding history, and a wallet's fills and PnL history. All read-only.

private func number(_ any: Any?) -> Double? {
    if let text = any as? String { return Double(text) }
    return (any as? NSNumber)?.doubleValue
}

private func date(_ any: Any?) -> Date? {
    number(any).map { Date(timeIntervalSince1970: $0 / 1000) }
}

/// Bids and asks, best first.
struct OrderBook: Equatable, Sendable {
    struct Level: Equatable, Sendable, Identifiable {
        let price: Double
        let size: Double
        let orders: Int
        var id: Double { price }
    }

    let bids: [Level]
    let asks: [Level]

    var spread: Double? { asks.first.flatMap { ask in bids.first.map { ask.price - $0.price } } }
    var mid: Double? { asks.first.flatMap { ask in bids.first.map { (ask.price + $0.price) / 2 } } }

    /// Bid share of the size in the top `depth` levels each side (0–1); above 0.5 means more bids.
    func imbalance(depth: Int = 10) -> Double? {
        let bid = bids.prefix(depth).reduce(0) { $0 + $1.size }, ask = asks.prefix(depth).reduce(0) { $0 + $1.size }
        return bid + ask > 0 ? bid / (bid + ask) : nil
    }

    static func decode(_ data: Data) -> OrderBook? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sides = json["levels"] as? [[[String: Any]]], sides.count == 2 else { return nil }
        func levels(_ raw: [[String: Any]]) -> [Level] {
            raw.compactMap { level in
                guard let price = number(level["px"]), let size = number(level["sz"]) else { return nil }
                return Level(price: price, size: size, orders: (level["n"] as? Int) ?? 0)
            }
        }
        return OrderBook(bids: levels(sides[0]), asks: levels(sides[1]))
    }
}

/// One public trade. `isBuy` means the taker bought.
struct MarketTrade: Equatable, Sendable, Identifiable {
    let id: Int
    let coin: String
    let isBuy: Bool
    let price: Double
    let size: Double
    let time: Date
    var notional: Double { price * size }

    /// A JSON array of trades, as in `recentTrades` and the websocket `trades` channel.
    static func decode(_ raw: [[String: Any]]) -> [MarketTrade] {
        raw.compactMap { t in
            guard let coin = t["coin"] as? String, let price = number(t["px"]), let size = number(t["sz"]),
                  let time = date(t["time"]), let id = (t["tid"] as? NSNumber)?.intValue else { return nil }
            return MarketTrade(id: id, coin: coin, isBuy: (t["side"] as? String) == "B", price: price, size: size, time: time)
        }
    }

    /// Trades in a websocket frame, or nil for any other frame.
    static func decodeFrame(_ text: String) -> [MarketTrade]? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              json["channel"] as? String == "trades", let raw = json["data"] as? [[String: Any]] else { return nil }
        return decode(raw)
    }
}

/// One hourly funding payment.
struct FundingPoint: Equatable, Sendable, Identifiable {
    let time: Date
    /// Hourly rate as a fraction (0.0000125 = 0.00125%).
    let rate: Double
    let premium: Double
    var id: Date { time }

    static func decode(_ data: Data) -> [FundingPoint] {
        ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []).compactMap { p in
            guard let time = date(p["time"]), let rate = number(p["fundingRate"]) else { return nil }
            return FundingPoint(time: time, rate: rate, premium: number(p["premium"]) ?? 0)
        }
    }
}

/// One of a wallet's fills (executions).
struct WalletFill: Equatable, Sendable, Identifiable {
    let id: Int
    let coin: String
    let isBuy: Bool
    let price: Double
    let size: Double
    let time: Date
    /// e.g. "Open Long", "Close Short".
    let direction: String
    let closedPnl: Double
    let fee: Double
    var notional: Double { price * size }

    static func decode(_ data: Data) -> [WalletFill] {
        ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []).compactMap { f in
            guard let coin = f["coin"] as? String, let price = number(f["px"]), let size = number(f["sz"]),
                  let time = date(f["time"]), let id = (f["tid"] as? NSNumber)?.intValue else { return nil }
            return WalletFill(id: id, coin: coin, isBuy: (f["side"] as? String) == "B", price: price, size: size, time: time,
                              direction: f["dir"] as? String ?? "", closedPnl: number(f["closedPnl"]) ?? 0, fee: number(f["fee"]) ?? 0)
        }
    }
}

/// A wallet's account value and PnL over time, per period.
struct WalletPortfolio: Equatable, Sendable {
    enum Period: String, CaseIterable, Sendable {
        case day, week, month, allTime
        var label: String { self == .allTime ? "All" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    struct Point: Equatable, Sendable, Identifiable {
        let time: Date
        let value: Double
        var id: Date { time }
    }

    struct Series: Equatable, Sendable {
        let accountValue: [Point]
        let pnl: [Point]
        let volume: Double
    }

    let periods: [Period: Series]

    static func decode(_ data: Data) -> WalletPortfolio? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[Any]] else { return nil }
        func points(_ any: Any?) -> [Point] {
            (any as? [[Any]] ?? []).compactMap { pair in
                guard pair.count == 2, let time = date(pair[0]), let value = number(pair[1]) else { return nil }
                return Point(time: time, value: value)
            }
        }
        var periods: [Period: Series] = [:]
        for row in rows {
            // "perpDay" etc. are perp-only; the plain names include spot too.
            guard row.count == 2, let name = row[0] as? String, let period = Period(rawValue: name),
                  let body = row[1] as? [String: Any] else { continue }
            periods[period] = Series(accountValue: points(body["accountValueHistory"]), pnl: points(body["pnlHistory"]),
                                     volume: number(body["vlm"]) ?? 0)
        }
        return WalletPortfolio(periods: periods)
    }
}

extension HyperliquidInfo {
    func orderBook(coin: String) async throws -> OrderBook {
        guard let book = OrderBook.decode(try await post(["type": "l2Book", "coin": coin])) else { throw HyperliquidError.status(0) }
        return book
    }

    func recentTrades(coin: String) async throws -> [MarketTrade] {
        let raw = (try? JSONSerialization.jsonObject(with: try await post(["type": "recentTrades", "coin": coin]))) as? [[String: Any]]
        return MarketTrade.decode(raw ?? [])
    }

    func fundingHistory(coin: String, since: Date) async throws -> [FundingPoint] {
        struct Body: Encodable { let type = "fundingHistory"; let coin: String; let startTime: Int }
        return FundingPoint.decode(try await post(Body(coin: coin, startTime: Int(since.timeIntervalSince1970 * 1000))))
    }

    func fills(user: String) async throws -> [WalletFill] {
        WalletFill.decode(try await post(["type": "userFills", "user": user]))
    }

    func portfolio(user: String) async throws -> WalletPortfolio {
        guard let portfolio = WalletPortfolio.decode(try await post(["type": "portfolio", "user": user])) else {
            throw HyperliquidError.badAccount
        }
        return portfolio
    }
}

// MARK: Statistics

enum Correlation {
    /// Pearson correlation of two equal-length series, or nil when either is flat or too short.
    static func pearson(_ a: [Double], _ b: [Double]) -> Double? {
        let n = min(a.count, b.count)
        guard n >= 3 else { return nil }
        let x = a.suffix(n), y = b.suffix(n)
        let mx = x.reduce(0, +) / Double(n), my = y.reduce(0, +) / Double(n)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (u, v) in zip(x, y) {
            sxy += (u - mx) * (v - my)
            sxx += (u - mx) * (u - mx)
            syy += (v - my) * (v - my)
        }
        guard sxx > 0, syy > 0 else { return nil }
        return sxy / (sxx * syy).squareRoot()
    }

    /// Log returns of consecutive closes.
    static func returns(_ closes: [Double]) -> [Double] {
        zip(closes.dropFirst(), closes).compactMap { $1 > 0 && $0 > 0 ? log($0 / $1) : nil }
    }

    /// Closes aligned by candle close time across coins (only times every coin has).
    static func aligned(_ series: [String: [PriceCandle]]) -> [String: [Double]] {
        var common: Set<Date>?
        for candles in series.values {
            let times = Set(candles.map(\.closeTime))
            common = common?.intersection(times) ?? times
        }
        let shared = common ?? []
        return series.mapValues { candles in
            candles.filter { shared.contains($0.closeTime) }.sorted { $0.closeTime < $1.closeTime }
                .map { ($0.close as NSDecimalNumber).doubleValue }
        }
    }
}
