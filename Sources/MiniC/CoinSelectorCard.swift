import SwiftUI

/// A tab in a symbol list: the user's favorites or one market group.
enum SymbolGroup: Hashable {
    case favorites
    case market(CoinInfo.Market)

    var label: String {
        switch self {
        case .favorites: "★"
        case .market(let market): market.tabLabel
        }
    }

    /// Favorites first, then market groups that have at least one coin (hides tradfi tabs while offline).
    @MainActor static func available(in viewModel: TickerViewModel) -> [SymbolGroup] {
        [.favorites] + CoinInfo.Market.allCases.filter { market in viewModel.coins.contains { $0.market == market } }.map { .market($0) }
    }

    /// Favorites when the coin is starred, else the coin's market.
    @MainActor static func opening(for coin: CoinInfo, in viewModel: TickerViewModel) -> SymbolGroup {
        viewModel.isFavorite(coin.id) ? .favorites : .market(coin.market)
    }

    @MainActor func coins(in viewModel: TickerViewModel) -> [CoinInfo] {
        switch self {
        case .favorites: viewModel.favoriteCoins
        case .market(let market): viewModel.coins.filter { $0.market == market }
        }
    }
}

/// Star button that adds or removes a coin from favorites.
struct FavoriteButton: View {
    @ObservedObject var viewModel: TickerViewModel
    let coin: CoinInfo

    var body: some View {
        let starred = viewModel.isFavorite(coin.id)
        Button { viewModel.toggleFavorite(coin.id) } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .font(.caption)
                .foregroundStyle(starred ? Color.yellow : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(starred ? "Remove \(coin.symbol) from favorites" : "Add \(coin.symbol) to favorites")
        .accessibilityLabel(starred ? "Unfavorite \(coin.symbol)" : "Favorite \(coin.symbol)")
    }
}

struct CoinSelectorCard: View {
    @ObservedObject var viewModel: TickerViewModel
    @State private var isExpanded = false
    @State private var query = ""
    @State private var tab: SymbolGroup = .market(.crypto)
    @FocusState private var searchFocused: Bool

    private var filteredCoins: [CoinInfo] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let inTab = tab.coins(in: viewModel)
        guard !trimmed.isEmpty else { return inTab }
        return inTab.filter { $0.symbol.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                // Open on the tab of the current pick.
                if !isExpanded { tab = SymbolGroup.opening(for: viewModel.selectedCoin, in: viewModel) }
                withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.selectedCoin.symbolName)
                        .foregroundStyle(CryptoMinbarDesign.accent)
                    Text(viewModel.selectedCoin.symbol)
                        .font(.headline)
                    Text("\(viewModel.coins.count) markets")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    FavoriteButton(viewModel: viewModel, coin: viewModel.selectedCoin)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // ⌘K: open the list and jump to search.
            .background {
                Button("") {
                    if !isExpanded { tab = SymbolGroup.opening(for: viewModel.selectedCoin, in: viewModel) }
                    withAnimation(.snappy(duration: 0.2)) { isExpanded = true }
                    query = ""
                    DispatchQueue.main.async { searchFocused = true }
                }
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }

            if isExpanded {
                PillTabs(options: SymbolGroup.available(in: viewModel), selection: $tab, fill: true) { $0.label }

                TextField("Search symbol (⌘K)", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .accessibilityLabel("Search symbol")

                if filteredCoins.isEmpty {
                    Text(tab == .favorites && query.isEmpty ? "No favorites yet. Star a symbol to add it here." : "No match")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(filteredCoins) { coin in
                                coinRow(coin)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
            }
        }
        .padding(12)
        .cardSurface(cornerRadius: CryptoMinbarDesign.compactCornerRadius)
    }

    private func coinRow(_ coin: CoinInfo) -> some View {
        let isSelected = coin.id == viewModel.selectedCoin.id
        return Button {
            select(coin)
        } label: {
            HStack {
                Text(coin.symbol)
                    .font(.callout)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CryptoMinbarDesign.accent)
                }
                FavoriteButton(viewModel: viewModel, coin: coin)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(
                isSelected ? CryptoMinbarDesign.accent.opacity(0.12) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
        }
        .buttonStyle(.plain)
    }

    private func select(_ coin: CoinInfo) {
        viewModel.selectCoin(coin)
        query = ""
        withAnimation(.snappy(duration: 0.2)) { isExpanded = false }
    }
}
