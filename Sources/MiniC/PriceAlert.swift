import Foundation
import UserNotifications

struct PriceAlert: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let symbol: String
    let threshold: Decimal
    let direction: Direction
    var isTriggered: Bool
    /// What is compared with `threshold`.
    var kind: Kind = .price
    /// Re-arms once the value moves back across the level, so it fires again next time.
    var repeats = false
    /// The user's (or agent's) reason, shown in the notification.
    var note = ""

    init(
        id: UUID = UUID(),
        symbol: String,
        threshold: Decimal,
        direction: Direction,
        isTriggered: Bool = false,
        kind: Kind = .price,
        repeats: Bool = false,
        note: String = ""
    ) {
        self.id = id
        self.symbol = symbol
        self.threshold = threshold
        self.direction = direction
        self.isTriggered = isTriggered
        self.kind = kind
        self.repeats = repeats
        self.note = note
    }

    // Alerts saved before kinds existed decode as one-shot price alerts.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        symbol = try c.decode(String.self, forKey: .symbol)
        threshold = try c.decode(Decimal.self, forKey: .threshold)
        direction = try c.decode(Direction.self, forKey: .direction)
        isTriggered = try c.decodeIfPresent(Bool.self, forKey: .isTriggered) ?? false
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .price
        repeats = try c.decodeIfPresent(Bool.self, forKey: .repeats) ?? false
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    enum Direction: String, CaseIterable, Codable, Sendable {
        case above
        case below

        var label: String {
            switch self {
            case .above:
                "Above"
            case .below:
                "Below"
            }
        }
    }

    enum Kind: String, CaseIterable, Codable, Sendable {
        case price
        /// 24h change in percent (e.g. 5 = +5%).
        case dayChange
        /// Hourly funding rate in percent (e.g. 0.01 = 0.01%/h).
        case funding
        /// RSI(14) on 1h candles.
        case rsi

        var label: String {
            switch self {
            case .price: "Price"
            case .dayChange: "24h change %"
            case .funding: "Funding %/h"
            case .rsi: "RSI 1h"
            }
        }
    }

    func isMet(by value: Decimal) -> Bool {
        direction == .above ? value >= threshold : value <= threshold
    }

    /// A triggered repeating alert re-arms once the value is back past the
    /// level by a small margin, so hovering at the level doesn't spam.
    func shouldRearm(at value: Decimal) -> Bool {
        let margin = abs(threshold) * Decimal(string: "0.002")!
        return direction == .above ? value < threshold - margin : value > threshold + margin
    }

    /// Evaluates one reading: (new alert state, whether to notify).
    func evaluate(_ value: Decimal) -> (alert: PriceAlert, fire: Bool) {
        var next = self
        if !isTriggered, isMet(by: value) {
            next.isTriggered = true
            return (next, true)
        }
        if isTriggered, repeats, shouldRearm(at: value) { next.isTriggered = false }
        return (next, false)
    }
}

extension PriceAlert.Kind {
    /// How a value of this kind reads to a person.
    func format(_ value: Decimal) -> String {
        let number = NSDecimalNumber(decimal: value).doubleValue
        return switch self {
        case .price: "$\(DisplayFormatters.priceString(value))"
        case .dayChange: "\(DisplayFormatters.percentString(value))%"
        case .funding: "\(number.formatted(.number.precision(.fractionLength(4))))%/h"
        case .rsi: number.formatted(.number.precision(.fractionLength(1)))
        }
    }

    /// The reading this kind compares, from a market's stats (RSI needs candles instead).
    func reading(from stats: MarketStats) -> Decimal? {
        switch self {
        case .price: stats.markPrice
        case .dayChange: stats.dayChangePercent
        case .funding: stats.fundingPercentPerHour
        case .rsi: nil
        }
    }
}

extension MarketStats {
    /// Hourly funding in percent (the API gives a fraction).
    var fundingPercentPerHour: Decimal? { fundingRate.map { $0 * 100 } }
}

/// A notification an alert asks for.
struct AlertNotice: Equatable, Sendable {
    let alertID: UUID
    let title: String
    let body: String
}

/// The user's alerts and the rules for applying readings to them. Pure
/// value: the ticker feeds it readings and posts the notices it returns.
struct AlertBook: Codable, Equatable, Sendable {
    private(set) var alerts: [PriceAlert] = []

    init(alerts: [PriceAlert] = []) { self.alerts = alerts }

    // Persisted as a bare array (the format before this type existed).
    init(from decoder: Decoder) throws { alerts = try [PriceAlert](from: decoder) }
    func encode(to encoder: Encoder) throws { try alerts.encode(to: encoder) }

    @discardableResult
    mutating func add(_ alert: PriceAlert) -> PriceAlert {
        alerts.append(alert)
        return alert
    }

    mutating func delete(_ id: UUID) { alerts.removeAll { $0.id == id } }

    mutating func reset(_ id: UUID) {
        if let index = alerts.firstIndex(where: { $0.id == id }) { alerts[index].isTriggered = false }
    }

    func alert(matching id: String) -> PriceAlert? {
        alerts.first { $0.id.matches(shortOrFull: id) }
    }

    /// Applies one reading to every alert of that kind on that symbol.
    mutating func apply(_ kind: PriceAlert.Kind, value: Decimal, symbol: String, names: CoinDirectory) -> [AlertNotice] {
        var notices: [AlertNotice] = []
        for index in alerts.indices where alerts[index].symbol == symbol && alerts[index].kind == kind {
            let (next, fire) = alerts[index].evaluate(value)
            alerts[index] = next
            if fire { notices.append(Self.notice(for: next, value: value, names: names)) }
        }
        return notices
    }

    /// Symbols whose alerts the periodic sweep must check. Price alerts on
    /// `liveSymbol` are left to the live trade stream.
    func sweepSymbols(liveSymbol: String) -> [String: Set<PriceAlert.Kind>] {
        alerts.filter { $0.kind != .price || $0.symbol != liveSymbol }
            .reduce(into: [:]) { $0[$1.symbol, default: []].insert($1.kind) }
    }

    /// Checks every non-live alert against a stats snapshot plus RSI readings.
    mutating func sweep(stats: [String: MarketStats], rsi: [String: Decimal], liveSymbol: String, names: CoinDirectory) -> [AlertNotice] {
        var notices: [AlertNotice] = []
        for (symbol, kinds) in sweepSymbols(liveSymbol: liveSymbol) {
            for kind in kinds {
                let value = kind == .rsi ? rsi[symbol] : stats[symbol].flatMap(kind.reading(from:))
                if let value { notices += apply(kind, value: value, symbol: symbol, names: names) }
            }
        }
        return notices
    }

    static func notice(for alert: PriceAlert, value: Decimal, names: CoinDirectory) -> AlertNotice {
        let symbol = names.displaySymbol(alert.symbol)
        let what = alert.kind == .price ? "" : "\(alert.kind.label) "
        return AlertNotice(
            alertID: alert.id,
            title: "\(symbol) Alert",
            body: "\(symbol) \(what)is \(alert.direction.label.lowercased()) \(alert.kind.format(alert.threshold)); now \(alert.kind.format(value))"
                + (alert.note.isEmpty ? "" : "\n\(alert.note)"))
    }
}

/// Delivers notices; the system notification center in the app, nothing in tests
/// or when running as a bare binary (where the center traps).
struct AlertNotifier: Sendable {
    var post: @MainActor @Sendable (AlertNotice) -> Void

    static let none = AlertNotifier { _ in }
    static let system = AlertNotifier { notice in
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        // Unique per firing so a repeating alert shows each time.
        let id = "\(notice.alertID.uuidString)-\(Date().timeIntervalSince1970)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

extension UUID {
    /// First 8 hex characters, lowercased: how the agent refers to alerts and notes.
    var shortID: String { String(uuidString.prefix(8)).lowercased() }

    /// True for this id's short form or full uuid string, ignoring case.
    func matches(shortOrFull text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !text.isEmpty && (shortID == text || uuidString.lowercased() == text)
    }
}
