import Foundation

protocol CoinCatalogProviding: Sendable {
    /// Tradeable Hyperliquid perp names, most relevant first.
    func coins() async throws -> [String]
}

protocol MarketStatsProviding: Sendable {
    /// Live market context for one perp (funding, open interest, ...), or nil if unlisted.
    func stats(coin: String) async throws -> MarketStats?
    /// Stats for every listed market on both DEXes, keyed by coin name.
    func allStats() async throws -> [String: MarketStats]
}

/// Per-market context from Hyperliquid's `metaAndAssetCtxs`.
struct MarketStats: Equatable, Sendable {
    let markPrice: Decimal
    let oraclePrice: Decimal?
    let midPrice: Decimal?
    let prevDayPrice: Decimal?
    let dayVolumeUSD: Decimal?
    /// In units of the asset; multiply by mark price for USD.
    let openInterest: Decimal?
    /// Hourly funding rate as a fraction (0.0000125 = 0.00125%/h).
    let fundingRate: Decimal?
    let maxLeverage: Int?

    var openInterestUSD: Decimal? { openInterest.map { $0 * markPrice } }
    /// 24h change of the mark price vs the previous day's price, in percent.
    var dayChangePercent: Decimal? {
        guard let prevDayPrice, prevDayPrice != 0 else { return nil }
        return (markPrice - prevDayPrice) / prevDayPrice * 100
    }
    /// Mark vs oracle, in percent.
    var premiumPercent: Decimal? {
        guard let oraclePrice, oraclePrice != 0 else { return nil }
        return (markPrice - oraclePrice) / oraclePrice * 100
    }
}

/// Fetches the Hyperliquid perp universe with per-asset context. The picker gets
/// the most-active crypto perps plus the most-active stock/commodity perps from
/// the `xyz` DEX. Hyperliquid has no market cap, so 24h notional volume is the
/// relevance proxy; delisted assets are excluded.
struct HyperliquidMetaService: CoinCatalogProviding, MarketStatsProviding {
    private let info: HyperliquidInfo
    private static let limit = 50

    init(info: HyperliquidInfo = HyperliquidInfo()) {
        self.info = info
    }

    func coins() async throws -> [String] {
        // ponytail: stocks are best-effort — if the xyz DEX fails, crypto still loads.
        async let tradfi = try? markets(dex: CoinInfo.tradfiDex)
        let crypto = try await markets(dex: nil)
        // Crypto is capped at the 50 most active; xyz is ~125 markets split over
        // four picker tabs, so all of it is kept.
        return Self.mostActive(crypto, limit: Self.limit) + Self.mostActive(await tradfi ?? [], limit: .max)
    }

    func stats(coin: String) async throws -> MarketStats? {
        try await markets(dex: CoinInfo.dex(of: coin)).first { $0.name == coin }?.stats
    }

    func allStats() async throws -> [String: MarketStats] {
        async let tradfi = try? markets(dex: CoinInfo.tradfiDex)
        let crypto = try await markets(dex: nil)
        var result: [String: MarketStats] = [:]
        for market in crypto + (await tradfi ?? []) where !market.isDelisted {
            result[market.name] = market.stats
        }
        return result
    }

    private static func mostActive(_ markets: [Market], limit: Int) -> [String] {
        markets
            .filter { !$0.isDelisted }
            .sorted { ($0.stats?.dayVolumeUSD ?? 0) > ($1.stats?.dayVolumeUSD ?? 0) }
            .prefix(limit)
            .map(\.name)
    }

    private func markets(dex: String?) async throws -> [Market] {
        var body = ["type": "metaAndAssetCtxs"]
        if let dex { body["dex"] = dex }
        return try Self.decodeMarkets(await info.post(body))
    }

    static func decodeMarkets(_ data: Data) throws -> [Market] {
        let response = try JSONDecoder().decode(MetaAndContexts.self, from: data)
        return zip(response.meta.universe, response.contexts).map { asset, context in
            Market(
                name: asset.name,
                isDelisted: asset.isDelisted ?? false,
                stats: Decimal(exchangeString: context.markPx ?? "").map { mark in
                    MarketStats(
                        markPrice: mark,
                        oraclePrice: context.oraclePx.flatMap(Decimal.init(exchangeString:)),
                        midPrice: context.midPx.flatMap(Decimal.init(exchangeString:)),
                        prevDayPrice: context.prevDayPx.flatMap(Decimal.init(exchangeString:)),
                        dayVolumeUSD: context.dayNtlVlm.flatMap(Decimal.init(exchangeString:)),
                        openInterest: context.openInterest.flatMap(Decimal.init(exchangeString:)),
                        fundingRate: context.funding.flatMap(Decimal.init(exchangeString:)),
                        maxLeverage: asset.maxLeverage
                    )
                }
            )
        }
    }

    struct Market {
        let name: String
        let isDelisted: Bool
        let stats: MarketStats?
    }

    /// `metaAndAssetCtxs` returns a heterogeneous JSON array: [meta, [contexts]].
    private struct MetaAndContexts: Decodable {
        let meta: Meta
        let contexts: [Context]

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            meta = try container.decode(Meta.self)
            contexts = try container.decode([Context].self)
        }
    }

    private struct Meta: Decodable {
        let universe: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let isDelisted: Bool?
        let maxLeverage: Int?
    }

    private struct Context: Decodable {
        let markPx: String?
        let oraclePx: String?
        let midPx: String?
        let prevDayPx: String?
        let dayNtlVlm: String?
        let openInterest: String?
        let funding: String?
    }
}
