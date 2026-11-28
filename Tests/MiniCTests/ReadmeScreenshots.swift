import AppKit
import SwiftUI
import Testing
@testable import MiniC

/// Not a test: renders README screenshots with live data. Run with SHOTS=<dir>.
@MainActor
@Test("screenshots", .enabled(if: ProcessInfo.processInfo.environment["SHOTS"] != nil))
func screenshots() async throws {
    let dir = ProcessInfo.processInfo.environment["SHOTS"]!
    let shots: [(name: String, tab: String, details: Bool, setup: (UserDefaults) -> Void)] = [
        ("compact", "markets", false, { _ in }),
        ("markets", "markets", true, { _ in }),
        ("chart", "chart", true, { d in
            d.set(true, forKey: "chart.showVolumeProfile"); d.set(true, forKey: "chart.showFVG"); d.set("Stats", forKey: "chartTab.pane")
        }),
        ("scan", "scan", true, { _ in }),
        ("news", "news", true, { _ in }),
    ]
    for shot in shots {
        let defaults = freshDefaults()
        defaults.set(shot.tab, forKey: "sidebarTab")
        defaults.set(false, forKey: "showAgent")
        defaults.set(shot.details, forKey: "showDetails")
        defaults.set(["ETH", "SOL", "HYPE"], forKey: "favoriteCoins")
        shot.setup(defaults)
        let ticker = TickerViewModel(statsService: HyperliquidMetaService(), defaults: defaults, notifier: .none)
        ticker.start()
        let news = NewsStore(defaults: defaults)
        if shot.tab == "news" {
            for feed in NewsFeed.suggestions.prefix(3) { try? await news.subscribe(feed.url.absoluteString, title: feed.title) }
        }
        let keys = MemoryKeys().store
        let tape = TradeTape(defaults: defaults, notifier: .none)
        tape.watch(["BTC"])
        let root = PopoverView(viewModel: ticker, agent: AgentViewModel(defaults: defaults, keys: keys),
                               tasks: ScheduledTaskStore(defaults: defaults), mcp: MCPManager(defaults: defaults, keys: keys),
                               memory: AgentMemoryStore(defaults: defaults), news: news, tape: tape)
            .defaultAppStorage(defaults)
            .background(Color(white: 0.925))
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(12))
        if shot.tab == "news", let first = news.items.first { news.markRead(first) }
        window.setContentSize(host.fittingSize)
        try await Task.sleep(for: .seconds(2))
        host.layoutSubtreeIfNeeded()
        let size = host.bounds.size
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/screenshot-\(shot.name).png"))
        print("SHOT \(shot.name) \(host.bounds.size) candles \(ticker.proChartCandles.count) news \(news.items.count)")
        window.orderOut(nil)
        ticker.stop()
    }
}
