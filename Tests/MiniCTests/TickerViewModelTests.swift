import Foundation
import Testing
@testable import MiniC

@Suite("Ticker view model")
struct TickerViewModelTests {
    @MainActor
    @Test("starts with the selected symbol placeholder before websocket tick")
    func startsWithSelectedSymbolPlaceholder() {
        let viewModel = makeTicker(streamProvider: MockTickerStreamProvider(), candleService: StubCandleService(), catalogService: StubCatalogService())

        #expect(viewModel.statusTitle == "BTC --")
    }

    @MainActor
    @Test("favorites keep their order, toggle off, and persist")
    func favorites() {
        let defaults = freshDefaults()
        let viewModel = makeTicker(defaults: defaults)
        let ids = CoinInfo.defaultSymbols.map(\.id)
        viewModel.toggleFavorite(ids[1])
        viewModel.toggleFavorite(ids[0])
        viewModel.toggleFavorite("NOT-LISTED")
        #expect(viewModel.favoriteCoins.map(\.id) == [ids[1], ids[0]])   // unlisted IDs are skipped
        viewModel.toggleFavorite(ids[1])
        #expect(!viewModel.isFavorite(ids[1]))
        #expect(makeTicker(defaults: defaults).favorites == [ids[0], "NOT-LISTED"])
    }

    @MainActor
    @Test("defaults to BTC on Hyperliquid")
    func defaultsToBtcUsdt() {
        let viewModel = makeTicker(streamProvider: MockTickerStreamProvider(), candleService: StubCandleService(), catalogService: StubCatalogService())

        #expect(viewModel.selectedCoin.id == "BTC")
        #expect(viewModel.coins == CoinInfo.defaultSymbols)
        #expect(viewModel.feedSourceLabel == "Hyperliquid")
    }

    @MainActor
    @Test("connects to the public feed without any credentials")
    func connectsWithoutCredentials() async {
        let provider = RecordingTickerStreamProvider()
        let viewModel = makeTicker(streamProvider: provider, candleService: StubCandleService(), catalogService: StubCatalogService())

        viewModel.start()

        #expect(await waitUntil { provider.snapshot.startedSymbols == ["BTC"] })
    }

    @MainActor
    @Test("switches websocket subscriptions one at a time")
    func switchesWebSocketSubscriptionsOneAtATime() async {
        let provider = RecordingTickerStreamProvider()
        let viewModel = makeTicker(streamProvider: provider, candleService: StubCandleService(), catalogService: StubCatalogService())

        viewModel.start()
        #expect(await waitUntil { provider.snapshot.startedSymbols == ["BTC"] })

        viewModel.selectCoin(CoinInfo.hyperliquid("ETH"))
        #expect(await waitUntil { provider.snapshot.startedSymbols == ["BTC", "ETH"] })
        #expect(provider.snapshot.maxActiveStreams == 1)
        #expect(provider.snapshot.terminatedSymbols == ["BTC"])
    }

    @MainActor
    @Test("computes the change from the historical baseline, not from zero")
    func computesChangeFromBaseline() async {
        let provider = RecordingTickerStreamProvider() // yields price 100
        let now = Date()
        let candles = [
            PriceCandle(closeTime: now.addingTimeInterval(-3600), close: 80), // 1h ago
            PriceCandle(closeTime: now.addingTimeInterval(-300), close: 95)    // 5m ago
        ]
        let viewModel = makeTicker(
            streamProvider: provider,
            candleService: StubCandleService(candles),
            catalogService: StubCatalogService()
        )

        viewModel.start() // primaryWindow defaults to 1h → reference close 80

        #expect(await waitUntil { viewModel.primaryChange != nil })
        #expect(viewModel.primaryChange == 25) // (100 - 80) / 80 * 100
    }
}

struct StubCandleService: CandleProviding {
    let candles: [PriceCandle]

    init(_ candles: [PriceCandle] = []) {
        self.candles = candles
    }

    func candles(coinID: String) async throws -> [PriceCandle] {
        candles
    }
}

struct StubCatalogService: CoinCatalogProviding {
    let names: [String]

    init(_ names: [String] = []) {
        self.names = names
    }

    func coins() async throws -> [String] {
        names
    }
}

/// A ticker with its own empty settings and no live network: tests never
/// share state with each other or with the installed app.
@MainActor
func makeTicker(
    streamProvider: any TickerStreamProvider = MockTickerStreamProvider(),
    candleService: any CandleProviding = StubCandleService(),
    catalogService: any CoinCatalogProviding = StubCatalogService(),
    statsService: any MarketStatsProviding = StubStatsService(),
    defaults: UserDefaults = freshDefaults(),
    notifier: AlertNotifier = .none
) -> TickerViewModel {
    TickerViewModel(streamProvider: streamProvider, candleService: candleService, catalogService: catalogService,
                    statsService: statsService, accountService: StubAccountService(), defaults: defaults,
                    loginItem: .off, notifier: notifier)
}

/// An empty, uniquely named UserDefaults suite.
func freshDefaults() -> UserDefaults {
    let name = "MiniCTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

struct StubStatsService: MarketStatsProviding {
    var all: [String: MarketStats] = [:]
    func stats(coin: String) async throws -> MarketStats? { all[coin] }
    func allStats() async throws -> [String: MarketStats] { all }
}

struct StubAccountService: AccountProviding {
    func account(address: String) async throws -> HyperliquidAccount {
        HyperliquidAccount(accountValue: 0, marginUsed: 0, withdrawable: 0, positions: [])
    }
}

struct MockTickerStreamProvider: TickerStreamProvider {
    func streamTicker(symbol: String) -> AsyncThrowingStream<BTCTicker, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(BTCTicker(
                id: symbol,
                symbol: "BTC/USDT",
                name: "Bitcoin/Tether",
                nameid: "bitcoin-tether",
                rank: 1,
                date: Date(),
                price: 100,
                volume24: nil
            ))
            continuation.finish()
        }
    }
}

final class RecordingTickerStreamProvider: TickerStreamProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var activeStreams = 0
    private var maxActiveStreams = 0
    private(set) var startedSymbols: [String] = []
    private(set) var terminatedSymbols: [String] = []

    var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            activeStreams: activeStreams,
            maxActiveStreams: maxActiveStreams,
            startedSymbols: startedSymbols,
            terminatedSymbols: terminatedSymbols
        )
    }

    func streamTicker(symbol: String) -> AsyncThrowingStream<BTCTicker, Error> {
        lock.lock()
        activeStreams += 1
        maxActiveStreams = max(maxActiveStreams, activeStreams)
        startedSymbols.append(symbol)
        lock.unlock()

        return AsyncThrowingStream { continuation in
            continuation.yield(BTCTicker(
                id: symbol,
                symbol: symbol,
                name: symbol,
                nameid: symbol.lowercased(),
                rank: 1,
                date: Date(),
                price: 100,
                volume24: nil
            ))

            continuation.onTermination = { @Sendable _ in
                Thread.sleep(forTimeInterval: 0.1)
                self.lock.lock()
                self.activeStreams -= 1
                self.terminatedSymbols.append(symbol)
                self.lock.unlock()
            }
        }
    }

    struct Snapshot: Sendable {
        let activeStreams: Int
        let maxActiveStreams: Int
        let startedSymbols: [String]
        let terminatedSymbols: [String]
    }
}

@MainActor
func waitUntil(
    timeoutNanoseconds: UInt64 = 2_000_000_000,
    condition: @escaping () -> Bool
) async -> Bool {
    let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
    while DispatchTime.now().uptimeNanoseconds < deadline {
        if condition() {
            return true
        }
        await Task.yield()
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}
