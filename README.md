# MiniC

A macOS menu-bar market terminal for **Hyperliquid**: live prices in your menu bar, and one click away a full chart with indicators, a market screener, funding and order-flow data, a read-only wallet view, RSS news, and an AI analyst that can read all of it. No exchange account or API key is needed for market data.

<p align="center">
  <img src="docs/screenshot-markets.png" alt="MiniC expanded view: top movers, price and stats, full chart" width="900">
</p>

## Features

### Markets
- **Live price in the menu bar**, streamed from Hyperliquid's public websocket, with optional change % and a 24h sparkline. Add up to three more symbols alongside it.
- **175+ markets**: crypto perps plus stocks, indices, commodities and FX from Hyperliquid's tradfi DEX. Search with **⌘K**, and star symbols into a **Favorites** group.
- **Top movers** by group, with volume and mini charts, plus a Favorites watchlist.
- **Price alerts** on price, 24h change, funding rate or 1h RSI, optionally repeating, as native notifications.
- **⌃⌥M** opens MiniC from any app.

### Chart
- **Candlestick chart** from 1m to 1W: pan and zoom with the trackpad or arrow keys, log scale, compare with another symbol, and draw horizontal levels (⌥-click).
- **Indicators**: MA 20, EMA 50, Bollinger Bands, RSI, MACD, **volume profile** (POC and value area) and **fair value gaps** (open and filled).
- **Side panel** with indicator readings (RSI, MACD, stochastic, %B, SMA/EMA distances), performance over 1h–90d, candle statistics, **order book**, **live trades** and **funding history**.

<p align="center">
  <img src="docs/screenshot-chart.png" alt="Chart tab with volume profile, fair value gaps and indicator readings" width="900">
</p>

### Scan
- **Screener** across a market group: sort by price, 24h change, volume, open interest, funding APR, 1h RSI or distance from SMA 20, with presets like "RSI < 30" or "volume > 2× OI".
- **Funding table**: which markets pay longs or shorts the most.
- **Compare**: your favorites on one % chart, with a correlation matrix.
- **Big trades**: trades above a threshold you set on your watched symbols, with optional notifications.

<p align="center">
  <img src="docs/screenshot-scan.png" alt="Scan tab screener" width="900">
</p>

### Wallet (read-only)
Paste any public Hyperliquid address to see positions, margin, PnL and account-value history, and up to 2,000 recent fills. **Wallet alerts** notify you when a position nears liquidation or PnL crosses a level. No key is needed and nothing can be traded.

### News
Subscribe to RSS or Atom feeds (six crypto and markets suggestions included). Read summaries, filter to the selected coin, and send any article to the AI with **Ask the agent**.

<p align="center">
  <img src="docs/screenshot-news.png" alt="News tab" width="900">
</p>

### AI agent
- **Bring your own model**: Anthropic, OpenAI, Gemini, DeepSeek, GLM, MiniMax, Kimi, Qwen, xAI, Mistral, OpenRouter, Groq, SiliconFlow, any OpenAI-compatible endpoint, or a local Ollama or LM Studio server. Keys are stored in the macOS Keychain.
- **Market-aware**: every question includes the selected symbol's live price, stats, candles and indicators.
- **Tools**: create and list alerts, draw chart levels, read wallet positions, plus any **MCP server** you connect (free presets included).
- **Memory**, **saved chat history**, **scheduled tasks** (e.g. "BTC summary every morning at 9", delivered as a notification) and a daily token limit.

| Compact panel | Alert notification |
| --- | --- |
| <img src="docs/screenshot-compact.png" alt="Compact menu-bar panel" width="280"> | <img src="docs/screenshot-alert.png" alt="Price alert notification" width="420"> |

## Install

1. Download **`MiniC.dmg`** from the latest [**Release**](../../releases/latest).
2. Open it and drag **MiniC** to **Applications**.
3. MiniC is ad-hoc signed, not notarized, so macOS blocks it the first time. Open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/MiniC.app
   ```

MiniC runs in the menu bar (no Dock icon). Requires **macOS 14 (Sonoma) or later** on Apple Silicon.

## Privacy and data

- **Everything stays on your Mac.** Settings, alerts, favorites, chats, memory, scheduled tasks and news subscriptions are stored in `~/Library/Preferences/local.minic.plist`. API keys and MCP secrets live in the macOS Keychain. Market data is held in memory only.
- **MiniC has no server, accounts or analytics.** It connects only to:
  - **Hyperliquid's public API**, for market data and any wallet address you enter;
  - **your chosen AI provider**, only when you use the agent;
  - **the RSS feeds and MCP servers you add**;
  - **GitHub**, once at launch to check for a newer release.
- **The settings file is not encrypted**, so avoid putting secrets in chats or memory notes. To remove everything, quit MiniC, delete the plist, and remove the `MiniC.agent` entries in Keychain Access.

## Build from source

Requires Xcode 16 or later (Swift 6.1).

```bash
./scripts/make_app.sh
```

This builds `MiniC.app` and `MiniC.dmg` in the repo root. For development:

```bash
swift build
```

```bash
swift test
```

To regenerate the README screenshots with live data:

```bash
SHOTS=docs swift test --filter screenshots
```

## Releasing

Pushing a version tag runs the GitHub Actions workflow. It runs the tests, builds the DMG on a macOS runner and attaches it to a GitHub Release.

```bash
git tag v2.0.0
```

```bash
git push origin v2.0.0
```

## Project layout

Domain terms used across the code are defined in [`GLOSSARY.md`](GLOSSARY.md). The main pieces:

- `TickerViewModel`: live state of the selected market, settings, alerts and wallet.
- `HyperliquidInfo`: every request to Hyperliquid's public `info` endpoint.
- `TradeTape`: live trades over one websocket.
- `Indicators`, `ChartReadings`, `VolumeProfile`, `FairValueGap`: pure, unit-tested calculations.
- `AgentViewModel`, `AgentToolRegistry`, `AgentWire`, `MCPManager`: the AI agent, its tools, the provider wire formats and MCP servers.
- `NewsStore`: RSS subscriptions.
- `ScheduledTaskStore`: scheduled AI tasks.
