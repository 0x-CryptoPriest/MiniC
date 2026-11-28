import Foundation

/// Live public trades for the selected coin and favorites over one websocket:
/// the recent-trades list, and the big-trades list with optional notifications.
@MainActor
final class TradeTape: ObservableObject {
    /// Newest first, per coin ID.
    @Published private(set) var recent: [String: [MarketTrade]] = [:]
    /// Trades at or above the threshold across watched coins, newest first.
    @Published private(set) var bigTrades: [MarketTrade] = []
    @Published private(set) var watched: [String] = []
    @Published var threshold: Double { didSet { defaults.set(threshold, forKey: Keys.threshold) } }
    @Published var notifies: Bool { didSet { defaults.set(notifies, forKey: Keys.notifies) } }

    private let defaults: UserDefaults
    private let notifier: AlertNotifier
    private let session: URLSession
    private var connection: Task<Void, Never>?
    private var lastNotified: [String: Date] = [:]

    private enum Keys {
        static let threshold = "bigTrades.threshold"
        static let notifies = "bigTrades.notify"
    }

    static let recentLimit = 80
    static let bigLimit = 150
    /// At most one big-trade notification per coin in this window.
    static let notifyCooldown: TimeInterval = 60

    init(defaults: UserDefaults = .standard, notifier: AlertNotifier = .system, session: URLSession = .shared) {
        self.defaults = defaults
        self.notifier = notifier
        self.session = session
        threshold = defaults.object(forKey: Keys.threshold) as? Double ?? 1_000_000
        notifies = defaults.bool(forKey: Keys.notifies)
    }

    /// Resubscribes when the set changes. Hyperliquid allows many subscriptions on one socket.
    func watch(_ coinIDs: [String]) {
        let ids = Array(NSOrderedSet(array: coinIDs).array as? [String] ?? coinIDs).prefix(25).map { $0 }
        guard ids != watched else { return }
        watched = ids
        connect()
    }

    /// Drops the socket and opens a fresh one (after wake or when the network returns).
    func reconnect() { connect() }

    private func connect() {
        let ids = watched
        connection?.cancel()
        guard !ids.isEmpty else { return }
        connection = Task { [weak self] in
            while !Task.isCancelled {
                await self?.run(ids)
                try? await Task.sleep(for: .seconds(3)) // reconnect backoff
            }
        }
    }

    private func run(_ ids: [String]) async {
        let socket = session.webSocketTask(with: URL(string: "wss://api.hyperliquid.xyz/ws")!)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        let ping = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                try? await socket.send(.string(#"{"method":"ping"}"#))
            }
        }
        defer { ping.cancel() }
        do {
            for id in ids {
                let coin = String(data: try JSONEncoder().encode(id), encoding: .utf8)!
                try await socket.send(.string(#"{"method":"subscribe","subscription":{"type":"trades","coin":"# + coin + "}}"))
            }
            while !Task.isCancelled {
                // Time-bound: a half-open socket (common after sleep) never errors, it just goes quiet.
                // The 30s ping gets a pong, so a healthy socket always delivers within the window.
                guard case .string(let text) = try await Self.receive(socket, timeout: Self.receiveTimeout),
                      let trades = MarketTrade.decodeFrame(text) else { continue }
                ingest(trades)
            }
        } catch {}
    }

    static let receiveTimeout: Duration = .seconds(45)

    private static func receive(_ socket: URLSessionWebSocketTask, timeout: Duration) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask { try await socket.receive() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let message = try await group.next() else { throw CancellationError() }
            return message
        }
    }

    func ingest(_ trades: [MarketTrade]) {
        for trade in trades.sorted(by: { $0.time < $1.time }) {
            var list = recent[trade.coin] ?? []
            guard !list.contains(where: { $0.id == trade.id }) else { continue }
            list.insert(trade, at: 0)
            recent[trade.coin] = Array(list.prefix(Self.recentLimit))
            guard trade.notional >= threshold else { continue }
            bigTrades.insert(trade, at: 0)
            if bigTrades.count > Self.bigLimit { bigTrades.removeLast() }
            if notifies, Date().timeIntervalSince(lastNotified[trade.coin] ?? .distantPast) > Self.notifyCooldown {
                lastNotified[trade.coin] = Date()
                notifier.post(AlertNotice(alertID: UUID(), title: "\(trade.coin) big \(trade.isBuy ? "buy" : "sell")",
                                          body: "\(DisplayFormatters.compactUSD(Decimal(trade.notional))) at \(DisplayFormatters.priceString(Decimal(trade.price)))"))
            }
        }
    }

    /// Fills the list before the socket delivers, from the REST snapshot.
    func seed(_ coinID: String, info: HyperliquidInfo = HyperliquidInfo()) async {
        guard (recent[coinID] ?? []).isEmpty, let trades = try? await info.recentTrades(coin: coinID) else { return }
        let fresh = trades.filter { t in !(recent[coinID] ?? []).contains { $0.id == t.id } }
        recent[coinID] = Array(((recent[coinID] ?? []) + fresh).sorted { $0.time > $1.time }.prefix(Self.recentLimit))
    }
}
