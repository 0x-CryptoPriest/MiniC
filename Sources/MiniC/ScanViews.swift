import Charts
import SwiftUI

/// The Scan tab: screener, funding table, favorites comparison and big trades.
struct ScanPanel: View {
    @ObservedObject var viewModel: TickerViewModel
    @ObservedObject var tape: TradeTape

    enum Pane: String, CaseIterable { case screener = "Screener", funding = "Funding", compare = "Compare", bigTrades = "Big trades" }
    @AppStorage("scanTab.pane") private var pane: Pane = .screener

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PillTabs(options: Pane.allCases, selection: $pane, fill: true) { $0.rawValue }
            switch pane {
            case .screener: ScreenerView(viewModel: viewModel)
            case .funding: FundingTableView(viewModel: viewModel)
            case .compare: CompareView(viewModel: viewModel)
            case .bigTrades: BigTradesView(viewModel: viewModel, tape: tape)
            }
        }
        .padding(CryptoMinbarDesign.contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
        // Market stats for every coin (also drives the movers column).
        .task { await viewModel.runMoversLoop() }
    }
}

/// Tabs for market groups, favorites first, shared by the scan panes.
private struct GroupTabs: View {
    @ObservedObject var viewModel: TickerViewModel
    @Binding var group: SymbolGroup

    var body: some View {
        PillTabs(options: SymbolGroup.available(in: viewModel), selection: $group, fill: true) { $0.label }
    }
}

// MARK: Screener

struct ScreenerRow: Identifiable, Equatable {
    let coin: CoinInfo
    let price: Double
    let change: Double?
    let volume: Double?
    let openInterest: Double?
    /// Funding as APR percent.
    let fundingAPR: Double?
    let rsi: Double?
    /// Percent above (+) or below (−) the 20-hour SMA.
    let vsSMA20: Double?
    var id: String { coin.id }

    /// Volume relative to open interest: high means heavy trading for the market's size.
    var turnover: Double? { volume.flatMap { v in openInterest.flatMap { $0 > 0 ? v / $0 : nil } } }

    init(coin: CoinInfo, stats: MarketStats, hourlyCloses: [Decimal]) {
        func d(_ v: Decimal?) -> Double? { v.map { ($0 as NSDecimalNumber).doubleValue } }
        self.coin = coin
        price = d(stats.markPrice) ?? 0
        change = d(stats.dayChangePercent)
        volume = d(stats.dayVolumeUSD)
        openInterest = d(stats.openInterestUSD)
        fundingAPR = d(stats.fundingRate).map { $0 * 100 * 24 * 365 }
        let closes = hourlyCloses.compactMap { d($0) }
        rsi = closes.isEmpty ? nil : Indicators.rsi(closes).last ?? nil
        let sma = closes.isEmpty ? nil : Indicators.sma(closes, period: 20).last ?? nil
        vsSMA20 = sma.flatMap { $0 > 0 ? (closes[closes.count - 1] - $0) / $0 * 100 : nil }
    }

    enum Filter: String, CaseIterable {
        case all = "All", gainers = "Up > 5%", losers = "Down > 5%", oversold = "RSI < 30", overbought = "RSI > 70",
             aboveSMA = "Above SMA 20", belowSMA = "Below SMA 20", funding = "Funding > ±20% APR", heavy = "Volume > 2× OI"

        func keeps(_ r: ScreenerRow) -> Bool {
            switch self {
            case .all: true
            case .gainers: (r.change ?? 0) > 5
            case .losers: (r.change ?? 0) < -5
            case .oversold: (r.rsi ?? 50) < 30
            case .overbought: (r.rsi ?? 50) > 70
            case .aboveSMA: (r.vsSMA20 ?? 0) > 0
            case .belowSMA: (r.vsSMA20 ?? 0) < 0
            case .funding: abs(r.fundingAPR ?? 0) > 20
            case .heavy: (r.turnover ?? 0) > 2
            }
        }
    }

    enum Column: String, CaseIterable {
        case symbol = "Symbol", price = "Price", change = "24h", volume = "Volume", oi = "OI", funding = "Funding APR",
             rsi = "RSI 1h", sma = "vs SMA 20"

        func value(_ r: ScreenerRow) -> Double? {
            switch self {
            case .symbol: nil
            case .price: r.price
            case .change: r.change
            case .volume: r.volume
            case .oi: r.openInterest
            case .funding: r.fundingAPR
            case .rsi: r.rsi
            case .sma: r.vsSMA20
            }
        }
    }

    /// Sorted by a column; rows without a value go last either way.
    static func sorted(_ rows: [ScreenerRow], by column: Column, descending: Bool) -> [ScreenerRow] {
        guard column != .symbol else {
            return rows.sorted { descending ? $0.coin.symbol > $1.coin.symbol : $0.coin.symbol < $1.coin.symbol }
        }
        return rows.sorted { a, b in
            switch (column.value(a), column.value(b)) {
            case let (x?, y?): descending ? x > y : x < y
            case (_?, nil): true
            default: false
            }
        }
    }
}

struct ScreenerView: View {
    @ObservedObject var viewModel: TickerViewModel
    @State private var group: SymbolGroup = .market(.crypto)
    @AppStorage("screener.filter") private var filter: ScreenerRow.Filter = .all
    @State private var sortColumn: ScreenerRow.Column = .volume
    @State private var descending = true
    @State private var query = ""

    /// Indicator columns need hourly candles; load them for the most traded markets only (API rate limits).
    private static let indicatorLimit = 40

    private var rows: [ScreenerRow] {
        group.coins(in: viewModel).compactMap { coin in
            viewModel.allMarketStats[coin.id].map { ScreenerRow(coin: coin, stats: $0, hourlyCloses: viewModel.sparklines[coin.id] ?? []) }
        }
    }

    var body: some View {
        let all = rows
        let q = query.trimmed
        let shown = ScreenerRow.sorted(all.filter { filter.keeps($0) && (q.isEmpty || $0.coin.symbol.localizedCaseInsensitiveContains(q)) },
                                       by: sortColumn, descending: descending)
        let indicatorIDs = all.sorted { ($0.volume ?? 0) > ($1.volume ?? 0) }.prefix(Self.indicatorLimit).map(\.id)
        VStack(alignment: .leading, spacing: 8) {
            GroupTabs(viewModel: viewModel, group: $group)
            HStack(spacing: 8) {
                TextField("Filter symbols", text: $query).textFieldStyle(.roundedBorder).frame(width: 140)
                Picker("Show", selection: $filter) {
                    ForEach(ScreenerRow.Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                Spacer()
                Text("\(shown.count) of \(all.count)").font(.caption).foregroundStyle(.secondary)
            }
            if viewModel.allMarketStats.isEmpty {
                ForEach(0..<10, id: \.self) { _ in SkeletonBar(height: 16) }
            } else {
                header
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(shown) { row($0) }
                    }
                }
                Text("RSI and SMA use hourly candles, loaded for the \(Self.indicatorLimit) most traded markets in this group. Click a row to open it.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: indicatorIDs) { await viewModel.loadSparklines(for: indicatorIDs) }
    }

    private static let widths: [ScreenerRow.Column: CGFloat] = [.symbol: 90, .price: 90, .change: 64, .volume: 70, .oi: 70,
                                                                .funding: 84, .rsi: 56, .sma: 72]

    private var header: some View {
        HStack(spacing: 4) {
            ForEach(ScreenerRow.Column.allCases, id: \.self) { column in
                Button {
                    if sortColumn == column { descending.toggle() } else { sortColumn = column; descending = column != .symbol }
                } label: {
                    HStack(spacing: 2) {
                        Text(column.rawValue)
                        if sortColumn == column { Image(systemName: descending ? "chevron.down" : "chevron.up") }
                    }
                    .frame(width: Self.widths[column], alignment: column == .symbol ? .leading : .trailing)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    private func row(_ r: ScreenerRow) -> some View {
        Button { viewModel.selectCoin(r.coin) } label: {
            HStack(spacing: 4) {
                Text(r.coin.symbol).fontWeight(.semibold).frame(width: Self.widths[.symbol], alignment: .leading)
                cell(Fmt.price(r.price), .price)
                cell(r.change.map { String(format: "%+.2f%%", $0) }, .change, tint: r.change.map(Fmt.tint))
                cell(r.volume.map(Fmt.usd), .volume)
                cell(r.openInterest.map(Fmt.usd), .oi)
                cell(r.fundingAPR.map { String(format: "%+.1f%%", $0) }, .funding, tint: r.fundingAPR.map(Fmt.tint))
                cell(r.rsi.map { String(format: "%.0f", $0) }, .rsi,
                     tint: r.rsi.map { $0 > 70 ? CryptoMinbarDesign.negative : $0 < 30 ? CryptoMinbarDesign.positive : .primary })
                cell(r.vsSMA20.map { String(format: "%+.2f%%", $0) }, .sma, tint: r.vsSMA20.map(Fmt.tint))
                Spacer(minLength: 0)
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(r.id == viewModel.selectedCoin.id ? CryptoMinbarDesign.accent.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(viewModel.isFavorite(r.id) ? "Remove from favorites" : "Add to favorites") { viewModel.toggleFavorite(r.id) }
        }
    }

    private func cell(_ text: String?, _ column: ScreenerRow.Column, tint: Color? = nil) -> some View {
        Text(text ?? "—")
            .foregroundStyle(text == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(tint ?? .primary))
            .frame(width: Self.widths[column], alignment: .trailing)
    }
}

// MARK: Funding table

struct FundingTableView: View {
    @ObservedObject var viewModel: TickerViewModel
    @State private var group: SymbolGroup = .market(.crypto)

    var body: some View {
        let rows = group.coins(in: viewModel).compactMap { coin -> (CoinInfo, Double, Double?)? in
            guard let stats = viewModel.allMarketStats[coin.id], let rate = stats.fundingRate else { return nil }
            return (coin, (rate as NSDecimalNumber).doubleValue, stats.openInterestUSD.map { ($0 as NSDecimalNumber).doubleValue })
        }
        let longsPay = rows.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        let shortsPay = rows.filter { $0.1 < 0 }.sorted { $0.1 < $1.1 }
        VStack(alignment: .leading, spacing: 8) {
            GroupTabs(viewModel: viewModel, group: $group)
            Text("Funding is paid every hour. Positive: longs pay shorts. Negative: shorts pay longs. APR = hourly × 24 × 365.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                column("Longs pay most", "Earn by going short", longsPay)
                column("Shorts pay most", "Earn by going long", shortsPay)
            }
        }
    }

    private func column(_ title: String, _ subtitle: String, _ rows: [(CoinInfo, Double, Double?)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(subtitle).font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text("Symbol"); Spacer(); Text("%/h").frame(width: 70, alignment: .trailing)
                Text("APR").frame(width: 64, alignment: .trailing); Text("OI").frame(width: 60, alignment: .trailing)
            }
            .font(.caption2).foregroundStyle(.tertiary)
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(rows, id: \.0.id) { coin, rate, oi in
                        Button { viewModel.selectCoin(coin) } label: {
                            HStack {
                                Text(coin.symbol).fontWeight(.semibold)
                                Spacer()
                                Text(String(format: "%+.4f%%", rate * 100)).frame(width: 70, alignment: .trailing)
                                Text(String(format: "%+.1f%%", rate * 100 * 24 * 365)).frame(width: 64, alignment: .trailing)
                                Text(oi.map(Fmt.usd) ?? "—").foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                            }
                            .foregroundStyle(Fmt.tint(rate))
                            .font(.caption.monospacedDigit())
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if rows.isEmpty { Text("None").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: Compare

struct CompareView: View {
    @ObservedObject var viewModel: TickerViewModel
    @AppStorage("compare.range") private var range: Range = .week
    @State private var closes: [String: [Double]] = [:]
    @State private var times: [Date] = []
    @State private var isLoading = false

    enum Range: String, CaseIterable {
        case week = "7D", month = "30D", quarter = "90D"
        var request: (ChartInterval, Int) {
            switch self { case .week: (.h1, 168); case .month: (.h4, 180); case .quarter: (.d1, 90) }
        }
    }

    /// Favorites, plus the selected coin when fewer than two are starred.
    private var coins: [CoinInfo] {
        var list = viewModel.favoriteCoins
        if list.count < 2, !list.contains(viewModel.selectedCoin) { list.insert(viewModel.selectedCoin, at: 0) }
        return Array(list.prefix(10))
    }

    var body: some View {
        let coins = coins
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Your favorites, as % change over the same period").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 150)
            }
            if coins.count < 2 {
                Text("Star at least two symbols to compare them.").font(.callout).foregroundStyle(.secondary)
            } else if closes.isEmpty {
                SkeletonChart(height: 220, label: isLoading ? "Loading \(coins.count) markets" : nil)
            } else {
                Chart {
                    ForEach(coins.filter { closes[$0.id] != nil }, id: \.id) { coin in
                        let series = closes[coin.id] ?? []
                        ForEach(Array(zip(times, series)), id: \.0) { time, close in
                            LineMark(x: .value("Time", time), y: .value("Change %", (close / series[0] - 1) * 100))
                                .foregroundStyle(by: .value("Symbol", coin.symbol))
                        }
                    }
                }
                .chartYAxis { AxisMarks(position: .trailing) { value in
                    AxisGridLine()
                    AxisValueLabel { Text("\(value.as(Double.self).map { String(format: "%+.0f%%", $0) } ?? "")") }
                } }
                .frame(minHeight: 200, maxHeight: .infinity)
                correlationGrid(coins.filter { closes[$0.id] != nil })
            }
        }
        .task(id: "\(coins.map(\.id))|\(range.rawValue)") { await load(coins) }
    }

    private func load(_ coins: [CoinInfo]) async {
        guard coins.count >= 2 else { return }
        isLoading = true
        closes = [:]
        let (interval, count) = range.request
        var fetched: [String: [PriceCandle]] = [:]
        let source = viewModel.candleSource
        let ids = coins.map(\.id)
        await withTaskGroup(of: (String, [PriceCandle]?).self) { group in
            for id in ids {
                group.addTask { (id, try? await source.candles(coinID: id, interval: interval, count: count)) }
            }
            for await (id, candles) in group { if let candles, candles.count >= 3 { fetched[id] = candles } }
        }
        guard !Task.isCancelled else { return }
        let aligned = Correlation.aligned(fetched)
        let first = fetched.values.first.map { Set($0.map(\.closeTime)) }
        times = fetched.values.reduce(first ?? []) { $0.intersection($1.map(\.closeTime)) }.sorted()
        closes = aligned.filter { !$0.value.isEmpty && $0.value.count == times.count && $0.value[0] > 0 }
        isLoading = false
    }

    private func correlationGrid(_ coins: [CoinInfo]) -> some View {
        let returns = closes.mapValues(Correlation.returns)
        return VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Correlation of \(range.request.0.label) returns")
            Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                GridRow {
                    Text("")
                    ForEach(coins, id: \.id) { Text($0.symbol).font(.caption2.weight(.semibold)).lineLimit(1) }
                }
                ForEach(coins, id: \.id) { row in
                    GridRow {
                        Text(row.symbol).font(.caption2.weight(.semibold)).lineLimit(1).gridColumnAlignment(.leading)
                        ForEach(coins, id: \.id) { column in
                            let value = Correlation.pearson(returns[row.id] ?? [], returns[column.id] ?? [])
                            Text(value.map { String(format: "%.2f", $0) } ?? "—")
                                .font(.caption2.monospacedDigit())
                                .frame(minWidth: 40, minHeight: 20)
                                .background((value ?? 0 >= 0 ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative)
                                    .opacity(abs(value ?? 0) * 0.45), in: RoundedRectangle(cornerRadius: 3))
                        }
                    }
                }
            }
            Text("1 = move together, 0 = unrelated, −1 = move opposite.").font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

// MARK: Big trades

struct BigTradesView: View {
    @ObservedObject var viewModel: TickerViewModel
    @ObservedObject var tape: TradeTape

    private static let thresholds: [Double] = [50_000, 100_000, 250_000, 500_000, 1_000_000, 5_000_000]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Big trade", selection: $tape.threshold) {
                    ForEach(Self.thresholds, id: \.self) { Text("≥ \(Fmt.usd($0))").tag($0) }
                }
                .fixedSize()
                Toggle("Notify me", isOn: $tape.notifies).toggleStyle(.switch).controlSize(.small)
                Spacer()
            }
            Text("Watching \(tape.watched.map { viewModel.directory.displaySymbol($0) }.joined(separator: ", ")). Star symbols to watch more (up to 25). Notifications are limited to one per symbol per minute.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Hyperliquid's public data doesn't mark liquidations, so this lists every large trade.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            if tape.bigTrades.isEmpty {
                Text("No trades over \(Fmt.usd(tape.threshold)) since MiniC opened.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(tape.bigTrades) { TradeRow(trade: $0, big: true, showsCoin: true) }
                    }
                }
            }
        }
    }
}
