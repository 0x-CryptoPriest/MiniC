import Charts
import SwiftUI

/// Formatting shared by the order book, trades, funding and wallet views.
enum Fmt {
    static func price(_ value: Double) -> String { DisplayFormatters.priceString(Decimal(value)) }
    static func usd(_ value: Double) -> String { (value < 0 ? "-" : "") + DisplayFormatters.compactUSD(Decimal(abs(value))) }
    static func size(_ value: Double) -> String {
        value >= 1000 ? DisplayFormatters.compactNumber(Decimal(value)) : value.formatted(.number.precision(.significantDigits(1...5)))
    }
    static func signedUSD(_ value: Double) -> String {
        (value >= 0 ? "+$" : "-$") + abs(value).formatted(.number.precision(.fractionLength(2)))
    }
    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .standard) }
    static func tint(_ value: Double) -> Color { value >= 0 ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative }
}

// MARK: Chart tab side panel

/// Right column in the Chart tab: readings, order book, trades or funding.
struct ChartSidePanel: View {
    @ObservedObject var viewModel: TickerViewModel
    @ObservedObject var tape: TradeTape

    enum Pane: String, CaseIterable { case readings = "Stats", book = "Book", trades = "Trades", funding = "Funding" }
    @AppStorage("chartTab.pane") private var pane: Pane = .readings

    var body: some View {
        VStack(spacing: CryptoMinbarDesign.sectionSpacing) {
            PillTabs(options: Pane.allCases, selection: $pane, fill: true) { $0.rawValue }
                .padding(6)
                .cardSurface()
            switch pane {
            case .readings:
                ScrollView {
                    VStack(spacing: CryptoMinbarDesign.sectionSpacing) {
                        ChartReadingsCard(viewModel: viewModel)
                        MarketDetailsCard(viewModel: viewModel)
                    }
                }
                .scrollIndicators(.never)
            case .book:
                OrderBookView(coinID: viewModel.selectedCoin.id).card()
            case .trades:
                TradesView(tape: tape, coinID: viewModel.selectedCoin.id).card()
            case .funding:
                FundingHistoryView(viewModel: viewModel).card()
            }
        }
    }
}

private extension View {
    func card() -> some View {
        padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).cardSurface()
    }
}

// MARK: Order book

struct OrderBookView: View {
    let coinID: String
    @State private var book: OrderBook?
    @State private var failed = false
    private static let rows = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionTitle("Order book")
                Spacer()
                if let imbalance = book?.imbalance() {
                    Text("Bids \(Int((imbalance * 100).rounded()))% / Asks \(Int(((1 - imbalance) * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(imbalance >= 0.5 ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative)
                        .help("Share of size in the top 10 levels each side")
                }
            }
            if let book {
                let asks = Array(book.asks.prefix(Self.rows))
                let bids = Array(book.bids.prefix(Self.rows))
                let largest = (asks + bids).map(\.size).max() ?? 1
                header
                ForEach(asks.reversed()) { level($0, isBid: false, largest: largest) }
                HStack {
                    Text(book.mid.map(Fmt.price) ?? "—")
                        .font(.callout.weight(.semibold).monospacedDigit())
                    Spacer()
                    if let spread = book.spread, let mid = book.mid, mid > 0 {
                        Text("Spread \(Fmt.price(spread)) (\(String(format: "%.3f", spread / mid * 100))%)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                ForEach(bids) { level($0, isBid: true, largest: largest) }
            } else if failed {
                Text("Couldn't load the order book.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(0..<12, id: \.self) { _ in SkeletonBar(height: 12) }
            }
            Spacer(minLength: 0)
        }
        .task(id: coinID) {
            book = nil
            await repeatEvery(.seconds(1.5)) {
                if let fresh = try? await HyperliquidInfo().orderBook(coin: coinID), !Task.isCancelled {
                    book = fresh
                    failed = false
                } else if book == nil {
                    failed = true
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Price"); Spacer(); Text("Size"); Text("Total").frame(width: 70, alignment: .trailing)
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }

    private func level(_ level: OrderBook.Level, isBid: Bool, largest: Double) -> some View {
        let tint = isBid ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative
        return HStack {
            Text(Fmt.price(level.price)).foregroundStyle(tint)
            Spacer()
            Text(Fmt.size(level.size))
            Text(Fmt.usd(level.price * level.size)).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(alignment: .trailing) {
            GeometryReader { proxy in
                tint.opacity(0.12).frame(width: proxy.size.width * level.size / max(largest, .ulpOfOne))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

// MARK: Trades

struct TradesView: View {
    @ObservedObject var tape: TradeTape
    let coinID: String

    var body: some View {
        let trades = tape.recent[coinID] ?? []
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionTitle("Recent trades")
                Spacer()
                Text("Big ≥ \(Fmt.usd(tape.threshold))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Time").frame(width: 62, alignment: .leading); Text("Price"); Spacer(); Text("Size"); Text("Value").frame(width: 64, alignment: .trailing)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            if trades.isEmpty {
                ForEach(0..<10, id: \.self) { _ in SkeletonBar(height: 12) }
            }
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(trades) { TradeRow(trade: $0, big: $0.notional >= tape.threshold, showsCoin: false) }
                }
            }
        }
        .task(id: coinID) { await tape.seed(coinID) }
    }
}

struct TradeRow: View {
    let trade: MarketTrade
    let big: Bool
    let showsCoin: Bool

    var body: some View {
        let tint = trade.isBuy ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative
        HStack {
            Text(Fmt.time(trade.time)).foregroundStyle(.secondary).frame(width: 62, alignment: .leading)
            if showsCoin { Text(trade.coin).fontWeight(.semibold).frame(width: 70, alignment: .leading) }
            Text(Fmt.price(trade.price)).foregroundStyle(tint)
            Spacer()
            Text(Fmt.size(trade.size))
            Text(Fmt.usd(trade.notional)).fontWeight(big ? .bold : .regular).frame(width: 64, alignment: .trailing)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(big ? tint.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: Funding

struct FundingHistoryView: View {
    @ObservedObject var viewModel: TickerViewModel
    @State private var points: [FundingPoint] = []
    @State private var days = 7
    @State private var isLoading = true

    var body: some View {
        let coin = viewModel.selectedCoin
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Funding history · \(coin.symbol)")
                Spacer()
                Picker("Range", selection: $days) {
                    Text("1D").tag(1); Text("7D").tag(7); Text("20D").tag(20)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 120)
            }
            if points.isEmpty {
                if isLoading { SkeletonChart(height: 160, label: nil) } else {
                    Text("No funding history for \(coin.symbol).").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Chart(points) { p in
                    BarMark(x: .value("Time", p.time), y: .value("Rate %/h", p.rate * 100))
                        .foregroundStyle(p.rate >= 0 ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative)
                }
                .chartYAxis { AxisMarks(position: .trailing) }
                .frame(height: 170)

                let average = { (hours: Int) -> Double? in
                    let recent = points.suffix(hours)
                    return recent.isEmpty ? nil : recent.reduce(0) { $0 + $1.rate } / Double(recent.count)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("").gridColumnAlignment(.leading)
                        Text("%/h").foregroundStyle(.secondary)
                        Text("APR").foregroundStyle(.secondary)
                    }
                    rateRow("Latest", points.last?.rate)
                    rateRow("Avg 24h", average(24))
                    rateRow("Avg \(days)d", average(points.count))
                }
                .font(.callout.monospacedDigit())
                let positive = points.filter { $0.rate > 0 }.count
                Text("Longs paid shorts in \(positive) of \(points.count) hours. Positive funding means longs pay.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .task(id: "\(coin.id)|\(days)") {
            isLoading = true
            points = (try? await HyperliquidInfo().fundingHistory(coin: coin.id, since: Date().addingTimeInterval(-Double(days) * 86_400))) ?? []
            isLoading = false
        }
    }

    private func rateRow(_ title: String, _ rate: Double?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(rate.map { String(format: "%+.4f%%", $0 * 100) } ?? "—").foregroundStyle(Fmt.tint(rate ?? 0))
            Text(rate.map { String(format: "%+.1f%%", $0 * 100 * 24 * 365) } ?? "—").foregroundStyle(Fmt.tint(rate ?? 0))
        }
    }
}
