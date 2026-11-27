import Charts
import SwiftUI

/// Full candlestick chart for the expanded panel: interval picker, price axis,
/// volume pane, optional RSI/MACD pane, indicator overlays, hover crosshair.
struct ProChartCard: View {
    @ObservedObject var viewModel: TickerViewModel

    @AppStorage("chart.showMA20") private var showMA = true
    @AppStorage("chart.showEMA50") private var showEMA = false
    @AppStorage("chart.showBollinger") private var showBollinger = false
    @AppStorage("chart.oscillator") private var oscillator: Oscillator = .none
    @State private var hoverIndex: Int?

    enum Oscillator: String, CaseIterable {
        case none, rsi, macd
    }

    /// Fixed y-axis label width so every pane's plot area lines up horizontally.
    private static let axisWidth: CGFloat = 56
    private static let maColor = Color.orange
    private static let emaColor = Color.purple
    private static let bandColor = Color.blue
    private static let rsiColor = Color.purple
    private static let macdColor = Color.blue
    private static let signalColor = Color.orange

    var body: some View {
        let model = ChartModel(all: viewModel.liveProChartCandles, visible: TickerViewModel.proChartVisibleCount)

        VStack(alignment: .leading, spacing: 8) {
            toolbar

            if model.candles.count >= 2 {
                readout(model)
                priceChart(model)
                volumeChart(model)
                    .padding(.top, -4)
                if oscillator != .none {
                    oscillatorChart(model)
                }
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.quaternary)
                    .frame(height: 260)
                    .overlay(
                        Text("Loading \(viewModel.chartInterval.label) candles…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .padding(CryptoMinbarDesign.contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
        .task(id: "\(viewModel.selectedCoin.id)|\(viewModel.chartInterval.rawValue)") {
            await viewModel.runProChartLoop()
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            PillTabs(options: ChartInterval.allCases, selection: $viewModel.chartInterval) { $0.label }
                .help("Candle interval")

            Spacer()

            Menu {
                Section("Overlays") {
                    Toggle("MA 20", isOn: $showMA)
                    Toggle("EMA 50", isOn: $showEMA)
                    Toggle("Bollinger Bands (20, 2)", isOn: $showBollinger)
                }
                Section("Lower pane") {
                    Picker("Oscillator", selection: $oscillator) {
                        Text("None").tag(Oscillator.none)
                        Text("RSI (14)").tag(Oscillator.rsi)
                        Text("MACD (12, 26, 9)").tag(Oscillator.macd)
                    }
                    .pickerStyle(.inline)
                }
            } label: {
                Label("Indicators", systemImage: "waveform.path.ecg")
            }
            .fixedSize()
            .help("Chart indicators")
        }
        .controlSize(.small)
    }

    // MARK: Readout

    private func readout(_ model: ChartModel) -> some View {
        let i = hoverIndex.map { min(max($0, 0), model.candles.count - 1) } ?? model.candles.count - 1
        let candle = model.candles[i]
        let change = candle.open == 0 ? nil : (candle.close - candle.open) / candle.open * 100
        let tint = candle.close < candle.open ? CryptoMinbarDesign.negative : CryptoMinbarDesign.positive

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(model.openTime(of: candle, interval: viewModel.chartInterval)
                    .formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .foregroundStyle(.secondary)
                ohlc("O", candle.open, tint)
                ohlc("H", candle.high, tint)
                ohlc("L", candle.low, tint)
                ohlc("C", candle.close, tint)
                if let change {
                    Text("\(DisplayFormatters.percentString(change))%").foregroundStyle(tint)
                }
            }
            HStack(spacing: 10) {
                if showMA, let v = model.ma20[i] { legend("MA20", v, Self.maColor) }
                if showEMA, let v = model.ema50[i] { legend("EMA50", v, Self.emaColor) }
                if showBollinger, let b = model.bands[i] {
                    legend("BB", b.upper, Self.bandColor)
                    Text(axisPrice(b.lower)).foregroundStyle(Self.bandColor)
                }
                Text("Vol \(DisplayFormatters.compactNumber(candle.volume))")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func ohlc(_ label: String, _ value: Decimal, _ tint: Color) -> some View {
        HStack(spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Text(DisplayFormatters.priceString(value)).foregroundStyle(tint)
        }
    }

    private func legend(_ label: String, _ value: Double, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Text(label)
            Text(axisPrice(value))
        }
        .foregroundStyle(color)
    }

    // MARK: Panes

    private func priceChart(_ model: ChartModel) -> some View {
        Chart {
            if showBollinger {
                ForEach(model.bandPoints, id: \.index) { point in
                    AreaMark(
                        x: .value("Bar", point.index),
                        yStart: .value("Lower", point.band.lower),
                        yEnd: .value("Upper", point.band.upper),
                        series: .value("Series", "BB")
                    )
                    .foregroundStyle(Self.bandColor.opacity(0.08))
                }
                ForEach(model.bandPoints, id: \.index) { point in
                    LineMark(x: .value("Bar", point.index), y: .value("Upper", point.band.upper), series: .value("Series", "BBU"))
                        .foregroundStyle(Self.bandColor.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
                ForEach(model.bandPoints, id: \.index) { point in
                    LineMark(x: .value("Bar", point.index), y: .value("Lower", point.band.lower), series: .value("Series", "BBL"))
                        .foregroundStyle(Self.bandColor.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }

            ForEach(Array(model.candles.enumerated()), id: \.offset) { index, candle in
                RuleMark(
                    x: .value("Bar", index),
                    yStart: .value("Low", model.double(candle.low)),
                    yEnd: .value("High", model.double(candle.high))
                )
                .lineStyle(StrokeStyle(lineWidth: 1))
                .foregroundStyle(color(candle))

                RectangleMark(
                    x: .value("Bar", index),
                    yStart: .value("Open", model.bodyRange(candle).lowerBound),
                    yEnd: .value("Close", model.bodyRange(candle).upperBound),
                    width: .fixed(model.barWidth)
                )
                .foregroundStyle(color(candle))
            }

            if showMA {
                ForEach(model.points(model.ma20), id: \.index) { point in
                    LineMark(x: .value("Bar", point.index), y: .value("MA20", point.value), series: .value("Series", "MA20"))
                        .foregroundStyle(Self.maColor)
                        .lineStyle(StrokeStyle(lineWidth: 1.2))
                }
            }
            if showEMA {
                ForEach(model.points(model.ema50), id: \.index) { point in
                    LineMark(x: .value("Bar", point.index), y: .value("EMA50", point.value), series: .value("Series", "EMA50"))
                        .foregroundStyle(Self.emaColor)
                        .lineStyle(StrokeStyle(lineWidth: 1.2))
                }
            }

            if let last = model.candles.last {
                RuleMark(y: .value("Last", model.double(last.close)))
                    .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                    .foregroundStyle(color(last).opacity(0.8))
            }

            crosshair
        }
        .chartXScale(domain: model.xDomain)
        .chartYScale(domain: model.priceDomain(includingBands: showBollinger))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 5)) { value in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel {
                    Text(value.as(Double.self).map(axisPrice) ?? "")
                        .frame(width: Self.axisWidth, alignment: .leading)
                }
            }
        }
        .chartOverlay { proxy in hoverLayer(proxy, count: model.candles.count) }
        // Flexible: the card stretches to the left column's height and the
        // price pane takes up the slack.
        .frame(minHeight: 200, idealHeight: 220, maxHeight: .infinity)
        .accessibilityLabel("\(viewModel.chartInterval.label) candlestick chart")
    }

    private func volumeChart(_ model: ChartModel) -> some View {
        Chart {
            ForEach(Array(model.candles.enumerated()), id: \.offset) { index, candle in
                // RectangleMark, not BarMark: BarMark's ratio width doesn't draw on a numeric x scale.
                RectangleMark(
                    x: .value("Bar", index),
                    yStart: .value("Zero", 0.0),
                    yEnd: .value("Volume", model.double(candle.volume)),
                    width: .fixed(model.barWidth)
                )
                .foregroundStyle(color(candle).opacity(0.45))
            }
            crosshair
        }
        .chartXScale(domain: model.xDomain)
        .chartXAxis(oscillator == .none ? .visible : .hidden)
        .chartXAxis { timeAxis(model) }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 2)) { value in
                AxisValueLabel {
                    Text(value.as(Double.self).map { DisplayFormatters.compactNumber(Decimal($0)) } ?? "")
                        .frame(width: Self.axisWidth, alignment: .leading)
                }
            }
        }
        .chartOverlay { proxy in hoverLayer(proxy, count: model.candles.count) }
        .frame(height: oscillator == .none ? 62 : 44)
        .accessibilityLabel("Volume")
    }

    @ViewBuilder
    private func oscillatorChart(_ model: ChartModel) -> some View {
        let i = hoverIndex.map { min(max($0, 0), model.candles.count - 1) } ?? model.candles.count - 1

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                switch oscillator {
                case .rsi:
                    Text("RSI 14").foregroundStyle(.secondary)
                    if let v = model.rsi[i] { Text(String(format: "%.1f", v)).foregroundStyle(Self.rsiColor) }
                case .macd:
                    Text("MACD 12 26 9").foregroundStyle(.secondary)
                    if let p = model.macd[i] {
                        Text(String(format: "%.4g", p.macd)).foregroundStyle(Self.macdColor)
                        Text(String(format: "%.4g", p.signal)).foregroundStyle(Self.signalColor)
                        Text(String(format: "%.4g", p.histogram)).foregroundStyle(p.histogram < 0 ? CryptoMinbarDesign.negative : CryptoMinbarDesign.positive)
                    }
                case .none:
                    EmptyView()
                }
            }
            .font(.caption2)
            .monospacedDigit()

            Chart {
                switch oscillator {
                case .rsi:
                    RuleMark(y: .value("Overbought", 70))
                        .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                        .foregroundStyle(.secondary)
                    RuleMark(y: .value("Oversold", 30))
                        .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                        .foregroundStyle(.secondary)
                    ForEach(model.points(model.rsi), id: \.index) { point in
                        LineMark(x: .value("Bar", point.index), y: .value("RSI", point.value), series: .value("Series", "RSI"))
                            .foregroundStyle(Self.rsiColor)
                            .lineStyle(StrokeStyle(lineWidth: 1.2))
                    }
                case .macd:
                    ForEach(model.macdPoints, id: \.index) { point in
                        RectangleMark(x: .value("Bar", point.index), yStart: .value("Zero", 0.0), yEnd: .value("Histogram", point.value.histogram), width: .fixed(model.barWidth))
                            .foregroundStyle((point.value.histogram < 0 ? CryptoMinbarDesign.negative : CryptoMinbarDesign.positive).opacity(0.45))
                    }
                    ForEach(model.macdPoints, id: \.index) { point in
                        LineMark(x: .value("Bar", point.index), y: .value("MACD", point.value.macd), series: .value("Series", "MACD"))
                            .foregroundStyle(Self.macdColor)
                            .lineStyle(StrokeStyle(lineWidth: 1.2))
                    }
                    ForEach(model.macdPoints, id: \.index) { point in
                        LineMark(x: .value("Bar", point.index), y: .value("Signal", point.value.signal), series: .value("Series", "Signal"))
                            .foregroundStyle(Self.signalColor)
                            .lineStyle(StrokeStyle(lineWidth: 1.2))
                    }
                case .none:
                    RuleMark(y: .value("Zero", 0.0)).opacity(0)
                }
                crosshair
            }
            .chartXScale(domain: model.xDomain)
            .chartYScale(domain: oscillator == .rsi ? 0...100 : model.macdDomain)
            .chartXAxis { timeAxis(model) }
            .chartYAxis {
                if oscillator == .rsi {
                    AxisMarks(position: .trailing, values: [30, 70]) { value in oscillatorAxisMark(value) }
                } else {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in oscillatorAxisMark(value) }
                }
            }
            .chartOverlay { proxy in hoverLayer(proxy, count: model.candles.count) }
            .frame(height: 70)
        }
    }

    // MARK: Shared pieces

    @AxisMarkBuilder
    private func oscillatorAxisMark(_ value: AxisValue) -> some AxisMark {
        AxisGridLine().foregroundStyle(.quaternary)
        AxisValueLabel {
            Text(value.as(Double.self).map { String(format: "%.3g", $0) } ?? "")
                .frame(width: Self.axisWidth, alignment: .leading)
        }
    }

    @ChartContentBuilder
    private var crosshair: some ChartContent {
        if let hoverIndex {
            RuleMark(x: .value("Hover", hoverIndex))
                .lineStyle(StrokeStyle(lineWidth: 0.8))
                .foregroundStyle(.secondary.opacity(0.7))
        }
    }

    private func timeAxis(_ model: ChartModel) -> some AxisContent {
        let count = model.candles.count
        let step = max(1, count / 4)
        let ticks = Array(stride(from: count - 1, through: 0, by: -step))
        return AxisMarks(values: ticks) { value in
            AxisGridLine().foregroundStyle(.quaternary)
            AxisValueLabel {
                if let index = value.as(Int.self), model.candles.indices.contains(index) {
                    Text(timeLabel(model.openTime(of: model.candles[index], interval: viewModel.chartInterval)))
                }
            }
        }
    }

    /// Tracks the pointer across any pane and maps it to a bar index.
    private func hoverLayer(_ proxy: ChartProxy, count: Int) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard let plotFrame = proxy.plotFrame else { return }
                        let x = location.x - geometry[plotFrame].origin.x
                        if let bar: Double = proxy.value(atX: x) {
                            hoverIndex = min(max(Int(bar.rounded()), 0), count - 1)
                        }
                    case .ended:
                        hoverIndex = nil
                    }
                }
        }
    }

    private func color(_ candle: PriceCandle) -> Color {
        candle.close < candle.open ? CryptoMinbarDesign.negative : CryptoMinbarDesign.positive
    }

    private func axisPrice(_ value: Double) -> String {
        DisplayFormatters.priceString(Decimal(value))
    }

    private func timeLabel(_ date: Date) -> String {
        switch viewModel.chartInterval {
        case .w1: date.formatted(.dateTime.year(.twoDigits).month(.abbreviated))
        case .d1: date.formatted(.dateTime.month(.abbreviated).day())
        case .h4, .h1, .m30: date.formatted(.dateTime.month(.defaultDigits).day().hour(.defaultDigits(amPM: .omitted)).minute())
        case .m1, .m5, .m15: date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
        }
    }
}

/// Visible candles plus indicator series computed over the full fetched history
/// (so indicators are warmed up at the left edge), sliced to the visible bars.
private struct ChartModel {
    let candles: [PriceCandle]
    let ma20: [Double?]
    let ema50: [Double?]
    let bands: [Indicators.Band?]
    let rsi: [Double?]
    let macd: [Indicators.MACDPoint?]
    /// Minimum candle body height so dojis stay visible.
    private let minBody: Double

    init(all: [PriceCandle], visible: Int) {
        let closes = all.map { ($0.close as NSDecimalNumber).doubleValue }
        let drop = max(0, all.count - visible)
        func slice<T>(_ series: [T]) -> [T] { Array(series.dropFirst(drop)) }
        candles = slice(all)
        ma20 = slice(Indicators.sma(closes, period: 20))
        ema50 = slice(Indicators.ema(closes, period: 50))
        bands = slice(Indicators.bollinger(closes))
        rsi = slice(Indicators.rsi(closes))
        macd = slice(Indicators.macd(closes))
        let highs = candles.map { ($0.high as NSDecimalNumber).doubleValue }
        let lows = candles.map { ($0.low as NSDecimalNumber).doubleValue }
        minBody = ((highs.max() ?? 0) - (lows.min() ?? 0)) * 0.004
    }

    struct Point { let index: Int; let value: Double }
    struct BandPoint { let index: Int; let band: Indicators.Band }
    struct MACDIndexed { let index: Int; let value: Indicators.MACDPoint }

    func points(_ series: [Double?]) -> [Point] {
        series.enumerated().compactMap { i, v in v.map { Point(index: i, value: $0) } }
    }

    var bandPoints: [BandPoint] {
        bands.enumerated().compactMap { i, b in b.map { BandPoint(index: i, band: $0) } }
    }

    var macdPoints: [MACDIndexed] {
        macd.enumerated().compactMap { i, p in p.map { MACDIndexed(index: i, value: $0) } }
    }

    var xDomain: ClosedRange<Double> { -0.6...(Double(candles.count) - 0.4) }

    /// Bar/body width in points. Swift Charts ignores `.ratio` widths on a
    /// numeric x scale, so derive it from the plot width.
    // ponytail: assumes the fixed expanded-panel width; measure the plot if the panel becomes resizable.
    var barWidth: CGFloat {
        let plotWidth = CryptoMinbarDesign.expandedPanelWidth - 2 * CryptoMinbarDesign.contentPadding - 64
        return max(1, plotWidth / CGFloat(max(candles.count, 1)) * 0.7)
    }

    func double(_ value: Decimal) -> Double { (value as NSDecimalNumber).doubleValue }

    func priceDomain(includingBands: Bool) -> ClosedRange<Double> {
        var low = candles.map { double($0.low) }.min() ?? 0
        var high = candles.map { double($0.high) }.max() ?? 1
        if includingBands {
            low = min(low, bands.compactMap { $0?.lower }.min() ?? low)
            high = max(high, bands.compactMap { $0?.upper }.max() ?? high)
        }
        let pad = max((high - low) * 0.06, abs(high) * 0.0005)
        return (low - pad)...(high + pad)
    }

    var macdDomain: ClosedRange<Double> {
        let values = macd.compactMap { $0 }.flatMap { [$0.macd, $0.signal, $0.histogram] }
        let bound = max(values.map(abs).max() ?? 1, 1e-12) * 1.1
        return -bound...bound
    }

    /// Open/close as a body range with a minimum visible height for dojis.
    func bodyRange(_ candle: PriceCandle) -> ClosedRange<Double> {
        let a = double(candle.open), b = double(candle.close)
        let low = min(a, b), high = max(max(a, b), low + minBody)
        return low...high
    }

    /// Hyperliquid's `T` is the period's last millisecond; label bars by their start.
    func openTime(of candle: PriceCandle, interval: ChartInterval) -> Date {
        candle.closeTime.addingTimeInterval(-interval.seconds + 0.001)
    }
}
