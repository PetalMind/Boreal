import SwiftUI

struct SavedDiscoveryGamesView: View {
    @Environment(BorealStore.self) private var store
    var searchText: String
    @AppStorage("savedDiscoveryGamesByDeal") private var sortsByDeal = false
    @AppStorage(ITADPriceService.countryCodeDefaultsKey) private var itadCountryCode = ""
    @State private var itadCredentials = ITADCredentials.shared
    @State private var selectedGame: AppleGamingWikiGame?

    private var games: [AppleGamingWikiGame] {
        let matching = store.savedDiscoveryGames.filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }
        guard sortsByDeal else { return matching }
        // Equal discounts keep the order in which the games were saved.
        return matching.enumerated().sorted { lhs, rhs in
            let (left, right) = (dealRank(lhs.element), dealRank(rhs.element))
            return left == right ? lhs.offset < rhs.offset : left > right
        }.map(\.element)
    }

    private var historicalLowCount: Int {
        store.savedDiscoveryGames.filter { store.discoveryPriceSummary(for: $0)?.isAtHistoricalLow == true }.count
    }

    private func dealRank(_ game: AppleGamingWikiGame) -> Int {
        guard let summary = store.discoveryPriceSummary(for: game) else { return -1 }
        return (summary.isAtHistoricalLow ? 1_000 : 0) + (summary.bestOffer?.cut ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            BorealSectionHeader("Saved from Discovery") {
                HStack(spacing: 14) {
                    if historicalLowCount > 0 {
                        Label("At their lowest price: \(historicalLowCount)", systemImage: "tag.fill")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.green)
                    }
                    if ITADPriceService.isConfigured {
                        Toggle("Best deals first", isOn: $sortsByDeal).toggleStyle(.checkbox)
                    }
                }
            }
            DiscoveryShelfScroll {
                ForEach(games) { game in
                    DiscoveryGameTile(game: game) { selectedGame = game }
                        .frame(width: DiscoveryGameTile.shelfWidth)
                }
            }
        }
        .sheet(item: $selectedGame) { DiscoveryGameDetailView(game: $0) }
        .task(id: "\(store.savedDiscoveryGames.count)-\(itadCredentials.apiKey)-\(itadCountryCode)") {
            await store.refreshSavedDiscoveryPrices()
        }
    }
}

struct DiscoveryGameDetailView: View {
    @Environment(BorealStore.self) private var store
    let game: AppleGamingWikiGame
    var onSelectProducer: (String) -> Void = { _ in }
    @State private var details: StoreLibraryGame?
    @State private var finishedLoading = false
    @State private var retryCount = 0

    var body: some View {
        Group {
            if let details {
                StoreGameDetailView(game: details, discoveryGame: game, onSelectProducer: onSelectProducer)
            } else if finishedLoading {
                ContentUnavailableView {
                    Label("Game details unavailable", systemImage: "gamecontroller")
                } description: {
                    Text("Boreal could not match \(game.title) to an unambiguous store record.")
                } actions: {
                    Button("Retry", systemImage: "arrow.clockwise") { retryCount += 1 }
                    if let url = URL(string: game.pageURL) {
                        Link("Open source page", destination: url)
                    }
                }
            } else {
                ProgressView("Loading details from Steam and compatibility sources…")
            }
        }
        .frame(minWidth: 900, minHeight: 650)
        .task(id: "\(game.id)|\(retryCount)") {
            finishedLoading = false
            details = nil
            await store.ensureDiscoveryMetadata(for: game)
            guard !Task.isCancelled else { return }
            details = await store.discoveryStoreDetails(for: game)
            if !Task.isCancelled {
                finishedLoading = true
            }
        }
    }
}

extension AppleGamingWikiRating {
    nonisolated var rank: Int { Self.allCases.firstIndex(of: self) ?? 5 }
    var color: Color {
        switch self {
        case .perfect, .playable: .green
        case .runs, .menu: .orange
        case .unplayable: .red
        case .unknown, .notApplicable: .secondary
        }
    }
}
