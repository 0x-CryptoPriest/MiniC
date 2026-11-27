import Foundation

enum DisplayFormatters {
    static let percent: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US") // match priceFormatter
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.positivePrefix = "+"
        return formatter
    }()

    private static let priceFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.usesGroupingSeparator = true
        return formatter
    }()

    /// Signed percent number (no `%` suffix), e.g. "+0.42" / "-0.18", or "—".
    static func percentString(_ value: Decimal) -> String {
        percent.string(from: NSDecimalNumber(decimal: value)) ?? "—"
    }

    private static let finePercent: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.minimumFractionDigits = 4
        formatter.maximumFractionDigits = 4
        formatter.positivePrefix = "+"
        return formatter
    }()

    /// Signed percent with 4 decimals for tiny rates (hourly funding), e.g. "+0.0013".
    static func finePercentString(_ value: Decimal) -> String {
        finePercent.string(from: NSDecimalNumber(decimal: value)) ?? "—"
    }

    /// Compact dollars for large totals, e.g. "$1.23B" / "$845.2M".
    static func compactUSD(_ value: Decimal) -> String {
        "$" + compactNumber(value)
    }

    /// Compact count, e.g. "1.23B" / "845.2M" / "950".
    static func compactNumber(_ value: Decimal) -> String {
        // ponytail: hand-rolled because FormatStyle's `.notation(.compactName)` needs macOS 15.
        let amount = (value as NSDecimalNumber).doubleValue
        let units: [(Double, String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
        guard let (scale, suffix) = units.first(where: { abs(amount) >= $0.0 }) else {
            return String(format: abs(amount) >= 10 || amount == 0 ? "%.0f" : "%.2f", amount)
        }
        let scaled = amount / scale
        let digits = abs(scaled) >= 100 ? 1 : 2
        return String(format: "%.\(digits)f", locale: Locale(identifier: "en_US"), scaled) + suffix
    }

    /// Grouped price string with magnitude-adaptive precision (no currency
    /// symbol), so sub-dollar coins (e.g. $0.0000123) don't collapse to "$0.00"
    /// while large prices keep two decimals.
    static func priceString(_ value: Decimal) -> String {
        let magnitude = abs((value as NSDecimalNumber).doubleValue)
        let maxFraction: Int
        switch magnitude {
        case 0:
            maxFraction = 2
        case 1000...:
            maxFraction = 2
        case 1...:
            // $1–$1000: keep a few decimals (e.g. $2.2241) but trim trailing zeros.
            maxFraction = 4
        default:
            // Sub-$1: enough decimals for ~5 significant figures past the leading zeros.
            let leadingZeros = max(0, Int(floor(-log10(magnitude))))
            maxFraction = min(leadingZeros + 5, 10)
        }
        priceFormatter.minimumFractionDigits = 2
        priceFormatter.maximumFractionDigits = maxFraction
        return priceFormatter.string(from: NSDecimalNumber(decimal: value)) ?? "\(value)"
    }
}
