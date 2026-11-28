# Glossary

Domain terms used in MiniC's code. Keep names in code and reviews consistent with these.

## Markets

- **Coin** (`CoinInfo`): one Hyperliquid perpetual market. Its **id** is the Hyperliquid name (`BTC`, `xyz:NVDA`); its **symbol** is the display form (`NVDA`).
- **Coin directory** (`CoinDirectory`): the coin list plus the one rule for turning typed text (from a person or the model) into a coin. Matches id or symbol, ignoring case.
- **Ticker** (`TickerViewModel`): the live state of the selected coin and the app's settings. It is the real **agent host**.
- **Info adapter** (`HyperliquidInfo`): every read from Hyperliquid's public `info` endpoint (markets, candles, accounts) goes through it.
- **Account** (`HyperliquidAccount`): a public wallet's perp positions, margin and PnL. Read-only.
- **Wallet alert** (`PositionAlert`): a condition on the saved wallet (near liquidation, PnL past a level), checked on each account refresh.
- **Trade tape** (`TradeTape`): live public trades for the selected coin and favorites over one websocket; feeds the trades list and **big trades** (at or above a dollar threshold).
- **Screener row** (`ScreenerRow`): one market's stats plus RSI and SMA 20 distance from hourly closes, for filtering and sorting.
- **Market snapshot** (`MarketSnapshot`): a plain value holding what the app knows about one market at a moment. The agent's prompt is rendered from it.

## Alerts

- **Alert** (`PriceAlert`): a level on one coin for a **kind** of reading: price, 24h change %, funding %/h, or RSI 1h. It may **repeat**, re-arming once the value moves back past the level.
- **Alert book** (`AlertBook`): the user's alerts and the rules for applying readings to them.
  - **Live readings** come from the trade stream, for price alerts on the selected coin.
  - The **sweep** checks every other alert once a minute against a stats snapshot.
- **Notice** (`AlertNotice`): a notification an alert asks for. A **notifier** (`AlertNotifier`) delivers it.

## Chart

- **Chart level** (`ChartLevel`): a horizontal line on a coin's chart, drawn by the user or by the agent.
- **Chart readings** (`ChartReadings`): latest indicator values, changes over fixed spans and candle statistics, shown in the Chart tab.
- **Volume profile** (`VolumeProfile`): volume by price over the visible bars. The **POC** is the busiest price bin; the **value area** is the range around it holding 70% of the volume.
- **Fair value gap** (`FairValueGap`): a three-candle gap where the first and third candles' wicks don't overlap. It is **filled** once a later candle trades through the whole gap.
- **Viewport** (`ChartViewport`): how many bars the chart shows and how far the right edge sits before the latest bar.

## Agent

- **Agent host** (`AgentHost`): what the agent may see and change in the app: snapshots, alerts, levels and the wallet.
- **Tool source** (`AgentToolSource`): one family of tools. There are three: memory, app tools, and MCP servers.
- **Tool registry** (`AgentToolRegistry`): every tool in one place. It decides which tools are offered, which source handles a call, and whether the call needs the user's OK first.
- **Clearance** (`ToolClearance`): whether a call runs at once or asks the user first.
- **Tainted run**: a reply that has already read outside content (MCP results). Memory saves in a tainted run need approval.
- **Unattended run**: a scheduled task. Nobody is there to approve, so anything that would ask is declined.
- **Wire format** (`AgentWire`): one chat API's request, stream and turn shapes. There are two adapters: Anthropic and OpenAI-compatible.
- **Transport** (`AgentTransport`): sends a request and yields response lines. It uses URLSession in the app and canned SSE in tests.
- **Chat** (`AgentChat`): one saved conversation, optionally about one coin.
- **Scheduled task** (`ScheduledTask`): a prompt the agent runs on a schedule. Its answer arrives as a notification.
- **Memory** (`AgentMemoryStore`): short notes about the user that the agent keeps across chats.

## News

- **Feed** (`NewsFeed`): a subscribed RSS or Atom address.
- **Article** (`NewsItem`): one entry from a feed. It is **read** once you open it.
- **News store** (`NewsStore`): your subscriptions, their latest articles and which you've read. It refreshes every 15 minutes while the News tab is open.
- **Tab strip** (`SidebarTabStrip`): the vertical tabs (Markets, Chart, Scan, Wallet, News, AI) on the far left of the expanded view. The AI tab holds chat history, the conversation and agent settings.
