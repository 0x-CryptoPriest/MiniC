import Foundation

struct CoinInfo: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let symbol: String
    let name: String
    let nameid: String
    let rank: Int
    let market: Market
    /// Symbol used when subscribing on the Hyperliquid public websocket (e.g. "BTC", "xyz:NVDA").
    let hyperliquidSymbol: String

    var symbolName: String {
        switch market {
        case .crypto: "bitcoinsign.circle.fill"
        case .stock: "chart.line.uptrend.xyaxis.circle.fill"
        case .index: "chart.pie.fill"
        case .commodity: "shippingbox.circle.fill"
        case .fx: "dollarsign.arrow.circlepath"
        }
    }

    /// The builder-deployed perp DEX this market lives on (e.g. "xyz"), or nil
    /// for Hyperliquid's main crypto perps.
    var dex: String? { Self.dex(of: id) }
}

extension CoinInfo {
    enum Market: String, CaseIterable, Codable, Sendable {
        case crypto = "Crypto"
        case stock = "Stocks"
        case index = "Indices"
        case commodity = "Commodities"
        case fx = "FX"

        /// Short label for the picker's segmented tabs.
        var tabLabel: String {
            switch self {
            case .crypto: "Crypto"
            case .stock: "Stocks"
            case .index: "Indices"
            case .commodity: "Cmdty"
            case .fx: "FX"
            }
        }

        /// Traditional-finance market served by a builder DEX (trades 24/7 as a perp).
        var isTradFi: Bool { self != .crypto }
    }

    /// The DEX that serves stocks, indices and commodities on Hyperliquid.
    static let tradfiDex = "xyz"

    // ponytail: Hyperliquid's API has no category field, so non-stock xyz
    // markets are listed by hand. Anything not listed (new listings) is a stock.
    private static let indexSymbols: Set<String> = [
        "XYZ100", "SP500", "JP225", "KR200", "NIFTY",
        // Index / sector ETFs and leveraged index products.
        "EWY", "EWJ", "EWZ", "EWT", "XLE", "SMH", "MAGS", "SOXL", "SOXS",
        "TQQQ", "KORU", "XBI", "TLT", "URNM", "DRAM", "MUU",
    ]
    private static let commoditySymbols: Set<String> = [
        "GOLD", "SILVER", "PLATINUM", "PALLADIUM", "COPPER", "ALUMINIUM",
        "CL", "BRENTOIL", "NATGAS", "HO",
    ]
    private static let fxSymbols: Set<String> = ["EUR", "JPY", "GBP", "KRW"]

    static func market(for name: String) -> Market {
        guard dex(of: name) != nil else { return .crypto }
        let symbol = name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? name
        if indexSymbols.contains(symbol) { return .index }
        if commoditySymbols.contains(symbol) { return .commodity }
        if fxSymbols.contains(symbol) { return .fx }
        return .stock
    }

    /// "xyz:NVDA" → "xyz"; "BTC" → nil.
    static func dex(of name: String) -> String? {
        guard let colon = name.firstIndex(of: ":") else { return nil }
        return String(name[..<colon])
    }

    /// Builds a coin from a Hyperliquid universe name (the identity used for
    /// subscribing, fetching candles, persistence, and display). DEX-prefixed
    /// names ("xyz:NVDA") are shown without the prefix.
    static func hyperliquid(_ name: String) -> CoinInfo {
        let display = name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? name
        return CoinInfo(
            id: name,
            symbol: display,
            name: display,
            nameid: name.lowercased(),
            rank: 0,
            market: market(for: name),
            hyperliquidSymbol: name
        )
    }

    /// Built-in fallback shown before the full universe loads (and offline).
    static let defaultSymbols: [CoinInfo] = ["BTC", "ETH", "SOL"].map(CoinInfo.hyperliquid)
}
