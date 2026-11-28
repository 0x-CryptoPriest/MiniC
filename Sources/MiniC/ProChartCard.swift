import Charts
import SwiftUI

/// Full candlestick chart for the expanded panel: interval picker, price axis,
/// volume pane, optional RSI/MACD pane, indicator overlays, hover crosshair.
struct ProChartCard: View {
    @ObservedObject var viewModel: TickerViewModel
    /// The card's laid-out width; bar widths are derived from it.
    var width: CGFloat = CryptoMinbarDesign.expandedPanelWidth

    @AppStorage("chart.showMA20") private var showMA = true
    @AppStorage("chart.showEMA50") private var showEMA = false
    @AppStorage("chart.showBollinger") private var showBollinger = false
    @AppStorage("chart.showVolumeProfile") private var showVolumeProfile = false
    @AppStorage("chart.showFVG") private var showFVG = false
    @AppStorage("chart.oscillator") private var oscillator: Oscillator = .none
    @State private var hoverIndex: Int?
    @State private var viewport = ChartViewport()
    @State private var indicatorCache = IndicatorCache()
    @State private var dragStartOffset: Double?
    @State private var pointerInChart = false
    @AppStorage("chart.logScale") private var logScale = false
    /// Coin ID overlaid for comparison ("" = none), rebased to the first visible bar.
    @AppStorage("chart.compare") private var compareID = ""

    enum Oscillator: String, CaseIterable {
        case none, rsi, macd
    }

    /// Fixed y-axis label width so every pane's plot area lines up horizontally.
    private static let axisWidth: CGFloat = 56
    private static let maColor = Color.orange
    private static let profileColor = Color.indigo
    private static let pocColor = Color.pink
    private static let emaColor = Color.purple
    private static let bandColor = Color.blue
    private static let rsiColor = Color.purple
    private static let macdColor = Color.blue
    private static let signalColor = Color.orange

    var body: some View {
        let all = viewModel.liveProChartCandles
        let model = ChartModel(all: all, indicators: indicatorCache.indicators(for: all), viewport: viewport, cardWidth: width)

        VStack(alignment: .leading, spacing: 8) {
            toolbar

            if model.candles.count >= 2 {
                readout(model)
                VStack(spacing: 8) {
                    priceChart(model)
                    volumeChart(model)
                    if oscillator != .none {
                        oscillatorChart(model)
                    }
                }
                .onHover { pointerInChart = $0 }
                // The monitor keeps the closure from when the pointer entered, so
                // scroll() reads current zoom from state rather than `model`.
                .background(ScrollWheelMonitor(isActive: pointerInChart, onScroll: { scroll($0) }, onKey: key))
                if let stats = PriceStatistics(candles: model.candles, interval: viewModel.chartInterval) {
                    Divider()
                    statisticsGrid(stats, count: model.candles.count)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBar(width: 260, height: 12, cornerRadius: 4)
                    SkeletonChart(height: 220, label: "Loading \(viewModel.selectedCoin.symbol) \(viewModel.chartInterval.label) candles")
                    SkeletonChart(height: 40, label: nil)
                        .opacity(0.6)
                }
                .transition(.opacity)
            }
        }
        .padding(CryptoMinbarDesign.contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
        .animation(.easeOut(duration: 0.3), value: viewModel.liveProChartCandles.count >= 2)
        .task(id: "\(viewModel.selectedCoin.id)|\(viewModel.chartInterval.rawValue)") {
            resetView()
            await viewModel.runProChartLoop()
        }
        .task(id: "\(compareID)|\(viewModel.chartInterval.rawValue)") {
            await viewModel.runCompareLoop(coinID: compareID)
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            PillTabs(options: ChartInterval.allCases, selection: $viewModel.chartInterval) { $0.label }
                .help("Candle interval")

            Spacer()

            HStack(spacing: 2) {
                Button { zoom(by: 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Zoom out (or scroll up over the chart)")
                Button { zoom(by: 1 / 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Zoom in (or scroll down over the chart)")
                Button(action: resetView) { Image(systemName: "arrow.right.to.line") }
                    .help("Back to the latest bars")
                    .disabled(viewport == ChartViewport())
            }
            .buttonStyle(.borderless)

            Menu {
                Toggle("Log scale", isOn: $logScale)
                Section("Compare with") {
                    Picker("Compare", selection: $compareID) {
                        Text("None").tag("")
                        ForEach(viewModel.coins.filter { $0.id != viewModel.selectedCoin.id }.prefix(40)) { coin in
                            Text(coin.symbol).tag(coin.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
                Section("Levels (⌥-click the chart to add)") {
                    let levels = viewModel.chartLevels[viewModel.selectedCoin.id] ?? []
                    ForEach(levels) { level in
                        Button("Remove \(DisplayFormatters.priceString(level.price))\(level.label.isEmpty ? "" : " · \(level.label)")") {
                            viewModel.removeLevel(level.id)
                        }
                    }
                    if !levels.isEmpty {
                        Button("Clear all levels") { viewModel.clearLevels() }
                    }
                }
                Section("Overlays") {
                    Toggle("MA 20", isOn: $showMA)
                    Toggle("EMA 50", isOn: $showEMA)
                    Toggle("Bollinger Bands (20, 2)", isOn: $showBollinger)
                    Toggle("Volume profile (visible bars)", isOn: $showVolumeProfile)
                    Toggle("Fair value gaps", isOn: $showFVG)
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
                if showVolumeProfile, let profile = model.volumeProfile {
                    legend("POC", (profile.poc.low + profile.poc.high) / 2, Self.pocColor)
                    Text("VA \(axisPrice(profile.valueAreaLow))–\(axisPrice(profile.valueAreaHigh))")
                        .foregroundStyle(Self.profileColor)
                        .help("Value area: the price range around the POC holding 70% of the visible volume")
                }
                if showFVG {
                    let open = model.gaps.filter { $0.filledAt == nil }
                    Text("FVG \(open.filter(\.gap.isBullish).count)↑ \(open.filter { !$0.gap.isBullish }.count)↓ open")
                        .foregroundStyle(.secondary)
                        .help("Unfilled fair value gaps on screen: bullish ↑, bearish ↓")
                }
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
        let domain = model.priceDomain(includingBands: showBollinger)
        return Chart {
            if showVolumeProfile, let profile = model.volumeProfile {
                volumeProfileMarks(profile, model: model)
            }
            if showFVG {
                gapMarks(model, domain: domain)
            }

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

            if !viewModel.compareCandles.isEmpty {
                let symbol = viewModel.displaySymbol(for: compareID)
                ForEach(model.rebased(viewModel.compareCandles), id: \.index) { point in
                    LineMark(x: .value("Bar", point.index), y: .value(symbol, point.value), series: .value("Series", "Compare"))
                        .foregroundStyle(Color.teal)
                        .lineStyle(StrokeStyle(lineWidth: 1.3))
                }
            }

            ForEach(levels(model)) { line in
                RuleMark(y: .value("Level", line.price))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: line.dash))
                    .foregroundStyle(line.color)
                    .annotation(position: .top, alignment: .leading, spacing: 1) {
                        Text(line.label)
                            .font(.system(size: 9))
                            .foregroundStyle(line.color)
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
        .chartYScale(domain: domain, type: logScale ? .log : .linear)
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
        .chartOverlay { proxy in hoverLayer(proxy, count: model.candles.count, spacing: model.barSpacing, addsLevels: true) }
        // Flexible: the card stretches to the left column's height and the
        // price pane takes up the slack.
        .frame(minHeight: 200, idealHeight: 220, maxHeight: .infinity)
        .accessibilityLabel("\(viewModel.chartInterval.label) candlestick chart")
    }

    /// Horizontal volume-by-price bars along the right edge, value area stronger, POC highlighted.
    @ChartContentBuilder
    private func volumeProfileMarks(_ profile: VolumeProfile, model: ChartModel) -> some ChartContent {
        let right = model.xDomain.upperBound
        // The longest bar spans about a quarter of the plot.
        let span = Double(model.candles.count) * 0.25
        let maxVolume = max(profile.maxVolume, .ulpOfOne)
        ForEach(Array(profile.bins.enumerated()), id: \.offset) { index, bin in
            let isPOC = index == profile.pocIndex
            let inValueArea = profile.valueArea.contains(index)
            RectangleMark(
                xStart: .value("Bar", right - span * bin.volume / maxVolume),
                xEnd: .value("Bar", right),
                yStart: .value("Low", bin.low),
                yEnd: .value("High", bin.high)
            )
            .foregroundStyle((isPOC ? Self.pocColor : Self.profileColor).opacity(isPOC ? 0.45 : inValueArea ? 0.22 : 0.1))
        }
        RuleMark(y: .value("POC", (profile.poc.low + profile.poc.high) / 2))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .foregroundStyle(Self.pocColor.opacity(0.8))
            .annotation(position: .top, alignment: .trailing, spacing: 1) {
                Text("POC").font(.system(size: 9)).foregroundStyle(Self.pocColor)
            }
    }

    /// Fair value gap zones: open ones run to the right edge, filled ones stop where they filled (fainter).
    @ChartContentBuilder
    private func gapMarks(_ model: ChartModel, domain: ClosedRange<Double>) -> some ChartContent {
        ForEach(Array(model.gaps.enumerated()), id: \.offset) { _, item in
            let bottom = max(item.gap.bottom, domain.lowerBound), top = min(item.gap.top, domain.upperBound)
            if top > bottom {
                let tint = item.gap.isBullish ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative
                RectangleMark(
                    xStart: .value("Bar", item.start),
                    xEnd: .value("Bar", item.end),
                    yStart: .value("Bottom", bottom),
                    yEnd: .value("Top", top)
                )
                .foregroundStyle(tint.opacity(item.filledAt == nil ? 0.18 : 0.07))
            }
        }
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
        .chartOverlay { proxy in hoverLayer(proxy, count: model.candles.count, spacing: model.barSpacing) }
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
            .chartOverlay { proxy in hoverLayer(proxy, count: model.candles.count, spacing: model.barSpacing) }
            .frame(height: 70)
        }
    }

    // MARK: Statistics

    private func statisticsGrid(_ stats: PriceStatistics, count: Int) -> some View {
        let positive = CryptoMinbarDesign.positive, negative = CryptoMinbarDesign.negative
        func percent(_ value: Double, signed: Bool = true) -> String {
            String(format: signed ? "%+.2f%%" : "%.2f%%", value)
        }
        let range = stats.low > 0 ? (stats.high - stats.low) / stats.low * 100 : 0

        return VStack(alignment: .leading, spacing: 6) {
            Text("Statistics · last \(count) × \(viewModel.chartInterval.label)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    statCell("Return", percent(stats.periodReturn), stats.periodReturn < 0 ? negative : positive,
                             help: "Change from the first candle's open to the last close")
                    statCell("High", axisPrice(stats.high), help: "Highest price in the window")
                    statCell("Low", axisPrice(stats.low), help: "Lowest price in the window")
                    statCell("Max drawdown", percent(stats.maxDrawdown), negative,
                             help: "Largest fall from a peak to a later low")
                    statCell("Max run-up", percent(stats.maxRunUp), positive,
                             help: "Largest rise from a low to a later peak")
                }
                GridRow {
                    statCell("Volatility", stats.volatility.map { percent($0, signed: false) },
                             help: "Annualized standard deviation of candle-to-candle returns (24/7 market)")
                    statCell("ATR 14", stats.atrPercent.map { percent($0, signed: false) },
                             help: "Average true range of the last 14 candles, as a share of price")
                    statCell("Range", percent(range, signed: false), help: "High vs low, as a share of the low")
                    statCell("Up candles", String(format: "%.0f%%", stats.upCandlePercent),
                             help: "Share of candles that closed above their open")
                    statCell("Avg vol/bar", DisplayFormatters.compactUSD(Decimal(stats.averageVolumeUSD)),
                             help: "Average traded value per candle")
                }
            }
        }
    }

    private func statCell(_ title: String, _ value: String?, _ tint: Color = .primary, help: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value ?? "—")
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(value == nil ? .secondary : tint)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help)
        .accessibilityElement(children: .combine)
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
    private func hoverLayer(_ proxy: ChartProxy, count: Int, spacing: CGFloat, addsLevels: Bool = false) -> some View {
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
                // Drag right to see older bars.
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { drag in
                            let start = dragStartOffset ?? viewport.barsFromEnd
                            dragStartOffset = start
                            pan(to: start + drag.translation.width / spacing)
                        }
                        .onEnded { _ in dragStartOffset = nil }
                )
                // ⌥-click on the price pane adds a level at that price.
                .onTapGesture(coordinateSpace: .local) { location in
                    guard addsLevels, NSEvent.modifierFlags.contains(.option), let plot = proxy.plotFrame,
                          let price: Double = proxy.value(atY: location.y - geometry[plot].origin.y) else { return }
                    viewModel.addLevel(Decimal(price))
                }
        }
    }

    // MARK: Lines

    struct Line: Identifiable {
        let id: String
        let price: Double
        let label: String
        let color: Color
        var dash: [CGFloat] = []
    }

    /// User/agent levels plus the open position's entry and liquidation, within view.
    private func levels(_ model: ChartModel) -> [Line] {
        var lines = (viewModel.chartLevels[viewModel.selectedCoin.id] ?? []).map { level in
            Line(id: level.id.uuidString, price: model.double(level.price),
                 label: [DisplayFormatters.priceString(level.price), level.label].filter { !$0.isEmpty }.joined(separator: " · "),
                 color: level.byAgent ? Color.purple : Color.secondary, dash: level.byAgent ? [4, 2] : [])
        }
        if let position = viewModel.selectedPosition {
            if let entry = position.entry {
                lines.append(Line(id: "entry", price: entry, label: "Entry \(position.isShort ? "short" : "long") \(entry.formatted())",
                                  color: CryptoMinbarDesign.accent))
            }
            if let liq = position.liquidation {
                lines.append(Line(id: "liq", price: liq, label: "Liquidation \(liq.formatted())", color: CryptoMinbarDesign.negative, dash: [5, 3]))
            }
        }
        let domain = model.priceDomain(includingBands: showBollinger)
        return lines.filter { domain.contains($0.price) }
    }

    // MARK: Pan & zoom (rules live in ChartViewport)

    private var totalBars: Int { viewModel.liveProChartCandles.count }
    private func pan(to offset: Double) { viewport.pan(to: offset, total: totalBars) }
    private func zoom(by factor: Double) { viewport.zoom(by: factor, total: totalBars) }
    private func resetView() { viewport = ChartViewport() }

    private func scroll(_ event: NSEvent) {
        viewport.scroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                        cardWidth: width, total: totalBars)
    }

    private func key(_ event: NSEvent) -> Bool { viewport.key(event.keyCode, total: totalBars) }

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
/// What the chart's viewport shows: how many bars, and how far the right
/// edge sits before the latest bar. Doubles so trackpad deltas accumulate.
struct ChartViewport: Equatable {
    var visibleBars = Double(TickerViewModel.proChartVisibleCount)
    var barsFromEnd = 0.0
    static let minBars = 20.0

    var visible: Int { Int(visibleBars.rounded()) }
    var offset: Int { Int(barsFromEnd.rounded()) }

    /// Plot width inside a card of `cardWidth` (padding and the price axis).
    static func plotWidth(cardWidth: CGFloat) -> CGFloat { cardWidth - 2 * CryptoMinbarDesign.contentPadding - 64 }

    /// Points per bar at this zoom.
    func barSpacing(cardWidth: CGFloat) -> CGFloat { max(Self.plotWidth(cardWidth: cardWidth) / max(visibleBars, 1), 0.5) }

    mutating func pan(to offset: Double, total: Int) {
        barsFromEnd = min(max(offset, 0), Double(max(total - visible, 0)))
    }

    /// Zooms around the right edge; factor > 1 shows more bars.
    mutating func zoom(by factor: Double, total: Int) {
        visibleBars = min(max(visibleBars * factor, Self.minBars), Double(max(total, Int(Self.minBars))))
        pan(to: barsFromEnd, total: total)
    }

    /// Vertical scroll zooms, horizontal scroll pans (trackpad or mouse wheel).
    mutating func scroll(dx: CGFloat, dy: CGFloat, precise: Bool, cardWidth: CGFloat, total: Int) {
        let scale: CGFloat = precise ? 1 : 10
        let dx = dx * scale, dy = dy * scale
        if abs(dx) > abs(dy) {
            pan(to: barsFromEnd + dx / barSpacing(cardWidth: cardWidth), total: total)
        } else if dy != 0 {
            zoom(by: pow(1.01, -dy), total: total)
        }
    }

    /// ← → pan by a tenth of the view, ↑ ↓ zoom. Returns whether the key was used.
    mutating func key(_ keyCode: UInt16, total: Int) -> Bool {
        let step = max(visibleBars / 10, 1)
        switch keyCode {
        case 123: pan(to: barsFromEnd + step, total: total)   // left: older
        case 124: pan(to: barsFromEnd - step, total: total)   // right: newer
        case 126: zoom(by: 1 / 1.25, total: total)            // up: zoom in
        case 125: zoom(by: 1.25, total: total)                // down: zoom out
        default: return false
        }
        return true
    }
}

/// Indicator series over the full fetched history (so they are warmed up at
/// the left edge of any viewport).
struct ChartIndicators {
    let ma20: [Double?]
    let ema50: [Double?]
    let bands: [Indicators.Band?]
    let rsi: [Double?]
    let macd: [Indicators.MACDPoint?]
    /// Over the whole history, so gaps opened before the viewport still show while unfilled.
    let gaps: [FairValueGap]

    init(_ candles: [PriceCandle]) {
        let closes = candles.map { ($0.close as NSDecimalNumber).doubleValue }
        // ponytail: skips gaps under 0.03% of price (noise on 1m bars); make it a setting if people ask.
        gaps = FairValueGap.find(highs: candles.map { ($0.high as NSDecimalNumber).doubleValue },
                                 lows: candles.map { ($0.low as NSDecimalNumber).doubleValue }, minSizeFraction: 0.0003)
        ma20 = Indicators.sma(closes, period: 20)
        ema50 = Indicators.ema(closes, period: 50)
        bands = Indicators.bollinger(closes)
        rsi = Indicators.rsi(closes)
        macd = Indicators.macd(closes)
    }
}

/// Recomputes indicators only when the candles change, not on every hover or pan.
final class IndicatorCache {
    private var candles: [PriceCandle]?
    private var cached: ChartIndicators?

    func indicators(for candles: [PriceCandle]) -> ChartIndicators {
        if let cached, candles == self.candles { return cached }
        let fresh = ChartIndicators(candles)
        self.candles = candles
        cached = fresh
        return fresh
    }
}

struct ChartModel {
    let candles: [PriceCandle]
    let ma20: [Double?]
    let ema50: [Double?]
    let bands: [Indicators.Band?]
    let rsi: [Double?]
    let macd: [Indicators.MACDPoint?]
    /// Fair value gaps overlapping the viewport, in viewport bar coordinates.
    let gaps: [VisibleGap]
    /// Minimum candle body height so dojis stay visible.
    private let minBody: Double

    private let cardWidth: CGFloat

    /// The viewport's slice of `all`; its `offset` bars are hidden past the right edge.
    init(all: [PriceCandle], indicators: ChartIndicators, viewport: ChartViewport, cardWidth: CGFloat) {
        self.cardWidth = cardWidth
        let shown = min(max(viewport.visible, 1), all.count)
        let end = all.count - min(max(viewport.offset, 0), all.count - shown)
        let range = (end - shown)..<end
        func slice<T>(_ series: [T]) -> [T] { series.count == all.count ? Array(series[range]) : [] }
        candles = slice(all)
        ma20 = slice(indicators.ma20)
        ema50 = slice(indicators.ema50)
        bands = slice(indicators.bands)
        rsi = slice(indicators.rsi)
        macd = slice(indicators.macd)
        let count = range.count, offset = range.lowerBound
        gaps = indicators.gaps.compactMap { gap in
            let start = gap.start - offset
            let filled = gap.filledAt.map { $0 - offset }
            guard start < count, (filled ?? count) >= 0 else { return nil }
            return VisibleGap(gap: gap, start: max(Double(start), -0.5),
                              end: filled.map { Double(min($0, count - 1)) } ?? Double(count) - 0.4,
                              filledAt: filled)
        }
        let highs = candles.map { ($0.high as NSDecimalNumber).doubleValue }
        let lows = candles.map { ($0.low as NSDecimalNumber).doubleValue }
        minBody = ((highs.max() ?? 0) - (lows.min() ?? 0)) * 0.004
    }

    struct Point { let index: Int; let value: Double }
    struct VisibleGap { let gap: FairValueGap; let start: Double; let end: Double; let filledAt: Int? }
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
    // ponytail: derived from the card's fixed width; measure the plot if the panel becomes resizable.
    var barWidth: CGFloat { max(1, barSpacing * 0.7) }

    /// Plot points per bar; also converts drag/scroll distance to bars.
    var barSpacing: CGFloat {
        max(ChartViewport.plotWidth(cardWidth: cardWidth) / CGFloat(max(candles.count, 1)), 0.5)
    }

    func double(_ value: Decimal) -> Double { (value as NSDecimalNumber).doubleValue }

    /// Volume by price over the visible bars.
    var volumeProfile: VolumeProfile? {
        VolumeProfile(highs: candles.map { double($0.high) }, lows: candles.map { double($0.low) },
                      volumes: candles.map { double($0.volume) })
    }

    /// `other` closes aligned to these bars by close time and scaled so the
    /// first matched bar sits on this series' close (relative performance).
    func rebased(_ other: [PriceCandle]) -> [Point] {
        let byTime = Dictionary(other.map { ($0.closeTime, double($0.close)) }, uniquingKeysWith: { _, last in last })
        var factor: Double?
        return candles.enumerated().compactMap { index, candle in
            guard let value = byTime[candle.closeTime], value > 0 else { return nil }
            let scale = factor ?? double(candle.close) / value
            factor = scale
            return Point(index: index, value: value * scale)
        }
    }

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

/// Delivers scroll-wheel events while the pointer is over the chart (SwiftUI
/// on macOS 14 has no scroll-wheel modifier). Consumes them while active.
private struct ScrollWheelMonitor: View {
    let isActive: Bool
    let onScroll: (NSEvent) -> Void
    /// Key presses while the pointer is over the chart; true consumes the event.
    var onKey: (NSEvent) -> Bool = { _ in false }
    @State private var monitor: Any?

    var body: some View {
        Color.clear
            .onChange(of: isActive, initial: true) { _, active in
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = active ? NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { event in
                    if event.type == .keyDown {
                        // Leave typing in text fields alone.
                        if event.window?.firstResponder is NSText { return event }
                        return onKey(event) ? nil : event
                    }
                    onScroll(event)
                    return nil
                } : nil
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}
