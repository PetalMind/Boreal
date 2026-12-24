import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scope: LibraryScope
    let projection: LibraryProjectionCache
    let style: ContentView.LibraryStyle
    let grouping: LibraryGrouping
    @Binding var searchText: String
    @Binding var sort: LibrarySort
    @Binding var reversed: Bool
    @Binding var refinements: LibraryRefinements
    let installAction: () -> Void
    let openAccountsAction: () -> Void
    let importAction: (URL) -> Void
    let selectAction: (UUID) -> Void
    let selectStoreGameAction: (UUID) -> Void
    let coverLocator: LibraryCoverLocator
    /// The game page above the library, if one is open.
    let openedPage: GamePagePresentation?
    let selectDiscoveryGameAction: (AppleGamingWikiGame) -> Void
    @AppStorage("developerMode") private var developerMode = false
    @State private var removeCandidate: WindowsApplication?
    @State private var uninstallCandidate: StoreLibraryGame?
    @State private var libraryRemovalCandidate: LibraryItem?
    @State private var coverEditorState: LibraryCoverEditorState?
    @State private var pendingFavoriteRemovals: Set<String> = []
    @State private var isDropTargeted = false
    @State private var contentWidth: CGFloat = 0
    @State private var entranceGate = BorealEntranceGate()
    @State private var coverSizeBeforePinch: Double?
    @AppStorage(LibraryCoverSize.storageKey) private var coverSize = LibraryCoverSize.standard

    private var motion: BorealMotionEnvironment {
        BorealMotionEnvironment(reduceMotion: reduceMotion)
    }

    private var pageInset: CGFloat { BorealSpacing.pageInset(for: contentWidth) }

    private var request: LibraryProjectionRequest {
        LibraryProjectionRequest(
            scope: scope,
            searchText: searchText,
            refinements: refinements,
            sort: sort,
            reversed: reversed,
            favorites: scope == .favorites ? store.favoriteKeys.union(pendingFavoriteRemovals) : []
        )
    }

    private var allItems: [LibraryItem] {
        projection.items(
            applications: store.applications, storeGames: store.storeGames,
            installations: store.installations, hiddenKeys: store.hiddenLibraryKeys
        )
    }

    private var items: [LibraryItem] {
        projection.projectedItems(
            applications: store.applications, storeGames: store.storeGames,
            installations: store.installations, hiddenKeys: store.hiddenLibraryKeys,
            request: request
        )
    }

    private var facets: LibraryFacets {
        projection.facets(
            applications: store.applications, storeGames: store.storeGames,
            installations: store.installations, hiddenKeys: store.hiddenLibraryKeys,
            request: request
        )
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Highlights and saved games belong to the untouched overview only.
    private var showsOverview: Bool {
        scope == .all && refinements.isEmpty && !isSearching
    }

    private var showsSavedDiscoveryGames: Bool {
        showsOverview && !store.savedDiscoveryGames.isEmpty
    }

    private var discoveryProducerGames: [AppleGamingWikiGame] {
        guard !refinements.producer.isEmpty else { return [] }
        let ownedSteamIDs = Set(store.storeGames.filter { $0.provider == .steam }.map(\.externalID))
        let ownedNames = Set(allItems.map { normalizedName($0.name) })
        return store.discoveryGames(developer: refinements.producer).filter { game in
            if let steamAppID = game.steamAppID, ownedSteamIDs.contains(steamAppID) { return false }
            return !ownedNames.contains(normalizedName(game.title))
        }
    }

    var body: some View {
        let items = items
        let facets = facets
        VStack(spacing: 0) {
            if facets.scopeTotal > 0 {
                LibraryFilterBar(scope: scope, facets: facets, inset: pageInset, refinements: $refinements)
            }
            if !refinements.producer.isEmpty { discoveryProducerSection }
            if showsSavedDiscoveryGames, facets.scopeTotal == 0 || style == .list {
                SavedDiscoveryGamesView().padding(.horizontal, pageInset).padding(.vertical, 12)
            }
            Group {
                if facets.scopeTotal == 0 {
                    emptyScope
                } else if items.isEmpty {
                    noResults
                } else if style == .grid {
                    grid(items)
                } else {
                    LibraryTableView(
                        items: items,
                        favorites: store.favoriteKeys,
                        sort: $sort,
                        reversed: $reversed,
                        open: select,
                        quickAction: quickAction
                    ) { item in
                        itemContextMenu(item)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .navigationSubtitle(openedPage == nil && !items.isEmpty ? Text(.Library.gameCount(items.count)) : Text(verbatim: ""))
        .task(id: refinements.producer) {
            await store.searchDiscoveryGames(developer: refinements.producer)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, ["exe", "msi"].contains(url.pathExtension.lowercased()) else { return false }
            importAction(url)
            return true
        } isTargeted: {
            isDropTargeted = $0
        }
        .overlay {
            if isDropTargeted { dropHint }
        }
        .confirmationDialog(
            Text(.Library.removeApplication(removeCandidate?.name ?? "application")),
            isPresented: Binding(get: { removeCandidate != nil }, set: { if !$0 { removeCandidate = nil } })
        ) {
            Button(.Library.removeAppAndEnvironment, role: .destructive) {
                if let id = removeCandidate?.id { store.removeApplication(id) }
                removeCandidate = nil
            }
            Button(.Library.cancel, role: .cancel) { removeCandidate = nil }
        } message: { Text(.Library.removeApplicationMessage) }
        .confirmationDialog(
            Text(.Library.removeFromLibraryTitle(libraryRemovalCandidate?.name ?? "game")),
            isPresented: Binding(get: { libraryRemovalCandidate != nil }, set: { if !$0 { libraryRemovalCandidate = nil } })
        ) {
            Button(.Library.removeFromLibrary) {
                if let item = libraryRemovalCandidate { store.removeFromLibrary(key: item.favoriteKey) }
                libraryRemovalCandidate = nil
            }
            Button(.Library.cancel, role: .cancel) { libraryRemovalCandidate = nil }
        } message: {
            Text(.Library.removeFromLibraryMessage)
        }
        .confirmationDialog(
            Text(.Library.uninstallGame(uninstallCandidate?.name ?? "game")),
            isPresented: Binding(get: { uninstallCandidate != nil }, set: { if !$0 { uninstallCandidate = nil } })
        ) {
            Button(.Library.uninstallGameAction, role: .destructive) {
                if let game = uninstallCandidate { store.uninstallStoreGame(game) }
                uninstallCandidate = nil
            }
            Button(.Library.cancel, role: .cancel) { uninstallCandidate = nil }
        } message: {
            Text(.Library.uninstallGameMessage)
        }
        .sheet(item: $coverEditorState) { state in
            CustomCoverEditorView(
                title: state.item.name,
                sourceLabel: String(localized: state.item.source.title),
                statusLabel: String(localized: state.item.localizedStatusText),
                sourceData: state.sourceData,
                initialCrop: state.crop,
                onCancel: { coverEditorState = nil },
                onSave: { originalData, renderedData, crop in
                    switch state.item.kind {
                    case .application(let application):
                        store.saveCustomArtwork(
                            originalData: originalData,
                            renderedData: renderedData,
                            crop: crop,
                            for: application.id
                        )
                    case .storeGame(let game):
                        store.saveCustomArtwork(
                            originalData: originalData,
                            renderedData: renderedData,
                            crop: crop,
                            forStoreGameID: game.id
                        )
                    }
                    coverEditorState = nil
                }
            )
        }
    }

    @ViewBuilder private var discoveryProducerSection: some View {
        if !discoveryProducerGames.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                BorealSectionHeader(.Library.moreFromDiscovery(refinements.producer))
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(discoveryProducerGames) { game in
                            DiscoveryGameTile(game: game, horizontal: true) {
                                selectDiscoveryGameAction(game)
                            }
                            .frame(width: 320)
                        }
                    }
                }
            }
            .padding(.horizontal, pageInset)
            .padding(.vertical, 12)
        } else if store.discoveryProducerSearchState == .loading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(.Library.lookingForMoreGamesBy(refinements.producer))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, pageInset)
            .padding(.vertical, 12)
        }
    }

    private func normalizedName(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var dropHint: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .overlay(alignment: .bottom) {
                Label(.Library.dropToInstall, systemImage: "shippingbox")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 20)
            }
            .padding(8)
            .allowsHitTesting(false)
    }

    @ViewBuilder private var emptyScope: some View {
        switch scope {
        case .all:
            BorealEmptyState(
                action: installAction,
                steamAction: { store.syncSteamLibrary() },
                accountsAction: openAccountsAction
            )
        case .favorites:
            ContentUnavailableView {
                Label(.Library.noFavoritesYet, systemImage: "heart")
            } description: {
                Text(.Library.favoritesEmptyDescription)
            }
        case .installed:
            ContentUnavailableView {
                Label(.Library.noInstalledGames, systemImage: "arrow.down.circle")
            } description: {
                Text(.Library.noInstalledGamesDescription)
            }
        case .hidden:
            ContentUnavailableView {
                Label(.Library.noHiddenGames, systemImage: "eye")
            } description: {
                Text(.Library.noHiddenGamesDescription)
            }
        case .source(let source):
            emptySource(source)
        }
    }

    private func emptySource(_ source: LibrarySourceFilter) -> some View {
        ContentUnavailableView {
            Label(
                source == .boreal ? .Library.noImportedGames : .Library.noSourceGames(source.searchTitle),
                systemImage: source.symbol
            )
        } description: {
            Text(source == .boreal ? .Library.noImportedGamesDescription : .Library.noSourceGamesDescription)
        } actions: {
            switch source {
            case .boreal:
                Button(.Library.installWindowsApp, systemImage: "shippingbox", action: installAction)
                    .buttonStyle(.borderedProminent)
            case .steam:
                Button(.Library.importSteamLibrary, systemImage: "arrow.triangle.2.circlepath") { store.syncSteamLibrary() }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isLibrarySyncing(.steam))
            case .epic, .gog:
                Button(.Library.openAccounts, systemImage: "person.crop.circle", action: openAccountsAction)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var noResults: some View {
        ContentUnavailableView {
            Label(.Library.noMatchingItems, systemImage: isSearching ? "magnifyingglass" : "line.3.horizontal.decrease.circle")
        } description: {
            Text(isSearching ? .Library.noItemsMatchSearch(searchText) : .Library.noItemsMatchSelectedFilters)
        } actions: {
            Button(.Library.clearSearchAndFilters) {
                searchText = ""
                refinements = LibraryRefinements()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func grid(_ items: [LibraryItem]) -> some View {
        let groups = groups(of: items)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: BorealSpacing.section) {
                if showsOverview { overview }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 12) {
                        // A single source repeats the information from its scope or count.
                        if let title = group.title, groups.count > 1 || grouping != .source {
                            BorealSectionHeader(title, detail: Text(group.items.count, format: .number)) {
                                if let provider = group.source?.provider { syncButton(for: provider) }
                            }
                        }
                        LazyVGrid(
                            columns: [
                                GridItem(
                                    .adaptive(minimum: coverSize, maximum: coverSize * 1.35),
                                    spacing: Self.gridSpacing
                                )
                            ],
                            alignment: .leading,
                            spacing: Self.gridSpacing
                        ) {
                            ForEach(group.items) { item in gridItem(item) }
                        }
                    }
                }
            }
            .padding(.horizontal, pageInset)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(motion.panel, value: pendingFavoriteRemovals)
            .animation(layoutAnimation, value: gridLayout)
        }
        .simultaneousGesture(pinchToResizeCovers)
    }

    private static let gridSpacing: CGFloat = 18

    /// Everything that rearranges the covers. A pinch follows the fingers
    /// directly and only a new column count is animated.
    private var gridLayout: LibraryGridLayout {
        LibraryGridLayout(
            columns: Int((contentWidth - pageInset * 2 + Self.gridSpacing) / (CGFloat(coverSize) + Self.gridSpacing)),
            grouping: grouping,
            request: request
        )
    }

    /// The first layout is covered by the entrance of the covers.
    private var layoutAnimation: Animation? {
        entranceGate.isOpen ? nil : motion.reorder
    }

    private var pinchToResizeCovers: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = coverSizeBeforePinch ?? coverSize
                coverSizeBeforePinch = start
                coverSize = LibraryCoverSize.clamped(start * value.magnification)
            }
            .onEnded { _ in coverSizeBeforePinch = nil }
    }

    @ViewBuilder private var overview: some View {
        let attention = attentionItems
        let recent = recentItems
        if !attention.isEmpty {
            LibraryAttentionSection(items: attention, select: select) {
                refinements.availability = [.needsAttention]
            }
            .borealEntrance()
        }
        if !recent.isEmpty {
            LibraryContinueSection(items: recent, select: select, quickAction: quickAction)
                .borealEntrance()
                .animation(motion.reorder, value: recent.map(\.id))
        }
        if showsSavedDiscoveryGames { SavedDiscoveryGamesView() }
    }

    private func gridItem(_ item: LibraryItem) -> some View {
        let isFavorite = store.isFavorite(key: item.favoriteKey)
        return LibraryGridCard(
            item: item,
            isFavorite: isFavorite,
            coverLocator: coverLocator,
            openedPage: openedPage,
            select: { select(item) },
            quickAction: { quickAction(item) },
            toggleFavorite: { toggleFavorite(item, wasFavorite: isFavorite) },
            dropArtwork: { handleArtworkDrop($0, for: item) }
        ) {
            itemContextMenu(item)
        }
        .borealEntrance(gate: entranceGate)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
    }

    private func groups(of items: [LibraryItem]) -> [LibraryGroup] {
        switch grouping {
        case .none:
            return [LibraryGroup(id: "all", title: nil, source: nil, items: items)]
        case .source:
            let values = Dictionary(grouping: items, by: \.source)
            return LibrarySourceFilter.allCases.compactMap { source in
                values[source].map { LibraryGroup(id: source.rawValue, title: source.title, source: source, items: $0) }
            }
        case .availability:
            let values = Dictionary(grouping: items, by: availabilityGroup)
            return [LibraryAvailabilityFilter.needsAttention, .readyToPlay, .installed, .notInstalled].compactMap { group in
                values[group].map { LibraryGroup(id: group.rawValue, title: group.title, source: nil, items: $0) }
            }
        case .compatibility:
            let values = Dictionary(grouping: items) { LibraryProjector.compatibilityFilter($0) }
            return LibraryCompatibilityFilter.allCases.compactMap { value in
                values[value].map { LibraryGroup(id: value.rawValue, title: value.title, source: nil, items: $0) }
            }
        }
    }

    /// Every item belongs to exactly one group; problems take precedence.
    private func availabilityGroup(_ item: LibraryItem) -> LibraryAvailabilityFilter {
        if item.needsAttention { return .needsAttention }
        if item.readyToPlay { return .readyToPlay }
        return item.installed ? .installed : .notInstalled
    }

    private var attentionItems: [LibraryItem] {
        allItems.filter(\.needsAttention).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var recentItems: [LibraryItem] {
        Array(
            allItems
                .filter { $0.lastUsed != nil && !$0.needsAttention }
                .sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
                .prefix(4)
        )
    }

    private func toggleFavorite(_ item: LibraryItem, wasFavorite: Bool) {
        let key = item.favoriteKey
        withAnimation(motion.control) {
            store.toggleFavorite(key: key)
            if scope == .favorites, wasFavorite {
                pendingFavoriteRemovals.insert(key)
            } else {
                pendingFavoriteRemovals.remove(key)
            }
        }

        guard scope == .favorites, wasFavorite else { return }
        let removalDelay = reduceMotion ? 0.08 : 0.18
        DispatchQueue.main.asyncAfter(deadline: .now() + removalDelay) {
            guard pendingFavoriteRemovals.contains(key) else { return }
            withAnimation(motion.panel) {
                pendingFavoriteRemovals.remove(key)
            }
        }
    }

    @ViewBuilder private func itemContextMenu(_ item: LibraryItem) -> some View {
        if scope == .hidden {
            Button(.Library.restoreToLibrary, systemImage: "arrow.uturn.backward") {
                store.restoreToLibrary(key: item.favoriteKey)
            }
            Divider()
            Button(.Library.showDetails, systemImage: "info.circle") { select(item) }
        } else {
            switch item.kind {
            case .application(let app): appContextMenu(app)
            case .storeGame: storeGameContextMenu(item)
            }
            Divider()
            favoriteMenuButton(item)
            customArtworkMenu(for: item)
            Divider()
            Button(.Library.removeFromLibrary, systemImage: "eye.slash") {
                libraryRemovalCandidate = item
            }
            destructiveMenu(item)
        }
    }

    @ViewBuilder private func storeGameContextMenu(_ item: LibraryItem) -> some View {
        Button(item.quickActionTitle, systemImage: item.quickActionSymbol) { quickAction(item) }
        if !item.needsAttention {
            Button(.Library.showDetails, systemImage: "info.circle") { select(item) }
        }
    }

    private func favoriteMenuButton(_ item: LibraryItem) -> some View {
        let isFavorite = store.isFavorite(key: item.favoriteKey)
        return Button(
            isFavorite ? .Library.removeFromFavorites : .Library.addToFavorites,
            systemImage: isFavorite ? "heart.slash" : "heart"
        ) {
            toggleFavorite(item, wasFavorite: isFavorite)
        }
    }

    @ViewBuilder private func destructiveMenu(_ item: LibraryItem) -> some View {
        switch item.kind {
        case .application(let app):
            Button(.Library.remove, systemImage: "trash", role: .destructive) { removeCandidate = app }
        case .storeGame(let game):
            if store.isInstalled(game), [.epic, .gog].contains(game.provider) {
                Button(.Library.uninstall, systemImage: "trash", role: .destructive) { uninstallCandidate = game }
            }
        }
    }

    @ViewBuilder private func customArtworkMenu(for item: LibraryItem) -> some View {
        Button(itemHasCustomArtwork(item) ? .Library.editCover : .Library.changeCover, systemImage: "photo.on.rectangle") {
            chooseCustomArtwork(for: item)
        }
        if itemHasCustomArtwork(item) {
            Button(.Library.resetCover, systemImage: "arrow.uturn.backward") {
                resetCustomArtwork(for: item)
            }
        }
    }

    private func itemHasCustomArtwork(_ item: LibraryItem) -> Bool {
        switch item.kind {
        case .application(let application):
            application.customArtworkPath != nil || application.customArtworkOriginalPath != nil
        case .storeGame(let game):
            game.customArtworkPath != nil || game.customArtworkOriginalPath != nil
        }
    }

    private func chooseCustomArtwork(for item: LibraryItem) {
        if let existing = customArtworkSource(for: item) {
            presentCoverEditor(for: item, sourceData: existing.data, crop: existing.crop)
            return
        }
        let panel = NSOpenPanel()
        panel.title = String(localized: .Library.changeCoverTitle)
        panel.message = String(localized: .Library.changeCoverMessage)
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        let hasSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { sourceURL.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: sourceURL), NSImage(data: data) != nil else { return }
        presentCoverEditor(for: item, sourceData: data, crop: .centered)
    }

    private func customArtworkSource(for item: LibraryItem) -> (data: Data, crop: ArtworkCrop)? {
        let originalPath: String?
        let processedPath: String?
        let crop: ArtworkCrop?
        switch item.kind {
        case .application(let application):
            originalPath = application.customArtworkOriginalPath
            processedPath = application.customArtworkPath
            crop = application.customArtworkCrop
        case .storeGame(let game):
            originalPath = game.customArtworkOriginalPath
            processedPath = game.customArtworkPath
            crop = game.customArtworkCrop
        }
        if let originalPath, let data = try? Data(contentsOf: URL(fileURLWithPath: originalPath)), NSImage(data: data) != nil {
            return (data, crop ?? .centered)
        }
        if let processedPath, let data = try? Data(contentsOf: URL(fileURLWithPath: processedPath)), NSImage(data: data) != nil {
            return (data, .centered)
        }
        return nil
    }

    private func presentCoverEditor(for item: LibraryItem, sourceData: Data, crop: ArtworkCrop) {
        guard NSImage(data: sourceData) != nil else { return }
        coverEditorState = LibraryCoverEditorState(item: item, sourceData: sourceData, crop: crop)
    }

    private func handleArtworkDrop(_ providers: [NSItemProvider], for item: LibraryItem) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            if let data, NSImage(data: data) != nil {
                DispatchQueue.main.async {
                    presentCoverEditor(for: item, sourceData: data, crop: .centered)
                }
                return
            }
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { fileData, _ in
                guard let fileData,
                      let url = URL(dataRepresentation: fileData, relativeTo: nil)
                        ?? String(data: fileData, encoding: .utf8).flatMap(URL.init(string:)),
                      let imageData = try? Data(contentsOf: url),
                      NSImage(data: imageData) != nil else { return }
                DispatchQueue.main.async {
                    presentCoverEditor(for: item, sourceData: imageData, crop: .centered)
                }
            }
        }
        return true
    }

    private func resetCustomArtwork(for item: LibraryItem) {
        switch item.kind {
        case .application(let application):
            store.resetCustomArtwork(for: application.id)
        case .storeGame(let game):
            store.resetCustomArtwork(forStoreGameID: game.id)
        }
    }

    @ViewBuilder private func syncButton(for provider: GameLibraryProvider) -> some View {
        if store.isLibrarySyncing(provider) {
            ProgressView().controlSize(.small).help(Text(.Library.importingLibrary(provider.rawValue)))
        } else {
            Button(.Library.refresh, systemImage: "arrow.clockwise") {
                store.syncLibrary(provider)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help(Text(.Library.refreshLibrary))
        }
    }

    private func select(_ item: LibraryItem) {
        switch item.id {
        case .application(let id): selectAction(id)
        case .storeGame(let id): selectStoreGameAction(id)
        }
    }

    private func quickAction(_ item: LibraryItem) {
        switch item.kind {
        case .application(let app):
            if app.status == .needsAttention || app.status == .unavailable || app.status.isBusy {
                selectAction(app.id)
            } else {
                store.toggleRunning(app.id)
            }
        case .storeGame(let game):
            if game.provider == .steam, store.usesSteamOnM1Wine, store.isInstalled(game),
               store.linkedApplication(for: game)?.status != .running,
               let url = URL(string: "steam://rungameid/\(game.externalID)") {
                store.openSteam(url, launchArguments: store.linkedApplication(for: game)?.resolvedCompatibilityProfile.parsedLaunchArguments ?? [])
            } else if let app = store.linkedApplication(for: game) {
                if app.status == .needsAttention || app.status == .unavailable || app.status.isBusy {
                    selectStoreGameAction(game.id)
                } else {
                    store.toggleRunning(app.id)
                }
            } else if game.provider == .steam, store.isInstalled(game),
                      let url = URL(string: "steam://rungameid/\(game.externalID)") {
                if !store.openSteam(url) {
                    // A Steam catalog entry can exist without a registered
                    // Steam URL handler. Keep the action useful by opening the
                    // game details instead of silently doing nothing.
                    selectStoreGameAction(game.id)
                }
            } else {
                selectStoreGameAction(game.id)
            }
        }
    }

    @ViewBuilder private func appContextMenu(_ app: WindowsApplication) -> some View {
        if app.status == .running {
            Button(.Library.stop, systemImage: "stop.fill") { store.toggleRunning(app.id) }
        } else if app.status == .needsAttention {
            Button(.Library.tryAgain, systemImage: "arrow.clockwise") { store.retry(app.id) }
        } else {
            Button(app.isInstallerOnly ? .Library.runInstaller : .Library.open, systemImage: "play.fill") { store.toggleRunning(app.id) }
                .disabled(app.status.isBusy || app.status == .unavailable)
        }
        Divider()
        Button(.Library.showDetails, systemImage: "info.circle") { selectAction(app.id) }
        Button(.Library.showInFinder, systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.executablePath)])
        }
        if developerMode {
            Divider()
            if let environment = store.environment(id: app.environmentID) {
                Button(.Library.openCDrive, systemImage: "externaldrive") {
                    if let prefix = environment.prefixPath { NSWorkspace.shared.open(URL(fileURLWithPath: prefix).appending(path: "drive_c")) }
                }
                Button(.Library.viewLogs, systemImage: "doc.text.magnifyingglass") {
                    if let logs = environment.logsPath { NSWorkspace.shared.open(URL(fileURLWithPath: logs)) }
                }
            }
            if app.status == .running { Button(.Library.forceQuit, systemImage: "xmark.octagon", role: .destructive) { store.forceQuit(app.id) } }
        }
    }
}

private struct LibraryCoverEditorState: Identifiable {
    let item: LibraryItem
    let sourceData: Data
    let crop: ArtworkCrop

    var id: String {
        switch item.id {
        case .application(let id): "application-cover-\(id.uuidString)"
        case .storeGame(let id): "store-game-cover-\(id.uuidString)"
        }
    }
}

private struct LibraryGridLayout: Equatable {
    let columns: Int
    let grouping: LibraryGrouping
    let request: LibraryProjectionRequest
}

private struct LibraryGroup: Identifiable {
    let id: String
    let title: LocalizedStringResource?
    let source: LibrarySourceFilter?
    let items: [LibraryItem]
}
