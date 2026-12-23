//
//  ContentView.swift
//  Boreal
//
//  Created by Dominik on 24/08/2026.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: SidebarDestination
    @State private var libraryPath: [LibraryRoute] = []
    @Namespace private var gameTransitionNamespace
    @State private var gameTransitionState = GameDetailsTransitionState.library
    @State private var searchText = ""
    @State private var discoverySearchText = ""
    @AppStorage("libraryStyle") private var libraryStyle = LibraryStyle.grid
    @AppStorage("librarySort") private var librarySort = LibrarySort.nameAscending
    @AppStorage("librarySortReversed") private var librarySortReversed = false
    @AppStorage("libraryGrouping") private var libraryGrouping = LibraryGrouping.source
    @AppStorage("libraryCardSize") private var libraryCardSize = LibraryCardSize.medium
    @AppStorage("librarySourceFilters") private var librarySourceFilters = LibraryFilterPreference<LibrarySourceFilter>()
    @AppStorage("libraryAvailabilityFilters") private var libraryAvailabilityFilters = LibraryFilterPreference<LibraryAvailabilityFilter>()
    @AppStorage("libraryCompatibilityFilters") private var libraryCompatibilityFilters = LibraryFilterPreference<LibraryCompatibilityFilter>()
    @AppStorage("libraryProducerFilter") private var libraryProducerFilter = ""
    @State private var libraryProjection = LibraryProjectionCache()
    @FocusState private var isSearchFocused: Bool
    @State private var showsImporter = false
    @State private var showsGameDiscovery = false
    @State private var installCandidate: InstallCandidate?
    @State private var showsNewEnvironment = false
    @State private var newEnvironmentName = ""
    @State private var controllerManager = ControllerManager.shared
    @AppStorage("developerMode") private var developerMode = false
    @AppStorage("consoleModeEnabled") private var consoleModeEnabled = false
    @AppStorage("consoleModeAutoEnter") private var consoleModeAutoEnter = true
    @AppStorage("consoleModeReturnAfterGame") private var consoleModeReturnAfterGame = true
    @State private var showsControllerPrompt = false
    @State private var hadRunningGame = false
    @State private var hasNativeRunningGame = false

    private var motion: BorealMotionEnvironment {
        BorealMotionEnvironment(reduceMotion: reduceMotion)
    }

    enum LibraryStyle: String, CaseIterable { case grid, list }

    private static let savedScopeKey = "libraryScope"

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.savedScopeKey).flatMap(LibraryScope.init(rawValue:)) ?? .all
        _selection = State(initialValue: .library(saved == .hidden ? .all : saved))
    }

    var body: some View {
        Group {
            if consoleModeEnabled {
                ConsoleModeView(exit: { consoleModeEnabled = false })
            } else {
                desktopBody
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .borealControllerConnected)) { _ in
            guard consoleModeAutoEnter, !consoleModeEnabled, !showsControllerPrompt else { return }
            showsControllerPrompt = true
        }
        .onChange(of: consoleModeEnabled) { _, enabled in
            synchronizeFullscreen(enabled: enabled)
        }
        .onChange(of: runningOverlayGames) { _, games in
            if !games.isEmpty {
                if !hadRunningGame, consoleModeEnabled { minimizeConsoleWindow() }
                hadRunningGame = true
            }
            if games.isEmpty, !hasNativeRunningGame { finishConsoleGameSession() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .borealNativeGameDidStart)) { _ in
            hasNativeRunningGame = true
            guard consoleModeEnabled else { return }
            hadRunningGame = true
            minimizeConsoleWindow()
        }
        .onReceive(NotificationCenter.default.publisher(for: .borealNativeGameDidStop)) { _ in
            hasNativeRunningGame = false
            if runningOverlayGames.isEmpty { finishConsoleGameSession() }
        }
        .overlay {
            if showsControllerPrompt {
                ControllerConsoleModeDialog(
                    confirm: {
                        showsControllerPrompt = false
                        consoleModeEnabled = true
                    },
                    dismiss: { showsControllerPrompt = false }
                )
            }
        }
    }

    private var desktopBody: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 300)
        } detail: {
            NavigationStack(path: $libraryPath) {
                ZStack {
                    BorealGlassBackdrop()
                    destinationView
                        .opacity(libraryTransitionOpacity)
                        .scaleEffect(libraryTransitionScale)
                        .allowsHitTesting(!isGameTransitionActive)
                        .animation(motion.stateChange, value: gameTransitionState.phase)

                    if let game = transitionGame,
                       isGameTransitionActive {
                        StoreGameDetailView(
                            game: game,
                            onSelectProducer: showProducer,
                            transitionNamespace: gameTransitionState.usesArtworkTransition ? gameTransitionNamespace : nil,
                            transitionPhase: gameTransitionState.phase
                        )
                        .zIndex(100)
                        .transition(gameTransitionState.usesArtworkTransition ? .identity : .opacity)
                    }
                }
                .frame(minWidth: 640, minHeight: 500)
                .navigationTitle(isGameTransitionActive ? transitionTitle : Text(title))
                .toolbar { toolbarContent }
                .navigationDestination(for: LibraryRoute.self) { route in
                    routeView(route)
                }
                .onExitCommand {
                    if isGameTransitionActive { closeGameTransition() }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.windowsExecutable, .windowsInstaller], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { installCandidate = InstallCandidate(url: url) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .installWindowsApp)) { _ in showsImporter = true }
        .onReceive(NotificationCenter.default.publisher(for: .showLibraryGrid)) { _ in showLibrary(style: .grid) }
        .onReceive(NotificationCenter.default.publisher(for: .showLibraryList)) { _ in showLibrary(style: .list) }
        .onReceive(NotificationCenter.default.publisher(for: .refreshLibrary)) { _ in refreshLibrary() }
        .onReceive(NotificationCenter.default.publisher(for: .findInLibrary)) { _ in focusSearch() }
        .onChange(of: runningOverlayGames, initial: true) { _, games in
            GameOverlayController.shared.synchronize(games: games)
        }
        .sheet(item: $installCandidate) { candidate in
            InstallationSheet(candidate: candidate) { installedID in showLibrary(route: .application(installedID)) }.environment(store)
        }
        .sheet(isPresented: $showsGameDiscovery) {
            GameDiscoverySheet().environment(store)
        }
        .alert("New Environment", isPresented: $showsNewEnvironment) {
            TextField("Name", text: $newEnvironmentName)
            Button("Cancel", role: .cancel) { newEnvironmentName = "" }
            Button("Create") {
                store.createEnvironment(named: newEnvironmentName.isEmpty ? "New Environment" : newEnvironmentName)
                newEnvironmentName = ""
                selectDestination(.environments)
            }
        } message: { Text("Create an empty, isolated Windows environment.") }
        .sheet(item: Binding(
            get: { store.presentedIssue },
            set: { store.presentedIssue = $0 }
        )) { issue in
            BorealErrorSheet(
                issue: issue,
                retry: issue.retryApplicationID.map { id in { store.retry(id) } },
                dismiss: { store.presentedIssue = nil }
            )
        }
    }

    private func synchronizeFullscreen(enabled: Bool) {
        // WindowGroup can publish the AppStorage change before its NSWindow is
        // key. Resolve it on the next run-loop turn and use the visible Boreal
        // window as a fallback for controller-driven startup.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else { return }
            let isFullscreen = window.styleMask.contains(.fullScreen)
            if enabled != isFullscreen { window.toggleFullScreen(nil) }
        }
    }

    private func minimizeConsoleWindow() {
        DispatchQueue.main.async {
            borealMainWindow?.miniaturize(nil)
        }
    }

    private func restoreConsoleWindow() {
        DispatchQueue.main.async {
            guard let window = borealMainWindow else { return }
            window.deminiaturize(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func finishConsoleGameSession() {
        guard hadRunningGame else { return }
        hadRunningGame = false
        if consoleModeReturnAfterGame, !controllerManager.controllers.isEmpty {
            restoreConsoleWindow()
            consoleModeEnabled = true
        }
    }

    private var borealMainWindow: NSWindow? {
        NSApp.mainWindow
            ?? NSApp.windows.first { window in
                !(window is NSPanel) && window.canBecomeMain
            }
    }

    private var runningOverlayGames: [OverlayGame] {
        store.applications.compactMap { application in
            guard application.status == .running,
                  !application.isSteamRuntimeHost,
                  !application.isInstallerOnly else { return nil }
            let metadata = store.storeGames.first { $0.storeReference == application.storeReference }
            let graphics = store.overlayGraphics(for: application.id)
            return OverlayGame(
                id: application.id,
                name: application.name,
                launchedAt: application.lastOpened ?? .distantPast,
                performanceLogURL: store.performanceLogURL(for: application.id),
                graphics: application.graphics,
                processIDs: store.performanceProcessIDs(for: application.id),
                gameAPI: graphics.gameAPI,
                translator: graphics.translator,
                hostAPI: graphics.hostAPI,
                runtime: graphics.runtime,
                discordArtworkURL: metadata?.portraitImageURL ?? metadata?.headerImageURL,
                discordStoreURL: metadata?.discordStorePageURL
            )
        }
    }

    private var sidebar: some View {
        let counts = libraryCounts
        return List(selection: sidebarSelection) {
            Section {
                sidebarRow(.discovery, title: .Navigation.discoveryTitle, symbol: "sparkles")
            }

            Section {
                sidebarRow(.library(.all), title: .Navigation.allGamesTitle, symbol: "square.grid.2x2", count: counts.all)
                sidebarRow(.library(.installed), title: .Navigation.installedTitle, symbol: "internaldrive", count: counts.installed)
                sidebarRow(.library(.favorites), title: .Navigation.favoritesTitle, symbol: "heart", count: counts.favorites)
                if counts.hidden > 0 || selection == .library(.hidden) {
                    sidebarRow(.library(.hidden), title: .Navigation.hiddenTitle, symbol: "eye.slash", count: counts.hidden)
                }
            } header: {
                Text(.Navigation.librarySectionTitle)
            }

            Section {
                ForEach([LibrarySourceFilter.steam, .epic, .gog, .boreal], id: \.self) { source in
                    let destination = SidebarDestination.library(.source(source))
                    Button { activate(destination) } label: { BorealStoreSidebarRow(source: source) }
                        .buttonStyle(.plain)
                        .badge(counts[.source(source)])
                        .tag(destination)
                }
            } header: {
                Text(.Navigation.sourcesSectionTitle)
            }

            Section {
                sidebarRow(.downloads, title: .Navigation.downloadsTitle, symbol: "arrow.down.circle", count: store.activeStoreGameOperations.count)
                sidebarRow(.accounts, title: .Navigation.accountsTitle, symbol: "person.crop.circle")
                sidebarRow(.controllers, title: .Navigation.controllerSettingsTitle, symbol: "gamecontroller")
                if developerMode {
                    sidebarRow(.environments, title: .Navigation.environmentsTitle, symbol: "externaldrive")
                }
            } header: {
                Text(.Navigation.servicesSectionTitle)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.cyan.gradient)
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 36, height: 36)
                .shadow(color: .cyan.opacity(0.24), radius: 7, y: 3)

                VStack(alignment: .leading, spacing: 1) {
                    Text("BOREAL")
                        .font(.system(.headline, design: .rounded, weight: .bold))
                        .tracking(1.1)
                    Text("One library. Every world.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                runtimeStatusButton
                SettingsLink {
                    Label(.Navigation.settingsTitle, systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(Text(.Navigation.settingsTitle))
            }
            .padding()
        }
    }

    /// Rows are buttons so that clicking the selected section again also closes game details.
    private func sidebarRow(
        _ destination: SidebarDestination,
        title: LocalizedStringResource,
        symbol: String,
        count: Int = 0
    ) -> some View {
        Button { activate(destination) } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .badge(count)
        .tag(destination)
    }

    private var runtimeStatusButton: some View {
        Button {
            selectDestination(.downloads)
        } label: {
            HStack(spacing: 7) {
                if store.runtimeOperationDetail != nil {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: runtimeFooter.symbol)
                        .foregroundStyle(runtimeFooter.tint)
                }
                Text(runtimeFooter.title).lineLimit(1)
                Image(systemName: controllerManager.detectionState.symbol)
                    .foregroundStyle(controllerTint)
                    .help(controllerHelp)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.caption)
        .foregroundStyle(.secondary)
        .help(Text(runtimeFooter.help))
    }

    @ViewBuilder private var destinationView: some View {
        switch selection {
        case .discovery:
            DiscoveryView(searchText: $discoverySearchText) {
                libraryPath.append(.discoveryGame($0))
            }
            .searchable(text: $discoverySearchText, placement: .toolbar, prompt: Text(.Navigation.searchDiscovery))
            .searchFocused($isSearchFocused)
        case .library(let scope):
            LibraryView(
                scope: scope,
                projection: libraryProjection,
                style: libraryStyle,
                grouping: libraryGrouping,
                cardSize: libraryCardSize,
                searchText: $searchText,
                sort: $librarySort,
                reversed: $librarySortReversed,
                refinements: libraryRefinements,
                installAction: { showsImporter = true },
                openAccountsAction: { selectDestination(.accounts) },
                importAction: { installCandidate = InstallCandidate(url: $0) },
                selectAction: { libraryPath.append(.application($0)) },
                selectStoreGameAction: openGameTransition,
                transitionNamespace: gameTransitionNamespace,
                selectedTransitionGameID: gameTransitionState.selectedGameID,
                transitionPhase: gameTransitionState.phase,
                selectDiscoveryGameAction: { libraryPath.append(.discoveryGame($0)) }
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                if scope == .all, !store.gameDiscoveryCandidates.isEmpty {
                    GameDiscoveryBanner(candidateCount: store.gameDiscoveryCandidates.count) {
                        showsGameDiscovery = true
                    }
                }
            }
            .searchable(text: $searchText, placement: .toolbar, prompt: Text(.Navigation.searchLibrary))
            .searchFocused($isSearchFocused)
        case .accounts: AccountsView()
        case .environments: EnvironmentsView { showsNewEnvironment = true }
        case .downloads: DownloadsView()
        case .controllers: ControllerSettingsView()
        }
    }

    @ViewBuilder private func routeView(_ route: LibraryRoute) -> some View {
        ZStack {
            BorealGlassBackdrop()
            switch route {
            case .application(let id):
                if let app = store.application(id: id) {
                    if app.usesStoreMetadataOnly,
                       let provider = app.storeProvider,
                       let externalID = app.storeExternalID,
                       let game = store.storeGames.first(where: {
                           $0.provider == provider && $0.externalID == externalID
                       }) {
                        StoreGameDetailView(game: game, onSelectProducer: showProducer)
                            .navigationTitle(app.name)
                    } else {
                        AppDetailView(app: app) { libraryPath.removeAll() }
                            .navigationTitle(app.name)
                    }
                } else {
                    ContentUnavailableView("App Not Found", systemImage: "questionmark.app")
                        .navigationTitle("App")
                }
            case .storeGame(let id):
                if let game = store.storeGame(id: id) {
                    StoreGameDetailView(game: game, onSelectProducer: showProducer)
                        .navigationTitle(store.linkedApplication(for: game)?.name ?? game.name)
                } else {
                    ContentUnavailableView("Game Not Found", systemImage: "questionmark.app")
                        .navigationTitle("Game")
                }
            case .discoveryGame(let game):
                DiscoveryGameDetailView(game: game, onSelectProducer: showProducer)
                    .navigationTitle(game.title)
            }
        }
        .frame(minWidth: 640, minHeight: 500)
    }

    private func showProducer(_ producer: String) {
        selectDestination(.library(.all))
        clearRefinements()
        libraryProducerFilter = producer
    }

    private var transitionGame: StoreLibraryGame? {
        guard let id = gameTransitionState.selectedGameID else { return nil }
        return store.storeGame(id: id)
    }

    private var transitionTitle: Text {
        guard let game = transitionGame else { return Text(title) }
        return Text(verbatim: store.linkedApplication(for: game)?.name ?? game.name)
    }

    private var isGameTransitionActive: Bool {
        gameTransitionState.selectedGameID != nil
            && gameTransitionState.phase != .library
    }

    private var libraryTransitionOpacity: Double {
        guard !gameTransitionState.usesArtworkTransition else { return 1 }
        switch gameTransitionState.phase {
        case .library, .opening, .closing: return 1
        case .details: return 0
        }
    }

    private var libraryTransitionScale: CGFloat {
        guard !reduceMotion, !gameTransitionState.usesArtworkTransition else { return 1 }
        return gameTransitionState.phase == .details ? 0.985 : 1
    }

    private func openGameTransition(_ gameID: UUID) {
        guard gameTransitionState.phase == .library,
              store.storeGame(id: gameID) != nil else { return }

        let usesArtworkTransition = libraryStyle == .grid && !reduceMotion
        guard usesArtworkTransition else {
            withAnimation(motion.stateChange) {
                gameTransitionState = GameDetailsTransitionState(selectedGameID: gameID, phase: .details)
            }
            return
        }

        withAnimation(motion.hero, completionCriteria: .logicallyComplete) {
            gameTransitionState = GameDetailsTransitionState(
                selectedGameID: gameID,
                phase: .opening,
                usesArtworkTransition: true
            )
        } completion: {
            guard gameTransitionState.selectedGameID == gameID,
                  gameTransitionState.phase == .opening else { return }
            withAnimation(motion.panel) {
                gameTransitionState.phase = .details
            }
        }
    }

    private func closeGameTransition() {
        guard isGameTransitionActive, gameTransitionState.phase != .closing else { return }

        guard gameTransitionState.usesArtworkTransition,
              let gameID = gameTransitionState.selectedGameID,
              transitionGame != nil else {
            withAnimation(motion.stateChange) {
                gameTransitionState = .library
            }
            return
        }

        withAnimation(motion.hero, completionCriteria: .removed) {
            gameTransitionState.phase = .closing
        } completion: {
            guard gameTransitionState.selectedGameID == gameID,
                  gameTransitionState.phase == .closing else { return }
            withAnimation(motion.panel) {
                gameTransitionState = .library
            }
        }
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        if isGameTransitionActive {
            ToolbarItem(placement: .navigation) {
                Button(action: closeGameTransition) {
                    Label(.Navigation.libraryTitle, systemImage: "chevron.left")
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(gameTransitionState.phase == .closing)
                .help(Text(.Navigation.libraryTitle))
            }
        }

        if showsLibraryToolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                LibraryToolbarControls(
                    style: $libraryStyle,
                    sort: $librarySort,
                    reversed: $librarySortReversed,
                    grouping: $libraryGrouping,
                    cardSize: $libraryCardSize
                )
            }
            ToolbarItem(placement: .primaryAction) {
                if isRefreshingLibrary {
                    ProgressView().controlSize(.small).help(Text(.Library.refreshLibrary))
                } else {
                    Button(action: refreshLibrary) {
                        Label(.Library.refreshLibrary, systemImage: "arrow.clockwise")
                    }
                    .disabled(refreshableProviders.isEmpty)
                    .help(Text(.Library.refreshLibrary))
                }
            }
        }
        if showsLibraryToolbar || (developerMode && selection == .environments) {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(.Library.installWindowsApp, systemImage: "shippingbox") { showsImporter = true }
                    Button(.Library.findInstalledGames, systemImage: "magnifyingglass") { showsGameDiscovery = true }
                    Button(.Library.importSteamLibrary, systemImage: "arrow.triangle.2.circlepath") { store.syncSteamLibrary() }
                        .disabled(store.isLibrarySyncing(.steam))
                    if developerMode {
                        Divider()
                        Button("Create Empty Environment…", systemImage: "externaldrive.badge.plus") { showsNewEnvironment = true }
                    }
                } label: {
                    Label(.Navigation.addTitle, systemImage: "plus")
                }
                .menuIndicator(.hidden)
                .help(Text(.Library.addGamesHelp))
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { consoleModeEnabled = true } label: {
                Label(.Library.openConsoleMode, systemImage: "gamecontroller")
            }
            .help(Text(.Library.openConsoleMode))
        }
    }

    private var showsLibraryToolbar: Bool {
        guard case .library = selection else { return false }
        return libraryPath.isEmpty && !isGameTransitionActive
    }

    private var title: LocalizedStringResource {
        switch selection {
        case .library(let scope): scope.title
        case .discovery: .Navigation.discoveryTitle
        case .accounts: .Navigation.accountsTitle
        case .environments: .Navigation.environmentsTitle
        case .downloads: .Navigation.downloadsTitle
        case .controllers: .Navigation.controllerSettingsTitle
        }
    }

    private var runtimeFooter: (title: LocalizedStringResource, symbol: String, tint: Color, help: LocalizedStringResource) {
        if store.runtimeOperationDetail != nil {
            return (.Navigation.runtimePreparingTitle, "shippingbox", .accentColor, .Navigation.runtimePreparingHelp)
        }
        if store.runtimeStatuses.contains(where: { $0.source == .installed && $0.isVerified }) {
            return (.Navigation.runtimeReadyTitle, "checkmark.circle.fill", .green, .Navigation.runtimeReadyHelp)
        }
        if !store.localRuntimeCandidates.isEmpty {
            return (.Navigation.wineDetectedTitle, "shippingbox.and.arrow.backward.fill", .cyan, .Navigation.wineDetectedHelp)
        }
        if store.runtimeStatuses.contains(where: { $0.state == .available }) {
            return (.Navigation.runtimeAvailableTitle, "arrow.down.circle.fill", .accentColor, .Navigation.runtimeAvailableHelp)
        }
        return (.Navigation.runtimeSetupNeededTitle, "shippingbox", .orange, .Navigation.runtimeSetupNeededHelp)
    }

    private var controllerTint: Color {
        switch controllerManager.detectionState {
        case .ready: .green
        case .unsupported: .red
        case .unavailable: .gray
        }
    }

    private var controllerHelp: LocalizedStringKey {
        switch controllerManager.detectionState {
        case .ready: "Controller detected and ready for Wine"
        case .unsupported: "Controller detected, but it does not expose the extended gamepad profile"
        case .unavailable: "No controller detected"
        }
    }

    private var sidebarSelection: Binding<SidebarDestination?> {
        Binding(
            get: { selection },
            set: { destination in
                // Clearing the selection must not leave the detail column empty.
                if let destination { selectDestination(destination) }
            }
        )
    }

    /// Clicking the current library scope again closes details, then resets its filters.
    private func activate(_ destination: SidebarDestination) {
        if destination == selection, case .library = destination, libraryPath.isEmpty, !isGameTransitionActive {
            clearRefinements()
        } else {
            selectDestination(destination)
        }
    }

    private func selectDestination(_ destination: SidebarDestination, route: LibraryRoute? = nil) {
        // Leaving game details cancels their overlay immediately. Animation
        // completions check the selected game and cannot restore the old screen.
        var transaction = Transaction()
        transaction.disablesAnimations = isGameTransitionActive
        withTransaction(transaction) {
            gameTransitionState = .library
            libraryPath = route.map { [$0] } ?? []
            guard destination != selection else { return }
            selection = destination
            switch destination {
            case .library(let scope):
                clearRefinements()
                UserDefaults.standard.set(scope.rawValue, forKey: Self.savedScopeKey)
            case .discovery:
                discoverySearchText = ""
            case .accounts, .environments, .downloads, .controllers:
                break
            }
        }
    }

    private func showLibrary(style: LibraryStyle? = nil, route: LibraryRoute? = nil) {
        if let style { libraryStyle = style }
        if case .library = selection {
            selectDestination(selection, route: route)
        } else {
            selectDestination(.library(.all), route: route)
        }
    }

    private func clearRefinements() {
        searchText = ""
        libraryRefinements.wrappedValue = LibraryRefinements()
    }

    private var libraryRefinements: Binding<LibraryRefinements> {
        Binding(
            get: {
                LibraryRefinements(
                    sources: librarySourceFilters.values,
                    availability: libraryAvailabilityFilters.values,
                    compatibility: libraryCompatibilityFilters.values,
                    producer: libraryProducerFilter
                )
            },
            set: { value in
                librarySourceFilters = LibraryFilterPreference(value.sources)
                libraryAvailabilityFilters = LibraryFilterPreference(value.availability)
                libraryCompatibilityFilters = LibraryFilterPreference(value.compatibility)
                libraryProducerFilter = value.producer
            }
        )
    }

    private var libraryCounts: LibraryCounts {
        libraryProjection.counts(
            applications: store.applications, storeGames: store.storeGames,
            installations: store.installations, hiddenKeys: store.hiddenLibraryKeys,
            favorites: store.favoriteKeys
        )
    }

    private func focusSearch() {
        switch selection {
        case .library, .discovery:
            // Details have no search field, so return to the list first.
            selectDestination(selection)
        case .accounts, .environments, .downloads, .controllers:
            selectDestination(.library(.all))
        }
        DispatchQueue.main.async { isSearchFocused = true }
    }

    /// Stores that can refresh without asking the user to sign in first.
    private var refreshableProviders: [GameLibraryProvider] {
        var providers: [GameLibraryProvider] = []
        if store.storeGames.contains(where: { $0.provider == .steam }) { providers.append(.steam) }
        if case .connected = store.epicConnectionState { providers.append(.epic) }
        if case .connected = store.gogConnectionState { providers.append(.gog) }
        guard case .library(.source(let source)) = selection else { return providers }
        return providers.filter { $0 == source.provider }
    }

    private var isRefreshingLibrary: Bool {
        refreshableProviders.contains { store.isLibrarySyncing($0) }
    }

    private func refreshLibrary() {
        refreshableProviders.forEach { store.syncLibrary($0) }
    }
}

private extension UTType {
    static let windowsExecutable = UTType(filenameExtension: "exe") ?? .data
    static let windowsInstaller = UTType(filenameExtension: "msi") ?? .data
}

#Preview { ContentView().environment(BorealStore(storageURL: URL(fileURLWithPath: "/tmp/boreal-preview.json"))) }
