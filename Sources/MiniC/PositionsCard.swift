import SwiftUI

/// Open Hyperliquid positions for the wallet saved in Settings (read-only).
struct PositionsCard: View {
    @ObservedObject var viewModel: TickerViewModel
    let account: HyperliquidAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "briefcase")
                Text("Positions")
                Spacer()
                if let value = account.accountValue {
                    Text(usd(value))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help("Account value")
                }
            }
            .font(.subheadline)

            if account.positions.isEmpty {
                Text("No open positions")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(account.positions) { position in
                Button {
                    if let coin = viewModel.directory.coin(id: position.coin) {
                        viewModel.selectCoin(coin)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(position.coin)
                            .font(.callout.weight(.semibold))
                        Text("\(position.isShort ? "Short" : "Long") \(abs(position.size).formatted())")
                            .font(.caption)
                            .foregroundStyle(position.isShort ? CryptoMinbarDesign.negative : CryptoMinbarDesign.positive)
                        if let leverage = position.leverage {
                            Text("\(leverage.formatted())x")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let pnl = position.pnl {
                            Text((pnl >= 0 ? "+" : "") + usd(pnl))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(pnl >= 0 ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Entry \(position.entry.map { $0.formatted() } ?? "?") · liquidation \(position.liquidation.map { $0.formatted() } ?? "none")")
            }
        }
        .padding(12)
        .cardSurface(cornerRadius: CryptoMinbarDesign.compactCornerRadius)
    }

    private func usd(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(2)))
    }
}
