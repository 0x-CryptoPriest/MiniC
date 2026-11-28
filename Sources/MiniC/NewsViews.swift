import SwiftUI

/// The expanded view's sections, picked from the vertical tab strip.
enum SidebarTab: String, CaseIterable {
    case markets, chart, scan, wallet, news, agent

    var label: String {
        switch self { case .markets: "Markets"; case .chart: "Chart"; case .scan: "Scan"; case .wallet: "Wallet"; case .news: "News"; case .agent: "AI" }
    }
    var icon: String {
        switch self {
        case .markets: "square.grid.2x2"; case .chart: "chart.xyaxis.line"; case .scan: "line.3.horizontal.decrease.circle"
        case .wallet: "wallet.bifold"; case .news: "newspaper"; case .agent: "sparkles"
        }
    }
    var help: String {
        switch self {
        case .markets: "Prices, movers, chart and the agent"
        case .chart: "A large chart with indicators, order book, trades and funding"
        case .scan: "Screener, funding table, favorites comparison and big trades"
        case .wallet: "Your wallet's PnL, trade history and alerts (read-only)"
        case .news: "News from your RSS subscriptions"
        case .agent: "Chat history, memory and agent settings"
        }
    }
}

/// Vertical tabs on the far left of the expanded view.
struct SidebarTabStrip: View {
    @Binding var selection: SidebarTab
    let unread: Int

    static let width: CGFloat = 54

    var body: some View {
        VStack(spacing: 6) {
            ForEach(SidebarTab.allCases, id: \.self) { tab in
                Button { selection = tab } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 16, weight: .medium))
                            .frame(height: 20)
                            .overlay(alignment: .topTrailing) {
                                if tab == .news, unread > 0 {
                                    Text(unread > 99 ? "99+" : "\(unread)")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 3)
                                        .padding(.vertical, 1)
                                        .background(CryptoMinbarDesign.accent, in: Capsule())
                                        .offset(x: 10, y: -6)
                                }
                            }
                        Text(tab.label)
                            .font(.system(size: 9, weight: .medium))
                    }
                    .frame(width: Self.width - 10, height: 46)
                    .foregroundStyle(selection == tab ? CryptoMinbarDesign.accent : .secondary)
                    .background(selection == tab ? CryptoMinbarDesign.accent.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.help)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .cardSurface()
    }
}

// MARK: Articles

/// Left column in the News tab: the feed picker, then articles, newest first.
struct NewsArticlesCard: View {
    @ObservedObject var news: NewsStore
    @ObservedObject var viewModel: TickerViewModel
    @Binding var selectedFeed: UUID?
    @Binding var selectedArticle: String?
    @AppStorage("news.onlySelectedCoin") private var onlySelectedCoin = false
    @State private var query = ""
    @State private var showsAddField = false
    @State private var urlText = ""
    @State private var isAdding = false
    @State private var addError: String?

    private func unread(_ feedID: UUID?) -> Int {
        news.items.filter { (feedID == nil || $0.feedID == feedID) && !news.readIDs.contains($0.id) }.count
    }

    private var shown: [NewsItem] {
        let coin = viewModel.selectedCoin
        let q = query.trimmed.lowercased()
        return news.items.filter { item in
            (selectedFeed == nil || item.feedID == selectedFeed)
                && (!onlySelectedCoin || item.mentions(coin))
                && (q.isEmpty || item.title.lowercased().contains(q) || item.summary.lowercased().contains(q))
        }
    }

    var body: some View {
        let shown = shown
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                feedMenu
                Spacer()
                Button { showsAddField.toggle() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("Subscribe to a feed")
                Button { news.markAllRead(shown) } label: { Image(systemName: "checkmark.circle") }
                    .buttonStyle(.borderless)
                    .help("Mark these as read")
                    .disabled(shown.allSatisfy { news.readIDs.contains($0.id) })
                Button { Task { await news.refresh() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(news.isRefreshing ? 360 : 0))
                        .animation(news.isRefreshing ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                                   value: news.isRefreshing)
                }
                .buttonStyle(.borderless)
                .help(news.lastRefresh.map { "Updated \($0.formatted(.relative(presentation: .named)))" } ?? "Refresh")
                .disabled(news.feeds.isEmpty)
            }

            if showsAddField { addField }

            HStack(spacing: 6) {
                TextField("Search headlines", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                Toggle("Only \(viewModel.selectedCoin.symbol)", isOn: $onlySelectedCoin)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Show only articles that mention \(viewModel.selectedCoin.name)")
            }

            if news.feeds.isEmpty {
                emptyState
            } else if shown.isEmpty {
                if news.isRefreshing && news.items.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(0..<6, id: \.self) { _ in SkeletonBar(height: 38) }
                    }
                } else {
                    Text(onlySelectedCoin ? "No recent articles mention \(viewModel.selectedCoin.symbol)." : "No articles.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(shown) { item in row(item) }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(CryptoMinbarDesign.contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
        .task { await news.runRefreshLoop() }
    }

    /// Picks the feed to show; also unsubscribes and offers suggested feeds.
    private var feedMenu: some View {
        let suggestions = NewsFeed.suggestions.filter { s in !news.feeds.contains { $0.url == s.url } }
        return Menu {
            Button("All news\(badge(unread(nil)))") { selectedFeed = nil }
            ForEach(news.feeds) { feed in
                Button("\(news.errors[feed.id] == nil ? "" : "⚠︎ ")\(feed.title)\(badge(unread(feed.id)))") { selectedFeed = feed.id }
            }
            if let id = selectedFeed, let feed = news.feed(id) {
                Divider()
                Button("Copy feed address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(feed.url.absoluteString, forType: .string)
                }
                Button("Unsubscribe from \(feed.title)", role: .destructive) {
                    selectedFeed = nil
                    news.unsubscribe(id)
                }
            }
            if !suggestions.isEmpty {
                Divider()
                Menu("Suggested feeds") {
                    ForEach(suggestions) { feed in
                        Button(feed.title) { add(feed.url.absoluteString, title: feed.title) }
                    }
                }
            }
        } label: {
            Label(selectedFeed.flatMap { news.feed($0)?.title } ?? "All news", systemImage: "dot.radiowaves.up.forward")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 150, alignment: .leading) // capped: a long feed title would widen the column
        .help("Choose a feed")
    }

    private func badge(_ count: Int) -> String { count > 0 ? "  (\(count))" : "" }

    private var addField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField("Feed URL (RSS or Atom)", text: $urlText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit { add(urlText) }
                if isAdding {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Add") { add(urlText) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(urlText.trimmed.isEmpty)
                }
            }
            if let addError {
                Text(addError)
                    .font(.caption2)
                    .foregroundStyle(CryptoMinbarDesign.negative)
            }
        }
    }

    private func add(_ text: String, title: String? = nil) {
        guard !text.trimmed.isEmpty, !isAdding else { return }
        isAdding = true
        addError = nil
        Task {
            do {
                try await news.subscribe(text, title: title)
                urlText = ""
                showsAddField = false
                selectedFeed = news.feeds.last?.id
            } catch {
                addError = error.localizedDescription
            }
            isAdding = false
        }
    }

    private func row(_ item: NewsItem) -> some View {
        let read = news.readIDs.contains(item.id)
        let selected = selectedArticle == item.id
        return Button {
            selectedArticle = item.id
            news.markRead(item)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(read ? Color.clear : CryptoMinbarDesign.accent)
                    .frame(width: 6, height: 6)
                    .padding(.top, 6)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.callout.weight(read ? .regular : .semibold))
                        .foregroundStyle(read ? .secondary : .primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text([news.feed(item.feedID)?.title, item.date.map { $0.formatted(.relative(presentation: .named)) }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(selected ? CryptoMinbarDesign.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "newspaper")
                .font(.largeTitle)
                .foregroundStyle(CryptoMinbarDesign.accent.opacity(0.6))
            Text("Subscribe to RSS or Atom feeds to follow the news here.")
                .font(.callout)
                .multilineTextAlignment(.center)
            Text("Start with one of these, or add any feed address with +.")
                .font(.caption)
                .foregroundStyle(.secondary)
            FlowButtons(feeds: NewsFeed.suggestions) { feed in
                Task { try? await news.subscribe(feed.url.absoluteString, title: feed.title) }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Suggested feeds as a wrapping row of buttons.
private struct FlowButtons: View {
    let feeds: [NewsFeed]
    let add: (NewsFeed) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], spacing: 6) {
            ForEach(feeds) { feed in
                Button("+ \(feed.title)") { add(feed) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }
}

// MARK: Reader

/// Center of the News tab: the selected article, with links out.
struct NewsReaderCard: View {
    @ObservedObject var news: NewsStore
    let articleID: String?
    let askAgent: (NewsItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let item = articleID.flatMap({ id in news.items.first { $0.id == id } }) {
                Text([news.feed(item.feedID)?.title, item.date.map { $0.formatted(date: .abbreviated, time: .shortened) }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(item.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(item.summary.isEmpty ? "This feed gives no summary. Open the article to read it." : item.summary)
                        .font(.callout)
                        .foregroundStyle(item.summary.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
                HStack {
                    if let link = item.link {
                        Button("Open article", systemImage: "safari") { NSWorkspace.shared.open(link) }
                    }
                    Spacer()
                    Button("Ask the agent", systemImage: "sparkles") { askAgent(item) }
                        .buttonStyle(.borderedProminent)
                        .help("Ask the agent what this means for the selected market")
                }
                .controlSize(.small)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "text.page")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                    Text("Select an article to read its summary.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }
}
