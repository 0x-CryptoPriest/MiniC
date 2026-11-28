import Foundation

/// A wallet's perp account from Hyperliquid's public `clearinghouseState` (read-only, no key).
struct HyperliquidAccount: Equatable, Sendable {
    struct Position: Equatable, Sendable, Identifiable {
        let coin: String
        /// Signed size in the asset; negative is short.
        let size: Double
        let entry: Double?
        let value: Double?
        let pnl: Double?
        let roe: Double?
        let leverage: Double?
        let liquidation: Double?
        var id: String { coin }
        var isShort: Bool { size < 0 }
    }

    let accountValue: Double?
    let marginUsed: Double?
    let withdrawable: Double?
    let positions: [Position]

    static func decode(_ data: Data) -> HyperliquidAccount? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func number(_ any: Any?) -> Double? {
            if let text = any as? String { return Double(text) }
            return (any as? NSNumber)?.doubleValue
        }
        let margin = json["marginSummary"] as? [String: Any] ?? [:]
        let positions = (json["assetPositions"] as? [[String: Any]] ?? []).compactMap { $0["position"] as? [String: Any] }.map { p in
            Position(coin: p["coin"] as? String ?? "?", size: number(p["szi"]) ?? 0, entry: number(p["entryPx"]),
                     value: number(p["positionValue"]), pnl: number(p["unrealizedPnl"]), roe: number(p["returnOnEquity"]),
                     leverage: number((p["leverage"] as? [String: Any])?["value"]), liquidation: number(p["liquidationPx"]))
        }
        return HyperliquidAccount(accountValue: number(margin["accountValue"]), marginUsed: number(margin["totalMarginUsed"]),
                                  withdrawable: number(json["withdrawable"]), positions: positions)
    }

    /// Plain-text summary for the agent.
    var summary: String {
        func usd(_ v: Double?) -> String { v.map { "$" + $0.formatted(.number.precision(.fractionLength(2))) } ?? "?" }
        var lines = ["Account value \(usd(accountValue)), margin used \(usd(marginUsed)), withdrawable \(usd(withdrawable))"]
        if positions.isEmpty { lines.append("No open positions.") }
        for p in positions {
            let roe = p.roe.map { ($0 * 100).formatted(.number.precision(.fractionLength(1))) + "%" } ?? "?"
            lines.append("- \(p.coin) \(p.isShort ? "short" : "long") \(abs(p.size).formatted()) @ \(p.entry.map { $0.formatted() } ?? "?"), value \(usd(p.value)), uPnL \(usd(p.pnl)) (ROE \(roe)), \(p.leverage.map { $0.formatted() } ?? "?")x, liq \(p.liquidation.map { $0.formatted() } ?? "none")")
        }
        return lines.joined(separator: "\n")
    }
}

/// An alert on the saved wallet: near liquidation, or PnL past a level.
struct PositionAlert: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case liquidationWithin, pnlBelow, pnlAbove
        var label: String {
            switch self {
            case .liquidationWithin: "Within % of liquidation"
            case .pnlBelow: "Unrealized PnL below $"
            case .pnlAbove: "Unrealized PnL above $"
            }
        }
    }

    var id = UUID()
    /// nil: any position (liquidation) or the whole account's PnL.
    var coin: String?
    var kind: Kind
    var threshold: Double
    /// Fired and waiting for the condition to clear before it can fire again.
    var isTriggered = false

    var summary: String {
        let scope = coin ?? (kind == .liquidationWithin ? "Any position" : "Total")
        switch kind {
        case .liquidationWithin: return "\(scope) within \(threshold.formatted())% of liquidation"
        case .pnlBelow: return "\(scope) PnL below $\(threshold.formatted())"
        case .pnlAbove: return "\(scope) PnL above $\(threshold.formatted())"
        }
    }

    /// The positions or total that meet the condition now, described for a notification; nil when none do.
    func match(in account: HyperliquidAccount) -> String? {
        let positions = account.positions.filter { coin == nil || $0.coin == coin }
        switch kind {
        case .liquidationWithin:
            let near = positions.compactMap { p -> String? in
                guard let liq = p.liquidation, let value = p.value, p.size != 0 else { return nil }
                let mark = value / abs(p.size)
                let distance = abs(mark - liq) / mark * 100
                return distance <= threshold ? "\(p.coin) is \(distance.formatted(.number.precision(.fractionLength(1))))% from liquidation at \(liq.formatted())" : nil
            }
            return near.isEmpty ? nil : near.joined(separator: "\n")
        case .pnlBelow, .pnlAbove:
            guard !positions.isEmpty else { return nil }
            let pnl = positions.compactMap(\.pnl).reduce(0, +)
            let hit = kind == .pnlBelow ? pnl <= threshold : pnl >= threshold
            return hit ? "\(coin ?? "Total") unrealized PnL is $\(pnl.formatted(.number.precision(.fractionLength(2))))" : nil
        }
    }

    /// Applies an account reading: fires alerts whose condition became true, re-arms ones that cleared.
    static func check(_ alerts: [PositionAlert], against account: HyperliquidAccount) -> (alerts: [PositionAlert], notices: [AlertNotice]) {
        var notices: [AlertNotice] = []
        let updated = alerts.map { alert -> PositionAlert in
            var alert = alert
            if let message = alert.match(in: account) {
                if !alert.isTriggered { notices.append(AlertNotice(alertID: alert.id, title: "Wallet alert", body: message)) }
                alert.isTriggered = true
            } else {
                alert.isTriggered = false
            }
            return alert
        }
        return (updated, notices)
    }
}
