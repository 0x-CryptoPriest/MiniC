import SwiftUI

/// Expanded-view column: top 5 gainers and losers by 24h change for one market
/// group, each with volume, a 24h mini chart, price and change. Click to select.
struct TopMoversCard: View {
    @ObservedObject var viewModel: TickerViewModel
    @State private var tab: SymbolGroup = .market(.crypto)

    private static let rowsPerSection = 6

    private struct Mover: Identifiable {
        let coin: CoinInfo
        let stats: MarketStats
        let change: Decimal
        var id: String { coin.id }
    }

    private func movers(_ coins: [CoinInfo]) -> [Mover] {
        coins.compactMap { coin in
            guard let stats = viewModel.allMarketStats[coin.id], let change = stats.dayChangePercent else { return nil }
            return Mover(coin: coin, stats: stats, change: change)
        }
    }

    /// Markets in the current tab, sorted by 24h change, best first.
    private var ranked: [Mover] {
        movers(tab.coins(in: viewModel)).sorted { $0.change > $1.change }
    }

    private var gainers: [Mover] { Array(ranked.prefix(Self.rowsPerSection)) }

    /// Worst first; never repeats a market already listed as a gainer (small groups like FX).
    private var losers: [Mover] {
        let shown = Set(gainers.map(\.id))
        return Array(ranked.reversed().filter { !shown.contains($0.id) }.prefix(Self.rowsPerSection))
    }

    var body: some View {
        let favorites = tab == .favorites
        let gainers = favorites ? movers(viewModel.favoriteCoins) : gainers
        let losers = favorites ? [] : losers

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(.orange)
                Text(favorites ? "Favorites" : "Top movers")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("24h")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            PillTabs(options: SymbolGroup.available(in: viewModel), selection: $tab, fill: true) { $0.label }

            if viewModel.allMarketStats.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if favorites {
                if gainers.isEmpty {
                    Text("No favorites yet. Star a symbol in the symbol list, or right-click a mover.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView {
                        VStack(spacing: 2) { ForEach(gainers) { row($0) } }
                    }
                }
            } else {
                section("Gainers", systemImage: "arrow.up.right", tint: CryptoMinbarDesign.positive, movers: gainers)
                if !losers.isEmpty {
                    section("Losers", systemImage: "arrow.down.right", tint: CryptoMinbarDesign.negative, movers: losers)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
        .onAppear { tab = SymbolGroup.opening(for: viewModel.selectedCoin, in: viewModel) }
        .task { await viewModel.runMoversLoop() }
        .task(id: (gainers + losers).map(\.id)) {
            await viewModel.loadSparklines(for: (gainers + losers).map(\.id))
        }
    }

    private func section(_ title: String, systemImage: String, tint: Color, movers: [Mover]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.bottom, 2)
            ForEach(movers) { row($0) }
        }
    }

    private func row(_ mover: Mover) -> some View {
        let isSelected = mover.id == viewModel.selectedCoin.id
        let tint = mover.change < 0 ? CryptoMinbarDesign.negative : CryptoMinbarDesign.positive

        return Button {
            viewModel.selectCoin(mover.coin)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(mover.coin.symbol)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(mover.stats.dayVolumeUSD.map { "Vol \(DisplayFormatters.compactUSD($0))" } ?? " ")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Sparkline(values: Array((viewModel.sparklines[mover.id] ?? []).suffix(24)), tint: tint)
                    .frame(width: 54, height: 22)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(viewModel.formatPrice(mover.stats.markPrice))
                        .font(.caption)
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("\(DisplayFormatters.percentString(mover.change))%")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.12), in: Capsule())
                }
                .frame(minWidth: 70, alignment: .trailing)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(
                isSelected ? CryptoMinbarDesign.accent.opacity(0.12) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(viewModel.isFavorite(mover.id) ? "Remove from favorites" : "Add to favorites",
                   systemImage: viewModel.isFavorite(mover.id) ? "star.slash" : "star") { viewModel.toggleFavorite(mover.id) }
        }
        .help("Show \(mover.coin.symbol)")
        .accessibilityLabel("\(mover.coin.symbol), \(DisplayFormatters.percentString(mover.change)) percent in 24 hours")
    }
}

/// Minimal line chart for a price series, scaled to fill its frame.
struct Sparkline: View {
    let values: [Decimal]
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let points = values.map { ($0 as NSDecimalNumber).doubleValue }
            if points.count >= 2, let low = points.min(), let high = points.max() {
                let range = max(high - low, .ulpOfOne)
                Path { path in
                    for (i, value) in points.enumerated() {
                        let point = CGPoint(
                            x: proxy.size.width * CGFloat(i) / CGFloat(points.count - 1),
                            y: proxy.size.height * (1 - CGFloat((value - low) / range))
                        )
                        i == 0 ? path.move(to: point) : path.addLine(to: point)
                    }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
            } else {
                Capsule()
                    .fill(.quaternary)
                    .frame(height: 2)
                    .frame(maxHeight: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}
