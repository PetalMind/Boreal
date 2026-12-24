import SwiftUI

/// The page of one store game, shared by the library, Discovery and console mode.
/// Every section is a view of its own; this one decides what is shown and owns
/// the sheets and confirmations that several sections open.
struct StoreGameDetailView: View {
    @Environment(BorealStore.self) var store
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @AppStorage(ITADPriceService.countryCodeDefaultsKey) private var itadCountryCode = ""
    @State private var itadCredentials = ITADCredentials.shared

    let game: StoreLibraryGame
    var discoveryGame: AppleGamingWikiGame?
    var onSelectProducer: (String) -> Void = { _ in }
    /// Set when the page opens above the library instead of being pushed.
    var presentation: GamePagePresentation?

    @State private var selectedTab: GameDetailTab = .overview
    /// Direction the newly selected section arrives from.
    @State private var tabMovesForward = true
    @State private var loadsData = false
    @State private var inspectedApplication: WindowsApplication?
    @State fileprivate var selectedMedia: StoreMediaSelection?
    @State private var isAnalyzingCompatibility = false
    @State var gogBuild = GOGBuildCheck()
    @State private var gogAdditionalContent = GOGAdditionalContentModel()
    /// The header has scrolled away, so a slim bar repeats the main action.
    @State var showsCompactHeader = false
    // Opened from the header, which lives in its own file.
    @State var showsInstallationOptions = false
    @State var showsUninstallConfirmation = false
    @State var showsDLSSUnlockerUninstallConfirmation = false
    @State var showsRenameDialog = false
    @State var renameValue = ""
    @State var compatibilityApplication: WindowsApplication?
    @State var customApplicationID: UUID?
    @State var coverEditorState: StoreGameCoverEditorState?

    /// Wider text is hard to read, so large windows get margins instead.
    private static let maximumContentWidth: CGFloat = 1_180

    var body: some View {
        confirmations(on: sheets(on: page))
    }

    private var page: some View {
        GeometryReader { geometry in
            let inset = BorealSpacing.pageInset(for: geometry.size.width)
            let contentWidth = min(max(0, geometry.size.width - inset * 2), Self.maximumContentWidth)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // The cover flies above everything below the header.
                    hero(width: contentWidth).zIndex(1)
                    if showsPageContent {
                        VStack(alignment: .leading, spacing: 0) {
                            StoreGameDetailTabBar(tabs: visibleTabs, selection: tabSelection, title: { $0.title })
                                .padding(.top, 4)
                                .borealEntrance()
                            VStack(alignment: .leading, spacing: 16) {
                                notices
                                tabContent(width: contentWidth)
                                    .borealEntrance(x: tabMovesForward ? 28 : -28, y: 0)
                                    .id(selectedTab)
                            }
                            .padding(.top, 16)
                            .borealEntrance(step: 1)
                        }
                        .modifier(GamePageReveal(presentation: presentation))
                    }
                }
                .frame(width: contentWidth, alignment: .leading)
                .padding(.top, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    if showsCompactHeader {
                        compactHeader(width: contentWidth)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -16)))
                    }
                }
                .animation(motion.panel, value: showsCompactHeader)
                .modifier(GamePageReveal(presentation: presentation))
            }
            .background {
                if presentation != nil {
                    Color(nsColor: .windowBackgroundColor)
                        .ignoresSafeArea()
                        .modifier(GamePageReveal(presentation: presentation))
                }
            }
            .onChange(of: geometry.size, initial: true) { _, size in presentation?.updatePaneSize(size) }
        }
        .id(currentGame.storeReference)
        .onAppear { customApplicationID = store.linkedApplication(for: game)?.id }
        .onChange(of: game.id) { selectedTab = .overview }
        .onChange(of: visibleTabs) {
            if !visibleTabs.contains(selectedTab) { selectedTab = .overview }
        }
        .background {
            if loadsData {
                StoreGameDetailLoading(
                    game: game,
                    currentGame: currentGame,
                    application: linkedApplication,
                    environment: linkedEnvironment,
                    discoveryGame: discoveryGame,
                    priceKey: "\(itadCredentials.apiKey)|\(itadCountryCode)",
                    gogBuild: gogBuild,
                    isAnalyzingCompatibility: $isAnalyzingCompatibility
                )
            }
        }
        .task(id: showsPageContent) {
            guard showsPageContent else { return }
            // Every result redraws the page, so none arrives while it settles.
            if presentation != nil {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            }
            loadsData = true
        }
    }

    /// The header stands alone while the cover flies.
    private var showsPageContent: Bool { presentation?.hasLanded ?? true }

    // MARK: Sections

    var visibleTabs: [GameDetailTab] {
        GameDetailTab.allCases.filter { tab in
            switch tab {
            case .overview: true
            case .compatibility: currentGame.supportsNativeMacOS != true
            case .activity: discoveryGame == nil
            case .installation:
                store.installedLocation(for: currentGame) != nil || linkedApplication != nil
                    || (discoveryGame == nil && currentGame.provider == .gog)
            case .additionalContent: currentGame.provider == .gog
            case .cloudSaves: discoveryGame == nil && currentGame.provider == .gog
            case .mods: store.shouldShowModsTab(for: currentGame)
            case .offers: discoveryGame != nil
            }
        }
    }

    private var tabSelection: Binding<GameDetailTab> {
        Binding(get: { selectedTab }, set: select)
    }

    private func select(_ tab: GameDetailTab) {
        let tabs = visibleTabs
        if let old = tabs.firstIndex(of: selectedTab), let new = tabs.firstIndex(of: tab) {
            tabMovesForward = new >= old
        }
        selectedTab = tab
    }

    @ViewBuilder private func tabContent(width: CGFloat) -> some View {
        switch selectedTab {
        case .overview:
            GameDetailOverview(
                game: currentGame,
                application: linkedApplication,
                discoveryGame: discoveryGame,
                compatibility: compatibilityRating,
                readiness: readiness,
                visibleTabs: visibleTabs,
                width: width,
                openTab: select,
                openMedia: { selectedMedia = StoreMediaSelection(items: currentGame.mediaItems, initialIndex: $0) },
                onSelectProducer: onSelectProducer
            )
        case .compatibility:
            GameDetailCompatibility(
                game: currentGame,
                application: linkedApplication,
                environment: linkedEnvironment,
                discoveryGame: discoveryGame,
                rating: compatibilityRating,
                readiness: readiness,
                isAnalyzing: isAnalyzingCompatibility,
                width: width,
                analyzeAgain: analyzeCompatibility,
                configure: { compatibilityApplication = linkedApplication }
            )
        case .activity:
            GameDetailActivity(game: currentGame, width: width)
        case .installation:
            GameDetailInstallation(
                game: currentGame,
                application: linkedApplication,
                gogBuild: gogBuild,
                hasActiveOperation: storeOperation != nil,
                uninstall: { showsUninstallConfirmation = true }
            )
        case .additionalContent:
            GameDetailAdditionalContent(game: currentGame, model: gogAdditionalContent)
        case .cloudSaves:
            CloudSaveCard(game: currentGame)
        case .mods:
            ModsView(game: currentGame, width: width)
        case .offers:
            if let discoveryGame { GameDetailOffers(game: discoveryGame) }
        }
    }

    @ViewBuilder private var notices: some View {
        if currentGame.resolvedEntitlementState == .accountDisconnected {
            GameDetailNotice(
                title: Text(.Library.accountDisconnectedTitle),
                message: Text(store.installation(for: currentGame)?.state.representsAnInstallation == true
                    ? .Library.accountDisconnectedInstalled
                    : .Library.accountDisconnectedNotInstalled),
                symbol: "person.crop.circle.badge.exclamationmark"
            )
        }
        if store.installation(for: currentGame)?.state == .volumeUnavailable {
            GameDetailNotice(
                title: Text(.Library.volumeUnavailableTitle),
                message: Text(.Library.volumeUnavailableMessage),
                symbol: "externaldrive.badge.xmark"
            )
        }
        if let storeOperation {
            StoreGameOperationStatusView(game: game, currentGame: currentGame, operation: storeOperation) {
                showsInstallationOptions = true
            }
        }
        if let application = linkedApplication, store.showsLaunchProblem(for: application) {
            GameLaunchProblemView(application: application) { inspectedApplication = application }
        } else if selectedTab == .overview, readiness == .needsAttention, visibleTabs.contains(.compatibility) {
            GameDetailNotice(
                title: Text(.Library.missingComponentsTitle),
                message: Text(.Library.missingComponentsMessage),
                symbol: "shippingbox.fill"
            ) {
                Button(.Library.viewDetails) { select(.compatibility) }
            }
        }
        if discoveryGame == nil, selectedTab != .mods, store.modState(for: currentGame)?.pendingChanges == true {
            // Switching a mod only changes the profile; without this the game
            // would start with the old set and nothing would say so.
            GameDetailNotice(
                title: Text("Mod changes are not in the game yet"),
                message: Text("Deploy them before you play."),
                symbol: "shippingbox"
            ) {
                Button("Deploy Changes") { store.deployMods(for: currentGame) }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isModOperationActive(for: currentGame) || linkedApplication?.status == .running)
            }
        }
    }

    // MARK: Current state

    var motion: BorealMotionEnvironment { BorealMotionEnvironment(reduceMotion: reduceMotion) }

    var currentGame: StoreLibraryGame {
        let linkedGame: StoreLibraryGame? = linkedApplication.flatMap { application in
            guard let provider = application.storeProvider,
                  let externalID = application.storeExternalID else { return nil }
            return store.storeGame(provider: provider, externalID: externalID)
        }
        var value = linkedGame ?? store.storeGame(provider: game.provider, externalID: game.externalID) ?? game
        if let application = linkedApplication, application.usesStoreMetadataOnly {
            value.name = application.name
        }
        return value
    }

    var linkedApplication: WindowsApplication? {
        customApplicationID.flatMap { store.application(id: $0) } ?? store.linkedApplication(for: game)
    }

    var linkedEnvironment: WindowsEnvironment? {
        linkedApplication.flatMap { store.environment(id: $0.environmentID) }
    }

    var storeOperation: StoreGameOperationState? { store.storeGameOperation(for: game) }

    private var readiness: GameReadiness {
        let missingRequired = linkedApplication.map { application in
            !store.isCheckingComponents(of: application)
                && store.dependencyStatuses(for: application.environmentID, application: application)
                    .contains { $0.recommendation == .required && !$0.state.satisfiesDependency }
        } ?? false
        return GameReadiness(
            application: linkedApplication,
            environment: linkedEnvironment,
            missingRequiredComponents: missingRequired
        )
    }

    private var compatibilityRating: CompatibilityRating {
        if let discoveryGame {
            switch discoveryGame.bestRating {
            case .perfect: return .excellent
            case .playable: return .good
            case .runs, .menu: return .limited
            case .unplayable: return .unsupported
            case .unknown, .notApplicable: break
            }
        }
        return currentGame.compatibility?.tier.rating ?? linkedApplication?.compatibility ?? .unknown
    }

    private func analyzeCompatibility() {
        guard let applicationID = linkedApplication?.id, !isAnalyzingCompatibility else { return }
        isAnalyzingCompatibility = true
        Task {
            await store.refreshCompatibility(for: applicationID)
            isAnalyzingCompatibility = false
        }
    }
}

/// Loads everything the page needs, whichever section is open. The requests end
/// when the page goes away.
private struct StoreGameDetailLoading: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let currentGame: StoreLibraryGame
    let application: WindowsApplication?
    let environment: WindowsEnvironment?
    let discoveryGame: AppleGamingWikiGame?
    let priceKey: String
    let gogBuild: GOGBuildCheck
    @Binding var isAnalyzingCompatibility: Bool

    var body: some View {
        Color.clear
            .task(id: game.id) {
                store.refreshSteamMetadataIfNeeded(for: game)
                store.refreshSteamPresentationFallbackIfNeeded(for: game)
                async let compatibility: Void = store.loadCommunityCompatibility(for: game.id)
                async let size: Void = store.loadStoreGameSizeIfNeeded(for: game.id)
                async let players: Void = store.loadSteamCurrentPlayerCountIfNeeded(for: game.id)
                _ = await (compatibility, size, players)
            }
            .task(id: "\(game.id)|\(priceKey)") {
                guard let discoveryGame else { return }
                await store.ensureDiscoveryPrice(for: discoveryGame)
                await store.ensureDiscoveryReviews(for: discoveryGame)
            }
            .task(id: game.id) {
                guard let discoveryGame else { return }
                await store.ensureGOGRevivedAvailability(for: discoveryGame)
            }
            .task(id: "\(currentGame.id)|\(store.installedLocation(for: currentGame)?.path ?? "")") {
                guard currentGame.provider == .gog else { return }
                await gogBuild.load(currentGame, from: store)
            }
            .task(id: "\(application?.id.uuidString ?? "")|\(environment?.id.uuidString ?? "")") {
                guard let application else { return }
                isAnalyzingCompatibility = true
                await store.refreshCompatibility(for: application.id)
                isAnalyzingCompatibility = false
            }
            .task(id: "\(game.id)|\(store.isInstalled(currentGame))|\(application?.id.uuidString ?? "")") {
                guard [.epic, .gog].contains(game.provider),
                      currentGame.resolvedEntitlementState.isUsable,
                      store.usesManagedRuntime(for: currentGame),
                      store.isInstalled(currentGame),
                      application == nil,
                      store.storeGameOperation(for: currentGame) == nil else { return }
                store.prepareStoreGame(currentGame)
            }
    }
}

// MARK: - Dialogs

extension StoreGameDetailView {
    /// Sheets opened from the header or a section.
    fileprivate func sheets(on content: some View) -> some View {
        content
            .sheet(item: $selectedMedia) { selection in
                StoreMediaViewer(selection: selection, game: currentGame) { selectedMedia = nil }
                    .presentationSizing(.page.fitted(horizontal: false, vertical: false))
            }
            .sheet(isPresented: $showsInstallationOptions) {
                StoreGameInstallationSheet(
                    game: currentGame,
                    defaultDestination: store.defaultGameInstallationRoot(for: game.provider)
                ) { destination in
                    if game.provider == .steam {
                        store.installSteamWindowsGame(currentGame)
                    } else {
                        store.installStoreGame(currentGame, destinationRoot: destination)
                    }
                }
            }
            .sheet(item: $inspectedApplication) { EnvironmentInspectorView(application: $0) }
            .sheet(item: $compatibilityApplication) { application in
                WineCompatibilityConfigurator(application: store.application(id: application.id) ?? application)
            }
            .sheet(item: $coverEditorState) { state in
                CustomCoverEditorView(
                    title: currentGame.name,
                    sourceLabel: currentGame.provider.rawValue,
                    statusLabel: String(localized: store.isInstalled(currentGame) ? .Library.installed : .Library.notInstalled),
                    sourceData: state.sourceData,
                    initialCrop: state.crop,
                    onCancel: { coverEditorState = nil },
                    onSave: { originalData, renderedData, crop in
                        store.saveCustomArtwork(
                            originalData: originalData,
                            renderedData: renderedData,
                            crop: crop,
                            forStoreGameID: state.gameID
                        )
                        coverEditorState = nil
                    }
                )
            }
    }

    /// Confirmations and the rename dialog.
    fileprivate func confirmations(on content: some View) -> some View {
        content
            .confirmationDialog(Text(.Library.uninstallGame(currentGame.name)), isPresented: $showsUninstallConfirmation) {
                Button(.Library.uninstallGameAction, role: .destructive) { uninstallGame() }
                Button(.Library.cancel, role: .cancel) {}
            } message: {
                Text(uninstallConfirmationMessage)
            }
            .confirmationDialog(Text(.Library.removeUnlockerTitle), isPresented: $showsDLSSUnlockerUninstallConfirmation) {
                Button(.Library.removeUnlocker, role: .destructive) {
                    if let application = linkedApplication { store.uninstallDLSSUnlocker(for: application.id) }
                }
                Button(.Library.cancel, role: .cancel) {}
            } message: {
                Text(.Library.removeUnlockerMessage)
            }
            .alert(Text(.Library.renameGameTitle), isPresented: $showsRenameDialog) {
                TextField(text: $renameValue) { Text(.Library.gameName) }
                Button(.Library.cancel, role: .cancel) { renameValue = "" }
                Button(.Library.rename) {
                    if let application = linkedApplication {
                        customApplicationID = application.id
                        store.renameCustomApplication(application.id, to: renameValue)
                    }
                    renameValue = ""
                }
                .disabled(renameValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text(.Library.renameGameMessage)
            }
    }
}
