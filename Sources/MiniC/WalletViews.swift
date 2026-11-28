import Charts
import SwiftUI

// MARK: Overview and position alerts

/// Left column in the Wallet tab: the address, account summary, positions and wallet alerts.
struct WalletOverviewCard: View {
    @ObservedObject var viewModel: TickerViewModel
    @State private var kind: PositionAlert.Kind = .liquidationWithin
    @State private var coin = ""
    @State private var threshold: Double?

    private var hasWallet: Bool { AgentAppTools.isAddress(viewModel.walletAddress.trimmed) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    sectionTitle("Wallet (read-only)")
                    TextField("0x… public address", text: $viewModel.walletAddress)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                    if !hasWallet {
                        Text("Paste a public Hyperliquid address to see its positions, PnL and trades. No key is needed and nothing can be traded.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let account = viewModel.account, hasWallet {
                    summary(account)
                    PositionsCard(viewModel: viewModel, account: account)
                }
                if hasWallet { alerts }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
        .task(id: viewModel.walletAddress) { await viewModel.refreshAccount() }
    }

    private func summary(_ account: HyperliquidAccount) -> some View {
        let pnl = account.positions.compactMap(\.pnl).reduce(0, +)
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow { label("Account value"); value(account.accountValue.map(Fmt.usd)) }
            GridRow { label("Unrealized PnL"); value(Fmt.signedUSD(pnl), tint: Fmt.tint(pnl)) }
            GridRow { label("Margin used"); value(account.marginUsed.map(Fmt.usd)) }
            GridRow { label("Withdrawable"); value(account.withdrawable.map(Fmt.usd)) }
        }
        .font(.callout)
    }

    private func label(_ text: String) -> some View { Text(text).foregroundStyle(.secondary) }
    private func value(_ text: String?, tint: Color = .primary) -> some View {
        Text(text ?? "—").monospacedDigit().foregroundStyle(tint).gridColumnAlignment(.trailing)
    }

    private var alerts: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Wallet alerts")
            ForEach(viewModel.positionAlerts) { alert in
                HStack(spacing: 6) {
                    Image(systemName: alert.isTriggered ? "bell.badge.fill" : "bell")
                        .foregroundStyle(alert.isTriggered ? Color.orange : Color.secondary)
                    Text(alert.summary).font(.caption).lineLimit(2)
                    Spacer()
                    Button { viewModel.positionAlerts.removeAll { $0.id == alert.id } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Delete")
                }
            }
            Picker("When", selection: $kind) {
                ForEach(PositionAlert.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            HStack(spacing: 6) {
                Picker("Position", selection: $coin) {
                    Text(kind == .liquidationWithin ? "Any position" : "All positions").tag("")
                    ForEach(viewModel.account?.positions ?? []) { Text($0.coin).tag($0.coin) }
                }
                .labelsHidden()
                TextField(kind == .liquidationWithin ? "10" : "-500", value: $threshold, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                Button("Add") {
                    guard let threshold else { return }
                    viewModel.positionAlerts.append(PositionAlert(coin: coin.isEmpty ? nil : coin, kind: kind, threshold: threshold))
                    self.threshold = nil
                }
                .disabled(threshold == nil)
            }
            .controlSize(.small)
            Text("Checked each time the wallet refreshes (every minute while MiniC runs). Each alert notifies once, then again after the condition clears.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: History

/// Wide panel in the Wallet tab: PnL or account value over time, and recent fills.
struct WalletHistoryCard: View {
    @ObservedObject var viewModel: TickerViewModel
    @AppStorage("wallet.period") private var period: WalletPortfolio.Period = .week
    @AppStorage("wallet.showsPnL") private var showsPnL = true
    @State private var portfolio: WalletPortfolio?
    @State private var fills: [WalletFill] = []
    @State private var query = ""
    @State private var error: String?

    var body: some View {
        let address = viewModel.walletAddress.trimmed
        VStack(alignment: .leading, spacing: 10) {
            if !AgentAppTools.isAddress(address) {
                ContentUnavailableView("No wallet", systemImage: "wallet.bifold",
                                       description: Text("Add a public Hyperliquid address on the left."))
            } else {
                chartSection
                Divider()
                fillsSection
            }
        }
        .padding(CryptoMinbarDesign.contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
        .task(id: address) {
            portfolio = nil
            fills = []
            guard AgentAppTools.isAddress(address) else { return }
            await repeatEvery(.seconds(60)) {
                let info = HyperliquidInfo()
                do {
                    async let p = info.portfolio(user: address)
                    async let f = info.fills(user: address)
                    (portfolio, fills) = try await (p, f)
                    error = nil
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private var chartSection: some View {
        let series = portfolio?.periods[period]
        let points = (showsPnL ? series?.pnl : series?.accountValue) ?? []
        let change = points.count >= 2 ? points[points.count - 1].value - points[0].value : nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PillTabs(options: [true, false], selection: $showsPnL) { $0 ? "PnL" : "Account value" }
                    .frame(width: 200)
                PillTabs(options: WalletPortfolio.Period.allCases, selection: $period) { $0.label }
                    .frame(width: 220)
                Spacer()
                if let change {
                    Text("\(Fmt.signedUSD(change)) this \(period == .allTime ? "history" : period.rawValue)")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Fmt.tint(change))
                }
                if let volume = series?.volume, volume > 0 {
                    Text("Vol \(Fmt.usd(volume))").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(CryptoMinbarDesign.negative)
            }
            if portfolio == nil {
                SkeletonChart(height: 180, label: "Loading wallet history")
            } else if points.count < 2 {
                Text("No history for this period.").font(.callout).foregroundStyle(.secondary).frame(height: 180)
            } else {
                let tint = Fmt.tint(change ?? 0)
                Chart(points) { p in
                    AreaMark(x: .value("Time", p.time), y: .value("USD", p.value))
                        .foregroundStyle(tint.opacity(0.15))
                    LineMark(x: .value("Time", p.time), y: .value("USD", p.value))
                        .foregroundStyle(tint)
                }
                .chartYScale(domain: .automatic(includesZero: showsPnL))
                .chartYAxis { AxisMarks(position: .trailing) { value in
                    AxisGridLine()
                    AxisValueLabel { Text(value.as(Double.self).map(Fmt.usd) ?? "") }
                } }
                .frame(minHeight: 160, maxHeight: 240)
            }
        }
    }

    private var fillsSection: some View {
        let q = query.trimmed
        let shown = fills.filter { q.isEmpty || $0.coin.localizedCaseInsensitiveContains(q) }
        let realized = shown.reduce(0) { $0 + $1.closedPnl }, fees = shown.reduce(0) { $0 + $1.fee }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                sectionTitle("Trade history")
                TextField("Filter coin", text: $query).textFieldStyle(.roundedBorder).frame(width: 110).controlSize(.small)
                Spacer()
                Text("\(shown.count) fills · realized \(Fmt.signedUSD(realized)) · fees \(Fmt.usd(fees))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text("Time").frame(width: 110, alignment: .leading)
                Text("Coin").frame(width: 70, alignment: .leading)
                Text("Action").frame(width: 90, alignment: .leading)
                Text("Price").frame(width: 80, alignment: .trailing)
                Text("Size").frame(width: 70, alignment: .trailing)
                Text("Value").frame(width: 70, alignment: .trailing)
                Text("Closed PnL").frame(width: 80, alignment: .trailing)
                Spacer(minLength: 0)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            if fills.isEmpty && portfolio != nil {
                Text("No trades.").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(shown) { fill in
                        HStack(spacing: 6) {
                            Text(fill.time.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                                .frame(width: 110, alignment: .leading)
                            Text(viewModel.directory.displaySymbol(fill.coin)).fontWeight(.semibold).frame(width: 70, alignment: .leading)
                            Text(fill.direction.isEmpty ? (fill.isBuy ? "Buy" : "Sell") : fill.direction)
                                .foregroundStyle(fill.isBuy ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative)
                                .frame(width: 90, alignment: .leading)
                            Text(Fmt.price(fill.price)).frame(width: 80, alignment: .trailing)
                            Text(Fmt.size(fill.size)).frame(width: 70, alignment: .trailing)
                            Text(Fmt.usd(fill.notional)).frame(width: 70, alignment: .trailing)
                            Text(fill.closedPnl == 0 ? "—" : Fmt.signedUSD(fill.closedPnl))
                                .foregroundStyle(fill.closedPnl == 0 ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Fmt.tint(fill.closedPnl)))
                                .frame(width: 80, alignment: .trailing)
                            Spacer(minLength: 0)
                        }
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                        .padding(.vertical, 2)
                    }
                }
            }
            Text("Hyperliquid returns the most recent 2,000 fills.").font(.caption2).foregroundStyle(.tertiary)
        }
    }
}
