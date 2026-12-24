import SwiftUI

/// The page of one store game, shared by the library, Discovery and console mode.
/// Every section is a view of its own; this one decides what is shown and owns
/// the sheets and confirmations that several sections open.
struct StoreGameDetailView: View {
    @Environment(BorealStore.self) var store
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @AppStorage(ITADPriceService.apiKeyDefaultsKey) private var itadAPIKey = ""
    @AppStorage(ITADPriceService.countryCodeDefaultsKey) private var itadCountryCode = "PL"

    let game: StoreLibraryGame
    var discoveryGame: AppleGamingWikiGame?
    var onSelectProducer: (String) -> Void = { _ in }
    var transitionNamespace: Namespace.ID?
    var transitionPhase: GameDetailsTransitionPhase = .details

    @State private var selectedTab: GameDetailTab = .overview
    @State fileprivate var selectedMedia: StoreMediaSelection?
    @State private var isAnalyzingCompatibility = false
    @State private var gogBuild = GOGBuildModel()
    @State private var gogAdditionalContent = GOGAdditionalContentModel()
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
            let inset: CGFloat = geometry.size.width < 600 ? 16 : 24
            let contentWidth = min(max(0, geometry.size.width - inset * 2), Self.maximumContentWidth)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(width: contentWidth)
                        .environment(\.colorScheme, .dark)
                    StoreGameDetailTabBar(tabs: visibleTabs, selection: $selectedTab, title: { $0.title })
                        .padding(.top, 4)
                        .modifier(entrance(offset: 8, delay: 0.04))
                    VStack(alignment: .leading, spacing: 16) {
                        notices
                        tabContent(width: contentWidth)
                            .id(selectedTab)
                            .transition(.opacity)
                    }
                    .animation(motion.stateChange, value: selectedTab)
                    .padding(.top, 16)
                    .modifier(entrance(offset: 10, delay: 0.08))
                }
                .frame(width: contentWidth, alignment: .leading)
                .padding(.top, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .background { transitionBackdrop }
        }
        .id(currentGame.storeReference)
        .onAppear { customApplicationID = store.linkedApplication(for: game)?.id }
        .onChange(of: game.id) { selectedTab = .overview }
        .onChange(of: visibleTabs) {
            if !visibleTabs.contains(selectedTab) { selectedTab = .overview }
        }
        .modifier(StoreGameDetailLoading(
            game: game,
            currentGame: currentGame,
            application: linkedApplication,
            environment: linkedEnvironment,
            discoveryGame: discoveryGame,
            priceKey: "\(itadAPIKey)|\(itadCountryCode)",
            gogBuild: gogBuild,
            isAnalyzingCompatibility: $isAnalyzingCompatibility
        ))
    }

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
                openTab: { selectedTab = $0 },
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
        if let application = linkedApplication, application.status == .needsAttention {
            GameLaunchProblemView(application: application)
        } else if selectedTab == .overview, readiness == .needsAttention, visibleTabs.contains(.compatibility) {
            GameDetailNotice(
                title: Text(.Library.missingComponentsTitle),
                message: Text(.Library.missingComponentsMessage),
                symbol: "shippingbox.fill"
            ) {
                Button(.Library.viewDetails) { selectedTab = .compatibility }
            }
        }
    }

    // MARK: Transition from the library

    var motion: BorealMotionEnvironment { BorealMotionEnvironment(reduceMotion: reduceMotion) }
    var isTransitioning: Bool { transitionNamespace != nil }
    var transitionContentVisible: Bool { !isTransitioning || transitionPhase == .details }

    func entrance(offset: CGFloat, delay: Double = 0) -> GameDetailEntrance {
        GameDetailEntrance(isVisible: transitionContentVisible, offset: offset, delay: delay)
    }

    @ViewBuilder private var transitionBackdrop: some View {
        if isTransitioning {
            ZStack {
                GeometryReader { geometry in
                    GameArtworkView(
                        game: currentGame,
                        width: geometry.size.width,
                        height: geometry.size.height,
                        kind: .hero,
                        displayMode: .fill,
                        showsChrome: false
                    )
                    .blur(radius: 12)
                    .opacity(transitionPhase == .details ? 0.18 : 0)
                    .scaleEffect(transitionPhase == .details ? 1 : 1.035)
                }
                .clipped()
                Color(nsColor: .windowBackgroundColor)
                    .opacity(transitionPhase == .details ? 0.85 : 0)
            }
            .animation(motion.panel?.delay(reduceMotion ? 0 : 0.04), value: transitionPhase)
        }
    }

    // MARK: Current state

    var currentGame: StoreLibraryGame {
        let linkedGame: StoreLibraryGame? = linkedApplication.flatMap { application in
            guard let provider = application.storeProvider,
                  let externalID = application.storeExternalID else { return nil }
            return store.storeGames.first { $0.provider == provider && $0.externalID == externalID }
        }
        var value = linkedGame ?? store.storeGames.first {
            $0.provider == game.provider && $0.externalID == game.externalID
        } ?? game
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

    var gogUpdateAvailable: Bool { gogBuild.build(for: currentGame)?.updateAvailable == true }

    private var readiness: GameReadiness {
        let missingRequired = linkedEnvironment.map { environment in
            store.dependencyStatuses(for: environment.id, application: linkedApplication)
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

/// Fades a part of the page in once the cover has arrived from the library.
struct GameDetailEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isVisible: Bool
    let offset: CGFloat
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible || reduceMotion ? 0 : offset)
            .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).panel?.delay(reduceMotion ? 0 : delay), value: isVisible)
    }
}

/// Loads everything the page needs, whichever section is open.
private struct StoreGameDetailLoading: ViewModifier {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let currentGame: StoreLibraryGame
    let application: WindowsApplication?
    let environment: WindowsEnvironment?
    let discoveryGame: AppleGamingWikiGame?
    let priceKey: String
    let gogBuild: GOGBuildModel
    @Binding var isAnalyzingCompatibility: Bool

    func body(content: Content) -> some View {
        content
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
            }
            .task(id: game.id) {
                guard let discoveryGame else { return }
                await store.ensureGOGRevivedAvailability(for: discoveryGame)
            }
            .task(id: "\(currentGame.id)|\(store.installedLocation(for: currentGame)?.path ?? "")") {
                guard currentGame.provider == .gog else { return }
                await gogBuild.load(for: currentGame, from: store)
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
