import Foundation

/// Hyperliquid's public `info` endpoint: every read (markets, candles,
/// accounts) is a JSON POST here. One place for the URL, the status check
/// and the session, so tests can stub every call with one URLSession.
struct HyperliquidInfo: Sendable {
    var session: URLSession = .shared
    static let endpoint = URL(string: "https://api.hyperliquid.xyz/info")!

    func post(_ body: some Encodable) async throws -> Data {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw HyperliquidError.status(status) }
        return data
    }
}

enum HyperliquidError: LocalizedError {
    case status(Int)
    case badAccount

    var errorDescription: String? {
        switch self {
        case .status(let code): "Hyperliquid returned HTTP \(code)."
        case .badAccount: "Hyperliquid returned no account for this address."
        }
    }
}

protocol AccountProviding: Sendable {
    /// Perp account for a public wallet address (read-only).
    func account(address: String) async throws -> HyperliquidAccount
}

extension HyperliquidInfo: AccountProviding {
    func account(address: String) async throws -> HyperliquidAccount {
        let data = try await post(["type": "clearinghouseState", "user": address])
        guard let account = HyperliquidAccount.decode(data) else { throw HyperliquidError.badAccount }
        return account
    }
}

/// The app's coin list, with the one rule for turning what a person (or the
/// model) typed into a coin. Coin ids are Hyperliquid names ("BTC",
/// "xyz:NVDA"); symbols are their display form ("NVDA").
struct CoinDirectory: Sendable {
    let coins: [CoinInfo]

    /// Matches a symbol or id, ignoring case.
    func resolve(_ typed: String) -> CoinInfo? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return coins.first { $0.id.caseInsensitiveCompare(text) == .orderedSame }
            ?? coins.first { $0.symbol.caseInsensitiveCompare(text) == .orderedSame }
    }

    func coin(id: String) -> CoinInfo? { coins.first { $0.id == id } }

    func displaySymbol(_ id: String) -> String { coin(id: id)?.symbol ?? id }
}
