import Foundation
import Testing
@testable import MiniC

@Suite("Market data")
struct MarketDataTests {
    @Test("order book decodes with spread and imbalance")
    func orderBook() throws {
        let json = #"{"coin":"BTC","time":1,"levels":[[{"px":"100","sz":"3","n":2},{"px":"99","sz":"1","n":1}],[{"px":"101","sz":"1","n":1}]]}"#
        let book = try #require(OrderBook.decode(Data(json.utf8)))
        #expect(book.bids.map(\.price) == [100, 99])
        #expect(book.spread == 1)
        #expect(book.mid == 100.5)
        #expect(book.imbalance() == 0.8)   // 4 bid vs 1 ask
    }

    @Test("trade frames decode; other frames are skipped")
    func trades() throws {
        let frame = #"{"channel":"trades","data":[{"coin":"ETH","side":"A","px":"2000","sz":"2","time":1000,"tid":7,"hash":"0x"}]}"#
        let trades = try #require(MarketTrade.decodeFrame(frame))
        #expect(trades == [MarketTrade(id: 7, coin: "ETH", isBuy: false, price: 2000, size: 2, time: Date(timeIntervalSince1970: 1))])
        #expect(trades[0].notional == 4000)
        #expect(MarketTrade.decodeFrame(#"{"channel":"pong"}"#) == nil)
    }

    @Test("funding, fills and portfolio decode")
    func walletAndFunding() throws {
        let funding = FundingPoint.decode(Data(#"[{"coin":"BTC","fundingRate":"0.0000125","premium":"-0.0001","time":3600000}]"#.utf8))
        #expect(funding.first?.rate == 0.0000125)

        let fills = WalletFill.decode(Data(#"[{"coin":"BTC","px":"50000","sz":"0.1","side":"B","time":1000,"dir":"Close Short","closedPnl":"12.5","fee":"1.2","tid":9}]"#.utf8))
        #expect(fills.first?.direction == "Close Short")
        #expect(fills.first?.closedPnl == 12.5)
        #expect(fills.first?.notional == 5000)

        let portfolio = try #require(WalletPortfolio.decode(Data(#"[["day",{"accountValueHistory":[[1000,"10"],[2000,"12"]],"pnlHistory":[[1000,"0"],[2000,"2"]],"vlm":"5"}],["perpDay",{"accountValueHistory":[],"pnlHistory":[],"vlm":"0"}]]"#.utf8)))
        #expect(portfolio.periods[.day]?.pnl.last?.value == 2)
        #expect(portfolio.periods[.day]?.volume == 5)
        #expect(portfolio.periods.count == 1)
    }

    @Test("correlation")
    func correlation() {
        #expect(Correlation.pearson([1, 2, 3, 4], [2, 4, 6, 8]) == 1)
        #expect(Correlation.pearson([1, 2, 3, 4], [8, 6, 4, 2]) == -1)
        #expect(Correlation.pearson([1, 1, 1], [1, 2, 3]) == nil)
        let t = { (s: Double) in Date(timeIntervalSince1970: s) }
        let candle = { (time: Double, close: Decimal) in PriceCandle(closeTime: t(time), open: close, high: close, low: close, close: close) }
        let aligned = Correlation.aligned(["A": [candle(1, 10), candle(2, 11), candle(3, 12)], "B": [candle(2, 5), candle(3, 6)]])
        #expect(aligned["A"] == [11, 12])
        #expect(aligned["B"] == [5, 6])
    }

    @Test("position alerts fire once per crossing")
    func positionAlerts() {
        func account(pnl: Double, liq: Double) -> HyperliquidAccount {
            HyperliquidAccount(accountValue: 1000, marginUsed: 100, withdrawable: 900, positions: [
                .init(coin: "BTC", size: 1, entry: 100, value: 100, pnl: pnl, roe: nil, leverage: 10, liquidation: liq),
            ])
        }
        let alerts = [PositionAlert(coin: nil, kind: .liquidationWithin, threshold: 10),
                      PositionAlert(coin: "BTC", kind: .pnlBelow, threshold: -50)]
        var (state, notices) = PositionAlert.check(alerts, against: account(pnl: 0, liq: 50))
        #expect(notices.isEmpty)
        (state, notices) = PositionAlert.check(state, against: account(pnl: -60, liq: 95))   // 5% from liquidation
        #expect(notices.count == 2)
        (state, notices) = PositionAlert.check(state, against: account(pnl: -70, liq: 95))
        #expect(notices.isEmpty)                                                            // still true: no repeat
        (state, notices) = PositionAlert.check(state, against: account(pnl: 0, liq: 50))
        (state, notices) = PositionAlert.check(state, against: account(pnl: -60, liq: 50))
        #expect(notices.map(\.body) == ["BTC unrealized PnL is $-60.00"])                  // re-armed
    }

    @MainActor
    @Test("trade tape keeps recent trades, flags big ones and rate-limits notices")
    func tradeTape() {
        var posted: [AlertNotice] = []
        let tape = TradeTape(defaults: freshDefaults(), notifier: AlertNotifier { posted.append($0) })
        tape.threshold = 10_000
        tape.notifies = true
        let trade = { (id: Int, size: Double) in MarketTrade(id: id, coin: "BTC", isBuy: true, price: 100, size: size, time: Date()) }
        tape.ingest([trade(1, 1), trade(2, 200), trade(3, 300), trade(2, 200)])
        #expect(tape.recent["BTC"]?.map(\.id) == [3, 2, 1])   // duplicate tid ignored
        #expect(tape.bigTrades.map(\.id) == [3, 2])
        #expect(posted.count == 1)                            // one notice per coin per minute
    }
}
