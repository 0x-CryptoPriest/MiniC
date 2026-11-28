import Foundation
import Testing
@testable import MiniC

@Suite("News feeds")
struct NewsTests {
    static let rss = """
    <?xml version="1.0"?><rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel>
    <title>Coin News</title>
    <item><title>Bitcoin tops $100K</title><link>https://n.test/a</link><guid>a1</guid>
      <pubDate>Fri, 27 Nov 2026 09:30:00 +0000</pubDate>
      <description><![CDATA[<p>BTC rallied &amp; held.</p>]]></description>
      <content:encoded><![CDATA[<p>Long body</p>]]></content:encoded></item>
    <item><title>ETH upgrade ships</title><link>https://n.test/b</link><pubDate>Thu, 26 Nov 2026 09:30:00 +0000</pubDate></item>
    </channel></rss>
    """

    static let atom = """
    <?xml version="1.0" encoding="utf-8"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Atom Desk</title>
    <entry><title>Solana outage</title><id>tag:x,1</id><link rel="alternate" href="https://a.test/1"/>
      <updated>2026-11-27T10:00:00Z</updated><summary>Validators restarted.</summary></entry>
    </feed>
    """

    @Test("RSS 2.0: title, items, CDATA summary, RFC 822 dates")
    func rss2() throws {
        let parsed = try #require(FeedParser.parse(Data(Self.rss.utf8)))
        #expect(parsed.title == "Coin News")
        let items = FeedParser.items(parsed.entries, feedID: UUID())
        #expect(items.map(\.title) == ["Bitcoin tops $100K", "ETH upgrade ships"])
        #expect(items[0].id == "a1" && items[1].id == "https://n.test/b")
        #expect(items[0].summary == "BTC rallied & held.")
        #expect(items[0].date == Date(timeIntervalSince1970: 1_795_771_800))
    }

    @Test("Atom: alternate link, id, ISO dates")
    func atom() throws {
        let parsed = try #require(FeedParser.parse(Data(Self.atom.utf8)))
        let item = try #require(FeedParser.items(parsed.entries, feedID: UUID()).first)
        #expect(parsed.title == "Atom Desk")
        #expect(item.link?.absoluteString == "https://a.test/1" && item.id == "tag:x,1")
        #expect(item.summary == "Validators restarted." && item.date != nil)
    }

    @Test("an HTML page is not a feed")
    func notAFeed() {
        #expect(FeedParser.parse(Data("<html><head><title>Hi</title></head><body></body></html>".utf8)) == nil)
    }

    @Test("articles match a coin by whole-word symbol or name")
    func mentions() {
        let item = NewsItem(id: "1", feedID: UUID(), title: "Bitcoin and SOL rally", link: nil, date: nil, summary: "")
        #expect(item.mentions(CoinInfo.hyperliquid("BTC")))  // via the "bitcoin" alias
        #expect(!item.mentions(CoinInfo.hyperliquid("ETH")))
        #expect(item.mentions(CoinInfo.hyperliquid("SOL")))
        #expect(!item.mentions(CoinInfo.hyperliquid("SO")))
    }

    @MainActor
    @Test("subscribe checks the feed, refresh merges newest first, state persists")
    func store() async throws {
        let defaults = freshDefaults()
        let feeds: [String: String] = ["https://n.test/rss": Self.rss, "https://a.test/atom": Self.atom, "https://web.test": "<html></html>"]
        let fetch: @Sendable (URL) async throws -> Data = { url in
            guard let body = feeds[url.absoluteString] else { throw URLError(.cannotFindHost) }
            return Data(body.utf8)
        }
        let news = NewsStore(defaults: defaults, fetch: fetch)
        try await news.subscribe("n.test/rss")                      // scheme added, title from the feed
        try await news.subscribe("https://a.test/atom", title: "Mine")
        await #expect(throws: NewsError.self) { try await news.subscribe("https://web.test") }
        await #expect(throws: NewsError.self) { try await news.subscribe("https://n.test/rss") }
        #expect(news.feeds.map(\.title) == ["Coin News", "Mine"])
        await news.refresh()
        #expect(news.items.map(\.title) == ["Solana outage", "Bitcoin tops $100K", "ETH upgrade ships"])
        news.markRead(news.items[0])

        let reopened = NewsStore(defaults: defaults, fetch: fetch)
        #expect(reopened.feeds.count == 2 && reopened.readIDs == ["tag:x,1"])
        reopened.unsubscribe(reopened.feeds[1].id)
        await reopened.refresh()
        #expect(reopened.items.count == 2 && NewsStore(defaults: defaults, fetch: fetch).feeds.count == 1)
    }

    @MainActor
    @Test("the read-state cap never drops articles still in the feeds")
    func readCap() async throws {
        let defaults = freshDefaults()
        let feed = Self.rss
        let news = NewsStore(defaults: defaults) { _ in Data(feed.utf8) }
        try await news.subscribe("https://n.test/rss")
        await news.refresh()
        news.markAllRead(news.items)
        let old = (0..<NewsStore.readLimit + 500).map {
            NewsItem(id: "old-\($0)", feedID: UUID(), title: "", link: nil, date: nil, summary: "")
        }
        news.markAllRead(old)
        let saved = Set(defaults.stringArray(forKey: "news.read") ?? [])
        #expect(saved.count == NewsStore.readLimit)
        #expect(Set(news.items.map(\.id)).isSubset(of: saved))
    }
}
