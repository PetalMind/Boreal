import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryToolbarControls: View {
    @Binding var style: ContentView.LibraryStyle
    @Binding var sourceFilters: String
    @Binding var availabilityFilters: String
    @Binding var compatibilityFilters: String

    private var filterCount: Int {
        rawSet(sourceFilters, as: LibrarySourceFilter.self).count
            + rawSet(availabilityFilters, as: LibraryAvailabilityFilter.self).count
            + rawSet(compatibilityFilters, as: LibraryCompatibilityFilter.self).count
    }

    var body: some View {
        Menu {
            Section(.Library.source) {
                ForEach(LibrarySourceFilter.allCases, id: \.self) { filterButton($0, title: $0.title, raw: $sourceFilters) }
            }
            Section(.Library.availability) {
                ForEach(LibraryAvailabilityFilter.allCases, id: \.self) { filterButton($0, title: $0.title, raw: $availabilityFilters) }
            }
            Section(.Library.compatibilityTitle) {
                ForEach(LibraryCompatibilityFilter.allCases, id: \.self) { filterButton($0, title: $0.title, raw: $compatibilityFilters) }
            }
            if filterCount > 0 {
                Divider()
                Button(.Library.clearFilters, systemImage: "xmark.circle") { clearFilters() }
            }
        } label: {
            Label(
                filterCount == 0 ? .Library.filters : .Library.filtersCount(filterCount),
                systemImage: filterCount == 0 ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
            )
        }
        .help(Text(filterCount == 0 ? .Library.filters : .Library.filtersCount(filterCount)))

        Picker(.Library.viewLayout, selection: $style) {
            Label(.Library.grid, systemImage: "square.grid.2x2").tag(ContentView.LibraryStyle.grid)
            Label(.Library.list, systemImage: "list.bullet").tag(ContentView.LibraryStyle.list)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 86)
    }

    @ViewBuilder private func filterButton<Value>(_ value: Value, title: LocalizedStringResource, raw: Binding<String>) -> some View where Value: RawRepresentable & Hashable, Value.RawValue == String {
        let selected = rawSet(raw.wrappedValue, as: Value.self).contains(value)
        Button {
            var values = rawSet(raw.wrappedValue, as: Value.self)
            if selected { values.remove(value) } else { values.insert(value) }
            raw.wrappedValue = serialized(values)
        } label: { Label(title, systemImage: selected ? "checkmark" : "circle") }
    }

    private func clearFilters() {
        sourceFilters = ""
        availabilityFilters = ""
        compatibilityFilters = ""
    }
}

struct LibraryView: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var searchText: String
    let style: ContentView.LibraryStyle
    @Binding var sort: LibrarySort
    @Binding var grouping: LibraryGrouping
    @Binding var sourceFilters: String
    @Binding var availabilityFilters: String
    @Binding var compatibilityFilters: String
    @Binding var producerFilter: String
    let favoritesOnly: Bool
    let installAction: () -> Void
    let syncSteamAction: () -> Void
    let importAction: (URL) -> Void
    let selectAction: (UUID) -> Void
    let selectStoreGameAction: (UUID) -> Void
    let transitionNamespace: Namespace.ID
    let selectedTransitionGameID: UUID?
    let transitionPhase: GameDetailsTransitionPhase
    let selectDiscoveryGameAction: (AppleGamingWikiGame) -> Void
    @AppStorage("developerMode") private var developerMode = false
    @State private var removeCandidate: WindowsApplication?
    @State private var uninstallCandidate: StoreLibraryGame?
    @State private var libraryRemovalCandidate: LibraryItem?
    @State private var coverEditorState: LibraryCoverEditorState?
    @State private var pendingFavoriteRemovals: Set<String> = []
    @State private var projectedLibrary = LibraryProjectionCache()
    @State private var contentWidth: CGFloat = 0
    @State private var entranceGate = BorealEntranceGate()
    @State private var coverSizeBeforePinch: Double?
    @AppStorage(LibraryCoverSize.storageKey) private var coverSize = LibraryCoverSize.standard

    private var motion: BorealMotionEnvironment {
        BorealMotionEnvironment(reduceMotion: reduceMotion)
    }

    private var allItems: [LibraryItem] {
        projectedLibrary.items(
            applications: store.applications,
            storeGames: store.storeGames,
            installations: store.installations,
            hiddenKeys: store.hiddenLibraryKeys
        )
    }

    private var items: [LibraryItem] {
        projectedLibrary.projectedItems(
            applications: store.applications, storeGames: store.storeGames,
            installations: store.installations, hiddenKeys: store.hiddenLibraryKeys,
            request: LibraryProjectionRequest(
                searchText: searchText, sources: rawSet(sourceFilters, as: LibrarySourceFilter.self),
                availability: rawSet(availabilityFilters, as: LibraryAvailabilityFilter.self),
                compatibility: rawSet(compatibilityFilters, as: LibraryCompatibilityFilter.self),
                sort: sort, producer: producerFilter,
                favorites: favoritesOnly ? store.favoriteKeys.union(pendingFavoriteRemovals) : [],
                favoritesOnly: favoritesOnly
            )
        )
    }

    private var activeFilters: [ActiveLibraryFilter] {
        (producerFilter.isEmpty ? [] : [ActiveLibraryFilter(id: "producer", title: .Library.producerFilter(producerFilter)) {
            producerFilter = ""
        }]) + LibraryAvailabilityFilter.allCases.filter(rawSet(availabilityFilters, as: LibraryAvailabilityFilter.self).contains).map { value in
            ActiveLibraryFilter(id: "availability:\(value.rawValue)", title: value.title) { toggle(value, raw: $availabilityFilters) }
        } + LibraryCompatibilityFilter.allCases.filter(rawSet(compatibilityFilters, as: LibraryCompatibilityFilter.self).contains).map { value in
            ActiveLibraryFilter(id: "compatibility:\(value.rawValue)", title: value.title) { toggle(value, raw: $compatibilityFilters) }
        }
    }

    private var selectedSources: Set<LibrarySourceFilter> {
        rawSet(sourceFilters, as: LibrarySourceFilter.self)
    }

    private var selectedCompatibility: Set<LibraryCompatibilityFilter> {
        rawSet(compatibilityFilters, as: LibraryCompatibilityFilter.self)
    }

    private var sourceScopedItems: [LibraryItem] {
        selectedSources.isEmpty ? allItems : allItems.filter { selectedSources.contains($0.source) }
    }

    private var showsSavedDiscoveryGames: Bool {
        !store.savedDiscoveryGames.isEmpty && !favoritesOnly && sourceFilters.isEmpty
            && availabilityFilters.isEmpty && compatibilityFilters.isEmpty && producerFilter.isEmpty
    }

    /// Recent games stay on screen while the user switches between stores, so
    /// the page does not jump. Every other refinement asks for a plain list.
    private var showsHighlights: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && activeFilters.isEmpty
            && !favoritesOnly
    }

    private var pageInset: CGFloat { BorealSpacing.pageInset(for: contentWidth) }

    private var discoveryProducerGames: [AppleGamingWikiGame] {
        guard !producerFilter.isEmpty else { return [] }
        let ownedSteamIDs = Set(store.storeGames.filter { $0.provider == .steam }.map(\.externalID))
        let ownedNames = Set(allItems.map { normalizedName($0.name) })
        return store.discoveryGames(developer: producerFilter).filter { game in
            if let steamAppID = game.steamAppID, ownedSteamIDs.contains(steamAppID) { return false }
            return !ownedNames.contains(normalizedName(game.title))
        }
    }

    var body: some View {
        Group {
            if allItems.isEmpty {
                emptyLibrary
            } else if style == .grid, !items.isEmpty {
                grid
            } else {
                VStack(spacing: 0) {
                    filterBar
                    if !producerFilter.isEmpty { discoveryProducerSection }
                    if items.isEmpty {
                        noResults
                    } else {
                        if showsSavedDiscoveryGames { savedDiscoveryGames }
                        table
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .task(id: producerFilter) {
            await store.searchDiscoveryGames(developer: producerFilter)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, ["exe", "msi"].contains(url.pathExtension.lowercased()) else { return false }
            importAction(url)
            return true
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
            Button(.Library.removeFromLibrary, role: .destructive) {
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

    @ViewBuilder private var emptyLibrary: some View {
        if showsSavedDiscoveryGames {
            ScrollView { savedDiscoveryGames.padding(.vertical, BorealSpacing.group) }
        } else {
            VStack(spacing: 0) {
                if !producerFilter.isEmpty { discoveryProducerSection }
                if favoritesOnly {
                    noResults
                } else {
                    BorealEmptyState(action: installAction, steamAction: syncSteamAction)
                }
            }
        }
    }

    private var savedDiscoveryGames: some View {
        SavedDiscoveryGamesView(searchText: searchText)
            .padding(.horizontal, pageInset)
    }

    @ViewBuilder private var discoveryProducerSection: some View {
        if !discoveryProducerGames.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                BorealSectionHeader(.Library.moreFromDiscovery(producerFilter))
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
                Text(.Library.lookingForMoreGamesBy(producerFilter))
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

    private enum SourceTab: Hashable {
        case all
        case source(LibrarySourceFilter)
        /// Several stores picked in the filter menu; no single tab applies.
        case several

        var title: LocalizedStringResource {
            switch self {
            case .all: .Library.all
            case .source(let source): source.title
            case .several: .Library.source
            }
        }
    }

    private var sourceTabs: [SourceTab] {
        let present = Set(allItems.lazy.map(\.source))
        return [.all] + LibrarySourceFilter.allCases.filter { present.contains($0) }.map(SourceTab.source)
    }

    private var selectedSourceTab: Binding<SourceTab> {
        Binding {
            switch selectedSources.count {
            case 0: .all
            case 1: selectedSources.first.map(SourceTab.source) ?? .all
            default: .several
            }
        } set: { tab in
            guard case .source(let source) = tab else {
                sourceFilters = ""
                return
            }
            sourceFilters = serialized(Set([source]))
        }
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                sourceSelector.layoutPriority(1)
                Spacer(minLength: 0)
                if case .source(let source) = selectedSourceTab.wrappedValue { syncButton(for: source) }
                compatibilityMenu
                sortMenu
                if style == .grid { coverSizeSlider }
            }
            .frame(minHeight: 44)
            Divider()
            if !activeFilters.isEmpty {
                activeFilterTokens
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
            }
        }
        .animation(motion.control, value: activeFilters.map(\.id))
        .padding(.horizontal, pageInset)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var sourceSelector: some View {
        if sourceTabs.count > 2 {
            ViewThatFits(in: .horizontal) {
                BorealTabRow(tabs: sourceTabs, selection: selectedSourceTab) { $0.title }
                Menu {
                    Picker(.Library.source, selection: selectedSourceTab) {
                        ForEach(sourceTabs, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(selectedSourceTab.wrappedValue.title)
                }
                .fixedSize()
            }
        } else {
            Text(.Library.gameCount(items.count)).foregroundStyle(.secondary)
        }
    }

    private var compatibilityMenu: some View {
        Menu {
            compatibilityButton(.Library.all, count: sourceScopedItems.count, isSelected: selectedCompatibility.isEmpty) {
                compatibilityFilters = ""
            }
            Divider()
            ForEach(LibraryCompatibilityFilter.allCases, id: \.self) { value in
                let count = sourceScopedItems.lazy.filter { LibraryProjector.compatibilityFilter($0) == value }.count
                let isSelected = selectedCompatibility.contains(value)
                compatibilityButton(value.title, count: count, isSelected: isSelected) {
                    compatibilityFilters = selectedCompatibility == [value] ? "" : serialized(Set([value]))
                }
                .disabled(count == 0 && !isSelected)
            }
        } label: {
            Text(.Library.compatibilityTitle)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundStyle(.secondary)
    }

    private func compatibilityButton(
        _ title: LocalizedStringResource,
        count: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Toggle(isOn: Binding(get: { isSelected }, set: { _ in action() })) {
            Text(verbatim: "\(String(localized: title)) (\(count.formatted()))")
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker(.Library.sortBy, selection: $sort) {
                ForEach(LibrarySort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Picker(.Library.groupBy, selection: $grouping) {
                ForEach(LibraryGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(sort.title)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help(Text(.Library.filterAndSort))
        .accessibilityLabel(Text(.Library.filterAndSort))
        .accessibilityValue(Text(sort.title))
    }

    @ViewBuilder private var coverSizeSlider: some View {
        if contentWidth >= 760 {
            Slider(value: $coverSize, in: LibraryCoverSize.range) {
                Text(.Library.coverSize)
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 96)
            .help(Text(.Library.coverSize))
        }
    }

    private var activeFilterTokens: some View {
        HStack(spacing: 8) {
            ForEach(activeFilters) { filter in
                Button(action: filter.remove) {
                    Label(filter.title, systemImage: "xmark")
                        .labelStyle(BorealTokenLabelStyle())
                }
                .buttonStyle(.plain)
                .help(Text(.Library.removeFilter))
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
            }
            if activeFilters.count > 1 {
                Button(.Library.clearAll) { clearFilters() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.vertical, 10)
    }

    private var noResults: some View {
        ContentUnavailableView {
            Label(
                favoritesOnly ? .Library.noFavoritesYet : .Library.noMatchingItems,
                systemImage: favoritesOnly ? "heart" : "line.3.horizontal.decrease.circle"
            )
        } description: {
            Text(
                favoritesOnly
                    ? .Library.favoritesEmptyDescription
                    : (searchText.isEmpty
                        ? .Library.noItemsMatchSelectedFilters
                        : .Library.noItemsMatchSearch(searchText))
            )
        } actions: {
            if !favoritesOnly {
                Button(.Library.clearSearchAndFilters) { searchText = ""; clearFilters() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                if showsHighlights {
                    VStack(alignment: .leading, spacing: BorealSpacing.group) {
                        if !recentItems.isEmpty { continuePlayingSection }
                        if !attentionItems.isEmpty { attentionSection }
                    }
                    .padding(.horizontal, pageInset)
                    .padding(.top, 12)
                    .padding(.bottom, BorealSpacing.tight)
                    .animation(motion.reorder, value: recentItems.map(\.id))
                }

                Section {
                    VStack(alignment: .leading, spacing: BorealSpacing.section) {
                        if !producerFilter.isEmpty {
                            // The section already brings its own page margin.
                            discoveryProducerSection.padding(.horizontal, -pageInset)
                        }
                        ForEach(groups) { group in groupSection(group) }
                        if showsSavedDiscoveryGames { SavedDiscoveryGamesView(searchText: searchText) }
                    }
                    .padding(.horizontal, pageInset)
                    .padding(.top, BorealSpacing.group)
                    .padding(.bottom, BorealSpacing.section)
                } header: {
                    filterBar
                }
            }
            .animation(motion.panel, value: pendingFavoriteRemovals)
            .animation(layoutAnimation, value: gridLayout)
        }
        .simultaneousGesture(pinchToResizeCovers)
    }

    /// Everything that rearranges the covers. Dragging the size slider follows
    /// the pointer directly and only a new column count is animated.
    private var gridLayout: LibraryGridLayout {
        let spacing: CGFloat = 20
        return LibraryGridLayout(
            columns: Int((contentWidth - pageInset * 2 + spacing) / (CGFloat(coverSize) + spacing)),
            sort: sort,
            grouping: grouping,
            searchText: searchText,
            filters: [sourceFilters, availabilityFilters, compatibilityFilters, producerFilter],
            favoritesOnly: favoritesOnly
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

    private func groupSection(_ group: LibraryGroup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title = group.title, showsHeader(for: group) {
                BorealSectionHeader(title, detail: Text(group.items.count.formatted())) {
                    if grouping == .source, let source = group.source { syncButton(for: source) }
                }
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: coverSize, maximum: coverSize * 1.4), spacing: 20, alignment: .top)],
                alignment: .leading,
                spacing: 26
            ) {
                ForEach(group.items) { item in gridItem(item) }
            }
        }
    }

    private var table: some View {
        Table(of: LibraryItem.self) {
            TableColumn(.Library.name, content: { (item: LibraryItem) in
                Button { select(item) } label: {
                    HStack(spacing: 9) {
                        itemIcon(item, compact: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).fontWeight(.medium).lineLimit(1)
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .contextMenu { itemContextMenu(item) }
            })
            .width(min: 220, ideal: 300)
            TableColumn(.Library.source, content: { (item: LibraryItem) in
                Text(item.source.title).foregroundStyle(.secondary)
            })
            .width(min: 90, ideal: 120)
            TableColumn(.Library.status, content: { (item: LibraryItem) in
                HStack(spacing: 7) {
                    BorealStatusDot(tone: statusTone(item), isActive: item.running)
                    Text(item.localizedStatusText)
                }
            })
            .width(min: 105, ideal: 135)
            TableColumn(.Library.compatibilityTitle, content: { (item: LibraryItem) in
                Text(item.localizedCompatibilityText)
                    .foregroundStyle(item.compatibility == .unknown && !item.supportsNativeMacOS ? .secondary : .primary)
            })
                .width(min: 115, ideal: 145)
            TableColumn(.Library.lastUsed, content: { (item: LibraryItem) in
                if let lastUsed = item.lastUsed {
                    Text(lastUsed, format: Date.FormatStyle(date: .abbreviated))
                        .foregroundStyle(.primary)
                } else {
                    Text(.Library.never).foregroundStyle(.secondary)
                }
            })
            .width(min: 90, ideal: 110)
            TableColumn(.Library.playtime, content: { (item: LibraryItem) in
                Text(playtime(item.playtimeMinutes)).foregroundStyle(item.playtimeMinutes == nil ? .tertiary : .secondary)
            })
            .width(min: 70, ideal: 85)
        } rows: {
            ForEach(items) { item in
                TableRow(item)
            }
        }
    }

    private var groups: [LibraryGroup] {
        switch grouping {
        case .none:
            [LibraryGroup(id: "all", title: nil, source: nil, items: items)]
        case .source:
            LibrarySourceFilter.allCases.compactMap { source in
                let values = items.filter { $0.source == source }
                return values.isEmpty ? nil : LibraryGroup(id: source.rawValue, title: source.title, source: source, items: values)
            }
        case .availability:
            [
                ("needsAttention", .Library.needsAttention, { (item: LibraryItem) in item.needsAttention }),
                ("readyToPlay", .Library.readyToPlay, { (item: LibraryItem) in !item.needsAttention && item.readyToPlay }),
                ("installed", .Library.installed, { (item: LibraryItem) in !item.needsAttention && !item.readyToPlay && item.installed }),
                ("available", .Library.available, { (item: LibraryItem) in !item.installed })
            ].compactMap { id, title, matches in
                let values = items.filter(matches)
                return values.isEmpty ? nil : LibraryGroup(id: id, title: title, source: nil, items: values)
            }
        case .compatibility:
            LibraryCompatibilityFilter.allCases.compactMap { value in
                let values = items.filter { LibraryProjector.compatibilityFilter($0) == value }
                return values.isEmpty ? nil : LibraryGroup(id: value.rawValue, title: value.title, source: nil, items: values)
            }
        }
    }

    private var attentionItems: [LibraryItem] {
        Array(sourceScopedItems.filter(\.needsAttention).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.prefix(4))
    }

    private var recentItems: [LibraryItem] {
        Array(
            sourceScopedItems
                .filter { $0.lastUsed != nil && !$0.needsAttention }
                .sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
                .prefix(5)
        )
    }

    private var attentionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(.Library.needsAttention, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.primary, .orange)
                .help(Text(.Library.attentionDescription))
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220), spacing: 12)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(attentionItems) { item in
                    Button { select(item) } label: {
                        HStack(spacing: 10) {
                            itemIcon(item, compact: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).fontWeight(.medium).lineLimit(1)
                                Text(item.localizedStatusText)
                                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .borealSurface()
    }

    /// The most recent game takes the lead, up to four earlier ones follow.
    @ViewBuilder private var continuePlayingSection: some View {
        if let featured = recentItems.first {
            let available = max(0, contentWidth - pageInset * 2)
            let others = Array(recentItems.dropFirst())
            if others.isEmpty {
                featuredCard(featured, height: 270).borealEntrance()
            } else if available >= 860 {
                let shown = Array(others.prefix(others.count == 3 ? 2 : 4))
                let rows = shown.count > 1 ? 2 : 1
                let columns = shown.count > 2 ? 2 : 1
                HStack(spacing: 14) {
                    featuredCard(featured, height: 278).borealEntrance()
                    recentGrid(shown, columns: columns, height: (278 - CGFloat(rows - 1) * 14) / CGFloat(rows))
                        .frame(width: available * (columns == 2 ? 0.4 : 0.28))
                }
            } else {
                VStack(spacing: 14) {
                    featuredCard(featured, height: 240).borealEntrance()
                    recentGrid(Array(others.prefix(others.count == 3 ? 2 : 4)), columns: 2, height: 112)
                }
            }
        }
    }

    private func recentGrid(_ items: [LibraryItem], columns: Int, height: CGFloat) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                recentTile(item, height: height).borealEntrance(step: index + 1)
            }
        }
    }

    private func featuredCard(_ item: LibraryItem, height: CGFloat) -> some View {
        artworkTile(item, height: height, cornerRadius: BorealRadius.feature) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.title.weight(.bold)).lineLimit(2)
                Text(verbatim: featuredMetadata(item)).font(.body).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
            }
            .padding(.leading, 22)
            .padding(.bottom, 20)
            // Leaves room for the button, which sits above this label.
            .padding(.trailing, 190)
        }
        .accessibilityLabel(Text(.Library.continueGame(item.name)))
        .overlay(alignment: .bottomTrailing) {
            Button(quickActionTitle(item), systemImage: quickActionSymbol(item)) { quickAction(item) }
                .buttonStyle(BorealPrimaryActionButtonStyle())
                .environment(\.colorScheme, .dark)
                .frame(maxWidth: 170, alignment: .trailing)
                .padding(20)
        }
        .contextMenu { itemContextMenu(item) }
    }

    private func recentTile(_ item: LibraryItem, height: CGFloat) -> some View {
        artworkTile(item, height: height, cornerRadius: BorealRadius.surface) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(verbatim: lastPlayedText(item)).font(.callout).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
            }
            .padding(12)
        }
        .contextMenu { itemContextMenu(item) }
    }

    private func artworkTile<Caption: View>(
        _ item: LibraryItem,
        height: CGFloat,
        cornerRadius: CGFloat,
        @ViewBuilder caption: () -> Caption
    ) -> some View {
        let caption = caption()
        return LibraryGridHoverContainer { hovering in
            Button { select(item) } label: {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .overlay {
                        featuredArtwork(item)
                            .id(item.id)
                            .scaleEffect(hovering && !reduceMotion ? 1.045 : 1)
                            .animation(motion.zoom, value: hovering)
                    }
                    .overlay { BorealArtworkScrim() }
                    .overlay(alignment: .bottomLeading) { caption.foregroundStyle(.white) }
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .buttonStyle(LibraryArtworkButtonStyle())
        }
    }

    @ViewBuilder private func featuredArtwork(_ item: LibraryItem) -> some View {
        switch item.kind {
        case .application(let app):
            if let image = ArtworkImageCache.customImage(
                processedPath: app.customArtworkPath,
                originalPath: app.customArtworkOriginalPath
            ) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                BorealArtworkPlaceholder(symbol: app.iconSymbol, symbolSize: 64)
            }
        case .storeGame(let game):
            GeometryReader { geometry in
                GameArtworkView(
                    game: game,
                    width: geometry.size.width,
                    height: geometry.size.height,
                    usesCustomArtwork: false,
                    kind: .hero,
                    displayMode: .fill,
                    showsChrome: false
                )
            }
        }
    }

    private func featuredMetadata(_ item: LibraryItem) -> String {
        var parts = [item.running ? String(localized: item.localizedStatusText) : lastPlayedText(item)]
        if let minutes = item.playtimeMinutes, minutes > 0 { parts.append(String(localized: playtime(minutes))) }
        parts.append(String(localized: item.source.title))
        return parts.joined(separator: " · ")
    }

    private func lastPlayedText(_ item: LibraryItem) -> String {
        guard let date = item.lastUsed else { return String(localized: .Library.notPlayedYet) }
        return date.formatted(Date.RelativeFormatStyle(presentation: .named, capitalizationContext: .beginningOfSentence))
    }

    private func showsHeader(for group: LibraryGroup) -> Bool {
        grouping != .none && !(grouping == .source && groups.count == 1)
    }

    private func gridItem(_ item: LibraryItem) -> some View {
        LibraryGridHoverContainer { hovering in
            gridItemCard(item, hovering: transitionPhase == .library && hovering)
        }
        .borealEntrance(gate: entranceGate)
        .zIndex(isSelectedTransitionItem(item) ? 100 : 0)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
    }

    private func gridItemCard(_ item: LibraryItem, hovering: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            cover(item, hovering: hovering)
            Button { select(item) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if statusTone(item) != .neutral { BorealStatusDot(tone: statusTone(item), isActive: item.running) }
                        Text(verbatim: statusLine(item)).lineLimit(1)
                        Spacer(minLength: 4)
                        compatibilitySymbol(item)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.name)
            .accessibilityLabel(Text(verbatim: "\(item.name), \(String(localized: item.source.title)), \(String(localized: item.localizedCompatibilityText)), \(statusLine(item))"))
        }
        .modifier(LibraryCardContextMenuModifier(menu: erasedItemContextMenu(item)))
    }

    private func cover(_ item: LibraryItem, hovering: Bool) -> some View {
        let shape = RoundedRectangle(
            cornerRadius: isSelectedTransitionItem(item) ? BorealRadius.surface : BorealRadius.artwork,
            style: .continuous
        )
        return Button { select(item) } label: {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { transitionableLibraryArtwork(item) }
                .overlay { BorealArtworkScrim(strength: 0.7).opacity(hovering ? 1 : 0) }
                .clipShape(shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
                .contentShape(shape)
        }
        .buttonStyle(LibraryArtworkButtonStyle())
        .borealCoverTilt(isActive: hovering)
        // The caption below already names the game and opens the same page.
        .accessibilityHidden(true)
        .onDrop(
            of: [UTType.image.identifier, UTType.fileURL.identifier],
            isTargeted: nil,
            perform: { providers in handleArtworkDrop(providers, for: item) }
        )
        .overlay(alignment: .topTrailing) {
            favoriteButton(for: item, isHovered: hovering).padding(2)
        }
        .overlay(alignment: .bottom) {
            if hovering {
                coverActions(item)
                    .padding(10)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 10)))
            }
        }
        .shadow(color: .black.opacity(hovering ? 0.3 : 0.14), radius: hovering ? 16 : 5, y: hovering ? 9 : 2)
        .scaleEffect(motion.interactionScale(isHovered: hovering))
        .animation(motion.lift ?? motion.control, value: hovering)
    }

    private func coverActions(_ item: LibraryItem) -> some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                Button(quickActionTitle(item), systemImage: quickActionSymbol(item)) { quickAction(item) }
                Button(quickActionTitle(item), systemImage: quickActionSymbol(item)) { quickAction(item) }
                    .labelStyle(.iconOnly)
                    .help(Text(quickActionTitle(item)))
            }
            .buttonStyle(BorealPrimaryActionButtonStyle(compact: true))
            Spacer(minLength: 0)
            Menu {
                erasedItemContextMenu(item)
            } label: {
                BorealCircleActionLabel(symbol: "ellipsis", size: 34)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text(.Library.moreActions))
            .accessibilityLabel(Text(.Library.moreActions))
        }
        .environment(\.colorScheme, .dark)
    }

    private func statusLine(_ item: LibraryItem) -> String {
        let status: LocalizedStringResource
        if item.running || item.needsAttention {
            return String(localized: item.localizedStatusText)
        } else if item.readyToPlay {
            status = .Library.installed
        } else {
            status = item.status == .available ? .Library.notInstalled : item.localizedStatusText
        }
        if item.installed, let minutes = item.playtimeMinutes, minutes > 0 {
            return "\(String(localized: status)) · \(String(localized: playtime(minutes)))"
        }
        if !item.installed, let bytes = item.storageBytes, bytes > 0 {
            return "\(String(localized: status)) · \(item.storageIsEstimate ? "≈ " : "")\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        }
        return String(localized: status)
    }

    @ViewBuilder private func compatibilitySymbol(_ item: LibraryItem) -> some View {
        if item.supportsNativeMacOS || item.compatibility != .unknown {
            Image(systemName: item.supportsNativeMacOS ? "apple.logo" : item.compatibility.symbol)
                .font(.caption)
                .foregroundStyle(item.supportsNativeMacOS ? BorealStatusTone.neutral.color : item.compatibility.tone.color)
                .help(Text(item.localizedCompatibilityText))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func libraryCardArtwork(_ item: LibraryItem) -> some View {
        switch item.kind {
        case .application(let app):
            if let image = ArtworkImageCache.customImage(
                processedPath: app.customArtworkPath,
                originalPath: app.customArtworkOriginalPath
            ) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                BorealArtworkPlaceholder(symbol: app.iconSymbol, symbolSize: 56)
            }
        case .storeGame(let game):
            GeometryReader { geometry in
                GameArtworkView(
                    game: game,
                    width: geometry.size.width,
                    height: geometry.size.height,
                    showsChrome: false
                )
            }
        }
    }

    @ViewBuilder private func transitionableLibraryArtwork(_ item: LibraryItem) -> some View {
        if case .storeGame(let game) = item.kind,
           (transitionPhase == .opening || transitionPhase == .closing) {
            libraryCardArtwork(item)
                .matchedGeometryEffect(
                    id: game.id,
                    in: transitionNamespace,
                    isSource: transitionPhase != .closing
                )
        } else {
            libraryCardArtwork(item)
        }
    }

    private func isSelectedTransitionItem(_ item: LibraryItem) -> Bool {
        guard case .storeGame(let game) = item.kind else { return false }
        return selectedTransitionGameID == game.id
    }

    private func favoriteButton(for item: LibraryItem, isHovered: Bool) -> some View {
        let favorite = store.isFavorite(key: item.favoriteKey)
        return FavoriteButton(
            isFavorite: favorite,
            isHovered: isHovered,
            revealsOnHover: true,
            helpText: String(localized: favorite ? .Library.removeFromFavorites : .Library.addToFavorites),
            accessibilityText: String(localized: favorite ? .Library.removeItemFromFavorites(item.name) : .Library.addItemToFavorites(item.name))
        ) {
            toggleFavorite(item, wasFavorite: favorite)
        }
    }

    private func toggleFavorite(_ item: LibraryItem, wasFavorite: Bool) {
        let key = item.favoriteKey
        withAnimation(motion.control) {
            store.toggleFavorite(key: key)
            if favoritesOnly, wasFavorite {
                pendingFavoriteRemovals.insert(key)
            } else {
                pendingFavoriteRemovals.remove(key)
            }
        }

        guard favoritesOnly, wasFavorite else { return }
        let removalDelay = reduceMotion ? 0.08 : 0.18
        DispatchQueue.main.asyncAfter(deadline: .now() + removalDelay) {
            guard pendingFavoriteRemovals.contains(key) else { return }
            withAnimation(motion.panel) {
                pendingFavoriteRemovals.remove(key)
            }
        }
    }

    @ViewBuilder private func itemIcon(_ item: LibraryItem, compact: Bool) -> some View {
        switch item.kind {
        case .application(let app):
            AppIconView(symbol: app.iconSymbol, size: compact ? 32 : 92)
        case .storeGame(let game):
            GameArtworkView(
                game: game,
                width: compact ? 32 : 148,
                height: compact ? 44 : 222,
                cornerRadius: compact ? 5 : BorealRadius.artwork
            )
        }
    }

    @ViewBuilder private func itemContextMenu(_ item: LibraryItem) -> some View {
        switch item.kind {
        case .application(let app):
            appContextMenu(app)
            Divider()
            customArtworkMenu(for: item)
            Divider()
            Button(.Library.removeFromLibrary, systemImage: "rectangle.badge.minus", role: .destructive) {
                libraryRemovalCandidate = item
            }
        case .storeGame:
            if item.readyToPlay || item.running {
                Button(quickActionTitle(item), systemImage: quickActionSymbol(item)) { quickAction(item) }
                Divider()
            }
            Button(.Library.showDetails, systemImage: "info.circle") { select(item) }
            Divider()
            customArtworkMenu(for: item)
            Divider()
            Button(.Library.removeFromLibrary, systemImage: "rectangle.badge.minus", role: .destructive) {
                libraryRemovalCandidate = item
            }
            if case .storeGame(let game) = item.kind,
               store.isInstalled(game),
               [.epic, .gog].contains(game.provider) {
                Divider()
                Button(.Library.uninstall, systemImage: "trash", role: .destructive) {
                    uninstallCandidate = game
                }
            }
        }
    }

    private func erasedItemContextMenu(_ item: LibraryItem) -> AnyView {
        AnyView(itemContextMenu(item))
    }

    private struct LibraryCardContextMenuModifier: ViewModifier {
        let menu: AnyView

        func body(content: Content) -> some View {
            content.contextMenu {
                menu
            }
        }
    }

    private struct LibraryArtworkButtonStyle: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .scaleEffect(BorealMotionEnvironment(reduceMotion: reduceMotion).interactionScale(isPressed: configuration.isPressed))
                .opacity(configuration.isPressed ? 0.86 : 1)
                .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).instant, value: configuration.isPressed)
        }
    }

    @ViewBuilder private func customArtworkMenu(for item: LibraryItem) -> some View {
        Button(itemHasCustomArtwork(item) ? "Edit Cover…" : "Change Cover…", systemImage: "photo.on.rectangle") {
            chooseCustomArtwork(for: item)
        }
        if itemHasCustomArtwork(item) {
            Button("Reset to Default", systemImage: "arrow.uturn.backward") {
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
        panel.title = "Change Cover"
        panel.message = "Select an image to crop for this game's cover."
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

    @ViewBuilder private func syncButton(for source: LibrarySourceFilter) -> some View {
        if let provider = provider(source) {
            if libraryIsSyncing(provider) {
                ProgressView().controlSize(.small).help(Text(.Library.importingLibrary(provider.rawValue)))
            } else {
                Button(.Library.refresh, systemImage: "arrow.clockwise") {
                    store.syncLibrary(provider)
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(Text(.Library.refreshLibrary))
            }
        }
    }

    private func provider(_ source: LibrarySourceFilter) -> GameLibraryProvider? {
        switch source {
        case .boreal: nil
        case .steam: .steam
        case .epic: .epic
        case .gog: .gog
        }
    }

    private func libraryIsSyncing(_ provider: GameLibraryProvider) -> Bool {
        store.isLibrarySyncing(provider)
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

    private func quickActionTitle(_ item: LibraryItem) -> LocalizedStringResource {
        if item.running { return .Library.stop }
        if item.needsAttention { return .Library.details }
        if item.isInstallerOnly { return .Library.runInstaller }
        if item.readyToPlay { return .Library.play }
        if item.installed { return .Library.prepare }
        return .Library.install
    }

    private func quickActionSymbol(_ item: LibraryItem) -> String {
        if item.running { return "stop.fill" }
        if item.needsAttention { return "exclamationmark.triangle.fill" }
        if item.isInstallerOnly { return "shippingbox.fill" }
        if item.readyToPlay { return "play.fill" }
        if item.installed { return "wand.and.stars" }
        return "arrow.down.circle.fill"
    }

    private func statusTone(_ item: LibraryItem) -> BorealStatusTone {
        if item.needsAttention { return .attention }
        return item.readyToPlay || item.running ? .positive : .neutral
    }

    private func playtime(_ minutes: Int?) -> LocalizedStringResource {
        guard let minutes else { return .Library.emDash }
        if minutes == 0 { return .Library.notPlayed }
        if minutes < 60 { return .Library.playtimeMinutesValue(minutes) }
        let hours = (Double(minutes) / 60).formatted(.number.precision(.fractionLength(1)))
        return .Library.playtimeHoursValue(hours)
    }

    private func clearFilters() {
        sourceFilters = ""
        availabilityFilters = ""
        compatibilityFilters = ""
        producerFilter = ""
    }

    private func toggle<Value>(_ value: Value, raw: Binding<String>) where Value: RawRepresentable & Hashable, Value.RawValue == String {
        var values = rawSet(raw.wrappedValue, as: Value.self)
        if values.contains(value) { values.remove(value) } else { values.insert(value) }
        raw.wrappedValue = serialized(values)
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
        Divider()
        Button(.Library.remove, systemImage: "trash", role: .destructive) { removeCandidate = app }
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

struct CustomCoverEditorView: View {
    let title: String
    let sourceLabel: String
    let statusLabel: String
    let onCancel: () -> Void
    let onSave: (Data, Data, ArtworkCrop) -> Void

    @State private var sourceData: Data
    @State private var sourceImage: NSImage?
    @State private var crop: ArtworkCrop
    @State private var dragStartCrop: ArtworkCrop?
    @State private var zoomStart: Double?

    init(
        title: String,
        sourceLabel: String,
        statusLabel: String,
        sourceData: Data,
        initialCrop: ArtworkCrop,
        onCancel: @escaping () -> Void,
        onSave: @escaping (Data, Data, ArtworkCrop) -> Void
    ) {
        self.title = title
        self.sourceLabel = sourceLabel
        self.statusLabel = statusLabel
        self.onCancel = onCancel
        self.onSave = onSave
        _sourceData = State(initialValue: sourceData)
        _sourceImage = State(initialValue: NSImage(data: sourceData))
        _crop = State(initialValue: initialCrop)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Change Cover").font(.title2.weight(.semibold))
                    Text(title).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
            }

            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Crop preview").font(.headline)
                    cropCanvas
                    HStack {
                        Text("Zoom").font(.caption.weight(.semibold))
                        Slider(value: $crop.scale, in: 1...3)
                            .frame(width: 180)
                        Text("\(crop.scale, format: .number.precision(.fractionLength(1)))×")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Button("Reset Crop", systemImage: "arrow.counterclockwise") {
                        crop = .centered
                    }
                    .buttonStyle(.borderless)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Library preview").font(.headline)
                    cardPreview
                    Text("The preview uses the same 2:3 cover ratio as the library card.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack(spacing: 10) {
                Button("Choose Image…", systemImage: "photo.on.rectangle") {
                    chooseReplacementImage()
                }
                Button("Paste Image", systemImage: "clipboard") {
                    pasteImage()
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(sourceImage == nil)
            }
        }
        .padding(24)
        .frame(minWidth: 700, minHeight: 560)
        .onPasteCommand(of: [UTType.image]) { _ in
            pasteImage()
        }
    }

    private var cropCanvas: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let sourceImage {
                    Image(nsImage: sourceImage)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(crop.scale)
                        .offset(
                            x: crop.offsetX * geometry.size.width * 0.5,
                            y: crop.offsetY * geometry.size.height * 0.5
                        )
                } else {
                    ContentUnavailableView("Image unavailable", systemImage: "photo")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.accentColor.opacity(0.8), lineWidth: 2)
            }
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .simultaneousGesture(zoomGesture)
        }
        .frame(width: 280, height: 420)
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStartCrop == nil { dragStartCrop = crop }
                guard let start = dragStartCrop else { return }
                let nextX = start.offsetX + value.translation.width / 140
                let nextY = start.offsetY + value.translation.height / 210
                crop.offsetX = min(1, max(-1, nextX))
                crop.offsetY = min(1, max(-1, nextY))
            }
            .onEnded { _ in
                dragStartCrop = nil
            }
    }

    private var zoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                if zoomStart == nil { zoomStart = crop.scale }
                crop.scale = min(3, max(1, (zoomStart ?? 1) * value))
            }
            .onEnded { _ in
                zoomStart = nil
            }
    }

    private var cardPreview: some View {
        VStack(alignment: .leading, spacing: 9) {
            Group {
                if let image = croppedImage() {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    BorealArtworkPlaceholder()
                }
            }
            .frame(width: 200, height: 300)
            .clipShape(RoundedRectangle(cornerRadius: BorealRadius.artwork, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold)).lineLimit(1)
                Text(verbatim: "\(sourceLabel) · \(statusLabel)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: 200)
    }

    private func chooseReplacementImage() {
        let panel = NSOpenPanel()
        panel.title = "Choose Image"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let image = NSImage(data: data) else { return }
        sourceData = data
        sourceImage = image
        crop = .centered
    }

    private func pasteImage() {
        guard let image = NSImage(pasteboard: NSPasteboard.general), let data = image.tiffRepresentation else { return }
        sourceData = data
        sourceImage = image
        crop = .centered
    }

    private func save() {
        guard let renderedData = renderedImageData() else { return }
        onSave(sourceData, renderedData, crop)
    }

    private func croppedImage() -> NSImage? {
        guard let sourceImage,
              let sourceCGImage = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let sourceWidth = CGFloat(sourceCGImage.width)
        let sourceHeight = CGFloat(sourceCGImage.height)
        let targetAspect: CGFloat = 2 / 3
        let baseWidth = min(sourceWidth, sourceHeight * targetAspect)
        let baseHeight = baseWidth / targetAspect
        let cropWidth = baseWidth / min(3, max(1, crop.scale))
        let cropHeight = baseHeight / min(3, max(1, crop.scale))
        let availableX = max(0, sourceWidth - cropWidth)
        let availableY = max(0, sourceHeight - cropHeight)
        let originX = (availableX / 2) - crop.offsetX * (availableX / 2)
        let originY = (availableY / 2) - crop.offsetY * (availableY / 2)
        let imageBounds = CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
        let rect = CGRect(x: originX, y: originY, width: cropWidth, height: cropHeight)
            .integral
            .intersection(imageBounds)
        guard rect.width > 0, rect.height > 0 else { return nil }
        guard let cropped = sourceCGImage.cropping(to: rect) else { return nil }
        return NSImage(cgImage: cropped, size: NSSize(width: 600, height: 900))
    }

    private func renderedImageData() -> Data? {
        guard let image = croppedImage(),
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: 600,
                  pixelsHigh: 900,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bitmapFormat: [],
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(
            in: NSRect(x: 0, y: 0, width: 600, height: 900),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}

private struct LibraryGroup: Identifiable {
    let id: String
    let title: LocalizedStringResource?
    let source: LibrarySourceFilter?
    let items: [LibraryItem]
}

private struct ActiveLibraryFilter: Identifiable {
    let id: String
    let title: LocalizedStringResource
    let remove: () -> Void
}

private struct LibraryGridLayout: Equatable {
    let columns: Int
    let sort: LibrarySort
    let grouping: LibraryGrouping
    let searchText: String
    let filters: [String]
    let favoritesOnly: Bool
}

/// Cover width in the grid, shared by the slider, the pinch and the View menu.
enum LibraryCoverSize {
    static let storageKey = "libraryCoverSize"
    static let standard = 168.0
    static let range = 132.0...260.0
    static let step = 24.0

    static func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }
}

private struct LibraryGridHoverContainer<Content: View>: View {
    @State private var hovering = false
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(hovering)
            .onHover { value in
                guard value != hovering else { return }
                hovering = value
            }
    }
}

private func rawSet<Value>(_ raw: String, as type: Value.Type) -> Set<Value> where Value: RawRepresentable & Hashable, Value.RawValue == String {
    Set(raw.split(separator: ",").compactMap { Value(rawValue: String($0)) })
}

private func serialized<Value>(_ values: Set<Value>) -> String where Value: RawRepresentable, Value.RawValue == String {
    values.map(\.rawValue).sorted().joined(separator: ",")
}
