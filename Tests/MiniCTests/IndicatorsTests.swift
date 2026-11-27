import Foundation
import Testing
@testable import MiniC

@Suite("Indicators")
struct IndicatorsTests {
    private func close(_ a: Double?, _ b: Double, tolerance: Double = 1e-6) -> Bool {
        guard let a else { return false }
        return abs(a - b) < tolerance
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
