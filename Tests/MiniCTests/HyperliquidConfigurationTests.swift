import Foundation
import Testing
@testable import MiniC

@Suite("Hyperliquid configuration")
struct HyperliquidConfigurationTests {
    @Test("default fallback catalog is BTC/ETH/SOL")
    func defaultCatalogIsBtcEthSol() {
        #expect(CoinInfo.defaultSymbols.map(\.id) == ["BTC", "ETH", "SOL"])
    }

    @Test("a coin's identity is its Hyperliquid name")
    func coinIdentityIsHyperliquidName() {
        let coin = CoinInfo.hyperliquid("kPEPE")
        #expect(coin.id == "kPEPE")
        #expect(coin.symbol == "kPEPE")
        #expect(coin.hyperliquidSymbol == "kPEPE")
    }

    @Test("hyperliquid ignores subscription acknowledgements")
    func hyperliquidIgnoresSubscriptionAcknowledgements() throws {
        let acknowledgement = """
        {"channel":"subscriptionResponse","data":{"method":"subscribe","subscription":{"type":"trades","coin":"BTC"}}}
        """

        #expect(try HyperliquidTradeDecoder.decodeTrade(from: acknowledgement, expectedSymbol: "BTC") == nil)
    }

    @Test("hyperliquid decodes trade frames")
    func hyperliquidDecodesTradeFrames() throws {
        let trade = """
        {"channel":"trades","data":[{"coin":"BTC","side":"A","px":"75743.0","sz":"0.00132","time":1779847758283,"hash":"0x0","tid":1,"users":[]}]}
        """

        let decoded = try HyperliquidTradeDecoder.decodeTrade(from: trade, expectedSymbol: "BTC")

        #expect(decoded?.price == Decimal(string: "75743.0", locale: Locale(identifier: "en_US_POSIX")))
        #expect(decoded?.date == Date(timeIntervalSince1970: 1_779_847_758.283))
    }

    @Test("hyperliquid returns every trade in a batch, oldest first")
    func hyperliquidDecodesTradeBatchesInTimeOrder() throws {
        let batch = """
        {"channel":"trades","data":[{"coin":"BTC","px":"101","time":2000},{"coin":"BTC","px":"99","time":1000},{"coin":"ETH","px":"5","time":3000}]}
        """

        let trades = try HyperliquidTradeDecoder.decodeTrades(from: batch, expectedSymbol: "BTC")

        #expect(trades.map(\.price) == [99, 101])
        #expect(try HyperliquidTradeDecoder.decodeTrade(from: batch, expectedSymbol: "BTC")?.price == 101)
    }
}
