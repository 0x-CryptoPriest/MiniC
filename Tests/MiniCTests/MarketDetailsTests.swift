import Foundation
import Testing
@testable import MiniC

@Suite("Market details")
struct MarketDetailsTests {
    @Test("xyz names become stock markets shown without the prefix")
    func tradfiNames() {
        let nvda = CoinInfo.hyperliquid("xyz:NVDA")
        #expect(nvda.id == "xyz:NVDA")
        #expect(nvda.symbol == "NVDA")
        #expect(nvda.market == .stock)
        #expect(CoinInfo.hyperliquid("xyz:SP500").market == .index)
        #expect(CoinInfo.hyperliquid("xyz:GOLD").market == .commodity)
        #expect(CoinInfo.hyperliquid("xyz:JPY").market == .fx)
        #expect(CoinInfo.hyperliquid("xyz:NEWCO").market == .stock)
        #expect(nvda.dex == "xyz")

        let btc = CoinInfo.hyperliquid("BTC")
        #expect(btc.market == .crypto)
        #expect(btc.dex == nil)
    }

    @Test("decodes market stats from metaAndAssetCtxs")
    func decodesStats() throws {
        let json = """
        [{"universe":[{"name":"xyz:NVDA","szDecimals":3,"maxLeverage":20},{"name":"xyz:OLD","isDelisted":true}]},
         [{"markPx":"150.0","oraclePx":"149.0","midPx":"150.05","prevDayPx":"148.0","dayNtlVlm":"1234567.8","openInterest":"1000","funding":"0.0000125","premium":"0.0005"},
          {"markPx":null,"dayNtlVlm":"0"}]]
        """
        let markets = try HyperliquidMetaService.decodeMarkets(Data(json.utf8))

        #expect(markets.count == 2)
        #expect(markets[1].isDelisted)
        #expect(markets[1].stats == nil)
        let stats = try #require(markets[0].stats)
        #expect(stats.maxLeverage == 20)
        #expect(stats.openInterestUSD == 150_000)
        #expect(stats.fundingRate == Decimal(string: "0.0000125"))
        #expect(stats.dayChangePercent.map { abs(($0 as NSDecimalNumber).doubleValue - 1.35135) < 0.001 } == true) // 148 → 150
        #expect(stats.premiumPercent.map { ($0 as NSDecimalNumber).doubleValue } .map { abs($0 - 0.6711) < 0.001 } == true)
    }

    @Test("compact dollars")
    func compactUSD() {
        #expect(DisplayFormatters.compactUSD(1_234_567_890) == "$1.23B")
        #expect(DisplayFormatters.compactUSD(845_200_000) == "$845.2M")
        #expect(DisplayFormatters.compactUSD(950) == "$950")
    }
}
