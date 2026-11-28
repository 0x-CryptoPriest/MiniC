import SwiftUI

struct PopoverView: View {
    @ObservedObject var viewModel: TickerViewModel
    @ObservedObject var agent: AgentViewModel
    @ObservedObject var tasks: ScheduledTaskStore
    let mcp: MCPManager
    let memory: AgentMemoryStore
    @ObservedObject var news: NewsStore
    let tape: TradeTape
    @AppStorage("showAgent") private var showAgent = true
    @AppStorage("sidebarTab") private var tab: SidebarTab = .markets
    @State private var selectedFeed: UUID?
    @State private var selectedArticle: String?

    private var showsRightColumn: Bool { tab == .agent || showAgent }

    /// News and AI tabs: one wide panel across the price and chart columns.
    private func wideWidth(_ layout: (showMovers: Bool, chartWidth: CGFloat)) -> CGFloat {
        let D = CryptoMinbarDesign.self
        return layout.showMovers
            ? D.panelWidth + D.sectionSpacing + layout.chartWidth
            : D.panelWidth + layout.chartWidth - D.moversPanelWidth
    }

    /// A wide panel with the action bar under it, as tall as the Markets tab.
    private func widePanel(_ content: some View, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // Invisible, so the popover keeps the Markets tab's height.
            mainColumn
                .frame(width: CryptoMinbarDesign.panelWidth)
                .hidden()
            VStack(spacing: CryptoMinbarDesign.sectionSpacing) {
                content.scrollHeightNeutral()
                actionBar
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    private var agentCard: some View {
        AgentCard(agent: agent, viewModel: viewModel, tasks: tasks, openSettings: { viewModel.isShowingSettings = true })
    }

    /// Column layout that fits the screen: the chart shrinks first (down to
    /// `minChartWidth`), then the movers column hides.
    private var layout: (showMovers: Bool, chartWidth: CGFloat) {
        let preferred = showsRightColumn ? CryptoMinbarDesign.compactChartWidth : CryptoMinbarDesign.expandedPanelWidth
        // ponytail: read once per body pass; NSScreen.main is the screen with the menu bar click.
        let available = (NSScreen.main?.visibleFrame.width ?? 1440) - 40 // popover border and edge margin
        let D = CryptoMinbarDesign.self
        let fixed = 2 * D.contentPadding + D.panelWidth + D.sectionSpacing
            + SidebarTabStrip.width + D.sectionSpacing
            + (showsRightColumn ? D.agentPanelWidth + D.sectionSpacing : 0)
        let withMovers = available - fixed - D.moversPanelWidth - D.sectionSpacing
        if withMovers >= D.minChartWidth { return (true, min(preferred, withMovers)) }
        return (false, max(D.minChartWidth, min(preferred, available - fixed)))
    }

    var body: some View {
        let layout = layout
        return HStack(alignment: .top, spacing: CryptoMinbarDesign.sectionSpacing) {
            if viewModel.isShowingDetails {
                SidebarTabStrip(selection: $tab, unread: news.items.filter { !news.readIDs.contains($0.id) }.count)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            if viewModel.isShowingDetails && tab == .news {
                // News: articles on the left, the reader across the price and
                // chart area, the agent stays on the right.
                NewsArticlesCard(news: news, viewModel: viewModel, selectedFeed: $selectedFeed, selectedArticle: $selectedArticle)
                    .scrollHeightNeutral()
                    .frame(width: CryptoMinbarDesign.moversPanelWidth)
                    .transition(.opacity)

                widePanel(NewsReaderCard(news: news, articleID: selectedArticle, askAgent: askAgent), width: wideWidth(layout))
                    .transition(.opacity)
            } else if viewModel.isShowingDetails && tab == .chart {
                // Chart: the chart, then stats/book/trades/funding, then the agent (when shown) as on Markets.
                let D = CryptoMinbarDesign.self
                let space = D.panelWidth + D.sectionSpacing + layout.chartWidth + (layout.showMovers ? D.moversPanelWidth + D.sectionSpacing : 0)
                let width = space - D.moversPanelWidth - D.sectionSpacing
                widePanel(ProChartCard(viewModel: viewModel, width: width), width: width)
                    .transition(.opacity)
                ChartSidePanel(viewModel: viewModel, tape: tape)
                    .scrollHeightNeutral()
                    .frame(width: D.moversPanelWidth)
                    .transition(.opacity)
            } else if viewModel.isShowingDetails && tab == .scan {
                let width = CryptoMinbarDesign.panelWidth + CryptoMinbarDesign.sectionSpacing + layout.chartWidth
                    + (layout.showMovers ? CryptoMinbarDesign.moversPanelWidth + CryptoMinbarDesign.sectionSpacing : 0)
                widePanel(ScanPanel(viewModel: viewModel, tape: tape), width: width)
                    .transition(.opacity)
            } else if viewModel.isShowingDetails && tab == .wallet {
                WalletOverviewCard(viewModel: viewModel)
                    .scrollHeightNeutral()
                    .frame(width: CryptoMinbarDesign.moversPanelWidth)
                    .transition(.opacity)
                widePanel(WalletHistoryCard(viewModel: viewModel), width: wideWidth(layout))
                    .transition(.opacity)
            } else if viewModel.isShowingDetails && tab == .agent {
                // AI: chats on the left, the conversation in the middle, settings on the right.
                AgentHistoryCard(agent: agent, viewModel: viewModel)
                    .scrollHeightNeutral()
                    .frame(width: CryptoMinbarDesign.moversPanelWidth)
                    .transition(.opacity)
                widePanel(agentCard, width: wideWidth(layout))
                    .transition(.opacity)
                AgentSettingsCard(agent: agent, viewModel: viewModel, tasks: tasks, mcp: mcp, memory: memory)
                    .scrollHeightNeutral()
                    .frame(width: CryptoMinbarDesign.agentPanelWidth)
                    .transition(.opacity)
            } else {
                if viewModel.isShowingDetails && layout.showMovers {
                    TopMoversCard(viewModel: viewModel)
                        .scrollHeightNeutral()
                        .frame(width: CryptoMinbarDesign.moversPanelWidth)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }

                mainColumn
                    .frame(width: CryptoMinbarDesign.panelWidth, alignment: .leading)

                if viewModel.isShowingDetails {
                    // Stretches to the main column's height (see fixedSize below).
                    ProChartCard(viewModel: viewModel, width: layout.chartWidth)
                        .frame(width: layout.chartWidth)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }

            if viewModel.isShowingDetails && tab != .agent {
                if showAgent {
                    agentCard
                        .scrollHeightNeutral()
                        .frame(width: CryptoMinbarDesign.agentPanelWidth)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        // Equal-height columns: the HStack takes its tallest child's ideal
        // height, then the chart fills that height.
        .fixedSize(horizontal: false, vertical: true)
        .padding(CryptoMinbarDesign.contentPadding)
        .animation(.snappy(duration: 0.2), value: viewModel.isShowingDetails)
        .animation(.snappy(duration: 0.2), value: showAgent)
        .animation(.snappy(duration: 0.2), value: tab)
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

            if let account = viewModel.account {
                PositionsCard(viewModel: viewModel, account: account)
            }

            AlertsCard(viewModel: viewModel)

            if let errorMessage = viewModel.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(CryptoMinbarDesign.negative)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Error: \(errorMessage)")
            }

            actionBar
        }
    }

    private var actionBar: some View {
            PopoverActionBar(
                isShowingSettings: viewModel.isShowingSettings,
                isShowingDetails: viewModel.isShowingDetails,
                toggleDetails: { viewModel.isShowingDetails.toggle() },
                isShowingAgent: showAgent,
                toggleAgent: { showAgent.toggle() },
                refresh: refreshNow,
                toggleSettings: toggleSettings,
                quit: quit
            )
    }

    /// Opens the agent beside the article and asks about it.
    private func askAgent(_ item: NewsItem) {
        showAgent = true
        let source = news.feed(item.feedID)?.title ?? "a news feed"
        agent.send("""
        How could this news affect \(viewModel.selectedCoin.symbol)? Summarize it in two sentences, then give the likely impact and what to watch.

        "\(item.title)" (\(source)\(item.date.map { ", " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
        \(item.summary.prefix(1500))
        \(item.link?.absoluteString ?? "")
        """)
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

private extension View {
    /// Scrolling columns report no ideal height, so the popover's height comes
    /// from the price column (see `fixedSize` in `body`) instead of growing
    /// with every article or chat reply.
    func scrollHeightNeutral() -> some View {
        frame(minHeight: 0, idealHeight: 0, maxHeight: .infinity, alignment: .top)
    }
}
