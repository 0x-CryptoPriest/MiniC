import SwiftUI

/// Right column in the Chart tab: indicator readings, performance over fixed
/// spans and candle statistics, from every loaded candle.
struct ChartReadingsCard: View {
    @ObservedObject var viewModel: TickerViewModel

    private static let positive = CryptoMinbarDesign.positive
    private static let negative = CryptoMinbarDesign.negative

    var body: some View {
        let candles = viewModel.liveProChartCandles
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(viewModel.selectedCoin.symbol)
                    .font(.headline)
                Text(viewModel.heroPriceText)
                    .font(.headline.monospacedDigit())
                Spacer()
                Text("\(candles.count) × \(viewModel.chartInterval.label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let r = ChartReadings(candles: candles) {
                indicators(r)
                Divider()
                performance(r)
                Divider()
                candleStats(r, PriceStatistics(candles: candles, interval: viewModel.chartInterval))
            } else {
                VStack(spacing: 8) {
                    ForEach(0..<8, id: \.self) { _ in SkeletonBar(height: 14) }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .cardSurface()
    }

    // MARK: Sections

    private func indicators(_ r: ChartReadings) -> some View {
        section("Indicators") {
            if let rsi = r.rsi {
                row("RSI 14", String(format: "%.1f", rsi),
                    tag: rsi >= 70 ? ("Overbought", Self.negative) : rsi <= 30 ? ("Oversold", Self.positive) : ("Neutral", .secondary),
                    help: "Relative strength over 14 candles. Above 70 is stretched up, below 30 stretched down.")
            }
            if let macd = r.macd {
                row("MACD 12/26/9", price(macd.histogram, signed: true),
                    tag: macd.histogram >= 0 ? ("Bullish", Self.positive) : ("Bearish", Self.negative),
                    help: "Histogram (MACD minus signal). Positive means momentum is turning up.")
            }
            if let k = r.stochK {
                row("Stochastic 14", String(format: "%.1f", k) + (r.stochD.map { String(format: " / %.1f", $0) } ?? ""),
                    tag: k >= 80 ? ("High", Self.negative) : k <= 20 ? ("Low", Self.positive) : nil,
                    help: "%K / %D: where the close sits in the last 14 candles' range (0–100).")
            }
            if let b = r.percentB, let width = r.bandWidth {
                row("Bollinger %B", String(format: "%.0f", b),
                    tag: (String(format: "width %.1f%%", width), .secondary),
                    help: "0 = lower band, 100 = upper band. Width is the band's spread relative to its middle.")
            }
            ForEach(r.averages, id: \.label) { average in
                let distance = (r.close - average.value) / average.value * 100
                row(average.label, price(average.value),
                    tag: (String(format: "%+.2f%%", distance), distance >= 0 ? Self.positive : Self.negative),
                    help: "Price is \(distance >= 0 ? "above" : "below") this average by the shown amount.")
            }
        }
    }

    private func performance(_ r: ChartReadings) -> some View {
        section("Performance") {
            if r.changes.isEmpty {
                Text("Not enough history loaded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 8) {
                ForEach(r.changes, id: \.label) { change in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(change.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(String(format: "%+.2f%%", change.percent))
                            .font(.callout.weight(.medium).monospacedDigit())
                            .foregroundStyle(change.percent >= 0 ? Self.positive : Self.negative)
                    }
                }
            }
        }
    }

    private func candleStats(_ r: ChartReadings, _ stats: PriceStatistics?) -> some View {
        section("All loaded candles") {
            if let stats {
                row("Return", percent(stats.periodReturn), tint: stats.periodReturn >= 0 ? Self.positive : Self.negative,
                    help: "First open to last close")
                row("High / low", "\(price(stats.high)) / \(price(stats.low))", help: "Extremes of all loaded candles")
                row("From high", percent(r.distanceFromHigh), tint: Self.negative, help: "Distance below the highest high")
                row("From low", percent(r.distanceFromLow), tint: Self.positive, help: "Distance above the lowest low")
                row("Max drawdown", percent(stats.maxDrawdown), tint: Self.negative, help: "Largest fall from a peak to a later low")
                row("Max run-up", percent(stats.maxRunUp), tint: Self.positive, help: "Largest rise from a low to a later peak")
                if let volatility = stats.volatility {
                    row("Volatility (ann.)", String(format: "%.1f%%", volatility), help: "Annualized stdev of candle returns")
                }
                if let atr = stats.atrPercent {
                    row("ATR 14", String(format: "%.2f%%", atr), help: "Average true range of the last 14 candles, as a share of price")
                }
                row("Up candles", String(format: "%.0f%%", stats.upCandlePercent), help: "Share of candles that closed above their open")
                row("Avg volume / candle", DisplayFormatters.compactUSD(Decimal(stats.averageVolumeUSD)), help: "Average traded value per candle")
            }
            row("Streak", "\(abs(r.streak)) \(r.streak >= 0 ? "up" : "down")", tint: r.streak >= 0 ? Self.positive : Self.negative,
                help: "Consecutive candles closing the same way as the last one")
            if let relative = r.relativeVolume {
                row("Relative volume", String(format: "%.2f×", relative), tint: relative >= 2 ? .orange : .primary,
                    help: "Last candle's volume vs the average of the 20 before it")
            }
            row("Biggest candle", "\(percent(r.biggestUpCandle)) / \(percent(r.biggestDownCandle))",
                help: "Largest single-candle rise and fall, open to close")
        }
    }

    // MARK: Rows

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(title)
            content()
        }
    }

    private func row(_ title: String, _ value: String, tint: Color = .primary, tag: (String, Color)? = nil, help: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let tag {
                Text(tag.0)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(tag.1)
            }
            Text(value)
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .font(.callout)
        .lineLimit(1)
        .help(help)
    }

    private func price(_ value: Double, signed: Bool = false) -> String {
        let text = DisplayFormatters.priceString(Decimal(abs(value)))
        return signed ? (value < 0 ? "-" : "+") + text : (value < 0 ? "-" : "") + text
    }

    private func percent(_ value: Double) -> String { String(format: "%+.2f%%", value) }
}
