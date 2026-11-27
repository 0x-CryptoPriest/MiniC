import Foundation

/// Technical indicators over a close-price series. Each result is index-aligned
/// with the input; entries are nil until the indicator has enough history.
enum Indicators {
    static func sma(_ values: [Double], period: Int) -> [Double?] {
        guard period > 0 else { return values.map { _ in nil } }
        var result = [Double?](repeating: nil, count: values.count)
        var sum = 0.0
        for i in values.indices {
            sum += values[i]
            if i >= period { sum -= values[i - period] }
            if i >= period - 1 { result[i] = sum / Double(period) }
        }
        return result
    }

    /// Exponential moving average, seeded with the SMA of the first `period` values.
    static func ema(_ values: [Double], period: Int) -> [Double?] {
        guard period > 0, values.count >= period else { return values.map { _ in nil } }
        var result = [Double?](repeating: nil, count: values.count)
        let k = 2 / Double(period + 1)
        var previous = values[0..<period].reduce(0, +) / Double(period)
        result[period - 1] = previous
        for i in period..<values.count {
            previous = values[i] * k + previous * (1 - k)
            result[i] = previous
        }
        return result
    }

    struct Band: Equatable {
        let middle: Double
        let upper: Double
        let lower: Double
    }

    /// Bollinger Bands: SMA ± `deviations` population standard deviations.
    static func bollinger(_ values: [Double], period: Int = 20, deviations: Double = 2) -> [Band?] {
        let middles = sma(values, period: period)
        return values.indices.map { i in
            guard let middle = middles[i] else { return nil }
            let window = values[(i - period + 1)...i]
            let variance = window.reduce(0) { $0 + ($1 - middle) * ($1 - middle) } / Double(period)
            let spread = deviations * variance.squareRoot()
            return Band(middle: middle, upper: middle + spread, lower: middle - spread)
        }
    }

    /// Relative Strength Index with Wilder smoothing, 0...100.
    static func rsi(_ values: [Double], period: Int = 14) -> [Double?] {
        guard period > 0, values.count > period else { return values.map { _ in nil } }
        var result = [Double?](repeating: nil, count: values.count)
        var gain = 0.0, loss = 0.0
        for i in 1...period {
            let change = values[i] - values[i - 1]
            gain += max(change, 0)
            loss += max(-change, 0)
        }
        gain /= Double(period)
        loss /= Double(period)
        func value() -> Double { loss == 0 ? 100 : 100 - 100 / (1 + gain / loss) }
        result[period] = value()
        for i in (period + 1)..<values.count {
            let change = values[i] - values[i - 1]
            gain = (gain * Double(period - 1) + max(change, 0)) / Double(period)
            loss = (loss * Double(period - 1) + max(-change, 0)) / Double(period)
            result[i] = value()
        }
        return result
    }

    struct MACDPoint: Equatable {
        let macd: Double
        let signal: Double
        var histogram: Double { macd - signal }
    }

    /// MACD line (fast EMA − slow EMA) with its signal EMA.
    static func macd(_ values: [Double], fast: Int = 12, slow: Int = 26, signal: Int = 9) -> [MACDPoint?] {
        let fastEMA = ema(values, period: fast)
        let slowEMA = ema(values, period: slow)
        let lines: [Double?] = values.indices.map { i in
            guard let f = fastEMA[i], let s = slowEMA[i] else { return nil }
            return f - s
        }
        // Signal EMA runs over the defined part of the MACD line only.
        guard let start = lines.firstIndex(where: { $0 != nil }) else { return values.map { _ in nil } }
        let signals = ema(lines[start...].compactMap { $0 }, period: signal)
        return values.indices.map { i in
            guard i >= start, let line = lines[i], let sig = signals[i - start] else { return nil }
            return MACDPoint(macd: line, signal: sig)
        }
    }
}
