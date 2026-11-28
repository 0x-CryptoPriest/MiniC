import Foundation

/// A subscribed RSS or Atom feed.
struct NewsFeed: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var url: URL

    /// Free crypto and markets feeds offered from the Add menu.
    static let suggestions: [NewsFeed] = [
        NewsFeed(title: "CoinDesk", url: URL(string: "https://www.coindesk.com/arc/outboundfeeds/rss/")!),
        NewsFeed(title: "Cointelegraph", url: URL(string: "https://cointelegraph.com/rss")!),
        NewsFeed(title: "Decrypt", url: URL(string: "https://decrypt.co/feed")!),
        NewsFeed(title: "Bitcoin Magazine", url: URL(string: "https://bitcoinmagazine.com/.rss/full/")!),
        NewsFeed(title: "The Defiant", url: URL(string: "https://thedefiant.io/feed")!),
        NewsFeed(title: "CNBC Markets", url: URL(string: "https://www.cnbc.com/id/10000664/device/rss/rss.html")!),
    ]
}

/// One article from a feed.
struct NewsItem: Identifiable, Equatable, Sendable {
    /// The entry's guid/id, else its link: stable across refreshes.
    let id: String
    let feedID: UUID
    let title: String
    let link: URL?
    let date: Date?
    /// Plain text (HTML stripped).
    let summary: String

    /// Names articles use for coins whose Hyperliquid name is only the ticker.
    static let aliases: [String: [String]] = [
        "BTC": ["bitcoin"], "ETH": ["ethereum", "ether"], "SOL": ["solana"], "XRP": ["ripple"],
        "DOGE": ["dogecoin"], "ADA": ["cardano"], "AVAX": ["avalanche"], "LINK": ["chainlink"],
        "DOT": ["polkadot"], "LTC": ["litecoin"], "BNB": ["binance coin"], "HYPE": ["hyperliquid"],
        "SUI": ["sui network"], "TRX": ["tron"], "TON": ["toncoin"], "kPEPE": ["pepe"],
    ]

    /// Mentions a coin by symbol, name or common alias (whole word, any case).
    func mentions(_ coin: CoinInfo) -> Bool {
        let haystack = " " + (title + " " + summary).lowercased() + " "
        return ([coin.symbol, coin.name] + (Self.aliases[coin.id] ?? [])).contains { needle in
            haystack.range(of: "[^a-z0-9]\(NSRegularExpression.escapedPattern(for: needle.lowercased()))[^a-z0-9]",
                           options: .regularExpression) != nil
        }
    }
}

/// Parses RSS 2.0, RSS 1.0 (RDF) and Atom into a title and items.
final class FeedParser: NSObject, XMLParserDelegate {
    struct Entry { var id = "", title = "", link = "", date = "", summary = "" }

    private(set) var feedTitle = ""
    private(set) var entries: [Entry] = []
    private var current: Entry?
    private var text = ""
    private var isFeed = false

    /// Nil when the data isn't a feed (e.g. an HTML page).
    static func parse(_ data: Data) -> (title: String, entries: [Entry])? {
        let delegate = FeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() || !delegate.entries.isEmpty, delegate.isFeed else { return nil }
        return (delegate.feedTitle.trimmed, delegate.entries)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        let name = name.lowercased()
        text = ""
        switch name {
        case "rss", "feed", "rdf:rdf", "rdf": isFeed = true
        case "item", "entry": current = Entry()
        case "link" where current != nil:
            // Atom: <link href="…" rel="alternate"/>; keep the first alternate.
            if let href = attributes["href"], current?.link.isEmpty == true,
               attributes["rel"].map({ $0 == "alternate" }) ?? true {
                current?.link = href
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        text += String(decoding: block, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let name = name.lowercased(), value = text.trimmed
        defer { text = "" }
        guard current != nil else {
            if name == "title", feedTitle.isEmpty { feedTitle = value }
            return
        }
        switch name {
        case "item", "entry":
            if let entry = current { entries.append(entry) }
            current = nil
        case "title": current?.title = value
        case "link": if current?.link.isEmpty == true, !value.isEmpty { current?.link = value }
        case "guid", "id": current?.id = value
        case "pubdate", "published", "updated", "dc:date":
            if current?.date.isEmpty == true { current?.date = value }
        case "description", "summary", "content", "content:encoded":
            // Prefer the short summary; take full content only when nothing else exists.
            if current?.summary.isEmpty == true || name == "description" || name == "summary" { current?.summary = value }
        default: break
        }
    }

    /// RFC 822 (RSS) or ISO 8601 (Atom).
    static func date(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// Tags removed, common entities decoded, whitespace collapsed.
    static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, char) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'",
                               "&nbsp;": " ", "&#8217;": "’", "&#8216;": "‘", "&#8220;": "“", "&#8221;": "”", "&#8211;": "–", "&#8212;": "—"] {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        return text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmed
    }

    static func items(_ entries: [Entry], feedID: UUID) -> [NewsItem] {
        entries.compactMap { entry in
            let title = plainText(entry.title)
            guard !title.isEmpty else { return nil }
            let link = URL(string: entry.link.trimmed)
            return NewsItem(id: entry.id.isEmpty ? (entry.link.isEmpty ? title : entry.link) : entry.id,
                            feedID: feedID, title: title, link: link, date: date(entry.date),
                            summary: String(plainText(entry.summary).prefix(1200)))
        }
    }
}

/// Subscriptions, their latest articles, and what has been read.
@MainActor
final class NewsStore: ObservableObject {
    @Published private(set) var feeds: [NewsFeed] { didSet { saveFeeds() } }
    @Published private(set) var items: [NewsItem] = []
    static let readLimit = 2000
    @Published private(set) var readIDs: Set<String> { didSet { saveRead() } }
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?

    private let defaults: UserDefaults
    private let fetch: @Sendable (URL) async throws -> Data
    private static let feedsKey = "news.feeds"
    private static let readKey = "news.read"
    static let refreshInterval: Duration = .seconds(15 * 60)

    init(defaults: UserDefaults = .standard,
         fetch: @escaping @Sendable (URL) async throws -> Data = NewsStore.download) {
        self.defaults = defaults
        self.fetch = fetch
        feeds = defaults.data(forKey: Self.feedsKey).flatMap { try? JSONDecoder().decode([NewsFeed].self, from: $0) } ?? []
        readIDs = Set(defaults.stringArray(forKey: Self.readKey) ?? [])
    }

    nonisolated static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/rss+xml, application/atom+xml, application/xml, text/xml", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }
        return data
    }

    /// Checks the URL is a feed, then subscribes (title from the feed unless given).
    func subscribe(_ urlText: String, title: String? = nil) async throws {
        var text = urlText.trimmed
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { throw NewsError.badURL }
        guard !feeds.contains(where: { $0.url == url }) else { throw NewsError.duplicate }
        guard let parsed = FeedParser.parse(try await fetch(url)) else { throw NewsError.notAFeed }
        let feed = NewsFeed(title: title ?? (parsed.title.isEmpty ? url.host() ?? text : parsed.title), url: url)
        feeds.append(feed)
        merge(FeedParser.items(parsed.entries, feedID: feed.id), for: feed.id)
    }

    func unsubscribe(_ id: UUID) {
        feeds.removeAll { $0.id == id }
        items.removeAll { $0.feedID == id }
        errors[id] = nil
    }

    func rename(_ id: UUID, to title: String) {
        guard let index = feeds.firstIndex(where: { $0.id == id }), !title.trimmed.isEmpty else { return }
        feeds[index].title = title.trimmed
    }

    func feed(_ id: UUID) -> NewsFeed? { feeds.first { $0.id == id } }

    /// Refetches every feed concurrently; a failing feed keeps its old items.
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let fetch = fetch
        await withTaskGroup(of: (UUID, Result<Data, Error>).self) { group in
            for feed in feeds {
                group.addTask {
                    do { return (feed.id, .success(try await fetch(feed.url))) } catch { return (feed.id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                switch result {
                case .success(let data):
                    if let parsed = FeedParser.parse(data) {
                        merge(FeedParser.items(parsed.entries, feedID: id), for: id)
                        errors[id] = nil
                    } else {
                        errors[id] = NewsError.notAFeed.localizedDescription
                    }
                case .failure(let error):
                    errors[id] = error.localizedDescription
                }
            }
        }
        lastRefresh = Date()
    }

    /// Refreshes now and then every 15 minutes while the caller's task lives.
    func runRefreshLoop() async {
        await repeatEvery(Self.refreshInterval) { await refresh() }
    }

    func markRead(_ item: NewsItem) { readIDs.insert(item.id) }
    func markAllRead(_ shown: [NewsItem]) { readIDs.formUnion(shown.map(\.id)) }

    /// Newest first; undated items keep their feed order at the end.
    private func merge(_ fresh: [NewsItem], for feedID: UUID) {
        guard feeds.contains(where: { $0.id == feedID }) else { return }
        var seen = Set<String>()
        let others = items.filter { $0.feedID != feedID }
        items = (others + fresh.filter { seen.insert($0.id).inserted }).sorted {
            ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
        }
    }

    private func saveFeeds() {
        if let data = try? JSONEncoder().encode(feeds) { defaults.set(data, forKey: Self.feedsKey) }
    }

    private func saveRead() {
        // ponytail: keep the newest 2,000 read ids; older articles have left the feeds anyway.
        // Articles still in the feeds first, so the cap only ever drops IDs nobody can see any more.
        let current = Set(items.map(\.id))
        let kept: [String] = Array(readIDs.intersection(current)) + Array(readIDs.subtracting(current))
        defaults.set(Array(kept.prefix(Self.readLimit)), forKey: Self.readKey)
    }
}

enum NewsError: LocalizedError {
    case badURL, duplicate, notAFeed

    var errorDescription: String? {
        switch self {
        case .badURL: "That isn't a web address."
        case .duplicate: "You're already subscribed to this feed."
        case .notAFeed: "That address isn't an RSS or Atom feed."
        }
    }
}
