import SwiftUI

enum CryptoMinbarDesign {
    static let panelWidth: CGFloat = 320
    static let expandedPanelWidth: CGFloat = 600
    static let moversPanelWidth: CGFloat = 290
    static let agentPanelWidth: CGFloat = 340
    static let settingsPanelWidth: CGFloat = 380
    /// Chart width while the agent column is open, so four columns fit a ~1500pt screen.
    static let compactChartWidth: CGFloat = 480
    /// Narrowest the chart gets on small screens before the movers column hides.
    static let minChartWidth: CGFloat = 420
    static let sectionSpacing: CGFloat = 10
    static let contentPadding: CGFloat = 14
    static let cardCornerRadius: CGFloat = 12
    static let compactCornerRadius: CGFloat = 10

    static let positive = Color.green
    static let negative = Color.red
    static let accent = Color.accentColor
}

extension View {
    /// The standard card surface used by the popover sections.
    func cardSurface(cornerRadius: CGFloat = CryptoMinbarDesign.cardCornerRadius) -> some View {
        background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: cornerRadius))
    }
}
