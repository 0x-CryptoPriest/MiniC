import SwiftUI

/// The expanded panel: 24h range plus Hyperliquid market context (volume, open
/// interest, funding, mark/oracle). Polls stats only while it is on screen.
struct MarketDetailsCard: View {
    @ObservedObject var viewModel: TickerViewModel

    private var stats: MarketStats? { viewModel.marketStats }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            rangeSection

            Divider()

            VStack(spacing: 6) {
                cell("24h volume", stats?.dayVolumeUSD.map(DisplayFormatters.compactUSD))
                cell("Open interest", stats?.openInterestUSD.map(DisplayFormatters.compactUSD))
                cell("Funding 1h", fundingText, detail: fundingDetail, tone: fundingTone)
                cell("Funding APR", fundingAPRText)
                cell("Oracle", stats?.oraclePrice.map(price))
                cell("Premium", stats?.premiumPercent.map { "\(DisplayFormatters.finePercentString($0))%" })
                    .help("Mark price vs oracle price")
                cell("Max leverage", stats?.maxLeverage.map { "\($0)×" })
            }

            if viewModel.selectedCoin.market.isTradFi {
                Label(
                    "Perpetual contract that trades 24/7. Outside exchange hours the price is set by Hyperliquid traders, not the stock exchange.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .cardSurface(cornerRadius: CryptoMinbarDesign.compactCornerRadius)
        .task(id: viewModel.selectedCoin.id) {
            await viewModel.runStatsLoop()
        }
    }

    // MARK: 24h range

    private var rangeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("24h range")
                .font(.caption)
                .foregroundStyle(.secondary)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    if let position = rangePosition {
                        Capsule()
                            .fill(CryptoMinbarDesign.accent.opacity(0.35))
                            .frame(width: max(6, proxy.size.width * position))
                        Circle()
                            .fill(CryptoMinbarDesign.accent)
                            .frame(width: 10, height: 10)
                            .offset(x: (proxy.size.width - 10) * position)
                    }
                }
            }
            .frame(height: 10)
            .accessibilityHidden(true)

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Low").font(.caption2).foregroundStyle(.secondary)
                    Text(viewModel.dayLow.map(price) ?? "—").font(.caption).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("High").font(.caption2).foregroundStyle(.secondary)
                    Text(viewModel.dayHigh.map(price) ?? "—").font(.caption).monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Where the live price sits in today's low→high range, 0...1.
    private var rangePosition: Double? {
        guard let low = viewModel.dayLow, let high = viewModel.dayHigh, high > low,
              let current = viewModel.ticker?.price ?? stats?.markPrice else { return nil }
        let fraction = ((current - low) / (high - low) as NSDecimalNumber).doubleValue
        return min(max(fraction, 0), 1)
    }

    // MARK: Funding

    private var fundingText: String? {
        stats?.fundingRate.map { "\(DisplayFormatters.finePercentString($0 * 100))%" }
    }

    private var fundingAPRText: String? {
        stats?.fundingRate.map { "\(DisplayFormatters.percentString($0 * 100 * 24 * 365))%" }
    }

    private var fundingDetail: String? {
        guard let rate = stats?.fundingRate, rate != 0 else { return nil }
        return rate > 0 ? "longs pay" : "shorts pay"
    }

    private var fundingTone: Color {
        guard let rate = stats?.fundingRate, rate != 0 else { return .primary }
        return rate > 0 ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative
    }

    // MARK: Helpers

    private func price(_ value: Decimal) -> String {
        viewModel.formatPrice(value)
    }

    /// One label/value pair; two per grid row.
    private func cell(_ title: String, _ value: String?, detail: String? = nil, tone: Color = .primary) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(value ?? "—")
                .monospacedDigit()
                .foregroundStyle(value == nil ? .secondary : tone)
                .contentTransition(.numericText())
        }
        .font(.callout)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
