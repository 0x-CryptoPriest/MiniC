import AppKit
import Combine
import Foundation
import ServiceManagement
import UserNotifications

/// A horizontal line on the full chart (drawn by the user or the agent).
struct ChartLevel: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var price: Decimal
    var label = ""
    var byAgent = false
}

/// Launch-at-login switch; the system's login items in the app, a stub in tests.
struct LoginItem: Sendable {
    var isEnabled: @Sendable () -> Bool
    var setEnabled: @Sendable (Bool) throws -> Void

    static let system = LoginItem(
        isEnabled: { SMAppService.mainApp.status == .enabled },
        setEnabled: { try $0 ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() })
    static let off = LoginItem(isEnabled: { false }, setEnabled: { _ in })
}

/// Runs `body` now and then every `interval` until the calling task is cancelled.
@MainActor
func repeatEvery(_ interval: Duration, _ body: @MainActor () async -> Void) async {
    while !Task.isCancelled {
        await body()
        try? await Task.sleep(for: interval)
    }
}

/// What the menu bar item shows, as one value (AppDelegate only draws it).
struct StatusItemContent: Equatable {
    var title: String
    /// Longest realistic title for the current settings, to reserve a stable width.
    var widthTemplate: String
    /// 24h closes for the sparkline, or nil when it is off.
    var sparkline: [Double]?
}

@MainActor
final class TickerViewModel: ObservableObject {
    @Published private(set) var ticker: BTCTicker?
    @Published private(set) var coins: [CoinInfo] = CoinInfo.defaultSymbols
    @Published private(set) var selectedCoin: CoinInfo = CoinInfo.defaultSymbols[0]
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var errorMessage: String?
    @Published private(set) var connectionState: ConnectionState = .connecting
    @Published var isShowingSettings = false
    @Published private(set) var notificationStatusText = "Checking notifications..."
    @Published private(set) var primaryWindow: ChangeWindow = .h1
    @Published private(set) var secondaryWindow: ChangeWindow = .h24
    @Published private(set) var primaryChange: Decimal?
    @Published private(set) var secondaryChange: Decimal?
    /// 24h of 5-minute candles backing the popover sparkline (same data as the
    /// change baseline; reused so the chart costs no extra network).
    @Published private(set) var chartCandles: [PriceCandle] = []
    /// Candles for the full chart in the expanded view, at `chartInterval`.
    @Published private(set) var proChartCandles: [PriceCandle] = []
    @Published var chartInterval: ChartInterval {
        didSet {
            guard chartInterval != oldValue else { return }
            proChartCandles = []
            defaults.set(chartInterval.rawValue, forKey: Keys.chartInterval)
        }
    }
    /// Every market's stats, for the top-movers list (polled while it is visible).
    @Published private(set) var allMarketStats: [String: MarketStats] = [:]
    /// 24h of hourly closes per coin for the top-movers mini charts.
    @Published private(set) var sparklines: [String: [Decimal]] = [:]
    private var sparklineFetchedAt: [String: Date] = [:]
    /// Funding, open interest, etc. for the expanded details view.
    @Published private(set) var marketStats: MarketStats?
    @Published var isShowingDetails: Bool {
        didSet { defaults.set(isShowingDetails, forKey: Keys.showDetails) }
    }
    /// The user's alerts; readings are applied here and notices posted.
    @Published private(set) var alertBook: AlertBook {
        didSet { if let data = try? JSONEncoder().encode(alertBook) { defaults.set(data, forKey: Keys.alerts) } }
    }
    var alerts: [PriceAlert] { alertBook.alerts }
    @Published var showChangeInBar: Bool {
        didSet { defaults.set(showChangeInBar, forKey: Keys.showChangeInBar) }
    }
    /// Extra tickers shown after the main one in the menu bar ("ETH, SOL").
    @Published var menuBarExtras: String {
        didSet { defaults.set(menuBarExtras, forKey: Keys.menuBarExtras) }
    }
    @Published var showSparklineInBar: Bool {
        didSet { defaults.set(showSparklineInBar, forKey: Keys.showSparklineInBar) }
    }
    /// Mark prices for `menuBarExtras`, refreshed every 20s.
    @Published private(set) var extraPrices: [String: Decimal] = [:]
    /// No trade for a while although the feed says it is live.
    @Published private(set) var isFeedStale = false
    /// Public Hyperliquid address for positions (not a secret).
    @Published var walletAddress: String {
        didSet {
            defaults.set(walletAddress.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.walletAddress)
            Task { await refreshAccount() }
        }
    }
    @Published private(set) var account: HyperliquidAccount?
    @Published var positionAlerts: [PositionAlert] {
        didSet { if let data = try? JSONEncoder().encode(positionAlerts) { defaults.set(data, forKey: Keys.positionAlerts) } }
    }
    /// Starred coin IDs, in the order they were added.
    @Published private(set) var favorites: [String] {
        didSet { defaults.set(favorites, forKey: Keys.favorites) }
    }
    /// Horizontal lines on the full chart, per coin ID.
    @Published private(set) var chartLevels: [String: [ChartLevel]] {
        didSet { if let data = try? JSONEncoder().encode(chartLevels) { defaults.set(data, forKey: Keys.chartLevels) } }
    }

    func addLevel(_ price: Decimal, label: String = "", symbol: String? = nil, byAgent: Bool = false) {
        chartLevels[symbol ?? selectedCoin.id, default: []].append(ChartLevel(price: price, label: label, byAgent: byAgent))
    }

    func removeLevel(_ id: UUID) {
        for key in chartLevels.keys { chartLevels[key]?.removeAll { $0.id == id } }
    }

    func clearLevels(symbol: String? = nil, agentOnly: Bool = false) {
        chartLevels[symbol ?? selectedCoin.id]?.removeAll { !agentOnly || $0.byAgent }
    }

    /// The open position on the selected coin, if a wallet is set.
    var selectedPosition: HyperliquidAccount.Position? {
        account?.positions.first { $0.coin == selectedCoin.id }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            guard !isUpdatingLaunchAtLogin else { return }
            guard launchAtLogin != oldValue else { return }
            do {
                try loginItem.setEnabled(launchAtLogin)
            } catch {
                isUpdatingLaunchAtLogin = true
                launchAtLogin = oldValue
                isUpdatingLaunchAtLogin = false
                errorMessage = error.localizedDescription
            }
        }
    }

    /// A second coin overlaid on the full chart (see `runCompareLoop`).
    @Published private(set) var compareCandles: [PriceCandle] = []

    private let streamProvider: any TickerStreamProvider
    private let candleService: any CandleProviding
    private let catalogService: any CoinCatalogProviding
    private let statsService: any MarketStatsProviding
    private let accountService: any AccountProviding
    private let defaults: UserDefaults
    private let loginItem: LoginItem
    private let notifier: AlertNotifier
    private var streamTask: Task<Void, Never>?
    private var connectionSetupTask: Task<Void, Never>?
    private var connectionRequestVersion = 0
    private var streamFailureCount = 0
    private var catalogTask: Task<Void, Never>?
    private var isUpdatingLaunchAtLogin = false
    private var baseline = PriceBaseline()
    private var baselineCoinID: String?
    private var lastBaselineFetch: Date?
    private var lastBaselineAttempt: Date?
    private var baselineTask: Task<Void, Never>?
    private let tickSubject = PassthroughSubject<BTCTicker, Never>()
    private var cancellables = Set<AnyCancellable>()

    init(
        streamProvider: any TickerStreamProvider = HyperliquidWebSocketProvider(),
        candleService: any CandleProviding = HyperliquidCandleService(),
        catalogService: any CoinCatalogProviding = HyperliquidMetaService(),
        statsService: any MarketStatsProviding = HyperliquidMetaService(),
        accountService: any AccountProviding = HyperliquidInfo(),
        defaults: UserDefaults = .standard,
        loginItem: LoginItem = .system,
        notifier: AlertNotifier = .system
    ) {
        self.streamProvider = streamProvider
        self.candleService = candleService
        self.catalogService = catalogService
        self.statsService = statsService
        self.accountService = accountService
        self.defaults = defaults
        self.loginItem = loginItem
        self.notifier = notifier
        self.isShowingDetails = defaults.bool(forKey: Keys.showDetails)
        self.chartInterval = defaults.string(forKey: Keys.chartInterval).flatMap(ChartInterval.init(rawValue:)) ?? .h1
        self.showChangeInBar = defaults.bool(forKey: Keys.showChangeInBar)
        self.menuBarExtras = defaults.string(forKey: Keys.menuBarExtras) ?? ""
        self.showSparklineInBar = defaults.bool(forKey: Keys.showSparklineInBar)
        self.walletAddress = defaults.string(forKey: Keys.walletAddress) ?? ""
        self.favorites = defaults.stringArray(forKey: Keys.favorites) ?? []
        self.positionAlerts = defaults.data(forKey: Keys.positionAlerts)
            .flatMap { try? JSONDecoder().decode([PositionAlert].self, from: $0) } ?? []
        self.chartLevels = defaults.data(forKey: Keys.chartLevels)
            .flatMap { try? JSONDecoder().decode([String: [ChartLevel]].self, from: $0) } ?? [:]
        self.alertBook = defaults.data(forKey: Keys.alerts)
            .flatMap { try? JSONDecoder().decode(AlertBook.self, from: $0) } ?? AlertBook()
        let initialCoins = defaults.stringArray(forKey: Keys.catalog).flatMap { $0.isEmpty ? nil : $0.map(CoinInfo.hyperliquid) }
            ?? CoinInfo.defaultSymbols
        self.coins = initialCoins
        let storedID = defaults.string(forKey: Keys.selectedCoin)
        self.selectedCoin = initialCoins.first { $0.id == storedID } ?? initialCoins[0]
        self.primaryWindow = defaults.string(forKey: Keys.primaryWindow).flatMap(ChangeWindow.init(rawValue:)) ?? .h1
        self.secondaryWindow = defaults.string(forKey: Keys.secondaryWindow).flatMap(ChangeWindow.init(rawValue:)) ?? .h24
        self.launchAtLogin = loginItem.isEnabled()

        // Apply incoming ticks to UI state at most ~5x/sec (alerts still run on
        // every raw tick in the stream loop, so no threshold crossing is missed).
        tickSubject
            .throttle(for: .milliseconds(200), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] tick in
                self?.applyTick(tick)
            }
            .store(in: &cancellables)
    }

    deinit {
        streamTask?.cancel()
        baselineTask?.cancel()
    }

    var statusTitle: String {
        let extras = extraSymbols.map { id in
            " · \(displaySymbol(for: id)) " + (extraPrices[id].map { "$\(DisplayFormatters.priceString($0))" } ?? "--")
        }.joined()
        return mainStatusTitle + (isFeedStale ? " ⚠︎" : "") + extras
    }

    /// Everything the menu bar item draws, derived from current state.
    var statusItem: StatusItemContent {
        StatusItemContent(
            title: statusTitle,
            widthTemplate: (showChangeInBar ? "MMMMMM $199,999.99 +99.99%" : "MMMMMM $199,999.99")
                + " ⚠︎" + String(repeating: " · MMMM $99,999.99", count: extraSymbols.count),
            sparkline: showSparklineInBar ? chartCandles.map { NSDecimalNumber(decimal: $0.close).doubleValue } : nil)
    }

    private var mainStatusTitle: String {
        guard let ticker else { return "\(selectedCoin.symbol) --" }
        let price = "$\(DisplayFormatters.priceString(ticker.price))"
        guard showChangeInBar, let change = primaryChange else {
            return "\(ticker.symbol) \(price)"
        }
        // `DisplayFormatters.percent` already prefixes "+" for non-negative
        // values, so no manual sign is added here (that produced "++0.42%").
        return "\(ticker.symbol) \(price) \(DisplayFormatters.percentString(change))%"
    }

    /// Coin IDs from `menuBarExtras`, at most three, excluding the selected one.
    var extraSymbols: [String] {
        let names = directory
        let ids = menuBarExtras.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { names.resolve(String($0))?.id }
        var seen = Set<String>()
        return Array(ids.filter { $0 != selectedCoin.id && seen.insert($0).inserted }.prefix(3))
    }

    /// Mark prices for the extra menu-bar symbols.
    private func refreshExtraPrices() async {
        let ids = extraSymbols
        guard !ids.isEmpty, let stats = try? await statsService.allStats() else { return }
        extraPrices = Dictionary(uniqueKeysWithValues: ids.compactMap { id in stats[id].map { (id, $0.markPrice) } })
    }

    /// Trades can pause on quiet markets; 3 minutes without one while "live"
    /// is treated as a stalled socket: flag it and reconnect.
    private func checkFeedStall() {
        let stale = connectionState == .live && (lastUpdated.map { Date().timeIntervalSince($0) > 180 } ?? false)
        if stale && !isFeedStale { requestConnect() }
        if stale != isFeedStale { isFeedStale = stale }
    }

    func refreshAccount() async {
        let address = walletAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgentAppTools.isAddress(address) else {
            account = nil
            return
        }
        guard let fetched = try? await accountService.account(address: address) else { return }
        account = fetched
        if !positionAlerts.isEmpty {
            let (updated, notices) = PositionAlert.check(positionAlerts, against: fetched)
            if updated != positionAlerts { positionAlerts = updated }
            notices.forEach(notifier.post)
        }
    }

    /// The candle service, for views that fetch several coins at once (Compare).
    nonisolated var candleSource: any CandleProviding { candleService }

    func account(address: String) async throws -> HyperliquidAccount {
        try await accountService.account(address: address)
    }

    var directory: CoinDirectory { CoinDirectory(coins: coins) }

    /// Polls the overlay coin's candles at the chart's interval while the caller's task lives.
    func runCompareLoop(coinID: String) async {
        compareCandles = []
        guard !coinID.isEmpty else { return }
        let interval = chartInterval
        await repeatEvery(.seconds(60)) {
            if let candles = try? await candleService.candles(coinID: coinID, interval: interval, count: Self.proChartFetchCount),
               !Task.isCancelled, chartInterval == interval {
                compareCandles = candles
            }
        }
    }

    var feedSourceLabel: String {
        selectedCoin.dex.map { "Hyperliquid · \($0)" } ?? "Hyperliquid"
    }

    /// 24h high/low from the candles already fetched for the chart.
    var dayHigh: Decimal? { chartCandles.map(\.high).max() }
    var dayLow: Decimal? { chartCandles.map(\.low).min() }

    /// The full chart's candles with the forming candle patched by the live
    /// price, so the last bar moves between 30s refetches.
    var liveProChartCandles: [PriceCandle] {
        guard var last = proChartCandles.last, let ticker,
              ticker.id == selectedCoin.id, ticker.date <= last.closeTime else {
            return proChartCandles
        }
        last = PriceCandle(
            closeTime: last.closeTime, open: last.open,
            high: max(last.high, ticker.price), low: min(last.low, ticker.price),
            close: ticker.price, volume: last.volume
        )
        return proChartCandles.dropLast() + [last]
    }

    /// Polls full-chart candles for the selected coin and interval while the
    /// caller's task lives (driven by the chart's `.task(id:)`).
    func runProChartLoop() async {
        let coinID = selectedCoin.id
        let interval = chartInterval
        // One full history fetch, then only the latest few bars each refresh.
        var loaded: [PriceCandle]?
        while !Task.isCancelled {
            let count = loaded == nil ? Self.proChartFetchCount : 3
            if let candles = try? await candleService.candles(coinID: coinID, interval: interval, count: count),
               !Task.isCancelled, selectedCoin.id == coinID, chartInterval == interval {
                let merged = loaded.flatMap { Self.mergeCandles($0, candles, interval: interval, limit: Self.proChartFetchCount) }
                // No merge (first load, or a gap after sleep): use the response, refetch in full if it was partial.
                loaded = merged ?? (count == Self.proChartFetchCount ? candles : nil)
                if let loaded { proChartCandles = loaded }
                if merged == nil, count != Self.proChartFetchCount { continue }
            }
            try? await Task.sleep(for: Self.statsRefreshInterval)
        }
    }

    /// Appends `recent` bars to `history`, replacing bars with the same close
    /// time. Nil when `recent` doesn't connect to `history` (a gap).
    nonisolated static func mergeCandles(_ history: [PriceCandle], _ recent: [PriceCandle], interval: ChartInterval, limit: Int) -> [PriceCandle]? {
        guard let first = recent.first else { return history }
        guard let last = history.last, first.closeTime <= last.closeTime.addingTimeInterval(interval.seconds + 1) else { return nil }
        let kept = history.filter { $0.closeTime < first.closeTime }
        return Array((kept + recent).suffix(limit))
    }

    /// Polls stats for all markets while the caller's task lives (top movers).
    func runMoversLoop() async {
        await repeatEvery(Self.moversRefreshInterval) {
            if let stats = try? await statsService.allStats(), !Task.isCancelled {
                allMarketStats = stats
            }
        }
    }

    /// Fetches 24h hourly closes for `ids` that have none or are older than
    /// the refresh interval, concurrently.
    func loadSparklines(for ids: [String]) async {
        let now = Date()
        let stale = ids.filter { id in
            sparklineFetchedAt[id].map { now.timeIntervalSince($0) > Self.sparklineRefreshInterval } ?? true
        }
        guard !stale.isEmpty else { return }
        let service = candleService
        await withTaskGroup(of: (String, [Decimal]?).self) { group in
            for id in stale {
                group.addTask {
                    // 50 hourly closes: the last 24 draw sparklines; all of them feed the screener's RSI and SMA 20.
                    (id, try? await service.candles(coinID: id, interval: .h1, count: 50).map(\.close))
                }
            }
            for await (id, closes) in group {
                guard let closes, !closes.isEmpty else { continue }
                sparklines[id] = closes
                sparklineFetchedAt[id] = now
            }
        }
    }

    /// Polls market stats for the selected coin while the caller's task lives.
    /// Driven by the details view's `.task(id:)`, so it stops when the view goes
    /// away and restarts on coin change.
    func runStatsLoop() async {
        let coinID = selectedCoin.id
        await repeatEvery(Self.statsRefreshInterval) {
            if let stats = try? await statsService.stats(coin: coinID),
               !Task.isCancelled, selectedCoin.id == coinID {
                marketStats = stats
            }
        }
    }

    /// The large headline price shown in the popover, formatted as USD currency.
    var heroPriceText: String {
        guard let ticker else { return "$ —" }
        return "$\(DisplayFormatters.priceString(ticker.price))"
    }

    func start() {
        if Self.canUseUserNotifications {
            Task { [weak self] in
                await self?.refreshNotificationStatus()
            }
        } else {
            notificationStatusText = "Notifications unavailable"
        }
        requestConnect()
        refreshBaseline(force: true)
        loadCatalog()
        backgroundTasks.forEach { $0.cancel() }
        backgroundTasks = [
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                await repeatEvery(.seconds(60)) { await self?.sweepAlerts() }
            },
            Task { [weak self] in
                await repeatEvery(.seconds(20)) {
                    await self?.refreshExtraPrices()
                    self?.checkFeedStall()
                }
            },
            Task { [weak self] in await repeatEvery(.seconds(60)) { await self?.refreshAccount() } },
        ]
    }

    private var backgroundTasks: [Task<Void, Never>] = []

    /// The live stream only covers the selected symbol; every other alert is
    /// checked here once a minute against all markets' stats (and 1h RSI).
    // ponytail: 60s polling can miss a brief wick; subscribe per alerted symbol if that matters.
    private func sweepAlerts() async {
        let needed = alertBook.sweepSymbols(liveSymbol: selectedCoin.id)
        guard !needed.isEmpty, let stats = try? await statsService.allStats(), !Task.isCancelled else { return }
        var rsi: [String: Decimal] = [:]
        for (symbol, kinds) in needed where kinds.contains(.rsi) {
            if let candles = try? await candleService.candles(coinID: symbol, interval: .h1, count: 100),
               let value = Indicators.rsi(candles.map { NSDecimalNumber(decimal: $0.close).doubleValue }).last ?? nil {
                rsi[symbol] = Decimal(value)
            }
        }
        post(alertBook.sweep(stats: stats, rsi: rsi, liveSymbol: selectedCoin.id, names: directory))
    }

    private func post(_ notices: [AlertNotice]) {
        notices.forEach { notifier.post($0) }
    }

    func stop() {
        connectionRequestVersion += 1
        connectionSetupTask?.cancel()
        connectionSetupTask = nil
        streamTask?.cancel()
        streamTask = nil
        baselineTask?.cancel()
        baselineTask = nil
        backgroundTasks.forEach { $0.cancel() }
        backgroundTasks = []
        catalogTask?.cancel()
        catalogTask = nil
    }

    /// Loads the full tradeable Hyperliquid universe to populate the coin picker.
    private func loadCatalog() {
        catalogTask?.cancel()
        let service = catalogService
        catalogTask = Task { [weak self] in
            guard var names = try? await service.coins(), !names.isEmpty else { return }
            guard let self, !Task.isCancelled else { return }
            // Keep the user's pick listed (and persisted) even if it fell out of the top 50.
            if !names.contains(self.selectedCoin.id) {
                names.append(self.selectedCoin.id)
            }
            self.coins = names.map(CoinInfo.hyperliquid)
            self.defaults.set(names, forKey: Keys.catalog)
        }
    }

    func isFavorite(_ coinID: String) -> Bool { favorites.contains(coinID) }

    func toggleFavorite(_ coinID: String) {
        if let index = favorites.firstIndex(of: coinID) {
            favorites.remove(at: index)
        } else {
            favorites.append(coinID)
        }
    }

    /// Starred coins that are still listed, in starred order.
    var favoriteCoins: [CoinInfo] { favorites.compactMap { id in coins.first { $0.id == id } } }

    func selectCoin(id: String) {
        guard let coin = directory.coin(id: id) else {
            return
        }
        selectCoin(coin)
    }

    func selectCoin(_ coin: CoinInfo) {
        guard coin.id != selectedCoin.id else {
            return
        }
        selectedCoin = coin
        ticker = nil
        lastUpdated = nil
        errorMessage = nil
        primaryChange = nil
        secondaryChange = nil
        chartCandles = []
        marketStats = nil
        proChartCandles = []
        baseline = PriceBaseline()
        baselineCoinID = nil
        defaults.set(coin.id, forKey: Keys.selectedCoin)
        requestConnect()
        refreshBaseline(force: true)
    }

    func selectPrimaryWindow(_ window: ChangeWindow) {
        guard window != primaryWindow else { return }
        primaryWindow = window
        defaults.set(window.rawValue, forKey: Keys.primaryWindow)
        recomputeChanges()
    }

    func selectSecondaryWindow(_ window: ChangeWindow) {
        guard window != secondaryWindow else { return }
        secondaryWindow = window
        defaults.set(window.rawValue, forKey: Keys.secondaryWindow)
        recomputeChanges()
    }

    func refreshNow() async {
        requestConnect()
        refreshBaseline(force: true)
    }

    func copyPriceToClipboard() {
        guard ticker != nil else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(statusTitle, forType: .string)
    }

    func toggleSettings() {
        isShowingSettings.toggle()
    }

    func requestNotificationPermission() {
        guard Self.canUseUserNotifications else {
            notificationStatusText = "Notifications unavailable"
            return
        }
        notificationStatusText = "Checking notifications..."
        Task { [weak self] in
            guard let self else { return }
            let authorizationStatus = await Self.currentNotificationAuthorizationStatus()
            switch authorizationStatus {
            case .notDetermined:
                do {
                    let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                    await self.refreshNotificationStatus()
                    if granted {
                        self.sendTestNotification()
                    }
                } catch {
                    self.notificationStatusText = "Notification failed"
                    self.errorMessage = error.localizedDescription
                }
            case .denied:
                self.notificationStatusText = "Notifications blocked"
                self.openNotificationSettings()
            case .authorized, .provisional, .ephemeral:
                await self.refreshNotificationStatus()
                self.sendTestNotification()
            @unknown default:
                await self.refreshNotificationStatus()
            }
        }
    }

    func sendTestNotification() {
        guard Self.canUseUserNotifications else {
            notificationStatusText = "Notifications unavailable"
            return
        }
        notificationStatusText = "Sending test notification..."
        let content = UNMutableNotificationContent()
        content.title = "MiniC"
        content.body = "Notifications are ready."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "notification-test-\(UUID().uuidString)", content: content, trigger: nil)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await UNUserNotificationCenter.current().add(request)
                self.notificationStatusText = "Test notification sent"
            } catch {
                self.notificationStatusText = "Notification failed"
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func refreshNotificationStatus() async {
        guard Self.canUseUserNotifications else {
            notificationStatusText = "Notifications unavailable"
            return
        }
        let authorizationStatus = await Self.currentNotificationAuthorizationStatus()
        notificationStatusText = Self.notificationStatusText(for: authorizationStatus)
    }

    func openNotificationSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications"
        ]

        for rawURL in urls {
            guard let url = URL(string: rawURL) else { continue }
            if NSWorkspace.shared.open(url) {
                return
            }
        }

        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: "/System/Applications/System Settings.app"),
            configuration: NSWorkspace.OpenConfiguration()
        )
    }

    @discardableResult
    func addAlert(_ alert: PriceAlert) -> PriceAlert { alertBook.add(alert) }
    func deleteAlert(id: UUID) { alertBook.delete(id) }
    func resetAlert(id: UUID) { alertBook.reset(id) }

    private func requestConnect() {
        connectionRequestVersion += 1
        let version = connectionRequestVersion
        let symbol = selectedCoin.id
        let previousTask = connectionSetupTask
        connectionSetupTask = Task { [weak self] in
            await previousTask?.value
            guard let self else { return }
            guard !Task.isCancelled else { return }
            await self.connect(symbol: symbol, version: version)
        }
    }

    private func connect(symbol: String, version: Int) async {
        await stopCurrentStream()
        guard connectionRequestVersion == version, selectedCoin.id == symbol, !Task.isCancelled else {
            return
        }
        startStream(symbol: symbol)
    }

    private func stopCurrentStream() async {
        let previousTask = streamTask
        streamTask = nil
        previousTask?.cancel()
        if let previousTask {
            await previousTask.value
        }
    }

    /// Applies a throttled tick to UI state. Guards against a late tick from a
    /// previously-selected coin arriving after a switch.
    private func applyTick(_ tick: BTCTicker) {
        guard tick.id == selectedCoin.id else { return }
        ticker = tick
        lastUpdated = Date()
        if isFeedStale { isFeedStale = false }
        connectionState = .live
        streamFailureCount = 0
        errorMessage = nil
        recomputeChanges()
        refreshBaseline(force: false)
    }

    /// A stream end/error: pulse yellow while retrying, turn red after repeated
    /// failures so the dot distinguishes "reconnecting" from "can't connect".
    private func registerStreamInterruption() {
        streamFailureCount += 1
        connectionState = streamFailureCount >= Self.offlineThreshold ? .offline : .reconnecting
    }

    private func recomputeChanges() {
        let now = Date()
        let price = ticker?.price
        primaryChange = price.flatMap { baseline.change(window: primaryWindow, currentPrice: $0, now: now) }
        secondaryChange = price.flatMap { baseline.change(window: secondaryWindow, currentPrice: $0, now: now) }
    }

    /// Fetches the historical candle baseline for the selected coin. `force`
    /// refetches immediately; otherwise it is skipped while the cached baseline
    /// is still fresh, so it is safe to call on every tick.
    private func refreshBaseline(force: Bool) {
        let coinID = selectedCoin.id
        if !force {
            // Never cancel an in-flight fetch from the tick path (that starved
            // slow requests on busy coins), and throttle retries after failures.
            if baselineTask != nil { return }
            if let lastBaselineAttempt,
               Date().timeIntervalSince(lastBaselineAttempt) < Self.baselineRetryInterval {
                return
            }
            if baselineCoinID == coinID,
               let lastBaselineFetch,
               Date().timeIntervalSince(lastBaselineFetch) < Self.baselineRefreshInterval {
                return
            }
        }

        baselineTask?.cancel()
        lastBaselineAttempt = Date()
        let service = candleService
        baselineTask = Task { [weak self] in
            let candles = try? await service.candles(coinID: coinID)
            guard let self, !Task.isCancelled else { return }
            self.baselineTask = nil
            guard let candles, self.selectedCoin.id == coinID else { return }
            self.baseline = PriceBaseline(candles: candles)
            self.baselineCoinID = coinID
            self.lastBaselineFetch = Date()
            // Aggregate the fine 5m candles into hourly OHLC so the chart shows a
            // readable number of candlesticks (~24) instead of ~288 slivers.
            self.chartCandles = candles.bucketed(bySeconds: 3600)
            self.recomputeChanges()
        }
    }

    private func startStream(symbol: String) {
        let provider = streamProvider
        streamTask?.cancel()
        connectionState = .connecting
        streamFailureCount = 0
        errorMessage = nil
        streamTask = Task { [weak self] in
            guard let self else { return }
            var delay: Duration = .seconds(1)
            while !Task.isCancelled {
                do {
                    for try await tick in provider.streamTicker(symbol: symbol) {
                        guard self.selectedCoin.id == symbol else {
                            return
                        }
                        // Alerts run on every raw tick so no crossing is missed;
                        // UI state is updated on a throttled cadence via applyTick.
                        self.post(self.alertBook.apply(.price, value: tick.price, symbol: tick.id, names: self.directory))
                        self.tickSubject.send(tick)
                        delay = .seconds(1)
                    }
                    self.registerStreamInterruption()
                } catch is CancellationError {
                    return
                } catch {
                    guard self.selectedCoin.id == symbol else {
                        return
                    }
                    self.registerStreamInterruption()
                }
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, .seconds(60))
            }
        }
    }

    func displaySymbol(for symbolID: String) -> String { directory.displaySymbol(symbolID) }

    func formatPrice(_ price: Decimal) -> String {
        "$\(DisplayFormatters.priceString(price))"
    }

    private static func notificationStatusText(for status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return "Notifications not requested"
        case .denied:
            return "Notifications blocked"
        case .authorized:
            return "Notifications enabled"
        case .provisional:
            return "Notifications provisional"
        case .ephemeral:
            return "Notifications temporary"
        @unknown default:
            return "Notification status unknown"
        }
    }

    private nonisolated static func currentNotificationAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    /// UserDefaults keys (names kept from earlier versions so settings survive).
    private enum Keys {
        static let selectedCoin = "selectedCoinID"
        static let alerts = "priceAlerts"
        static let primaryWindow = "primaryChangeWindow"
        static let secondaryWindow = "secondaryChangeWindow"
        static let catalog = "cachedCatalog"
        static let showDetails = "showDetails"
        static let chartInterval = "proChartInterval"
        static let showChangeInBar = "showChangeInBar"
        static let menuBarExtras = "menuBarExtras"
        static let showSparklineInBar = "showSparklineInBar"
        static let walletAddress = "agent.walletAddress"
        static let chartLevels = "chartLevels"
        static let favorites = "favoriteCoins"
        static let positionAlerts = "positionAlerts"
    }
    private static let baselineRefreshInterval: TimeInterval = 5 * 60
    private static let baselineRetryInterval: TimeInterval = 15
    private static let offlineThreshold = 4
    private static let moversRefreshInterval: Duration = .seconds(60)
    private static let sparklineRefreshInterval: TimeInterval = 5 * 60
    /// 120 visible bars plus warm-up history for the slowest indicator (MACD ≈ 34).
    nonisolated static let proChartVisibleCount = 120
    /// Enough history to zoom out and pan back; Hyperliquid serves up to 5000.
    nonisolated static let proChartFetchCount = 1000
    private static let statsRefreshInterval: Duration = .seconds(30)
    private static let canUseUserNotifications = Bundle.main.bundleURL.pathExtension == "app"
}

extension TickerViewModel: AgentHost {
    func liveSnapshot() -> MarketSnapshot {
        MarketSnapshot(
            coin: selectedCoin,
            live: .init(price: ticker?.price, time: ticker?.date, feedStatus: "\(connectionState)",
                        changes: [(primaryWindow.label, primaryChange), (secondaryWindow.label, secondaryChange)],
                        dayHigh: dayHigh, dayLow: dayLow),
            stats: marketStats, candles: liveProChartCandles, interval: chartInterval, hourly: chartCandles, alerts: alerts)
    }

    func snapshot(for coinID: String) async -> MarketSnapshot {
        if coinID == selectedCoin.id, !liveProChartCandles.isEmpty { return liveSnapshot() }
        let coin = directory.coin(id: coinID) ?? .hyperliquid(coinID)
        async let stats = try? statsService.stats(coin: coin.id)
        async let candles = try? candleService.candles(coinID: coin.id, interval: .h1, count: 170)
        let hourly = await candles ?? []
        return MarketSnapshot(coin: coin, stats: await stats, candles: hourly, interval: .h1,
                              hourly: Array(hourly.suffix(24)), alerts: alerts)
    }
}
