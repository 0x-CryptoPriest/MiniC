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

/// Summary statistics over a candle window (what the full chart shows).
struct PriceStatistics: Equatable {
    /// Percent change from the first candle's open to the last close.
    let periodReturn: Double
    let high: Double
    let low: Double
    /// Largest peak-to-trough fall within the window, as a negative percent.
    let maxDrawdown: Double
    /// Largest trough-to-peak rise within the window, as a positive percent.
    let maxRunUp: Double
    /// Annualized stdev of close-to-close log returns, in percent (24/7 markets).
    let volatility: Double?
    /// 14-period Average True Range as a percent of the last close.
    let atrPercent: Double?
    /// Share of candles that closed above their open, in percent.
    let upCandlePercent: Double
    /// Mean notional volume per candle (volume × close), in USD.
    let averageVolumeUSD: Double

    init?(candles: [PriceCandle], interval: ChartInterval) {
        func d(_ v: Decimal) -> Double { (v as NSDecimalNumber).doubleValue }
        guard candles.count >= 2, let first = candles.first, let last = candles.last, d(first.open) != 0 else { return nil }
        let opens = candles.map { d($0.open) }, highs = candles.map { d($0.high) }
        let lows = candles.map { d($0.low) }, closes = candles.map { d($0.close) }

        periodReturn = (closes[closes.count - 1] - opens[0]) / opens[0] * 100
        high = highs.max()!
        low = lows.min()!

        // Drawdown/run-up from intrabar extremes: a peak must come before its
        // trough. A candle's own high/low order is unknown, so each bar is only
        // measured against earlier bars (seeded with the first open).
        var peak = opens[0], trough = opens[0], drawdown = 0.0, runUp = 0.0
        for i in candles.indices {
            if peak > 0 { drawdown = min(drawdown, (lows[i] - peak) / peak * 100) }
            if trough > 0 { runUp = max(runUp, (highs[i] - trough) / trough * 100) }
            peak = max(peak, highs[i])
            trough = min(trough, lows[i])
        }
        maxDrawdown = drawdown
        maxRunUp = runUp

        let returns = zip(closes.dropFirst(), closes).compactMap { $1 > 0 && $0 > 0 ? log($0 / $1) : nil }
        if returns.count >= 2 {
            let mean = returns.reduce(0, +) / Double(returns.count)
            let variance = returns.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(returns.count - 1)
            let periodsPerYear = 365 * 24 * 3600 / interval.seconds
            volatility = variance.squareRoot() * periodsPerYear.squareRoot() * 100
        } else {
            volatility = nil
        }

        let period = 14
        if candles.count > period, d(last.close) != 0 {
            let trueRanges: [Double] = (1..<candles.count).map { (i: Int) -> Double in
                let range: Double = highs[i] - lows[i]
                let gapUp: Double = abs(highs[i] - closes[i - 1])
                let gapDown: Double = abs(lows[i] - closes[i - 1])
                return max(range, gapUp, gapDown)
            }
            atrPercent = trueRanges.suffix(period).reduce(0, +) / Double(period) / d(last.close) * 100
        } else {
            atrPercent = nil
        }

        upCandlePercent = Double(candles.filter { $0.close > $0.open }.count) / Double(candles.count) * 100
        averageVolumeUSD = candles.reduce(0) { $0 + d($1.volume) * d($1.close) } / Double(candles.count)
    }
}

extension Indicators {
    /// Stochastic %K: where the close sits in the last `period` bars' range (0–100).
    static func stochastic(highs: [Double], lows: [Double], closes: [Double], period: Int = 14) -> [Double?] {
        closes.indices.map { i in
            guard i + 1 >= period else { return nil }
            let window = (i + 1 - period)...i
            let high = highs[window].max()!, low = lows[window].min()!
            return high > low ? (closes[i] - low) / (high - low) * 100 : 50
        }
    }
}

/// Latest indicator values and multi-period statistics for the Chart tab,
/// computed from every loaded candle (not just the visible window).
struct ChartReadings: Equatable {
    struct Change: Equatable { let label: String; let percent: Double }

    let close: Double
    let rsi: Double?
    let macd: Indicators.MACDPoint?
    let stochK: Double?
    let stochD: Double?
    /// Moving averages that have enough history: (label, value).
    let averages: [Average]
    let band: Indicators.Band?
    /// Where the close sits in the Bollinger band: 0 = lower, 100 = upper.
    let percentB: Double?
    /// Band width as a percent of the middle band.
    let bandWidth: Double?
    /// Price change over fixed spans, where the history reaches.
    let changes: [Change]
    /// Consecutive candles closing the same way as the last one; negative = down.
    let streak: Int
    /// Last candle's volume relative to the average of the 20 before it.
    let relativeVolume: Double?
    let biggestUpCandle: Double
    let biggestDownCandle: Double
    let distanceFromHigh: Double
    let distanceFromLow: Double

    struct Average: Equatable { let label: String; let value: Double }

    static let spans: [(String, TimeInterval)] = [
        ("1h", 3600), ("4h", 4 * 3600), ("24h", 86_400), ("7d", 7 * 86_400), ("30d", 30 * 86_400), ("90d", 90 * 86_400),
    ]

    init?(candles: [PriceCandle]) {
        func d(_ v: Decimal) -> Double { (v as NSDecimalNumber).doubleValue }
        guard candles.count >= 2 else { return nil }
        let closes = candles.map { d($0.close) }, opens = candles.map { d($0.open) }
        let highs = candles.map { d($0.high) }, lows = candles.map { d($0.low) }
        let last = closes.count - 1
        close = closes[last]

        rsi = Indicators.rsi(closes)[last]
        macd = Indicators.macd(closes)[last]
        let stoch = Indicators.stochastic(highs: highs, lows: lows, closes: closes)
        stochK = stoch[last]
        let recentK = stoch.suffix(3).compactMap { $0 }
        stochD = recentK.count == 3 ? recentK.reduce(0, +) / 3 : nil

        averages = [("SMA 20", Indicators.sma(closes, period: 20)), ("SMA 50", Indicators.sma(closes, period: 50)),
                    ("SMA 200", Indicators.sma(closes, period: 200)), ("EMA 12", Indicators.ema(closes, period: 12)),
                    ("EMA 26", Indicators.ema(closes, period: 26))]
            .compactMap { label, series in series[last].map { Average(label: label, value: $0) } }

        band = Indicators.bollinger(closes)[last]
        if let band, band.upper > band.lower, band.middle != 0 {
            percentB = (close - band.lower) / (band.upper - band.lower) * 100
            bandWidth = (band.upper - band.lower) / band.middle * 100
        } else {
            percentB = nil
            bandWidth = nil
        }

        let end = candles[last].closeTime
        let lastClose = closes[last]
        changes = Self.spans.compactMap { label, span in
            guard let base = candles.last(where: { $0.closeTime <= end.addingTimeInterval(-span) }), d(base.close) != 0 else { return nil }
            return Change(label: label, percent: (lastClose - d(base.close)) / d(base.close) * 100)
        }

        let up = closes[last] >= opens[last]
        var run = 0
        for i in stride(from: last, through: 0, by: -1) {
            guard (closes[i] >= opens[i]) == up else { break }
            run += 1
        }
        streak = up ? run : -run

        let volumes = candles.map { d($0.volume) }
        let prior = volumes.dropLast().suffix(20)
        let average = prior.isEmpty ? 0 : prior.reduce(0, +) / Double(prior.count)
        relativeVolume = average > 0 ? volumes[last] / average : nil

        let moves = zip(opens, closes).map { $0 > 0 ? ($1 - $0) / $0 * 100 : 0 }
        biggestUpCandle = max(moves.max() ?? 0, 0)
        biggestDownCandle = min(moves.min() ?? 0, 0)
        let high = highs.max()!, low = lows.min()!
        distanceFromHigh = high > 0 ? (close - high) / high * 100 : 0
        distanceFromLow = low > 0 ? (close - low) / low * 100 : 0
    }
}

// MARK: Volume profile

/// Traded volume by price level over a set of candles.
struct VolumeProfile: Equatable {
    struct Bin: Equatable {
        let low: Double
        let high: Double
        let volume: Double
    }

    let bins: [Bin]
    /// Point of control: the bin with the most volume.
    let pocIndex: Int
    /// Bins around the POC holding `valueAreaShare` of all volume (70% by convention).
    let valueArea: ClosedRange<Int>

    var poc: Bin { bins[pocIndex] }
    var valueAreaLow: Double { bins[valueArea.lowerBound].low }
    var valueAreaHigh: Double { bins[valueArea.upperBound].high }
    var maxVolume: Double { bins.map(\.volume).max() ?? 0 }

    /// Each candle's volume is spread evenly across its high–low range (candles don't say
    /// where inside the bar volume traded), then summed into `binCount` equal price bins.
    init?(highs: [Double], lows: [Double], volumes: [Double], binCount: Int = 24, valueAreaShare: Double = 0.7) {
        guard binCount > 0, let top = highs.max(), let bottom = lows.min(), top > bottom,
              highs.count == lows.count, lows.count == volumes.count else { return nil }
        let step = (top - bottom) / Double(binCount)
        var totals = [Double](repeating: 0, count: binCount)
        for (i, volume) in volumes.enumerated() where volume > 0 {
            let low = lows[i], high = highs[i]
            guard high > low else {
                totals[min(Int((low - bottom) / step), binCount - 1)] += volume
                continue
            }
            let first = max(Int((low - bottom) / step), 0), last = min(Int((high - bottom) / step), binCount - 1)
            for b in first...max(first, last) {
                let binLow = bottom + Double(b) * step
                let overlap = min(high, binLow + step) - max(low, binLow)
                if overlap > 0 { totals[b] += volume * overlap / (high - low) }
            }
        }
        let total = totals.reduce(0, +)
        guard total > 0 else { return nil }
        bins = totals.enumerated().map { Bin(low: bottom + Double($0) * step, high: bottom + Double($0 + 1) * step, volume: $1) }
        pocIndex = totals.indices.max { totals[$0] < totals[$1] }!

        // Grow from the POC toward whichever neighbor has more volume until the share is covered.
        var lo = pocIndex, hi = pocIndex, covered = totals[pocIndex]
        while covered < total * valueAreaShare, lo > 0 || hi < binCount - 1 {
            let below = lo > 0 ? totals[lo - 1] : -1, above = hi < binCount - 1 ? totals[hi + 1] : -1
            if above >= below { hi += 1; covered += totals[hi] } else { lo -= 1; covered += totals[lo] }
        }
        valueArea = lo...hi
    }
}

// MARK: Fair value gaps

/// A three-candle imbalance: the first candle's wick and the third's don't overlap,
/// leaving a price range the middle candle moved through with no two-sided trade.
struct FairValueGap: Equatable {
    /// Index of the middle candle, where the gap is drawn from.
    let start: Int
    let bottom: Double
    let top: Double
    let isBullish: Bool
    /// First later candle that traded through the whole gap, if any.
    let filledAt: Int?

    /// Bullish when candle i's low is above candle i−2's high; bearish when its high is below i−2's low.
    /// A bullish gap fills when a later low reaches its bottom; a bearish one when a later high reaches its top.
    static func find(highs: [Double], lows: [Double], minSizeFraction: Double = 0) -> [FairValueGap] {
        guard highs.count == lows.count, highs.count >= 3 else { return [] }
        var gaps: [FairValueGap] = []
        for i in 2..<highs.count {
            let bullish = lows[i] > highs[i - 2], bearish = highs[i] < lows[i - 2]
            guard bullish || bearish else { continue }
            let bottom = bullish ? highs[i - 2] : highs[i]
            let top = bullish ? lows[i] : lows[i - 2]
            guard top - bottom > abs(top) * minSizeFraction else { continue }
            let filled = (i + 1..<highs.count).first { j in bullish ? lows[j] <= bottom : highs[j] >= top }
            gaps.append(FairValueGap(start: i - 1, bottom: bottom, top: top, isBullish: bullish, filledAt: filled))
        }
        return gaps
    }
}
