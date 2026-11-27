import SwiftUI

struct PopoverView: View {
    @ObservedObject var viewModel: TickerViewModel

    var body: some View {
        HStack(alignment: .top, spacing: CryptoMinbarDesign.sectionSpacing) {
            mainColumn
                .frame(width: CryptoMinbarDesign.panelWidth, alignment: .leading)

            if viewModel.isShowingDetails {
                // Stretches to the left column's height (see fixedSize below).
                ProChartCard(viewModel: viewModel)
                    .frame(width: CryptoMinbarDesign.expandedPanelWidth)
                    .frame(maxHeight: .infinity)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        // Equal-height columns: the HStack takes its tallest child's ideal
        // height, then the chart fills that height.
        .fixedSize(horizontal: false, vertical: true)
        .padding(CryptoMinbarDesign.contentPadding)
        .animation(.snappy(duration: 0.2), value: viewModel.isShowingSettings)
        .animation(.snappy(duration: 0.2), value: viewModel.isShowingDetails)
        .animation(.snappy(duration: 0.2), value: viewModel.errorMessage)
    }

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: CryptoMinbarDesign.sectionSpacing) {
            PriceHeroCard(
                selectedCoin: viewModel.selectedCoin,
                feedSourceLabel: viewModel.feedSourceLabel,
                priceText: viewModel.heroPriceText,
                ticker: viewModel.ticker,
                change: viewModel.primaryChange,
                changeLabel: viewModel.primaryWindow.label,
                connectionState: viewModel.connectionState,
                copyPrice: copyPrice
            )

            CoinSelectorCard(viewModel: viewModel)

            // The full chart replaces the mini chart when expanded.
            if !viewModel.isShowingDetails {
                PriceChartCard(candles: viewModel.chartCandles)
            }

            MarketStatsCard(viewModel: viewModel)

            if viewModel.isShowingDetails {
                MarketDetailsCard(viewModel: viewModel)
            }

            AlertsCard(viewModel: viewModel)

            if viewModel.isShowingSettings {
                SettingsCard(viewModel: viewModel)
            }

            if let errorMessage = viewModel.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(CryptoMinbarDesign.negative)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Error: \(errorMessage)")
            }

            PopoverActionBar(
                isShowingSettings: viewModel.isShowingSettings,
                isShowingDetails: viewModel.isShowingDetails,
                toggleDetails: { viewModel.isShowingDetails.toggle() },
                refresh: refreshNow,
                toggleSettings: toggleSettings,
                quit: quit
            )
        }
    }

    private func copyPrice() {
        viewModel.copyPriceToClipboard()
    }

    private func refreshNow() {
        Task { await viewModel.refreshNow() }
    }

    private func toggleSettings() {
        viewModel.toggleSettings()
    }

    private func quit() {
        NSApp.terminate(nil)
    }
}
