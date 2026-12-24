import SwiftUI

/// Games to find before they belong to the library: a page of recommendations
/// and, behind it, the searchable catalog.
struct DiscoveryView: View {
    private static let pageSize = 60

    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var searchText: String
    let selectGame: (AppleGamingWikiGame) -> Void
    @AppStorage("discoveryListLayout") private var listLayout = false
    /// Everything but the search text, which belongs to the window toolbar.
    @State private var filters = DiscoveryFilters()
    @State private var projection = DiscoveryProjection()
    @State private var showcase: DiscoveryShowcase?
    @State private var ownedSteamIDs: Set<String> = []
    @State private var visibleCount = pageSize
    @State private var width: CGFloat = 0
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var showsSources = false

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var activeFilters: DiscoveryFilters {
        var value = filters
        value.query = query
        return value
    }

    private var projectionRequest: DiscoveryProjectionRequest {
        DiscoveryProjectionRequest(revision: store.discoveryCatalogRevision, filters: activeFilters)
    }

    private var showcaseRequest: DiscoveryShowcaseRequest? {
        store.discoveryCatalog.map {
            DiscoveryShowcaseRequest(
                day: DiscoveryShowcaseRequest.day(of: .now),
                catalogDate: $0.fetchedAt,
                steamOffset: $0.steamOffset,
                ownedSteamIDs: ownedSteamIDs
            )
        }
    }

    private var inset: CGFloat { BorealSpacing.pageInset(for: width) }
    private var contentWidth: CGFloat { max(1, width - inset * 2) }

    var body: some View {
        Group {
            if let catalog = store.discoveryCatalog {
                VStack(spacing: 0) {
                    DiscoveryFilterBar(
                        filters: $filters,
                        listLayout: $listLayout,
                        genres: projection.genres,
                        showsListControls: !activeFilters.showsShowcase
                    )
                    .padding(.horizontal, inset)
                    page(catalog)
                }
            } else {
                catalogUnavailable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .toolbar { toolbarContent }
        .sheet(isPresented: $showsSources) { DiscoverySourcesView() }
        .task { if store.discoveryCatalog == nil { store.loadDiscoveryCatalog() } }
        .onChange(of: store.storeGames.count, initial: true) {
            ownedSteamIDs = Set(store.storeGames.lazy.filter { $0.provider == .steam }.map(\.externalID))
        }
        .task(id: projectionRequest) { await updateProjection() }
        .task(id: showcaseRequest) { await updateShowcase() }
        .task(id: query) { await searchSteam() }
    }

    private func page(_ catalog: AppleGamingWikiCatalog) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BorealSpacing.group) {
                notices
                if activeFilters.showsShowcase {
                    if let showcase {
                        DiscoveryShowcaseView(
                            showcase: showcase,
                            width: contentWidth,
                            inset: inset,
                            open: selectGame,
                            showAll: { filters = $0 }
                        )
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
                    }
                } else {
                    results(catalog)
                }
                footer(catalog)
            }
            .padding(.horizontal, inset)
            .padding(.top, BorealSpacing.group)
            .padding(.bottom, BorealSpacing.section)
        }
        .scrollPosition($scrollPosition)
        .onChange(of: activeFilters) {
            visibleCount = Self.pageSize
            scrollPosition.scrollTo(edge: .top)
        }
    }

    // MARK: Results

    /// The previous results stay on screen, dimmed, until the new ones are ready.
    private var isUpdating: Bool { projection.filters != activeFilters }

    @ViewBuilder private func results(_ catalog: AppleGamingWikiCatalog) -> some View {
        let games = projection.games
        if games.isEmpty {
            if isUpdating || (!query.isEmpty && store.discoverySearchState == .loading) {
                ProgressView("Searching…").frame(maxWidth: .infinity).padding(.vertical, 80)
            } else {
                ContentUnavailableView {
                    Label("No games found", systemImage: "magnifyingglass")
                } description: {
                    Text("Try another search or reset your filters.")
                } actions: {
                    Button("Reset filters") {
                        filters.clearRefinements()
                        searchText = ""
                    }
                }
                .padding(.vertical, 40)
            }
        } else {
            VStack(alignment: .leading, spacing: BorealSpacing.group) {
                Text("\(games.count) games").font(.callout).foregroundStyle(.secondary)
                if listLayout { list(games) } else { grid(games) }
            }
            .opacity(isUpdating ? 0.5 : 1)
            .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).control, value: isUpdating)

            if visibleCount >= games.count { loadMore(catalog) }
        }
    }

    private func grid(_ games: [AppleGamingWikiGame]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 230, maximum: 330), spacing: 20, alignment: .top)],
            alignment: .leading,
            spacing: 26
        ) {
            visible(games) { game in
                DiscoveryGameTile(game: game, filters: activeFilters, isOwned: isOwned(game)) { selectGame(game) }
            }
        }
    }

    private func list(_ games: [AppleGamingWikiGame]) -> some View {
        LazyVStack(spacing: 0) {
            visible(games) { game in
                DiscoveryGameRow(
                    game: game,
                    filters: activeFilters,
                    isOwned: isOwned(game),
                    showsReportColumn: contentWidth >= 760
                ) {
                    selectGame(game)
                }
            }
        }
        .padding(.horizontal, -10)
    }

    /// The catalog holds tens of thousands of games. The list grows by one page
    /// whenever its end comes close; this never asks the network for more.
    private func visible<Row: View>(
        _ games: [AppleGamingWikiGame],
        @ViewBuilder row: @escaping (AppleGamingWikiGame) -> Row
    ) -> some View {
        let shown = games.prefix(visibleCount)
        let count = shown.count
        let trigger = Set(count < games.count ? shown.suffix(12).map(\.id) : [])
        return ForEach(shown) { game in
            row(game).onAppear {
                // Several rows can ask for the same page.
                if trigger.contains(game.id) { visibleCount = max(visibleCount, count + Self.pageSize) }
            }
        }
    }

    private func isOwned(_ game: AppleGamingWikiGame) -> Bool {
        game.steamAppID.map(ownedSteamIDs.contains) ?? false
    }

    @ViewBuilder private func loadMore(_ catalog: AppleGamingWikiCatalog) -> some View {
        if query.isEmpty, (catalog.steamOffset ?? 0) < (catalog.steamTotal ?? 0) {
            VStack(spacing: 10) {
                if store.discoveryPaginationState == .loading {
                    ProgressView("Loading more games…")
                } else {
                    if case .failed(let message) = store.discoveryPaginationState {
                        Label(message, systemImage: "wifi.exclamationmark").font(.callout).foregroundStyle(.secondary)
                    }
                    Button("Load more games", systemImage: "arrow.down") { store.loadMoreDiscoveryGames() }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    // MARK: Status

    @ViewBuilder private var notices: some View {
        if case .failed(let message) = store.discoveryState {
            HStack(spacing: 12) {
                Label { Text(verbatim: message) } icon: {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
                Button("Retry") { store.refreshDiscoveryCatalog() }
            }
            .font(.callout)
            .padding(14)
            .borealSurface()
        }
        if !query.isEmpty, let message = store.discoverySearchMessage {
            Label { Text(verbatim: message) } icon: { Image(systemName: "magnifyingglass") }
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func footer(_ catalog: AppleGamingWikiCatalog) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let notice = catalog.sourceNotice {
                Text(LocalizedStringKey(notice))
            } else if catalog.isStale {
                Text("Showing the last saved catalog.")
            }
            HStack(spacing: 6) {
                Text("Updated \(catalog.fetchedAt.formatted(date: .abbreviated, time: .omitted))")
                Text(verbatim: "·").accessibilityHidden(true)
                Button("Data sources") { showsSources = true }.buttonStyle(.link)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.top, BorealSpacing.tight)
    }

    private var catalogUnavailable: some View {
        ContentUnavailableView {
            Label(.Navigation.discoveryTitle, systemImage: "safari")
        } description: {
            if case .failed(let message) = store.discoveryState {
                Text(verbatim: message)
            } else {
                ProgressView("Loading catalog…")
            }
        } actions: {
            if case .failed = store.discoveryState {
                Button("Retry") { store.refreshDiscoveryCatalog() }
            }
        }
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if store.discoveryState == .loading {
                ProgressView().controlSize(.small).accessibilityLabel("Loading catalog…")
            } else {
                Button("Refresh Discovery", systemImage: "arrow.clockwise") { store.refreshDiscoveryCatalog() }
            }
        }
    }

    // MARK: Work

    private func updateProjection() async {
        guard let catalog = store.discoveryCatalog else { return }
        let request = projectionRequest
        if request.filters.query != projection.filters?.query, !request.filters.query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        }
        let prepared = await prepare { request.filters.project(catalog) }
        guard !Task.isCancelled, request == projectionRequest else { return }
        projection = prepared
    }

    private func updateShowcase() async {
        guard let catalog = store.discoveryCatalog, let request = showcaseRequest else { return }
        let prepared = await prepare { request.build(from: catalog) }
        guard !Task.isCancelled, request == showcaseRequest else { return }
        showcase = prepared
    }

    /// Runs away from the main thread and stops together with the calling task.
    private func prepare<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        let task = Task.detached(priority: .userInitiated, operation: work)
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func searchSteam() async {
        guard !query.isEmpty else {
            store.clearDiscoverySearch()
            return
        }
        store.prepareDiscoverySearch(query)
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        await store.searchDiscoveryGames(query)
    }
}
