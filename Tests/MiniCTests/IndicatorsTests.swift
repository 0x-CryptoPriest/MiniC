import Foundation
import Testing
@testable import MiniC

@Suite("Indicators")
struct IndicatorsTests {
    private func close(_ a: Double?, _ b: Double, tolerance: Double = 1e-6) -> Bool {
        guard let a else { return false }
        return abs(a - b) < tolerance
    }

    @Test("Volume profile spreads volume across each bar's range and finds POC and value area")
    func volumeProfile() throws {
        // Bins of width 1 from 0 to 4. Bar 1 covers 0–2, bar 2 sits in 2–3 (heavy), bar 3 covers 3–4.
        let vp = try #require(VolumeProfile(highs: [2, 3, 4], lows: [0, 2, 3], volumes: [10, 30, 5], binCount: 4))
        #expect(vp.bins.map(\.volume) == [5, 5, 30, 5])
        #expect(vp.pocIndex == 2)
        #expect(vp.poc.low == 2 && vp.poc.high == 3)
        // POC alone is 30 of 45 (67%) < 70%: grows one bin; on a tie it grows upward.
        #expect(vp.valueArea == 2...3)
        #expect(vp.valueAreaLow == 2 && vp.valueAreaHigh == 4)
        #expect(VolumeProfile(highs: [1, 1], lows: [1, 1], volumes: [1, 1]) == nil)   // no range
    }

    @Test("Fair value gaps: bullish and bearish, filled and open")
    func fairValueGaps() {
        // Bars: 0 [10,11], 1 [11,14], 2 [13,15] → bullish gap 11–13 from bar 1.
        // Bar 3 [12,14] dips into but not through it; bar 4 [10.5,12] fills it.
        let highs: [Double] = [11, 14, 15, 14, 12]
        let lows: [Double] = [10, 11, 13, 12, 10.5]
        let gaps = FairValueGap.find(highs: highs, lows: lows)
        #expect(gaps.first == FairValueGap(start: 1, bottom: 11, top: 13, isBullish: true, filledAt: 4))

        // Bearish: bar 0 [20,22], bar 1 [16,21], bar 2 [15,18] → gap 18–20, never filled.
        let bear = FairValueGap.find(highs: [22, 21, 18, 17], lows: [20, 16, 15, 14])
        #expect(bear == [FairValueGap(start: 1, bottom: 18, top: 20, isBullish: false, filledAt: nil)])
        #expect(FairValueGap.find(highs: [22, 21, 18], lows: [20, 16, 15], minSizeFraction: 0.2).isEmpty)
    }

    @Test("Stochastic and chart readings")
    func chartReadings() throws {
        let k = Indicators.stochastic(highs: [2, 3, 4], lows: [0, 1, 2], closes: [1, 2, 4], period: 3)
        #expect(k[1] == nil)
        #expect(k[2] == 100)                  // close at the 3-bar high

        // Hourly candles: 48 up bars from 100 (+1 each), then one big red bar.
        let start = Date(timeIntervalSince1970: 0)
        var candles: [PriceCandle] = []
        for i in 0..<48 {
            let base = Decimal(100 + i)
            let time = start.addingTimeInterval(Double(i + 1) * 3600)
            candles.append(PriceCandle(closeTime: time, open: base, high: base + 1, low: base, close: base + 1, volume: 10))
        }
        candles.append(PriceCandle(closeTime: start.addingTimeInterval(49 * 3600), open: 148, high: 148, low: 140,
                                   close: 140, volume: 30))
        let r = try #require(ChartReadings(candles: candles))
        #expect(r.close == 140)
        #expect(r.streak == -1)
        #expect(r.relativeVolume == 3)
        #expect(r.changes.map { $0.label } == ["1h", "4h", "24h"])   // only 49h of history
        #expect(close(r.changes[0].percent, (140 - 148) / 148.0 * 100))
        #expect(r.averages.map { $0.label } == ["SMA 20", "EMA 12", "EMA 26"])
        #expect(close(r.biggestDownCandle, -8 / 148.0 * 100))
        #expect(close(r.distanceFromHigh, (140 - 148) / 148.0 * 100))
    }

    @Test("SMA and EMA")
    func movingAverages() {
        let values: [Double] = [1, 2, 3, 4, 5]
        let sma = Indicators.sma(values, period: 3)
        #expect(sma[0] == nil && sma[1] == nil)
        #expect(sma[2] == 2 && sma[3] == 3 && sma[4] == 4)

        let ema = Indicators.ema(values, period: 3)
        #expect(ema[1] == nil)
        #expect(ema[2] == 2)          // seeded with SMA
        #expect(ema[3] == 3)          // 4*0.5 + 2*0.5
        #expect(ema[4] == 4)          // 5*0.5 + 3*0.5
    }

    @Test("Bollinger bands widen with volatility")
    func bollinger() {
        let flat = Indicators.bollinger(Array(repeating: 10, count: 20))
        #expect(flat.last??.upper == 10 && flat.last??.lower == 10)

        let bands = Indicators.bollinger([2, 4, 4, 4, 5, 5, 7, 9], period: 8, deviations: 2)
        #expect(bands.last??.middle == 5)
        #expect(close(bands.last??.upper, 9))  // population σ = 2
        #expect(close(bands.last??.lower, 1))
    }

    @Test("RSI is 100 on a pure uptrend and ~50 when flat-ish")
    func rsi() {
        let up = Indicators.rsi((1...30).map(Double.init))
        #expect(up[13] == nil)
        #expect(up[14] == 100)

        let zigzag = Indicators.rsi((0..<40).map { $0 % 2 == 0 ? 10.0 : 11.0 })
        #expect(close(zigzag.last!, 50, tolerance: 5))
    }

    @Test("MACD is zero on a flat series and positive in an uptrend")
    func macd() {
        let flat = Indicators.macd(Array(repeating: 5, count: 60))
        #expect(flat.last??.macd == 0 && flat.last??.histogram == 0)
        #expect(flat[32] == nil)      // needs 26 + 9 - 1 = 34 values
        #expect(flat[33] != nil)

        let rising = Indicators.macd((1...60).map(Double.init))
        #expect((rising.last??.macd ?? 0) > 0)
    }
}

@Suite("Price statistics")
struct PriceStatisticsTests {
    private func candle(_ o: Decimal, _ h: Decimal, _ l: Decimal, _ c: Decimal, v: Decimal = 1) -> PriceCandle {
        PriceCandle(closeTime: Date(), open: o, high: h, low: l, close: c, volume: v)
    }

    @Test("drawdown needs the peak before the trough; run-up the trough before the peak")
    func drawdownAndRunUp() throws {
        // Rises 100 → 120, falls to 90, recovers to 110.
        let stats = try #require(PriceStatistics(candles: [
            candle(100, 100, 100, 100),
            candle(100, 120, 100, 120),
            candle(120, 120, 90, 90),
            candle(90, 110, 90, 110),
        ], interval: .h1))
        #expect(stats.periodReturn == 10)
        #expect(stats.high == 120 && stats.low == 90)
        #expect(stats.maxDrawdown == -25)        // 120 → 90
        #expect(abs(stats.maxRunUp - 22.2222) < 0.001) // 90 → 110 beats 100 → 120 (20%)
        #expect(stats.upCandlePercent == 50)
        #expect(stats.atrPercent == nil)          // fewer than 15 candles
    }

    @Test("a monotonic rise has no drawdown and zero volatility when steps are equal ratios")
    func monotonic() throws {
        let prices: [Decimal] = (0..<20).map { 100 * pow(Decimal(2), $0) }
        let candles = zip(prices, prices.dropFirst()).map { candle($0, $1, $0, $1) }
        let stats = try #require(PriceStatistics(candles: candles, interval: .d1))
        #expect(stats.maxDrawdown == 0)
        #expect(stats.volatility.map { $0 < 1e-6 } == true)
        #expect(stats.atrPercent != nil)
    }
}
