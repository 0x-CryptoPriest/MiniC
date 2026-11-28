import SwiftUI

struct PriceHeroCard: View {
    let selectedCoin: CoinInfo
    let feedSourceLabel: String
    let priceText: String
    let ticker: BTCTicker?
    let change: Decimal?
    let changeLabel: String
    let connectionState: ConnectionState
    let copyPrice: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: selectedCoin.symbolName)
                    .contentTransition(.symbolEffect(.replace))
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(CryptoMinbarDesign.accent)

                VStack(alignment: .leading, spacing: 1) {
                    Text(selectedCoin.name)
                        .contentTransition(.opacity)
                        .font(.headline)
                        .lineLimit(1)

                    Text("\(selectedCoin.symbol) · \(feedSourceLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                ConnectionStatusDot(state: connectionState)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ZStack(alignment: .leading) {
                    if ticker != nil {
                        Text(priceText)
                            .font(.system(size: 32, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .contentTransition(.numericText())
                            .animation(.snappy, value: priceText)
                            .accessibilityLabel("\(selectedCoin.name) price \(priceText)")
                            .transition(.opacity.combined(with: .offset(y: 4)))
                    } else {
                        // Same height as the price text, so nothing shifts when it lands.
                        Text("$0").font(.system(size: 32, weight: .semibold, design: .rounded)).hidden()
                        SkeletonBar(width: 170, height: 28, cornerRadius: 7)
                            .transition(.opacity)
                            .accessibilityLabel("Loading \(selectedCoin.symbol) price")
                    }
                }
                .animation(.easeOut(duration: 0.25), value: ticker == nil)

                Spacer(minLength: 4)

                Button(action: copyPrice) {
                    Image(systemName: "square.on.square")
                        .font(.body)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Copy price to clipboard")
                .opacity(ticker != nil ? 1 : 0.3)
                .disabled(ticker == nil)
            }

            Group {
                if let change {
                    TrendPill(value: change, label: changeLabel)
                        .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .leading)))
                } else {
                    SkeletonBar(width: 110, height: 24, cornerRadius: 12)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.25), value: change == nil)
            // Fixed height so the card doesn't grow when the change pill replaces
            // the placeholder (which would shift the popover as data loads).
            .frame(height: 30, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(CryptoMinbarDesign.contentPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}
