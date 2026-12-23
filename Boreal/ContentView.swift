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
    @State private var selection: SidebarDestination? = .library
    @State private var libraryPath: [LibraryRoute] = []
    @Namespace private var gameTransitionNamespace
    @State private var gameTransitionState = GameDetailsTransitionState.library
    @State private var searchText = ""
    @State private var discoverySearchText = ""
    @AppStorage("libraryStyle") private var libraryStyle = LibraryStyle.grid
    @AppStorage("librarySort") private var librarySort = LibrarySort.nameAscending
    @AppStorage("libraryGrouping") private var libraryGrouping = LibraryGrouping.source
    @AppStorage("librarySourceFilters") private var librarySourceFilters = ""
    @AppStorage("libraryAvailabilityFilters") private var libraryAvailabilityFilters = ""
    @AppStorage("libraryCompatibilityFilters") private var libraryCompatibilityFilters = ""
    @AppStorage("libraryProducerFilter") private var libraryProducerFilter = ""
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
                .transition(.opacity)
            }
        }
        .animation(motion.panel, value: showsControllerPrompt)
    }

    private var desktopBody: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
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
                .navigationTitle(navigationTitle)
                .navigationSubtitle(navigationSubtitle)
                // The game page prints its own title over the artwork.
                .toolbar(removing: isGameTransitionActive ? .title : nil)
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
        let counts = sidebarCounts
        return List(selection: sidebarSelection) {
            Section {
                sidebarRow(.discovery, title: .Navigation.discoveryTitle, symbol: "safari")
                sidebarRow(.library, title: .Navigation.libraryTitle, symbol: "square.grid.2x2", count: counts.total)
                sidebarRow(.installed, title: .Navigation.installedTitle, symbol: "internaldrive", count: counts.installed)
                    .selectionDisabled(counts.installed == 0)
                    .disabled(counts.installed == 0)
                sidebarRow(.favorites, title: .Navigation.favoritesTitle, symbol: "heart", count: counts.favorites)
            }

            if !counts.sources.isEmpty {
                Section {
                    ForEach(LibrarySourceFilter.allCases.filter { counts.sources[$0] != nil }, id: \.self) { source in
                        sidebarRow(
                            .source(source),
                            title: source.title,
                            symbol: "shippingbox",
                            assetName: source.brandAssetName,
                            count: counts.sources[source]
                        )
                    }
                } header: { Text(.Navigation.sourcesSectionTitle) }
            }

            Section {
                sidebarRow(.downloads, title: .Navigation.downloadsTitle, symbol: "arrow.down.circle", count: activeDownloadCount, bouncesOnChange: true)
                sidebarRow(.accounts, title: .Navigation.accountsTitle, symbol: "person.crop.circle")
                sidebarRow(.controllers, title: .Navigation.controllersTitle, symbol: "gamecontroller")
                if developerMode {
                    sidebarRow(.environments, title: .Navigation.environmentsTitle, symbol: "externaldrive")
                }
                sidebarRow(.settings, title: .Navigation.settingsTitle, symbol: "gearshape")
            } header: { Text(.Navigation.manageSectionTitle) }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { runtimeStatusButton }
    }

    private func sidebarRow(
        _ item: SidebarItem,
        title: LocalizedStringResource,
        symbol: String,
        assetName: String? = nil,
        count: Int? = nil,
        bouncesOnChange: Bool = false
    ) -> some View {
        BorealSidebarRow(title: title, symbol: symbol, assetName: assetName, count: count, bouncesOnChange: bouncesOnChange)
            .tag(item)
            // List does not report a click on the row that is already selected.
            // Such a click still has to leave game details and reset the list.
            .simultaneousGesture(TapGesture().onEnded {
                activate(item)
            })
    }

    private var runtimeStatusButton: some View {
        Button {
            selectDestination(.downloads)
        } label: {
            HStack(spacing: 8) {
                if store.runtimeOperationDetail != nil {
                    ProgressView().controlSize(.mini)
                } else {
                    BorealStatusDot(tone: runtimeFooter.tone)
                }
                Text(runtimeFooter.title)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: controllerManager.detectionState.symbol)
                    .foregroundStyle(controllerTone.color)
                    .help(controllerHelp)
                    .accessibilityLabel(controllerHelp)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.callout)
        .foregroundStyle(.secondary)
        .help(Text(runtimeFooter.help))
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
    }

    private var sidebarCounts: SidebarCounts {
        SidebarCounts(
            items: LibraryProjector.makeItems(
                applications: store.applications,
                storeGames: store.storeGames,
                installations: store.installations
            ).filter { !store.hiddenLibraryKeys.contains($0.favoriteKey) },
            favoriteKeys: store.favoriteKeys
        )
    }

    private var activeDownloadCount: Int {
        store.storeGameOperations.values.lazy.filter(\.isCancellable).count
    }

    @ViewBuilder private var destinationView: some View {
        switch selection ?? .library {
        case .discovery:
                DiscoveryView(searchText: $discoverySearchText) {
                    libraryPath.append(.discoveryGame($0))
                }
                .borealEntrance()
                .searchable(text: $discoverySearchText, placement: .toolbar, prompt: Text(.Navigation.searchDiscovery))
        case .library, .favorites:
            LibraryView(
                searchText: $searchText,
                style: libraryStyle,
                sort: $librarySort,
                grouping: $libraryGrouping,
                sourceFilters: $librarySourceFilters,
                availabilityFilters: $libraryAvailabilityFilters,
                compatibilityFilters: $libraryCompatibilityFilters,
                producerFilter: $libraryProducerFilter,
                favoritesOnly: selection == .favorites,
                installAction: { showsImporter = true },
                syncSteamAction: { store.syncSteamLibrary() },
                importAction: { installCandidate = InstallCandidate(url: $0) },
                selectAction: { libraryPath.append(.application($0)) },
                selectStoreGameAction: openGameTransition,
                transitionNamespace: gameTransitionNamespace,
                selectedTransitionGameID: gameTransitionState.selectedGameID,
                transitionPhase: gameTransitionState.phase,
                selectDiscoveryGameAction: { libraryPath.append(.discoveryGame($0)) }
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                if selection == .library, !store.gameDiscoveryCandidates.isEmpty {
                    GameDiscoveryBanner(candidateCount: store.gameDiscoveryCandidates.count) {
                        showsGameDiscovery = true
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -12)))
                }
            }
            .animation(motion.panel, value: store.gameDiscoveryCandidates.isEmpty)
            .borealEntrance(y: 0)
            .searchable(text: $searchText, placement: .toolbar, prompt: Text(.Navigation.searchLibrary))
        case .accounts: AccountsView()
        case .environments: EnvironmentsView { showsNewEnvironment = true }.borealEntrance()
        case .downloads: DownloadsView()
        case .controllers: ControllerSettingsView().borealEntrance()
        case .settings: BorealSettingsView().borealEntrance(y: 0)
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
                            .toolbar(removing: .title)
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
                        .toolbar(removing: .title)
                } else {
                    ContentUnavailableView("Game Not Found", systemImage: "questionmark.app")
                        .navigationTitle("Game")
                }
            case .discoveryGame(let game):
                DiscoveryGameDetailView(game: game, onSelectProducer: showProducer)
                    .navigationTitle(game.title)
                    .toolbar(removing: .title)
            }
        }
        .frame(minWidth: 640, minHeight: 500)
    }

    private func showProducer(_ producer: String) {
        libraryProducerFilter = producer
        selectDestination(.library)
    }

    private var transitionGame: StoreLibraryGame? {
        guard let id = gameTransitionState.selectedGameID else { return nil }
        return store.storeGame(id: id)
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
                    Label { Text(.Navigation.libraryTitle) } icon: { Image(systemName: "chevron.left") }
                }
                .labelStyle(.iconOnly)
                .disabled(gameTransitionState.phase == .closing)
                .help(Text(.Navigation.libraryTitle))
            }
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                consoleModeEnabled.toggle()
            } label: {
                Image(systemName: consoleModeEnabled ? "gamecontroller.fill" : "gamecontroller")
            }
            .help(consoleModeEnabled ? "Turn off console mode" : "Turn on console mode")
            .accessibilityLabel(consoleModeEnabled ? "Turn off console mode" : "Turn on console mode")
        }
        if isLibraryVisible {
            ToolbarItemGroup(placement: .primaryAction) {
                LibraryToolbarControls(
                    style: $libraryStyle,
                    sourceFilters: $librarySourceFilters,
                    availabilityFilters: $libraryAvailabilityFilters,
                    compatibilityFilters: $libraryCompatibilityFilters
                )
            }
        }
        if isLibraryVisible || (developerMode && selection == .environments) {
            ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Install Windows App…", systemImage: "shippingbox") { showsImporter = true }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Find Installed Games…", systemImage: "magnifyingglass") { showsGameDiscovery = true }
                Button("Import Steam Library", systemImage: "arrow.triangle.2.circlepath") { store.syncSteamLibrary() }
                    .disabled(store.isLibrarySyncing(.steam))
                if developerMode {
                    Divider()
                    Button("Create Empty Environment…", systemImage: "externaldrive.badge.plus") { showsNewEnvironment = true }
                }
            } label: { Label("Add", systemImage: "plus") }
            .menuIndicator(.hidden)
            .help(developerMode ? "Install an app or create an environment" : "Install a Windows app")
            }
        }
    }

    private var isLibraryVisible: Bool {
        (selection == .library || selection == .favorites) && libraryPath.isEmpty && !isGameTransitionActive
    }

    private var navigationTitle: Text {
        if isGameTransitionActive, let transitionGame { return Text(transitionGame.name) }
        return Text(title)
    }

    private var navigationSubtitle: Text {
        guard selection == .library, !isGameTransitionActive, libraryPath.isEmpty else { return Text(verbatim: "") }
        let counts = sidebarCounts
        guard counts.total > 0 else { return Text(verbatim: "") }
        let games = String(localized: .Library.gameCount(counts.total))
        let installed = String(localized: .Library.installedGameCount(counts.installed))
        return Text(verbatim: "\(games), \(installed)")
    }

    private var title: LocalizedStringResource {
        switch selection ?? .library {
        case .library:
            switch selectedLibraryItem {
            case .installed: .Navigation.installedTitle
            case .source(let source): source.title
            default: .Navigation.libraryTitle
            }
        case .discovery: .Navigation.discoveryTitle
        case .favorites: .Navigation.favoritesTitle
        case .accounts: .Navigation.accountsTitle
        case .environments: .Navigation.environmentsTitle
        case .downloads: .Navigation.downloadsTitle
        case .controllers: .Navigation.controllersTitle
        case .settings: .Navigation.settingsTitle
        }
    }

    private var runtimeFooter: (title: LocalizedStringResource, tone: BorealStatusTone, help: LocalizedStringResource) {
        if store.runtimeOperationDetail != nil {
            return (.Navigation.runtimePreparingTitle, .neutral, .Navigation.runtimePreparingHelp)
        }
        if store.runtimeStatuses.contains(where: { $0.source == .installed && $0.isVerified }) {
            return (.Navigation.runtimeReadyTitle, .positive, .Navigation.runtimeReadyHelp)
        }
        if !store.localRuntimeCandidates.isEmpty {
            return (.Navigation.wineDetectedTitle, .neutral, .Navigation.wineDetectedHelp)
        }
        if store.runtimeStatuses.contains(where: { $0.state == .available }) {
            return (.Navigation.runtimeAvailableTitle, .neutral, .Navigation.runtimeAvailableHelp)
        }
        return (.Navigation.runtimeSetupNeededTitle, .attention, .Navigation.runtimeSetupNeededHelp)
    }

    private var controllerTone: BorealStatusTone {
        switch controllerManager.detectionState {
        case .ready: .positive
        case .unsupported: .critical
        case .unavailable: .neutral
        }
    }

    private var controllerHelp: String {
        switch controllerManager.detectionState {
        case .ready: "Controller detected and ready for Wine"
        case .unsupported: "Controller detected, but it does not expose the extended gamepad profile"
        case .unavailable: "No controller detected"
        }
    }

    private var sidebarSelection: Binding<SidebarItem?> {
        Binding(
            get: { selectedSidebarItem },
            set: { if let item = $0 { activate(item) } }
        )
    }

    /// `nil` when the library shows a filter combination without its own row.
    private var selectedSidebarItem: SidebarItem? {
        switch selection ?? .library {
        case .discovery: .discovery
        case .favorites: .favorites
        case .accounts: .accounts
        case .environments: .environments
        case .downloads: .downloads
        case .controllers: .controllers
        case .settings: .settings
        case .library: selectedLibraryItem
        }
    }

    private var selectedLibraryItem: SidebarItem? {
        guard libraryCompatibilityFilters.isEmpty, libraryProducerFilter.isEmpty else { return nil }
        if libraryAvailabilityFilters == LibraryAvailabilityFilter.installed.rawValue {
            return librarySourceFilters.isEmpty ? .installed : nil
        }
        guard libraryAvailabilityFilters.isEmpty else { return nil }
        if librarySourceFilters.isEmpty { return .library }
        return LibrarySourceFilter(rawValue: librarySourceFilters).map(SidebarItem.source)
    }

    private func activate(_ item: SidebarItem) {
        switch item {
        case .discovery:
            selectDestination(.discovery)
            discoverySearchText = ""
        case .library: showLibrary(source: nil)
        case .installed: showLibrary(source: nil, availability: .installed)
        case .favorites: showLibrary(source: nil, favorites: true)
        case .source(let source): showLibrary(source: source)
        case .downloads: selectDestination(.downloads)
        case .accounts: selectDestination(.accounts)
        case .controllers: selectDestination(.controllers)
        case .environments: selectDestination(.environments)
        case .settings: selectDestination(.settings)
        }
    }

    private func selectDestination(_ destination: SidebarDestination?, route: LibraryRoute? = nil) {
        // Leaving game details cancels their overlay immediately. Animation
        // completions check the selected game and cannot restore the old screen.
        var transaction = Transaction()
        transaction.disablesAnimations = isGameTransitionActive
        withTransaction(transaction) {
            gameTransitionState = .library
            libraryPath = route.map { [$0] } ?? []
            selection = destination
        }
    }

    private func showLibrary(style: LibraryStyle? = nil, route: LibraryRoute? = nil) {
        if let style { libraryStyle = style }
        selectDestination(.library, route: route)
    }

    private func showLibrary(
        source: LibrarySourceFilter?,
        availability: LibraryAvailabilityFilter? = nil,
        favorites: Bool = false
    ) {
        selectDestination(favorites ? .favorites : .library)
        searchText = ""
        librarySourceFilters = source?.rawValue ?? ""
        libraryAvailabilityFilters = availability?.rawValue ?? ""
        libraryCompatibilityFilters = ""
        libraryProducerFilter = ""
    }
}

private extension UTType {
    static let windowsExecutable = UTType(filenameExtension: "exe") ?? .data
    static let windowsInstaller = UTType(filenameExtension: "msi") ?? .data
}

#Preview { ContentView().environment(BorealStore(storageURL: URL(fileURLWithPath: "/tmp/boreal-preview.json"))) }
