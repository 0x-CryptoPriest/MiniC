import Foundation

protocol TickerStreamProvider: Sendable {
    func streamTicker(symbol: String) -> AsyncThrowingStream<BTCTicker, Error>
}

struct HyperliquidWebSocketProvider: TickerStreamProvider {
    private let session: URLSession
    private static let pingInterval: Duration = .seconds(30)
    private static let receiveTimeout: Duration = .seconds(45)

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Awaits the next message but fails with `staleConnection` if nothing
    /// arrives within `timeout` — the signal we use to drop a dead socket.
    private static func receive(
        _ webSocket: URLSessionWebSocketTask,
        timeout: Duration
    ) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask { try await webSocket.receive() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ExchangeFeedError.staleConnection(exchange: "Hyperliquid")
            }
            defer { group.cancelAll() }
            guard let message = try await group.next() else {
                throw CancellationError()
            }
            return message
        }
    }

    func streamTicker(symbol: String) -> AsyncThrowingStream<BTCTicker, Error> {
        AsyncThrowingStream { continuation in
            // `symbol` is the Hyperliquid coin name (e.g. "BTC", "kPEPE").
            guard let url = URL(string: "wss://api.hyperliquid.xyz/ws") else {
                continuation.finish(throwing: ExchangeFeedError.unsupportedSymbol(exchange: "Hyperliquid", symbol: symbol))
                return
            }

            let coin = CoinInfo.hyperliquid(symbol)
            let streamSymbol = symbol
            let webSocket = session.webSocketTask(with: url)
            let task = Task {
                webSocket.resume()

                // Keep the connection alive: Hyperliquid drops idle sockets.
                let heartbeat = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: Self.pingInterval)
                        guard !Task.isCancelled else { break }
                        try? await webSocket.send(.string(#"{"method":"ping"}"#))
                    }
                }

                do {
                    defer {
                        heartbeat.cancel()
                        webSocket.cancel(with: .goingAway, reason: nil)
                    }

                    try await subscribe(webSocket: webSocket, streamSymbol: streamSymbol)

                    while !Task.isCancelled {
                        // Time-bound the receive so a half-open socket (no error,
                        // no data) is detected and reconnected instead of hanging.
                        // Healthy connections always see a pong within the window.
                        let message = try await Self.receive(webSocket, timeout: Self.receiveTimeout)
                        // A malformed frame is skipped, not treated as a dead socket.
                        guard let text = message.textValue,
                              let trades = try? HyperliquidTradeDecoder.decodeTrades(from: text, expectedSymbol: streamSymbol) else {
                            continue
                        }
                        for trade in trades {
                            continuation.yield(coin.liveTicker(price: trade.price, date: trade.date, volume24: nil))
                        }
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
                webSocket.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    private func subscribe(webSocket: URLSessionWebSocketTask, streamSymbol: String) async throws {
        let payload = HyperliquidSubscribeMessage(
            method: "subscribe",
            subscription: .init(type: "trades", coin: streamSymbol)
        )
        let data = try JSONEncoder().encode(payload)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ExchangeFeedError.encodingFailed(exchange: "Hyperliquid")
        }
        try await webSocket.send(.string(text))
    }
}

enum HyperliquidTradeDecoder {
    private static let decoder = JSONDecoder()

    /// Most recent trade in a frame, or nil for non-trade frames.
    static func decodeTrade(from text: String, expectedSymbol: String) throws -> HyperliquidTrade? {
        try decodeTrades(from: text, expectedSymbol: expectedSymbol).last
    }

    /// Every trade in a frame for `expectedSymbol`, oldest first. Frames batch
    /// several trades; returning all of them lets alerts see intra-batch moves,
    /// and sorting by time makes "latest" independent of the feed's array order.
    static func decodeTrades(from text: String, expectedSymbol: String) throws -> [HyperliquidTrade] {
        let data = Data(text.utf8)
        // Decode the channel first so non-trade frames (e.g. subscription
        // acknowledgements, whose `data` is an object not an array) are skipped
        // before attempting the stricter trade decode.
        let envelope = try decoder.decode(HyperliquidEnvelope.self, from: data)
        guard envelope.channel == "trades" else {
            return []
        }

        let message = try decoder.decode(HyperliquidTradesMessage.self, from: data)
        return message.data
            .filter { $0.coin == expectedSymbol }
            .sorted { $0.time < $1.time }
            .compactMap { trade in
                Decimal(exchangeString: trade.price).map {
                    HyperliquidTrade(price: $0, date: Date(exchangeMilliseconds: Double(trade.time)))
                }
            }
    }
}

private struct HyperliquidSubscribeMessage: Encodable {
    let method: String
    let subscription: HyperliquidSubscription
}

private struct HyperliquidSubscription: Encodable {
    let type: String
    let coin: String
}

private struct HyperliquidEnvelope: Decodable {
    let channel: String?
}

private struct HyperliquidTradesMessage: Decodable {
    let channel: String
    let data: [HyperliquidTradeData]
}

private struct HyperliquidTradeData: Decodable {
    let coin: String
    let price: String
    let time: Int64

    enum CodingKeys: String, CodingKey {
        case coin
        case price = "px"
        case time
    }
}

struct HyperliquidTrade: Equatable, Sendable {
    let price: Decimal
    let date: Date
}
