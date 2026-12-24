import AppKit
import AVKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

struct StoreGameDetailView: View {
    private enum DetailTab: String, CaseIterable {
        case overview
        case cloudSaves
        case compatibility
        case offers
        case activity
        case files
        case audio
        case additionalContent
        case mods

        var title: LocalizedStringResource {
            switch self {
            case .overview: .Library.overviewTab
            case .cloudSaves: LocalizedStringResource("Cloud Saves", defaultValue: "Cloud Saves", table: "Library")
            case .compatibility: .Library.compatibilityTab
            case .offers: .Library.offersTab
            case .activity: .Library.activityTab
            case .files: .Library.filesTab
            case .audio: LocalizedStringResource("Audio", defaultValue: "Audio", table: "Library")
            case .additionalContent: LocalizedStringResource("Additional content", defaultValue: "Additional content", table: "Library")
            case .mods: LocalizedStringResource("Mods", defaultValue: "Mods", table: "Library")
            }
        }
    }

    private enum AdditionalContentFilter: String, CaseIterable, Identifiable {
        case all, available, downloaded, installed

        var id: Self { self }
        var title: LocalizedStringResource {
            switch self {
            case .all: LocalizedStringResource("All content", table: "Library")
            case .available: LocalizedStringResource("To download", table: "Library")
            case .downloaded: LocalizedStringResource("Downloaded", table: "Library")
            case .installed: LocalizedStringResource("Installed DLC", table: "Library")
            }
        }
    }

    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var itadCredentials = ITADCredentials.shared
    @AppStorage(ITADPriceService.countryCodeDefaultsKey) private var itadCountryCode = ""
    let game: StoreLibraryGame
    var discoveryGame: AppleGamingWikiGame? = nil
    var onSelectProducer: (String) -> Void = { _ in }
    /// Set when the page opens above the library instead of being pushed.
    var presentation: GamePagePresentation? = nil
    @State private var loadsData = false
    @State private var showsInstallationOptions = false
    @State private var showsProgressDetails = false
    @State private var selectedMedia: StoreMediaSelection?
    @State private var showsUninstallConfirmation = false
    @State private var showsDLSSUnlockerUninstallConfirmation = false
    @State private var activityWidth: CGFloat = 0
    @State private var activityDayCount = 7
    @State private var selectedActivityDate: Date?
    @State private var showsActivityInfo = false
    @State private var showsAllActivitySessions = false
    @State private var importingGOGPlaytimeGameIDs: Set<UUID> = []
    @State private var importedGOGPlaytimeGameIDs: Set<UUID> = []
    @State private var gogPlaytimeImportErrors: [UUID: String] = [:]
    @State private var selectedTab: DetailTab = .overview
    @State private var showsFullDescription = false
    @State private var compatibilityApplication: WindowsApplication?
    @State private var showsDiskStorageConfirmation = false
    @State private var diskStorageCategory: GameDiskStorageCategory?
    @State private var showsRenameDialog = false
    @State private var renameValue = ""
    @State private var customApplicationID: UUID?
    @State private var coverEditorState: StoreGameCoverEditorState?
    @State private var priceHistoryRange: DiscoveryPriceHistoryRange = .threeMonths
    @State private var priceHistory: [PriceHistoryStep] = []
    @State private var inspectedApplication: WindowsApplication?
    @State private var priceHistoryLoading = false
    @State private var selectedPriceDate: Date?
    @State private var showsAllDependencies = false
    @State private var gogAudioLanguages: [String] = []
    @State private var selectedGOGAudioLanguage = "pl-PL"
    @State private var isLoadingGOGAudioLanguages = false
    @State private var gogAudioLanguageError: String?
    @State private var gogAdditionalContent: [GOGAdditionalContentGroup] = []
    @State private var gogAdditionalContentGameID: UUID?
    @State private var isLoadingGOGAdditionalContent = false
    @State private var gogAdditionalContentError: String?
    @State private var gogAdditionalContentLoadedGameID: UUID?
    @State private var gogAdditionalContentRequestID: UUID?
    @State private var additionalContentSearch = ""
    @State private var additionalContentFilter: AdditionalContentFilter = .all
    @State private var collapsedAdditionalContentGroups: Set<String> = []
    @State private var gogContentSystemBuild: GOGContentSystemBuild?
    @State private var gogContentSystemBuildGameID: UUID?
    @State private var isLoadingGOGContentSystemBuild = false
    @State private var gogContentSystemBuildError: String?
    @State private var showsGOGContentSystemFiles = false
    @State private var gogContentSystemFiles: [GOGContentSystemFile]?
    @State private var isLoadingGOGContentSystemFiles = false
    @State private var gogContentSystemFilesError: String?

    /// Direction the newly selected tab arrives from.
    @State private var tabMovesForward = true
    /// The header has scrolled away, so a slim bar repeats the main action.
    @State private var showsCompactHeader = false

    private var motion: BorealMotionEnvironment {
        BorealMotionEnvironment(reduceMotion: reduceMotion)
    }

    private var currentGame: StoreLibraryGame {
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

    /// The header stands alone while the cover flies.
    private var showsPageContent: Bool { presentation?.hasLanded ?? true }

    var body: some View {
        GeometryReader { geometry in
            let pageWidth = geometry.size.width
            let inset = BorealSpacing.pageInset(for: pageWidth)
            let hasRail = pageWidth >= 1080
            let railWidth: CGFloat = 280
            let columnGap: CGFloat = 36
            let innerWidth = max(0, pageWidth - inset * 2)
            let contentWidth = max(0, innerWidth - (hasRail ? railWidth + columnGap : 0))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(width: pageWidth, inset: inset).zIndex(1)
                    if showsPageContent {
                        VStack(alignment: .leading, spacing: 0) {
                            headlineStats(width: innerWidth).borealEntrance()
                            detailTabBar.borealEntrance(step: 1)
                            HStack(alignment: .top, spacing: columnGap) {
                                VStack(alignment: .leading, spacing: BorealSpacing.section) {
                                    notices
                                    tabContent(width: contentWidth)
                                        .borealEntrance(x: tabMovesForward ? 28 : -28, y: 0)
                                        .id(selectedTab)
                                    if !hasRail { detailsSidebar }
                                }
                                .frame(width: contentWidth, alignment: .leading)
                                if hasRail { detailsSidebar.frame(width: railWidth) }
                            }
                            .padding(.top, BorealSpacing.group + 4)
                            .borealEntrance(step: 2)
                        }
                        .padding(.horizontal, inset)
                        .padding(.bottom, BorealSpacing.section)
                        .modifier(GamePageReveal(presentation: presentation))
                    }
                }
                .frame(width: pageWidth, alignment: .topLeading)
            }
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    if showsCompactHeader {
                        compactHeader(inset: inset)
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
        .onAppear {
            customApplicationID = store.linkedApplication(for: game)?.id
        }
        .onChange(of: game.id) {
            selectedTab = .overview
            showsFullDescription = false
            priceHistory = []
            gogAdditionalContent = []
            gogAdditionalContentGameID = nil
            gogAdditionalContentError = nil
            gogAdditionalContentLoadedGameID = nil
            gogAdditionalContentRequestID = nil
            isLoadingGOGAdditionalContent = false
            additionalContentSearch = ""
            additionalContentFilter = .all
            collapsedAdditionalContentGroups = []
            gogContentSystemBuild = nil
            gogContentSystemBuildGameID = nil
            gogContentSystemBuildError = nil
            showsGOGContentSystemFiles = false
            gogContentSystemFiles = nil
            gogContentSystemFilesError = nil
        }
        .onChange(of: visibleTabs) {
            if !visibleTabs.contains(selectedTab) { selectedTab = .overview }
        }
        .sheet(isPresented: $showsInstallationOptions) {
            StoreGameInstallationSheet(
                game: currentGame,
                defaultDestination: store.defaultGameInstallationRoot(for: game.provider)
            ) { destination in
                if game.provider == .steam { store.installSteamWindowsGame(currentGame) }
                else { store.installStoreGame(currentGame, destinationRoot: destination) }
            }
        }
        .background { if loadsData { dataLoading } }
        .task(id: showsPageContent) {
            guard showsPageContent else { return }
            // Every result redraws the page, so none arrives while it settles.
            if presentation != nil {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            }
            loadsData = true
        }
        .sheet(item: $compatibilityApplication) { application in
            WineCompatibilityConfigurator(application: store.application(id: application.id) ?? application)
        }
        .sheet(item: $selectedMedia) { selection in
            StoreMediaViewer(selection: selection, game: currentGame) {
                selectedMedia = nil
            }
            .frame(
                minWidth: 720,
                idealWidth: 900,
                maxWidth: 1200
            )
            .presentationBackground(.clear)
        }
        .sheet(item: $coverEditorState) { state in
            CustomCoverEditorView(
                title: currentGame.name,
                sourceLabel: currentGame.provider.rawValue,
                statusLabel: currentGame.isInstalled ? String(localized: .Library.installed) : String(localized: .Library.notInstalled),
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
        .confirmationDialog("Uninstall \(currentGame.name)?", isPresented: $showsUninstallConfirmation) {
            Button("Uninstall Game", role: .destructive) { uninstallGame() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(uninstallConfirmationMessage)
        }
        .confirmationDialog("Clear \(diskStorageCategory?.title ?? "selected storage")?", isPresented: $showsDiskStorageConfirmation) {
            Button("Clear", role: .destructive) {
                if let category = diskStorageCategory { store.clearGameDiskStorage(category, for: currentGame) }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This removes only data Boreal identified as disposable. Game files and the Windows prefix are not touched.")
        }
        .confirmationDialog("Remove GTA SA DLSS Unlocker?", isPresented: $showsDLSSUnlockerUninstallConfirmation) {
            Button("Remove Unlocker", role: .destructive) {
                if let application = linkedApplication {
                    store.uninstallDLSSUnlocker(for: application.id)
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Boreal will disable the signature override and restore the original DLLs saved before installation.")
        }
        .alert("Rename Game", isPresented: $showsRenameDialog) {
            TextField("Game name", text: $renameValue)
            Button("Cancel", role: .cancel) { renameValue = "" }
            Button("Rename") {
                if let application = linkedApplication {
                    customApplicationID = application.id
                    store.renameCustomApplication(application.id, to: renameValue)
                }
                renameValue = ""
            }
            .disabled(renameValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Boreal will search Steam, Epic Games and GOG for artwork, description and other game details.")
        }
    }

    /// Requests that belong to the page. They end when the page goes away.
    private var dataLoading: some View {
        Color.clear
            .task(id: game.id) {
                await store.loadCommunityCompatibility(for: game.id)
            }
            .task(id: "gog-audio-languages-\(currentGame.id.uuidString)-\(store.isInstalled(currentGame))") {
                guard store.supportsGOGAudioLanguages(for: currentGame) else { return }
                isLoadingGOGAudioLanguages = true
                gogAudioLanguageError = nil
                defer { isLoadingGOGAudioLanguages = false }
                do {
                    let languages = try await store.availableGOGAudioLanguages(for: currentGame)
                    guard !Task.isCancelled else { return }
                    gogAudioLanguages = languages
                    if let installedLanguage = store.installation(for: currentGame)?.language,
                       languages.contains(installedLanguage) {
                        selectedGOGAudioLanguage = installedLanguage
                    } else if languages.contains("pl-PL") {
                        selectedGOGAudioLanguage = "pl-PL"
                    } else if let first = languages.first {
                        selectedGOGAudioLanguage = first
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    gogAudioLanguageError = error.localizedDescription
                }
            }
            .task(id: "gog-additional-content-\(currentGame.id.uuidString)") {
                guard currentGame.provider == .gog else { return }
                await loadGOGAdditionalContent()
            }
            .task(id: diskReportTaskID) {
                store.refreshGameDiskStorage(for: currentGame)
            }
            .task(id: "compatibility-\(linkedApplication?.id.uuidString ?? "none")-\(linkedEnvironment?.id.uuidString ?? "none")") {
                if let applicationID = linkedApplication?.id {
                    await store.refreshCompatibility(for: applicationID)
                }
            }
            .task(id: "compatibility-preparation-\(game.id.uuidString)-\(store.isInstalled(currentGame))-\(linkedApplication?.id.uuidString ?? "none")") {
                guard [.epic, .gog].contains(game.provider),
                      currentGame.resolvedEntitlementState.isUsable,
                      store.usesManagedRuntime(for: currentGame),
                      store.isInstalled(currentGame),
                      linkedApplication == nil,
                      store.storeGameOperation(for: currentGame) == nil else { return }
                store.prepareStoreGame(currentGame)
            }
            .task(id: game.id) {
                await store.loadStoreGameSizeIfNeeded(for: game.id)
            }
            .task(id: "gog-content-system-\(currentGame.id.uuidString)-\(store.installedLocation(for: currentGame)?.path ?? "not-installed")") {
                guard currentGame.provider == .gog else { return }
                await loadGOGContentSystemBuild()
            }
            .task(id: game.id) {
                store.refreshSteamMetadataIfNeeded(for: game)
            }
            .task(id: "steam-fallback-\(game.id.uuidString)") {
                store.refreshSteamPresentationFallbackIfNeeded(for: game)
            }
            .task(id: "gog-revived-\(game.id.uuidString)") {
                guard let discoveryGame else { return }
                await store.ensureGOGRevivedAvailability(for: discoveryGame)
            }
            .task(id: game.id) {
                await store.loadSteamCurrentPlayerCountIfNeeded(for: game.id)
            }
            .task(id: "\(game.id)-itad-\(itadCredentials.apiKey)-\(itadCountryCode)") {
                if let discoveryGame {
                    await store.ensureDiscoveryPrice(for: discoveryGame)
                    await store.ensureDiscoveryReviews(for: discoveryGame)
                }
            }
            .sheet(item: $inspectedApplication) { EnvironmentInspectorView(application: $0) }
            .task(id: "\(game.id)-offers-\(selectedTab.rawValue)-\(priceHistoryRange.rawValue)-\(itadCredentials.apiKey)-\(itadCountryCode)") {
                guard selectedTab == .offers, let discoveryGame else { return }
                await store.ensureDiscoveryOffers(for: discoveryGame)
                priceHistoryLoading = true
                let points = await store.loadDiscoveryPriceHistory(for: discoveryGame, since: priceHistoryRange.since) ?? []
                priceHistory = PriceHistoryStep.lowestPrices(in: points)
                priceHistoryLoading = false
            }
    }

    @ViewBuilder private var notices: some View {
        if currentGame.resolvedEntitlementState == .accountDisconnected {
            notice(
                "Store account disconnected",
                message: store.installation(for: currentGame)?.state.representsAnInstallation == true
                    ? "The local installation and its play history were kept. Reconnect the account to install, update, or verify this game."
                    : "The entitlement is unavailable until this store account is connected again.",
                symbol: "person.crop.circle.badge.exclamationmark"
            )
        }
        if store.installation(for: currentGame)?.state == .volumeUnavailable {
            notice(
                "Installation volume unavailable",
                message: "Boreal found the saved installation identity, but the volume is not mounted. Connect the disk before launching or managing this installation.",
                symbol: "externaldrive.badge.xmark"
            )
        }
        if storeOperation != nil { operationStatus }
        if discoveryGame == nil, let linkedApplication {
            LaunchFailureCard(application: linkedApplication) { inspectedApplication = linkedApplication }
        }
        if discoveryGame == nil, selectedTab != .mods, store.modState(for: currentGame)?.pendingChanges == true {
            pendingModsNotice
        }
    }

    /// Switching a mod only changes the profile; without this the game would
    /// start with the old set and nothing would say so.
    private var pendingModsNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Mod changes are not in the game yet").font(.body.weight(.semibold))
                Text("Deploy them before you play.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Deploy Changes") { store.deployMods(for: currentGame) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.isModOperationActive(for: currentGame) || linkedApplication?.status == .running)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
    }

    private func notice(_ title: LocalizedStringKey, message: LocalizedStringKey, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(.orange)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
    }

    private func hero(width: CGFloat, inset: CGFloat) -> some View {
        let isCompact = width < 620
        return HStack(alignment: .bottom, spacing: isCompact ? 16 : 28) {
            GameArtworkView(
                game: currentGame,
                width: isCompact ? 92 : 156,
                height: isCompact ? 138 : 234,
                cornerRadius: BorealRadius.surface
            )
            .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
            .modifier(GameCoverFlight(presentation: presentation))
            .zIndex(1)
            VStack(alignment: .leading, spacing: isCompact ? 12 : 18) {
                heroIdentity(isCompact: isCompact)
                    .modifier(GamePageReveal(presentation: presentation, step: 1, distance: 14))
                primaryActions
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).maxY < 0 } action: { showsCompactHeader = $0 }
                    .modifier(GamePageReveal(presentation: presentation, step: 2, distance: 14))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .visualEffect { content, proxy in
                // Text dissolves before it reaches the toolbar.
                content.opacity(min(1, max(0, proxy.frame(in: .scrollView).maxY / 90)))
            }
        }
        .padding(.horizontal, inset)
        .padding(.top, isCompact ? 72 : 96)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, minHeight: isCompact ? 300 : min(500, max(380, width * 0.36)), alignment: .bottomLeading)
        .background { heroArtwork }
        // Text sits on darkened artwork, whatever the system appearance is.
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }

    private func compactHeader(inset: CGFloat) -> some View {
        HStack(spacing: 12) {
            GameArtworkView(game: currentGame, width: 28, height: 42, cornerRadius: 5)
            Text(currentGame.name)
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 12)
            primaryLaunchAction
                .environment(\.usesCompactPrimaryAction, true)
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var heroArtwork: some View {
        GeometryReader { geometry in
            GameArtworkView(
                game: currentGame,
                width: geometry.size.width,
                height: geometry.size.height,
                usesCustomArtwork: false,
                kind: .hero,
                displayMode: .fill,
                showsChrome: false
            )
            .overlay { Color.black.opacity(0.18) }
            .overlay { BorealArtworkScrim(strength: 0.9) }
        }
        .clipped()
        // Continues the picture under the toolbar and the sidebar. The picture
        // itself stands still, because the effect blurs a copy of it.
        .backgroundExtensionEffect()
        .modifier(GamePageReveal(presentation: presentation))
    }

    private func heroIdentity(isCompact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(currentGame.name)
                .font(.system(size: isCompact ? 26 : 40, weight: .bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { heroFacts }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 5) { heroFacts }
            }
            .font(.body)
            .foregroundStyle(.white.opacity(0.85))
        }
    }

    @ViewBuilder private var heroFacts: some View {
        if let developer = currentGame.developer {
            Button { onSelectProducer(developer) } label: {
                Text(developer).multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show all games by \(developer)")
        }
        if discoveryGame == nil, linkedApplication?.usesStoreMetadataOnly == true {
            Text(.Library.importedGames)
        } else {
            Text(currentGame.provider.rawValue)
        }
        StorePlatformBadge(game: currentGame)
        StoreRatingBadge(rating: currentGame.storeRating)
        if discoveryGame == nil,
           currentGame.provider == .gog,
           gogContentSystemBuildGameID == currentGame.id,
           let gogContentSystemBuild {
            gogContentSystemHeroBadge(gogContentSystemBuild)
        }
    }

    private func gogContentSystemHeroBadge(_ build: GOGContentSystemBuild) -> some View {
        let title: Text
        let symbol: String
        let tint: Color

        if build.updateAvailable == true {
            title = Text(LocalizedStringResource("Update available", defaultValue: "Update available", table: "Library"))
            symbol = "arrow.down.circle.fill"
            tint = .orange
        } else if build.updateAvailable == false {
            title = Text(LocalizedStringResource("Build is current", defaultValue: "Build is current", table: "Library"))
            symbol = "checkmark.circle.fill"
            tint = .white.opacity(0.85)
        } else {
            title = Text(verbatim: build.versionName ?? String(build.buildID.suffix(7)))
            symbol = "shippingbox"
            tint = .white.opacity(0.85)
        }

        let publicBuildLabel = String(localized: LocalizedStringResource("Public build", defaultValue: "Public build", table: "Library"))
        var helpText = "\(publicBuildLabel): \(build.buildID)"
        if let installedBuildID = build.installedBuildID {
            let installedBuildLabel = String(localized: LocalizedStringResource("Installed build", defaultValue: "Installed build", table: "Library"))
            helpText += "\n\(installedBuildLabel): \(installedBuildID)"
        }

        return Label { title } icon: { Image(systemName: symbol) }
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(helpText)
    }

    private var visibleTabs: [DetailTab] {
        DetailTab.allCases.filter { tab in
            switch tab {
            case .overview: true
            case .offers: discoveryGame != nil
            case .activity: discoveryGame == nil
            case .compatibility: currentGame.supportsNativeMacOS != true
            case .files: store.installedLocation(for: currentGame) != nil || linkedApplication != nil
            case .audio: store.supportsGOGAudioLanguages(for: currentGame)
            case .additionalContent: currentGame.provider == .gog
            case .mods: store.shouldShowModsTab(for: currentGame)
            case .cloudSaves: discoveryGame == nil && currentGame.provider == .gog
            }
        }
    }

    private var detailTabBar: some View {
        StoreGameDetailTabBar(
            tabs: visibleTabs,
            selection: Binding(
                get: { selectedTab },
                set: { tab in
                    let tabs = visibleTabs
                    if let old = tabs.firstIndex(of: selectedTab), let new = tabs.firstIndex(of: tab) {
                        tabMovesForward = new >= old
                    }
                    selectedTab = tab
                }
            ),
            title: { $0.title }
        )
    }

    /// The figures a player checks first, visible above every tab.
    private func headlineStats(width: CGFloat) -> some View {
        let columns = width >= 700 ? (discoveryGame == nil ? 4 : 3) : (width >= 340 ? 2 : 1)
        return TimelineView(.periodic(from: .now, by: 1)) { _ in
            BorealStatRow(columns: columns) {
                if let discoveryGame {
                    let offer = store.discoveryPriceSummary(for: discoveryGame)?.bestOffer
                    BorealStat(
                        title: .Library.bestPrice,
                        value: offer?.price.formatted ?? String(localized: .Library.emDash),
                        detail: offer?.shop.name
                    )
                } else {
                    BorealStat(title: .Library.playtime, value: playtime)
                    BorealStat(title: .Library.lastPlayed, value: lastPlayedValue)
                }
                BorealStat(title: requiredStorageTitle, value: formattedRequiredStorage)
                BorealStat(
                    title: .Library.compatibilityTitle,
                    value: String(localized: currentGame.supportsNativeMacOS == true ? .Compatibility.nativeTitle : compatibilityRating.localizedTitle),
                    detail: currentGame.supportsNativeMacOS == true ? nil : communityReportSummary,
                    tone: currentGame.supportsNativeMacOS == true ? .positive : compatibilityRating.tone,
                    symbol: currentGame.supportsNativeMacOS == true ? "apple.logo" : compatibilityRating.symbol
                )
            }
        }
    }

    @ViewBuilder private func tabContent(width: CGFloat) -> some View {
        switch selectedTab {
        case .overview:
            overviewMainColumn(width: width)
        case .compatibility:
            VStack(alignment: .leading, spacing: BorealSpacing.section) {
                compatibilitySection
                if linkedApplication != nil { launchPlanSection }
                if linkedEnvironment != nil {
                    requiredActionsSection
                    knownIssuesSection
                    configurationReasonsSection
                    dependenciesSection
                }
            }
        case .offers:
            discoveryOffersSection
        case .activity:
            activitySection
        case .files:
            installationFilesSection
        case .audio:
            gogAudioLanguageSection
        case .additionalContent:
            gogAdditionalContentSection
        case .mods:
            ModsView(game: currentGame)
        case .cloudSaves:
            CloudSaveCard(game: currentGame)
        }
    }

    private var gogContentSystemSection: some View {
        railCard(
            LocalizedStringResource("GOG Content System", defaultValue: "GOG Content System", table: "Library")
        ) {
            HStack {
                Text(LocalizedStringResource("Public build", defaultValue: "Public build", table: "Library"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    Task { await loadGOGContentSystemBuild(force: true) }
                } label: {
                    Label(.Library.refresh, systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(isLoadingGOGContentSystemBuild)
            }

            if isLoadingGOGContentSystemBuild || gogContentSystemBuildGameID != currentGame.id {
                ProgressView(LocalizedStringResource("Checking GOG build…", defaultValue: "Checking GOG build…", table: "Library"))
                    .controlSize(.small)
            } else if let gogContentSystemBuildError {
                Label {
                    Text(gogContentSystemBuildError)
                        .font(.caption)
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } else if let build = gogContentSystemBuild {
                metric(
                    LocalizedStringResource("Installed build", defaultValue: "Installed build", table: "Library"),
                    value: build.installedBuildID ?? (store.isInstalled(currentGame) ? "Unavailable" : "Not installed")
                )
                metric(
                    LocalizedStringResource("Latest version", defaultValue: "Latest version", table: "Library"),
                    value: build.versionName ?? build.buildID
                )
                metric(
                    LocalizedStringResource("Build ID", defaultValue: "Build ID", table: "Library"),
                    value: build.buildID
                )
                if let publishedAt = build.publishedAt {
                    metric(
                        LocalizedStringResource("Published", defaultValue: "Published", table: "Library"),
                        value: publishedAt
                    )
                }
                if build.updateAvailable == true {
                    Label(
                        LocalizedStringResource("Update available", defaultValue: "Update available", table: "Library"),
                        systemImage: "arrow.down.circle.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                } else if build.updateAvailable == false {
                    Label(
                        LocalizedStringResource("Installed build is current", defaultValue: "Installed build is current", table: "Library"),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                } else if build.installedBuildID != nil {
                    Label(
                        LocalizedStringResource("Update status unavailable", defaultValue: "Update status unavailable", table: "Library"),
                        systemImage: "questionmark.circle"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                }

                Button {
                    showsGOGContentSystemFiles.toggle()
                    if showsGOGContentSystemFiles, gogContentSystemFiles == nil {
                        Task { await loadGOGContentSystemFiles() }
                    }
                } label: {
                    Label(
                        showsGOGContentSystemFiles
                            ? LocalizedStringResource("Hide manifest files", defaultValue: "Hide manifest files", table: "Library")
                            : LocalizedStringResource("Inspect manifest files", defaultValue: "Inspect manifest files", table: "Library"),
                        systemImage: "doc.text.magnifyingglass"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                if showsGOGContentSystemFiles {
                    if isLoadingGOGContentSystemFiles {
                        ProgressView(LocalizedStringResource("Loading manifest files…", defaultValue: "Loading manifest files…", table: "Library"))
                            .controlSize(.small)
                    } else if let gogContentSystemFilesError {
                        Text(gogContentSystemFilesError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else if let files = gogContentSystemFiles {
                        Text(LocalizedStringResource("\(files.count) files in the latest build", table: "Library"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(Array(files.prefix(150))) { file in
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(file.path)
                                            .font(.caption.monospaced())
                                            .lineLimit(2)
                                            .truncationMode(.middle)
                                            .textSelection(.enabled)
                                        Spacer(minLength: 4)
                                        if let size = file.sizeBytes {
                                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 240)
                        if files.count > 150 {
                            Text(LocalizedStringResource("Showing the first 150 files.", defaultValue: "Showing the first 150 files.", table: "Library"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func loadGOGContentSystemBuild(force: Bool = false) async {
        guard currentGame.provider == .gog else { return }
        let requestedGame = currentGame
        guard force || gogContentSystemBuildGameID != requestedGame.id else { return }
        isLoadingGOGContentSystemBuild = true
        gogContentSystemBuildError = nil
        defer { isLoadingGOGContentSystemBuild = false }
        do {
            let build = try await store.loadGOGContentSystemBuild(for: requestedGame)
            guard !Task.isCancelled, currentGame.id == requestedGame.id else { return }
            gogContentSystemBuild = build
            gogContentSystemBuildGameID = requestedGame.id
            gogContentSystemFiles = nil
            gogContentSystemFilesError = nil
        } catch {
            guard !Task.isCancelled, currentGame.id == requestedGame.id else { return }
            gogContentSystemBuildError = error.localizedDescription
            gogContentSystemBuildGameID = requestedGame.id
        }
    }

    private func loadGOGContentSystemFiles() async {
        guard let build = gogContentSystemBuild else { return }
        let requestedGame = currentGame
        isLoadingGOGContentSystemFiles = true
        gogContentSystemFilesError = nil
        defer { isLoadingGOGContentSystemFiles = false }
        do {
            let files = try await store.loadGOGContentSystemFiles(for: requestedGame, buildID: build.buildID)
            guard !Task.isCancelled, currentGame.id == requestedGame.id else { return }
            gogContentSystemFiles = files
        } catch {
            guard !Task.isCancelled, currentGame.id == requestedGame.id else { return }
            gogContentSystemFilesError = error.localizedDescription
        }
    }

    private var filteredGOGAdditionalContent: [GOGAdditionalContentGroup] {
        let order = ["dlc", "patches", "language_packs", "bonus_content"]
        let query = additionalContentSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return gogAdditionalContent.sorted {
            (order.firstIndex(of: $0.id) ?? order.count) < (order.firstIndex(of: $1.id) ?? order.count)
        }.compactMap { group in
            let items = group.items.filter { item in
                guard query.isEmpty || item.name.localizedStandardContains(query) else { return false }
                switch additionalContentFilter {
                case .all: return true
                case .available:
                    return !store.isGOGAdditionalContentDownloaded(for: currentGame, groupID: group.id, item: item)
                        && !(group.id == "dlc" && gogDLCInstallState(item) == true)
                case .downloaded:
                    return store.isGOGAdditionalContentDownloaded(for: currentGame, groupID: group.id, item: item)
                case .installed: return group.id == "dlc" && gogDLCInstallState(item) == true
                }
            }
            return items.isEmpty ? nil : GOGAdditionalContentGroup(id: group.id, items: items)
        }
    }

    private var gogAdditionalContentSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(LocalizedStringResource("Content from GOG", table: "Library"), systemImage: "shippingbox")
                    .font(.title3.weight(.semibold))
                Spacer()
                if isLoadingGOGAdditionalContent {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text(LocalizedStringResource("Loading additional content…", table: "Library")))
                }
                Button {
                    Task { await loadGOGAdditionalContent(force: true) }
                } label: {
                    Label(.Library.refresh, systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(isLoadingGOGAdditionalContent)
            }

            if let error = gogAdditionalContentError {
                additionalContentLoadError(error)
            }

            if gogAdditionalContentLoadedGameID != currentGame.id {
                if isLoadingGOGAdditionalContent || gogAdditionalContentError == nil {
                    ProgressView {
                        Text(LocalizedStringResource("Loading additional content…", table: "Library"))
                    }
                    .padding(.vertical, 10)
                }
            } else if gogAdditionalContent.isEmpty {
                detailCard(LocalizedStringResource("No additional content", table: "Library")) {
                    Text(LocalizedStringResource(
                        "GOG has no DLC, language packs, patches, or bonus files listed for this game.", table: "Library"
                    ))
                    .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                additionalContentToolbar
                let groups = filteredGOGAdditionalContent
                if groups.isEmpty {
                    detailCard(LocalizedStringResource("No matching content", table: "Library")) {
                        Text(LocalizedStringResource("Change the search or filter to see more content.", table: "Library"))
                            .font(.callout).foregroundStyle(.secondary)
                        Button(.Library.clearSearchAndFilters) {
                            additionalContentSearch = ""
                            additionalContentFilter = .all
                        }
                        .buttonStyle(.bordered)
                    }
                }
                ForEach(groups) { group in
                    additionalContentGroup(group)
                }
                .onChange(of: additionalContentSearch) { collapsedAdditionalContentGroups = [] }
                .onChange(of: additionalContentFilter) { collapsedAdditionalContentGroups = [] }
            }
        }
    }

    private var additionalContentToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                additionalContentSearchField.frame(minWidth: 180, maxWidth: 320)
                Spacer(minLength: 0)
                additionalContentFilterPicker
            }
            VStack(alignment: .leading, spacing: 10) {
                additionalContentSearchField
                additionalContentFilterPicker
            }
        }
    }

    private var additionalContentSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(text: $additionalContentSearch) {
                Text(LocalizedStringResource("Search additional content", table: "Library"))
            }
            .textFieldStyle(.plain)
            if !additionalContentSearch.isEmpty {
                Button { additionalContentSearch = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringResource("Clear search", table: "Library")))
            }
        }
        .padding(9)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    private var additionalContentFilterPicker: some View {
        Picker(selection: $additionalContentFilter) {
            ForEach(AdditionalContentFilter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        } label: {
            Text(LocalizedStringResource("Content status", table: "Library"))
        }
        .pickerStyle(.menu)
        .fixedSize()
    }

    private func additionalContentLoadError(_ error: String) -> some View {
        detailCard(LocalizedStringResource("Couldn’t load additional content", table: "Library")) {
            if gogAdditionalContentLoadedGameID == currentGame.id {
                Text(LocalizedStringResource("The list could not be refreshed. Previously loaded content is still shown.", table: "Library"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            DisclosureGroup {
                Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } label: {
                Text(LocalizedStringResource("Error details", table: "Library"))
            }
            Button(LocalizedStringResource("Try again", table: "Library"), systemImage: "arrow.clockwise") {
                Task { await loadGOGAdditionalContent(force: true) }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(isLoadingGOGAdditionalContent)
        }
    }

    private func additionalContentGroup(_ group: GOGAdditionalContentGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DisclosureGroup(isExpanded: Binding(
                get: { !collapsedAdditionalContentGroups.contains(group.id) },
                set: { expanded in
                    if expanded { collapsedAdditionalContentGroups.remove(group.id) }
                    else { collapsedAdditionalContentGroups.insert(group.id) }
                }
            )) {
                VStack(spacing: 0) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().opacity(0.45) }
                        additionalContentRow(groupID: group.id, item: item)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Label(gogAdditionalContentTitle(group.id), systemImage: gogAdditionalContentSymbol(group.id))
                        .font(.headline)
                    Text(group.items.count.formatted())
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
    }

    private func additionalContentRow(groupID: String, item: GOGAdditionalContentItem) -> some View {
        let localFiles = store.downloadedGOGAdditionalContentFiles(for: currentGame, groupID: groupID, item: item)
        let isComplete = store.isGOGAdditionalContentDownloaded(for: currentGame, groupID: groupID, item: item)
        let downloadState = store.gogAdditionalContentDownloadState(for: currentGame, groupID: groupID, item: item)
        let installed = groupID == "dlc" && gogDLCInstallState(item) == true
        let installers = additionalContentInstallers(groupID: groupID, files: localFiles)
        let installationReason = additionalContentInstallationBlockReason
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    additionalContentSummary(item: item, installed: installed, isComplete: isComplete,
                                             hasLocalFiles: !localFiles.isEmpty, hasInstaller: !installers.isEmpty, state: downloadState)
                    Spacer(minLength: 12)
                    gogAdditionalContentActions(groupID: groupID, item: item, localFiles: localFiles,
                                                isComplete: isComplete, installed: installed, installers: installers,
                                                installationReason: installationReason, downloadState: downloadState)
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 10) {
                    additionalContentSummary(item: item, installed: installed, isComplete: isComplete,
                                             hasLocalFiles: !localFiles.isEmpty, hasInstaller: !installers.isEmpty, state: downloadState)
                    gogAdditionalContentActions(groupID: groupID, item: item, localFiles: localFiles,
                                                isComplete: isComplete, installed: installed, installers: installers,
                                                installationReason: installationReason, downloadState: downloadState)
                }
            }
            if let state = downloadState, state.phase == .downloading {
                additionalContentDownloadProgress(state)
            }
            if isComplete && !installed && !installers.isEmpty, let installationReason {
                Label(installationReason, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = downloadState?.error {
                Label(LocalizedStringResource("Download failed. Try again to download the missing files.", table: "Library"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                DisclosureGroup {
                    Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                } label: {
                    Text(LocalizedStringResource("Error details", table: "Library"))
                }
            }
            additionalContentFiles(item, localFiles: localFiles, isComplete: isComplete)
        }
        .padding(.vertical, 12)
    }

    private func additionalContentSummary(item: GOGAdditionalContentItem, installed: Bool, isComplete: Bool,
                                          hasLocalFiles: Bool, hasInstaller: Bool,
                                          state: GOGAdditionalContentDownloadState?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.name).font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if item.fileCount > 0 { Text(LocalizedStringResource("Files: \(item.fileCount)", table: "Library")) }
                if let size = item.sizeBytes {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).monospacedDigit()
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            if installed {
                Label(.Library.installed, systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.green)
            }
            if state?.phase == .downloading {
                Label(LocalizedStringResource("Downloading…", table: "Library"), systemImage: "arrow.down.circle")
                    .font(.caption).foregroundStyle(.secondary)
            } else if isComplete {
                Label(hasInstaller ? LocalizedStringResource("Installer downloaded", table: "Library")
                      : LocalizedStringResource("Downloaded", table: "Library"), systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.secondary)
            } else if hasLocalFiles {
                Label(LocalizedStringResource("Some files downloaded", table: "Library"), systemImage: "circle.lefthalf.filled")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !installed {
                Text(LocalizedStringResource("Not downloaded", table: "Library"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if state?.phase == .cancelled {
                Text(LocalizedStringResource("Download cancelled", table: "Library"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func additionalContentFiles(_ item: GOGAdditionalContentItem, localFiles: [URL], isComplete: Bool) -> some View {
        if !item.files.isEmpty || !localFiles.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    if !isComplete && !localFiles.isEmpty {
                        Text(LocalizedStringResource("Local files may be incomplete until the download finishes.", table: "Library"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if isComplete || item.files.isEmpty {
                        ForEach(localFiles, id: \.self) { file in
                            Text(file.lastPathComponent).font(.caption).textSelection(.enabled)
                        }
                    } else {
                        ForEach(item.files) { file in
                            HStack(alignment: .top) {
                                Text(file.fileName).textSelection(.enabled)
                                Spacer()
                                if let size = file.sizeBytes {
                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .font(.caption)
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                Text(LocalizedStringResource("Package files", table: "Library"))
            }
            .font(.caption)
        } else {
            Text(LocalizedStringResource("The package file list will be retrieved when the download starts.", table: "Library"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func gogAdditionalContentActions(
        groupID: String, item: GOGAdditionalContentItem, localFiles: [URL], isComplete: Bool,
        installed: Bool, installers: [URL], installationReason: LocalizedStringResource?,
        downloadState: GOGAdditionalContentDownloadState?
    ) -> some View {
        HStack(spacing: 8) {
            if downloadState?.phase == .downloading {
                Button(LocalizedStringResource("cancelAdditionalContentDownload", defaultValue: "Cancel download", table: "Library"), systemImage: "xmark") {
                    store.cancelGOGAdditionalContentDownload(for: currentGame, groupID: groupID, item: item)
                }
                .buttonStyle(.bordered).controlSize(.small)
            } else if isComplete && !installed && !installers.isEmpty {
                if installers.count == 1, let installer = installers.first {
                    Button(.Library.install, systemImage: "shippingbox.and.arrow.backward") {
                        store.installGOGAdditionalContent(installer, for: currentGame)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(installationReason != nil)
                } else {
                    Menu {
                        ForEach(installers, id: \.self) { installer in
                            Button(installer.lastPathComponent) {
                                store.installGOGAdditionalContent(installer, for: currentGame)
                            }
                        }
                    } label: {
                        Label(.Library.install, systemImage: "shippingbox.and.arrow.backward")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .disabled(installationReason != nil)
                    .help(LocalizedStringResource("Choose an installer from the downloaded package.", table: "Library"))
                }
            } else if !isComplete {
                Button {
                    store.downloadGOGAdditionalContent(item, groupID: groupID, for: currentGame)
                } label: {
                    Label(additionalContentDownloadTitle(installed: installed, hasLocalFiles: !localFiles.isEmpty, state: downloadState),
                          systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
            }
            if !localFiles.isEmpty {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting(localFiles)
                } label: {
                    Label(.Library.showInFinder, systemImage: "folder")
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
        }
    }

    private func additionalContentDownloadTitle(installed: Bool, hasLocalFiles: Bool,
                                                state: GOGAdditionalContentDownloadState?) -> LocalizedStringResource {
        if state?.phase == .failed { return LocalizedStringResource("Try again", table: "Library") }
        if hasLocalFiles { return LocalizedStringResource("downloadRemainingAdditionalContent", defaultValue: "Download missing files", table: "Library") }
        if installed { return LocalizedStringResource("Download installer", table: "Library") }
        return LocalizedStringResource("downloadAdditionalContent", defaultValue: "Download", table: "Library")
    }

    private func additionalContentDownloadProgress(_ state: GOGAdditionalContentDownloadState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let total = state.totalBytes, total > 0 {
                ProgressView(value: Double(min(state.transferredBytes, total)), total: Double(total))
            } else {
                ProgressView().controlSize(.small)
            }
            Text(gogAdditionalContentProgressText(state)).font(.caption.monospacedDigit())
            if let detail = gogAdditionalContentProgressDetail(state) {
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func additionalContentInstallers(groupID: String, files: [URL]) -> [URL] {
        guard ["patches", "language_packs", "dlc"].contains(groupID) else { return [] }
        return files.filter { ["exe", "msi"].contains($0.pathExtension.lowercased()) }
    }

    private var additionalContentInstallationBlockReason: LocalizedStringResource? {
        guard store.isInstalled(currentGame) else {
            return LocalizedStringResource("Install the game before installing this content.", table: "Library")
        }
        guard store.installedPlatform(for: currentGame) == .windows else {
            return LocalizedStringResource("Automatic installation is available for Windows game installations only. Open the files in Finder for manual installation.", table: "Library")
        }
        guard let application = store.linkedApplication(for: currentGame),
              !application.isInstallerOnly, !application.isSteamRuntimeHost else {
            return LocalizedStringResource("Link a Windows game installation before installing this content.", table: "Library")
        }
        if application.status == .running {
            return LocalizedStringResource("Close the game before installing this content.", table: "Library")
        }
        if application.status.isBusy {
            return LocalizedStringResource("Wait for the current game operation to finish before installing this content.", table: "Library")
        }
        return nil
    }

    private func gogAdditionalContentProgressText(_ state: GOGAdditionalContentDownloadState) -> String {
        let transferred = ByteCountFormatter.string(fromByteCount: state.transferredBytes, countStyle: .file)
        guard let total = state.totalBytes, total > 0 else { return transferred }
        let percent = Int((Double(min(state.transferredBytes, total)) / Double(total) * 100).rounded())
        return "\(percent)% · \(transferred) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
    }

    private func gogAdditionalContentProgressDetail(_ state: GOGAdditionalContentDownloadState) -> String? {
        var details: [String] = []
        if let total = state.totalBytes, total > state.transferredBytes {
            let remaining = ByteCountFormatter.string(
                fromByteCount: total - state.transferredBytes,
                countStyle: .file
            )
            details.append(String(localized: LocalizedStringResource("Remaining: \(remaining)", table: "Library")))
            if let speed = state.networkBytesPerSecond, speed > 0 {
                details.append(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
                details.append("~\(formatDuration(Double(total - state.transferredBytes) / speed))")
            }
        } else if let speed = state.networkBytesPerSecond, speed > 0 {
            details.append(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
        }
        return details.isEmpty ? nil : details.joined(separator: " · ")
    }

    private func loadGOGAdditionalContent(force: Bool = false) async {
        guard currentGame.provider == .gog, !isLoadingGOGAdditionalContent else { return }
        let requestedGame = currentGame
        guard force || gogAdditionalContentGameID != requestedGame.id else { return }
        let requestID = UUID()
        gogAdditionalContentRequestID = requestID
        isLoadingGOGAdditionalContent = true
        gogAdditionalContentError = nil
        defer {
            if gogAdditionalContentRequestID == requestID { isLoadingGOGAdditionalContent = false }
        }

        do {
            let content = try await store.additionalGOGContent(for: requestedGame)
            guard !Task.isCancelled, currentGame.id == requestedGame.id,
                  gogAdditionalContentRequestID == requestID else { return }
            gogAdditionalContent = content
            gogAdditionalContentGameID = requestedGame.id
            gogAdditionalContentLoadedGameID = requestedGame.id
        } catch {
            guard !Task.isCancelled, currentGame.id == requestedGame.id,
                  gogAdditionalContentRequestID == requestID else { return }
            gogAdditionalContentError = error.localizedDescription
            gogAdditionalContentGameID = requestedGame.id
        }
    }

    private func gogDLCInstallState(_ item: GOGAdditionalContentItem) -> Bool? {
        guard let installationURL = store.installedLocation(for: currentGame) else { return nil }
        return GOGInstalledGameDetector.isDLCInstalled(
            productID: item.id,
            installationURL: installationURL
        )
    }

    private func gogAdditionalContentTitle(_ groupID: String) -> LocalizedStringResource {
        switch groupID {
        case "bonus_content": LocalizedStringResource("Bonus content", defaultValue: "Bonus content", table: "Library")
        case "language_packs": LocalizedStringResource("Language packs", defaultValue: "Language packs", table: "Library")
        case "patches": LocalizedStringResource("Patches", defaultValue: "Patches", table: "Library")
        case "dlc": LocalizedStringResource("DLC", defaultValue: "DLC", table: "Library")
        default: LocalizedStringResource("Additional content", defaultValue: "Additional content", table: "Library")
        }
    }

    private func gogAdditionalContentSymbol(_ groupID: String) -> String {
        switch groupID {
        case "bonus_content": "gift"
        case "language_packs": "character.bubble"
        case "patches": "arrow.down.circle"
        case "dlc": "square.stack.3d.up"
        default: "shippingbox"
        }
    }

    private var gogAudioLanguageSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label {
                Text(LocalizedStringResource(
                    "Choose a voice language from GOG",
                    defaultValue: "Choose a voice language from GOG",
                    table: "Library"
                ))
            } icon: {
                Image(systemName: "waveform")
            }
            .font(.title3.weight(.semibold))

            Text(LocalizedStringResource(
                "GOG uses one language build for the game files; changing it may affect on-screen text as well as voice audio.",
                defaultValue: "GOG uses one language build for the game files; changing it may affect on-screen text as well as voice audio.",
                table: "Library"
            ))
                .font(.callout)
                .foregroundStyle(.secondary)

            if isLoadingGOGAudioLanguages {
                ProgressView {
                    Text(LocalizedStringResource(
                        "Loading GOG languages…",
                        defaultValue: "Loading GOG languages…",
                        table: "Library"
                    ))
                }
            } else if let gogAudioLanguageError {
                VStack(alignment: .leading, spacing: 4) {
                    Label {
                        Text(LocalizedStringResource(
                            "Couldn’t load GOG languages",
                            defaultValue: "Couldn’t load GOG languages",
                            table: "Library"
                        ))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    Text(gogAudioLanguageError)
                        .font(.caption)
                }
                .font(.callout)
                .foregroundStyle(.orange)
            } else if gogAudioLanguages.isEmpty {
                Text(LocalizedStringResource(
                    "GOG did not report any voice languages for this build.",
                    defaultValue: "GOG did not report any voice languages for this build.",
                    table: "Library"
                ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Picker(selection: $selectedGOGAudioLanguage) {
                    ForEach(gogAudioLanguages, id: \.self) { code in
                        Text(Locale.current.localizedString(forIdentifier: code) ?? code)
                            .tag(code)
                    }
                } label: {
                    Text(LocalizedStringResource("Voice language", defaultValue: "Voice language", table: "Library"))
                }
                .frame(maxWidth: 420, alignment: .leading)

                if let installedLanguage = store.installation(for: currentGame)?.language {
                    HStack(spacing: 6) {
                        Text(LocalizedStringResource(
                            "Installed GOG language",
                            defaultValue: "Installed GOG language",
                            table: "Library"
                        ))
                        Text(Locale.current.localizedString(forIdentifier: installedLanguage) ?? installedLanguage)
                            .fontWeight(.semibold)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Text(LocalizedStringResource(
                    "GOG will keep this language selected for future updates. Files available only in the previous language may be removed.",
                    defaultValue: "GOG will keep this language selected for future updates. Files available only in the previous language may be removed.",
                    table: "Library"
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    store.installGOGAudioLanguage(selectedGOGAudioLanguage, for: currentGame)
                } label: {
                    Label {
                        Text(LocalizedStringResource(
                            "Install selected GOG language",
                            defaultValue: "Install selected GOG language",
                            table: "Library"
                        ))
                    } icon: {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    storeOperation != nil
                        || linkedApplication?.status.isBusy == true
                        || !currentGame.resolvedEntitlementState.isUsable
                        || selectedGOGAudioLanguage.isEmpty
                        || store.installation(for: currentGame)?.language == selectedGOGAudioLanguage
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func overviewMainColumn(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: BorealSpacing.section) {
            if discoveryGame != nil { discoveryPriceCard }
            mediaSection(width: width)
            ratingsSection
            aboutGameSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var gameScores: [GameScore] {
        GameScore.make(
            rating: currentGame.storeRating,
            provider: currentGame.provider,
            steamAppID: discoveryGame?.steamAppID ?? (currentGame.provider == .steam ? currentGame.externalID : nil),
            reviews: discoveryGame.flatMap { store.discoveryReviews[$0.id] } ?? []
        )
    }

    @ViewBuilder private var ratingsSection: some View {
        let scores = gameScores
        if !scores.isEmpty {
            detailCard("Ratings") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 24, alignment: .topLeading)], alignment: .leading, spacing: 18) {
                    ForEach(scores) { score in
                        VStack(alignment: .leading, spacing: 4) {
                            if let url = score.url {
                                Link(score.source, destination: url).font(.callout)
                            } else {
                                Text(score.source).font(.callout).foregroundStyle(.secondary)
                            }
                            Text(score.value).font(.title2.weight(.semibold)).monospacedDigit()
                            if let detail = score.detail, !detail.isEmpty {
                                Text(detail).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    /// Says why there is no price, and offers to ask again when that can help.
    private func priceIssue(for game: AppleGamingWikiGame) -> some View {
        let issue = store.discoveryPriceIssues[game.id] ?? (ITADPriceService.isConfigured ? .unavailable : .missingKey)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(issue.message).foregroundStyle(.secondary)
            if !issue.isLasting {
                Button("Try again") { Task { await store.retryDiscoveryPrice(for: game) } }
                    .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder private var discoveryPriceCard: some View {
        if let discoveryGame {
            detailCard(.Library.priceTitle, actionTitle: .Library.viewOffers, action: { selectedTab = .offers }) {
                if let summary = store.discoveryPriceSummary(for: discoveryGame) {
                    if let offer = summary.bestOffer {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(offer.price.formatted)
                                .font(.system(size: 24, weight: .bold))
                            if let discount = offer.discountLabel {
                                Text(discount)
                                    .font(.callout.weight(.bold))
                                    .foregroundStyle(.green)
                            }
                            Spacer()
                            Text(offer.shop.name).font(.callout).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(.Library.noCurrentOffers).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 16) {
                        if let low = summary.historicalLow {
                            Label {
                                HStack(spacing: 4) {
                                    Text(.Library.lowPrice)
                                    Text(low.price.formatted)
                                }
                            } icon: {
                                Image(systemName: "chart.line.downtrend.xyaxis")
                            }
                        }
                        if summary.isAtHistoricalLow {
                            Label("Lowest price ever", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if let quality = summary.dealQuality {
                            Label(quality.title, systemImage: quality.symbol).foregroundStyle(quality == .poor ? .orange : .green)
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                } else if store.isDiscoveryPriceLoading(for: discoveryGame) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(.Library.loadingCurrentOffers)
                    }
                    .foregroundStyle(.secondary)
                } else {
                    priceIssue(for: discoveryGame)
                }
                Text(.Library.pricesByItad)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder private var discoveryOffersSection: some View {
        if let discoveryGame {
            let summary = store.discoveryPriceSummary(for: discoveryGame)
            VStack(alignment: .leading, spacing: BorealSpacing.section) {
                detailCard(.Library.offersTitle) {
                    if let summary {
                        if let offer = summary.bestOffer {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(.Library.bestPrice).font(.caption).foregroundStyle(.secondary)
                                    Text(offer.price.formatted).font(.title2.bold())
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(offer.shop.name).font(.callout.weight(.semibold))
                                    if let quality = summary.dealQuality {
                                        Label(quality.title, systemImage: quality.symbol)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(quality == .poor ? .orange : .green)
                                    }
                                }
                            }
                        }
                        if let low = summary.historicalLow {
                            HStack {
                                Label(.Library.historicalLow, systemImage: "chart.line.downtrend.xyaxis")
                                Spacer()
                                Text(low.price.formatted).font(.callout.weight(.semibold))
                                Text(low.timestamp.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        let offers = summary.offers.isEmpty ? (summary.bestOffer.map { [$0] } ?? []) : summary.offers
                        if !offers.isEmpty {
                            Divider()
                            ForEach(offers.sorted { $0.price.amount < $1.price.amount }) { offer in
                                discoveryOfferRow(offer)
                            }
                        } else {
                            Text(.Library.noCurrentOffers).font(.callout).foregroundStyle(.secondary)
                        }
                    } else if store.isDiscoveryPriceLoading(for: discoveryGame) {
                        ProgressView(.Library.loadingOffers)
                    } else {
                        priceIssue(for: discoveryGame)
                    }
                    Text(.Library.offerLinksByItad)
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                discoveryPriceHistorySection(for: discoveryGame)
            }
        }
    }

    private func discoveryOfferRow(_ offer: ITADOffer) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(offer.shop.name).font(.callout.weight(.semibold))
                let platformNames = offer.platforms.map(\.name).joined(separator: " · ")
                let drmNames = offer.drm.map(\.name).joined(separator: " · ")
                if !platformNames.isEmpty || !drmNames.isEmpty {
                    Text([platformNames, drmNames].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let voucher = offer.voucher, !voucher.isEmpty {
                    Label("Price with code \(voucher)", systemImage: "ticket")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let expiry = offer.expiry, expiry > .now {
                    Text("Ends \(expiry.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 7) {
                    Text(offer.price.formatted).font(.callout.weight(.semibold))
                    if let discount = offer.discountLabel {
                        Text(discount).font(.caption2.weight(.bold)).foregroundStyle(.green)
                    }
                }
                if let url = URL(string: offer.url) {
                    Link(.Library.viewOffer, destination: url)
                        .font(.callout)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func discoveryPriceHistorySection(for game: AppleGamingWikiGame) -> some View {
        detailCard(.Library.priceHistoryTitle) {
            Picker(.Library.period, selection: $priceHistoryRange) {
                ForEach(DiscoveryPriceHistoryRange.allCases, id: \.self) { range in
                    Text(range.title).tag(range)
                }
            }
            .pickerStyle(.segmented)
            if priceHistoryLoading {
                ProgressView(.Library.loadingPriceHistory)
                    .frame(maxWidth: .infinity, minHeight: 180)
            } else if priceHistory.isEmpty {
                Text(.Library.noPriceHistory)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 180, alignment: .center)
            } else {
                // One line for the lowest price anywhere. A line per shop
                // crossed dozens of others and hid the answer.
                Chart {
                    ForEach(priceHistory) { step in
                        LineMark(
                            x: .value(.Library.date, step.date),
                            y: .value(.Library.price, step.price.amount)
                        )
                        // A price holds until the shop changes it.
                        .interpolationMethod(.stepEnd)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel(step.date.formatted(date: .abbreviated, time: .omitted))
                        .accessibilityValue("\(step.price.formatted), \(step.shopName)")
                    }
                    if let selected = selectedPriceStep {
                        RuleMark(x: .value(.Library.date, selected.date))
                            .foregroundStyle(.secondary.opacity(0.5))
                            .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(selected.price.formatted).font(.callout.weight(.semibold))
                                    Text(selected.shopName).font(.caption).foregroundStyle(.secondary)
                                    Text(selected.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(8)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                    }
                }
                .chartXSelection(value: $selectedPriceDate)
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let amount = value.as(Double.self), let currency = priceHistory.first?.price.currency {
                                Text(ITADPrice(amount: amount, amountInt: nil, currency: currency).formatted)
                            }
                        }
                    }
                }
                .frame(height: 220)
            }
            Text(.Library.historyByItad)
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private var selectedPriceStep: PriceHistoryStep? {
        selectedPriceDate.flatMap { date in priceHistory.last { $0.date <= date } }
    }

    private var dependenciesSection: some View {
        let environmentID = linkedEnvironment!.id
        let statuses = store.dependencyStatuses(for: environmentID, application: linkedApplication)
        let readyCount = statuses.filter { $0.state.satisfiesDependency }.count
        return detailCard(.Library.dependenciesTitle) {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text("\(readyCount)/\(statuses.count) components ready")
                } icon: {
                    Image(systemName: readyCount == statuses.count ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(readyCount == statuses.count ? .green : .secondary)
                }
                .font(.callout.weight(.medium))

                DisclosureGroup(isExpanded: $showsAllDependencies) {
                    VStack(alignment: .leading, spacing: 10) {
                        dependencyGroup(.Library.required, statuses: statuses.filter { $0.recommendation == .required }, environmentID: environmentID)
                        dependencyGroup(.Library.recommendedForGame, statuses: statuses.filter { $0.recommendation == .recommended }, environmentID: environmentID)
                        dependencyGroup(.Library.optional, statuses: statuses.filter { $0.recommendation == .optional }, environmentID: environmentID)
                    }
                    .padding(.top, 8)
                } label: {
                    Text(showsAllDependencies ? "Hide all dependencies" : "Show all dependencies")
                        .font(.caption.weight(.semibold))
                }
            }
        }
    }

    @ViewBuilder
    private func dependencyGroup(_ title: LocalizedStringResource, statuses: [RuntimeDependencyStatus], environmentID: UUID) -> some View {
        if !statuses.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(statuses) { status in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: dependencySymbol(status.state))
                        .foregroundStyle(dependencyColor(status.state))
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status.dependency.displayName)
                        if let detail = status.detail {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if status.state == .installing {
                        ProgressView().controlSize(.small)
                    } else if status.state.satisfiesDependency {
                        Text(status.state == .installed ? String(localized: .Library.installed) : (status.state == .externallyInstalled ? "Externally installed" : "Detected"))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    } else {
                        Button((status.state == .failed || status.state == .partial || status.state == .broken) ? .Library.retry : .Library.install) {
                            store.installDependency(status.dependency, for: environmentID)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func dependencySymbol(_ state: RuntimeDependencyState) -> String {
        switch state {
        case .installed: "checkmark.circle.fill"
        case .missing: "circle"
        case .installing: "arrow.down.circle"
        case .failed: "xmark.circle.fill"
        case .partial: "exclamationmark.arrow.circlepath"
        case .broken: "exclamationmark.triangle.fill"
        case .detected: "questionmark.circle.fill"
        case .externallyInstalled: "checkmark.seal.fill"
        }
    }

    private func dependencyColor(_ state: RuntimeDependencyState) -> Color {
        switch state {
        case .installed: .green
        case .missing: .secondary
        case .installing: .accentColor
        case .failed: .red
        case .partial: .orange
        case .broken: .red
        case .detected: .orange
        case .externallyInstalled: .green
        }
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

    private var aboutGameSection: some View {
        detailCard(.Library.aboutThisGameTitle) {
            if let summary = currentGame.summary, !summary.isEmpty {
                Text(summary)
                    .font(.body).lineSpacing(4)
                    .lineLimit(showsFullDescription ? nil : 6)
                    .frame(maxWidth: 720, alignment: .leading)
                    .textSelection(.enabled)
                if summary.count > 160 {
                    Button(showsFullDescription ? .Library.showLess : .Library.readMore) { showsFullDescription.toggle() }
                        .buttonStyle(.borderless).foregroundStyle(Color.accentColor).font(.callout.weight(.semibold))
                }
            } else {
                Text(.Library.noStoreDescription).font(.callout).foregroundStyle(.secondary)
            }
            if let developer = currentGame.developer {
                Divider()
                metric(.Library.developer, value: developer)
            }
            metric(.Library.source, value: currentGame.provider.rawValue)
            if let discoveryGame {
                switch store.gogRevivedAvailability(for: discoveryGame) {
                case .available(let entry):
                    if let url = URL(string: entry.pageURL) {
                        Divider()
                        Link(destination: url) {
                            Label(.Library.openOnGogRevived, systemImage: "arrow.up.right.square")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .help("GOG Revived lists this title as \(entry.title).")
                    }
                case .unknown, .checking:
                    Divider()
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(.Library.checkingGogRevived).font(.caption).foregroundStyle(.secondary)
                    }
                case .notFound:
                    Divider()
                        Label(.Library.notListedOnGogRevived, systemImage: "minus.circle")
                        .font(.caption).foregroundStyle(.secondary)
                case .unavailable:
                    Divider()
                        Label(.Library.gogStatusUnavailable, systemImage: "questionmark.circle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private var primaryActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                primaryLaunchAction
                secondaryHeroActions
                cloudSaveCompactStatus.padding(.leading, 6)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 10) {
                primaryLaunchAction
                HStack(spacing: 10) {
                    secondaryHeroActions
                    cloudSaveCompactStatus
                }
            }
        }
    }

    @ViewBuilder private var cloudSaveCompactStatus: some View {
        if discoveryGame == nil, currentGame.provider == .gog, linkedApplication != nil {
            let state = store.cloudSaveStatus(for: currentGame).state
            Group {
                switch state {
                case .synced:
                    Label("Synced", systemImage: "icloud.fill")
                case .syncing:
                    Label("Syncing…", systemImage: "icloud.and.arrow.up")
                case .conflict:
                    Label("Conflict", systemImage: "exclamationmark.icloud").foregroundStyle(.orange)
                case .reauthenticationRequired:
                    Label("Sign-in required", systemImage: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange)
                case .unavailable, .needsConfiguration, .checking, .failed:
                    EmptyView()
                }
            }
            .font(.callout)
            .foregroundStyle(.white.opacity(0.85))
            .transition(.opacity)
            .animation(motion.stateChange, value: state)
        }
    }

    @ViewBuilder private var primaryLaunchAction: some View {
            if let discoveryGame, !isInLibrary {
                GamePrimaryActionButton(title: String(localized: .Library.addToLibrary), symbol: "plus", state: .ready) {
                    store.addDiscoveryGameToLibrary(discoveryGame, details: currentGame)
                }
            } else if let operation = storeOperation {
                storeOperationPrimaryButton(operation)
            } else if game.provider == .steam,
                      let app = linkedApplication {
                runtimeLaunchControl(for: app, playTitle: .Library.play)
            } else if game.provider == .steam, store.usesSteamOnM1Wine, linkedApplication?.status != .running {
                GamePrimaryActionButton(
                    title: store.isInstalled(currentGame) ? String(localized: .Library.play) : String(localized: .Library.install),
                    symbol: store.isInstalled(currentGame) ? "play.fill" : "arrow.down.circle.fill",
                    state: .ready, action: openSteam
                )
            } else if store.installation(for: currentGame)?.state == .volumeUnavailable {
                primaryStatusButton("Volume unavailable", symbol: "externaldrive.badge.xmark")
            } else if game.provider == .steam {
                if store.isInstalled(currentGame), store.installedPlatform(for: currentGame) == .nativeMacOS, store.installedLocation(for: currentGame) != nil {
                    GamePrimaryActionButton(title: String(localized: .Library.play), symbol: "play.fill", state: .ready, action: openNativeInstallation)
                } else if currentGame.supportsNativeMacOS == true {
                    let title = store.isInstalled(currentGame) ? String(localized: .Library.play) : String(localized: .Library.install)
                    let symbol = store.isInstalled(currentGame) ? "play.fill" : "arrow.down.circle.fill"
                    GamePrimaryActionButton(title: title, symbol: symbol, state: .ready, action: openSteam)
                } else if currentGame.supportsWindows == true, storeOperation == nil {
                    GamePrimaryActionButton(title: String(localized: .Library.installWindowsVersion), symbol: "arrow.down.circle.fill", state: .ready) {
                        showsInstallationOptions = true
                    }
                } else {
                    GamePrimaryActionButton(title: String(localized: .Library.openInSteam), symbol: "arrow.up.right.square", state: .ready, action: openSteam)
                }
            } else if currentGame.resolvedEntitlementState == .accountDisconnected, linkedApplication == nil {
                primaryStatusButton("Reconnect account…", symbol: "person.crop.circle.badge.exclamationmark")
            } else if store.isInstalled(currentGame) {
                if let app = linkedApplication {
                    runtimeLaunchControl(for: app, playTitle: .Library.play)
                } else if store.usesManagedRuntime(for: currentGame), storeOperation == nil {
                    primaryStatusButton("Preparing compatibility…", symbol: "gearshape.2.fill")
                } else if store.installedPlatform(for: currentGame) == .nativeMacOS {
                    GamePrimaryActionButton(title: String(localized: .Library.play), symbol: "play.fill", state: .ready, action: openNativeInstallation)
                } else if storeOperation == nil {
                    runtimePreparationMenu
                }
            } else if storeOperation == nil {
            GamePrimaryActionButton(title: String(localized: installButtonTitle), symbol: "arrow.down.circle.fill", state: .ready) {
                    showsInstallationOptions = true
                }
            }
    }

    private var secondaryHeroActions: some View {
        HStack(spacing: 10) {
            FavoriteButton(
                isFavorite: isFavorite,
                showsBackground: false,
                helpText: String(localized: isFavorite ? .Library.removeFromFavorites : .Library.addToFavorites),
                accessibilityText: String(localized: isFavorite ? .Library.removeFromFavorites : .Library.addToFavorites)
            ) {
                store.toggleFavorite(key: "\(currentGame.provider.rawValue):\(currentGame.externalID)")
            }
            .frame(width: 44, height: 44)
            .background(.ultraThinMaterial, in: Circle())
            moreActionsMenu
        }
    }

    private var isFavorite: Bool {
        store.isFavorite(key: "\(currentGame.provider.rawValue):\(currentGame.externalID)")
    }

    private var isInLibrary: Bool {
        store.storeGames.contains {
            $0.provider == currentGame.provider && $0.externalID == currentGame.externalID
        }
    }

    private var moreActionsMenu: some View {
        Menu {
            if let app = linkedApplication {
                if app.usesStoreMetadataOnly {
                    Button(.Library.renameGame, systemImage: "pencil") {
                        renameValue = app.name
                        showsRenameDialog = true
                    }
                }
                Button(.Library.compatibilitySettings, systemImage: "slider.horizontal.3") {
                    compatibilityApplication = app
                }
                if !app.isInstallerOnly, !app.isSteamRuntimeHost {
                    Button("Change Main Executable…", systemImage: "doc.badge.gearshape") {
                        selectMainExecutable(for: app)
                    }
                    .disabled(app.status == .running || app.status.isBusy || storeOperation != nil)
                }
                if !app.isInstallerOnly, !app.isSteamRuntimeHost {
                    Button(.Library.installPatchOrDLC, systemImage: "shippingbox.and.arrow.backward") {
                        selectWindowsInstaller(for: app)
                    }
                    .disabled(app.status == .running || app.status.isBusy || storeOperation != nil)
                }
                if GameLaunchCompatibility.supportsDLSSUnlocker(for: app) {
                    if store.dlssUnlockerInstalled(for: app) {
                        Button("Remove GTA SA DLSS Unlocker", systemImage: "arrow.uturn.backward", role: .destructive) {
                            showsDLSSUnlockerUninstallConfirmation = true
                        }
                        .disabled(app.status == .running || app.status.isBusy || storeOperation != nil)
                    } else {
                        Button("Install GTA SA DLSS Unlocker…", systemImage: "arrow.down.app") {
                            selectDLSSUnlockerArchive(for: app)
                        }
                        .disabled(app.status == .running || app.status.isBusy || storeOperation != nil)
                    }
                }
                let gameActions = store.auxiliaryExecutables(for: app)
                if !gameActions.isEmpty {
                    Section(content: {
                        ForEach(gameActions) { action in
                            Menu {
                                Button("Run", systemImage: "play.fill") {
                                    store.runAuxiliaryExecutable(action, for: app.id)
                                }
                                Button("Use as Main Executable", systemImage: "star") {
                                    store.setPrimaryExecutable(URL(fileURLWithPath: action.executablePath), for: app.id)
                                }
                            } label: {
                                Label(action.displayName, systemImage: action.role.symbol)
                            }
                            .disabled(app.status == .running || app.status.isBusy || storeOperation != nil)
                        }
                    }, header: { Text(.Library.gameActions) })
                }
                Divider()
            }
            if let app = linkedApplication, canChooseRuntime(for: app) {
                Section("Runtime") {
                    runtimeSettingsButton(.gamePortingToolkit, for: app)
                    runtimeSettingsButton(.wine, for: app)
                }
                Divider()
            }
            if store.installedLocation(for: currentGame) != nil {
                Button(.Library.showGameFiles, systemImage: "folder") { showGameFiles() }
            }
            Divider()
            let hasCustomArtwork = currentGame.customArtworkPath != nil || currentGame.customArtworkOriginalPath != nil
            Button(hasCustomArtwork ? "Edit Cover…" : "Change Cover…", systemImage: "photo.on.rectangle") {
                chooseCustomCover()
            }
            if hasCustomArtwork {
                Button("Reset to Default", systemImage: "arrow.uturn.backward") {
                    store.resetCustomArtwork(forStoreGameID: currentGame.id)
                }
            }
            if !store.isInstalled(currentGame) && linkedApplication == nil {
                Button(.Library.locateInstalledGame, systemImage: "folder.badge.plus") { locateInstalledGame() }
            }

            if currentGame.provider == .steam {
                Button(.Library.viewSteamStorePage, systemImage: "arrow.up.right.square") { openStorePage() }
            }
            if store.isInstalled(currentGame), store.supportsStoreGameUpdate(currentGame) {
                Button(.Library.checkForUpdates, systemImage: "arrow.triangle.2.circlepath") {
                    store.updateStoreGame(currentGame)
                }
                .disabled(storeOperation != nil || !currentGame.resolvedEntitlementState.isUsable)
            }
            if store.isInstalled(currentGame), store.supportsStoreGameVerification(currentGame) {
                Button(.Library.verifyGameFiles, systemImage: "checkmark.shield") {
                    store.verifyStoreGame(currentGame)
                }
                .disabled(storeOperation != nil || !currentGame.resolvedEntitlementState.isUsable)
            }
            if store.isInstalled(currentGame) || linkedApplication != nil {
                Divider()
                Button(.Library.uninstall, systemImage: "trash", role: .destructive) { showsUninstallConfirmation = true }
            }
        } label: {
            BorealCircleActionLabel(symbol: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text(.Library.moreActions))
        .accessibilityLabel(Text(.Library.moreActions))
    }

    @ViewBuilder private func runtimeLaunchControl(for app: WindowsApplication, playTitle: LocalizedStringResource) -> some View {
        switch app.status {
        case .running:
            GamePrimaryActionButton(title: "Stop", symbol: "stop.fill", state: .running) {
                store.toggleRunning(app.id)
            }
        case .preparing:
            primaryStatusButton("Preparing…", symbol: "gearshape.2.fill", state: .preparing)
        case .starting:
            primaryStatusButton("Launching…", symbol: "play.circle.fill", state: .starting)
        case .installing:
            primaryStatusButton("Installing…", symbol: "shippingbox.fill", state: .installing)
        case .needsAttention:
            GamePrimaryActionButton(title: "Retry", symbol: "arrow.clockwise", state: .failed) {
                store.retry(app.id)
            }
        case .unavailable:
            primaryStatusButton("Unsupported", symbol: "xmark.octagon.fill", state: .failed)
        case .ready:
            GamePrimaryActionButton(title: String(localized: playTitle), symbol: "play.fill", state: .ready) {
                store.toggleRunning(app.id)
            }
        }
    }

    @ViewBuilder private func storeOperationPrimaryButton(_ operation: StoreGameOperationState) -> some View {
        switch operation {
        case .installing(let progress):
            primaryStatusButton(operationTitle(for: progress), symbol: operationSymbol(for: progress), state: .installing)
        case .preparingEnvironment:
            primaryStatusButton("Preparing…", symbol: "gearshape.2.fill", state: .preparing)
        case .paused:
            GamePrimaryActionButton(title: "Queued", symbol: "clock.fill", state: .preparing) {
                store.resumeStoreGameOperation(currentGame)
            }
                .help("Resume installation")
        case .awaitingProvider:
            primaryStatusButton("Queued", symbol: "clock.fill", state: .preparing)
        case .failed:
            GamePrimaryActionButton(title: "Retry", symbol: "arrow.clockwise", state: .failed) {
                if store.canResumeStoreGameOperation(currentGame) {
                    store.resumeStoreGameOperation(currentGame)
                } else {
                    store.clearStoreGameOperation(for: currentGame)
                    showsInstallationOptions = true
                }
            }
        }
    }

    private func primaryStatusButton(
        _ title: String,
        symbol: String,
        state: GamePrimaryActionState = .preparing
    ) -> some View {
        GamePrimaryActionButton(title: title, symbol: symbol, state: state, action: {})
            .disabled(true)
    }

    private func operationTitle(for progress: StoreGameOperationProgress) -> String {
        let base: String
        if store.isInstalled(currentGame) {
            base = progress.phase == .verifying ? "Repairing" : "Updating"
        } else {
            switch progress.phase {
            case .preparing: base = "Preparing"
            case .downloading: base = "Downloading"
            case .installing: base = "Installing"
            case .verifying: base = "Finishing"
            }
        }
        if let fraction = progress.clampedFraction {
            return "\(base)… \(Int((fraction * 100).rounded()))%"
        }
        return "\(base)…"
    }

    private func operationSymbol(for progress: StoreGameOperationProgress) -> String {
        switch progress.phase {
        case .preparing: "gearshape.2.fill"
        case .downloading: "arrow.down.circle.fill"
        case .installing: "shippingbox.fill"
        case .verifying: "checkmark.shield.fill"
        }
    }

    private func runtimeSettingsButton(_ engine: RuntimeEngine, for app: WindowsApplication) -> some View {
        let isCurrent = currentRuntimeEngine(for: app) == engine
        return Button {
            if !isCurrent {
                store.recreateEnvironment(app.id, with: engine)
            }
        } label: {
            Label(
                engine.displayName + " (" + engine.graphicsName + ")" + (isCurrent ? " · Current" : ""),
                systemImage: engine == .gamePortingToolkit ? "cpu" : "shippingbox"
            )
        }
        .disabled(
            isCurrent
                || (engine == .gamePortingToolkit && store.runtimeCompatibilityIssue(for: app, engine: engine) != nil)
        )
    }

    private func canChooseRuntime(for app: WindowsApplication) -> Bool {
        guard let provider = app.storeProvider else { return false }
        return [.epic, .gog].contains(provider)
    }

    private func currentRuntimeEngine(for app: WindowsApplication) -> RuntimeEngine? {
        store.runtimeEngine(for: app)
    }

    private var runtimePreparationMenu: some View {
        Menu {
            let recommended = store.recommendedRuntimeEngine(for: currentGame)
            Button("Recommended: \(recommended.displayName)", systemImage: recommended == .gamePortingToolkit ? "cpu.fill" : "shippingbox.fill") {
                store.prepareStoreGame(currentGame, runtimeEngine: recommended)
            }
            Divider()
            Button("Game Porting Toolkit (D3DMetal)", systemImage: "cpu") {
                store.prepareStoreGame(currentGame, runtimeEngine: .gamePortingToolkit)
            }
            Button("Wine (WineD3D)", systemImage: "shippingbox") {
                store.prepareStoreGame(currentGame, runtimeEngine: .wine)
            }
        } label: {
            Label(.Library.prepareToPlay, systemImage: "wand.and.stars")
        }
        .menuStyle(.button)
        .buttonStyle(BorealPrimaryActionButtonStyle())
        .fixedSize()
    }

    @ViewBuilder private var operationStatus: some View {
        if let progress = storeOperation?.progress {
            operationProgress(progress)
        } else if case .awaitingProvider(let message) = storeOperation {
            statusCard(symbol: "info.circle.fill", tint: .secondary) {
                Text(message)
                if game.provider == .steam {
                    Button("Refresh Windows Steam Status", systemImage: "arrow.clockwise") {
                        store.refreshSteamWindowsGame(currentGame)
                    }
                    .buttonStyle(.bordered)
                }
                Button("Dismiss Status") { store.clearStoreGameOperation(for: game) }.buttonStyle(.plain)
            }
        } else if case .failed(let message) = storeOperation {
            statusCard(symbol: "exclamationmark.triangle.fill", tint: .orange) {
                Text(message)
                retryAction
            }
        }
    }

    private func statusCard<Content: View>(symbol: String, tint: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 8) { content() }
            Spacer()
        }
        .padding(16)
        .borealSurface()
    }

    @ViewBuilder private var retryAction: some View {
        if store.canResumeStoreGameOperation(game) {
            Button("Resume Download", systemImage: "arrow.clockwise") { store.resumeStoreGameOperation(game) }
                .buttonStyle(.borderedProminent)
        } else if game.provider == .steam {
            Button("Try Windows Installation Again", systemImage: "arrow.clockwise") {
                store.clearStoreGameOperation(for: game); showsInstallationOptions = true
            }
        } else if store.isInstalled(currentGame) {
            Button("Try Preparation Again", systemImage: "arrow.clockwise") {
                store.clearStoreGameOperation(for: game); store.prepareStoreGame(game)
            }
        } else {
            Button("Try \(preferredPlatformName) Installation Again", systemImage: "arrow.clockwise") {
                store.clearStoreGameOperation(for: game); showsInstallationOptions = true
            }
        }
    }

    private var playtime: String {
        let providerSeconds = TimeInterval(currentGame.playtimeMinutes * 60)
        let activeSeconds = store.activePlaySessionElapsed(for: currentGame) ?? 0
        let completedMeasuredSeconds = currentGame.completedPlaySessions.reduce(0) { $0 + $1.duration }
        let recordedActiveSeconds = activeSeconds >= GamePlaySession.minimumRecordedDuration ? activeSeconds : 0
        let totalSeconds = recordedActiveSeconds > 0
            ? max(providerSeconds, completedMeasuredSeconds) + recordedActiveSeconds
            : max(providerSeconds, currentGame.measuredPlaytime)
        guard totalSeconds > 0 else { return String(localized: .Library.notPlayed) }
        return formatDuration(totalSeconds)
    }

    private var lastPlayedValue: String {
        if store.activePlaySessionStart(for: currentGame) != nil { return String(localized: .Library.playingNow) }
        return currentGame.lastPlayed?.formatted(date: .abbreviated, time: .omitted) ?? String(localized: .Library.never)
    }

    private var activitySection: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            activityDashboard(at: context.date)
        }
    }

    private func activityDashboard(at date: Date) -> some View {
        let sessions = activitySessions
        let statistics = GameActivityStatistics(sessions: sessions, now: date, heatmapDayCount: max(84, activityDayCount))
        let columns = activityWidth >= 900 ? 5 : (activityWidth >= 560 ? 3 : (activityWidth >= 350 ? 2 : 1))
        return VStack(alignment: .leading, spacing: BorealSpacing.section) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .topLeading), count: columns), alignment: .leading, spacing: 18) {
                BorealStat(title: .Library.totalPlaytime, value: formatDuration(sessions.reduce(0) { $0 + $1.duration }))
                BorealStat(title: .Library.sessions, value: sessions.count.formatted())
                BorealStat(title: .Library.averageSession, value: formatDuration(statistics.averageSession))
                BorealStat(title: .Library.longestSession, value: formatDuration(statistics.longestSession))
                BorealStat(title: .Library.lastPlayed, value: lastPlayedValue, detail: currentGame.lastPlayed.map { $0.formatted(.relative(presentation: .named)) })
            }
            if activityWidth >= 760 {
                HStack(alignment: .top, spacing: 36) {
                    activityTrackingCard.frame(width: (activityWidth - 36) * 0.56)
                    activityWeekCard(statistics, at: date)
                }
            } else {
                activityTrackingCard
                activityWeekCard(statistics, at: date)
            }
            if activityWidth >= 900 {
                HStack(alignment: .top, spacing: 36) {
                    activityChart(statistics).frame(width: (activityWidth - 36) * 0.6)
                    activityHeatmap(statistics)
                }
            } else {
                activityChart(statistics)
                activityHeatmap(statistics)
            }
            activityHistory(sessions)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { activityWidth = $0 }
    }

    private var activityTrackingCard: some View {
        activityCard(.Library.trackedByBoreal, minimumHeight: 100) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    Text(.Library.activityTrackingDescription)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(.Library.learnMore) { showsActivityInfo = true }
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .popover(isPresented: $showsActivityInfo) {
                            Text(.Library.activityTrackingDetails)
                                .font(.callout).padding(20).frame(width: 320)
                        }
                }
                if currentGame.provider == .gog {
                    Divider().opacity(0.45)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(LocalizedStringResource(
                            "gogPlaytimeImportDescription",
                            defaultValue: "Imports GOG’s reported total playtime using an unofficial endpoint. Individual sessions are not imported, and Boreal does not send its playtime to GOG.",
                            table: "Library"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 10) {
                            Button {
                                Task { await importGOGPlaytime() }
                            } label: {
                                if importingGOGPlaytimeGameIDs.contains(currentGame.id) {
                                    ProgressView()
                                        .controlSize(.small)
                                        .frame(minWidth: 22)
                                } else {
                                    Label(
                                        LocalizedStringResource(
                                            "importGOGPlaytime",
                                            defaultValue: "Import playtime from GOG",
                                            table: "Library"
                                        ),
                                        systemImage: "arrow.down.circle"
                                    )
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(importingGOGPlaytimeGameIDs.contains(currentGame.id))

                            if importedGOGPlaytimeGameIDs.contains(currentGame.id) {
                                Label(
                                    LocalizedStringResource(
                                        "gogPlaytimeImported",
                                        defaultValue: "GOG account playtime imported",
                                        table: "Library"
                                    ),
                                    systemImage: "checkmark.circle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(.green)
                            }
                            if let error = gogPlaytimeImportErrors[currentGame.id] {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
        }
    }

    private func importGOGPlaytime() async {
        let requestedGame = currentGame
        guard requestedGame.provider == .gog,
              importingGOGPlaytimeGameIDs.insert(requestedGame.id).inserted else { return }
        importedGOGPlaytimeGameIDs.remove(requestedGame.id)
        gogPlaytimeImportErrors[requestedGame.id] = nil
        defer { importingGOGPlaytimeGameIDs.remove(requestedGame.id) }

        do {
            _ = try await store.importGOGPlaytime(for: requestedGame)
            importedGOGPlaytimeGameIDs.insert(requestedGame.id)
        } catch {
            gogPlaytimeImportErrors[requestedGame.id] = SecretRedactor.redact(error.localizedDescription)
        }
    }

    private func activityWeekCard(_ statistics: GameActivityStatistics, at date: Date) -> some View {
        activityCard(.Library.thisWeek, minimumHeight: 100) {
            HStack(alignment: .top) {
                if let week = Calendar.autoupdatingCurrent.dateInterval(of: .weekOfYear, for: date) {
                    Text("\(week.start.formatted(.dateTime.day().month())) – \(week.end.addingTimeInterval(-1).formatted(.dateTime.day().month().year()))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(formatDuration(statistics.thisWeek)).font(.headline).monospacedDigit()
                        if statistics.lastWeek > 0 {
                            let change = (statistics.thisWeek - statistics.lastWeek) / statistics.lastWeek
                            Text(change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always())))
                                .font(.caption).foregroundStyle(change >= 0 ? .green : .secondary)
                        }
                    }
                    HStack(spacing: 4) {
                        Text(.Library.lastWeek)
                        Text(formatDuration(statistics.lastWeek))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func activityChart(_ statistics: GameActivityStatistics) -> some View {
        let days = Array(statistics.days.suffix(activityDayCount))
        return activityCard(.Library.playtimeOverTime, minimumHeight: 180, showsPeriod: true) {
            Chart(days) { day in
                AreaMark(x: .value(.Library.date, day.date), y: .value(.Library.minutes, day.duration / 60))
                    .foregroundStyle(LinearGradient(colors: [Color.accentColor.opacity(0.25), Color.accentColor.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value(.Library.date, day.date), y: .value(.Library.minutes, day.duration / 60))
                    .foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 2))
                if activityDayCount == 7 {
                    PointMark(x: .value(.Library.date, day.date), y: .value(.Library.minutes, day.duration / 60))
                        .foregroundStyle(Color.accentColor).symbolSize(28)
                }
                if let selection = selectedActivityDate,
                   Calendar.autoupdatingCurrent.isDate(day.date, inSameDayAs: selection) {
                    RuleMark(x: .value(.Library.selectedDate, day.date))
                        .foregroundStyle(.secondary.opacity(0.4))
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(formatDuration(day.duration)).fontWeight(.semibold)
                                Text(day.date.formatted(date: .abbreviated, time: .omitted))
                            }
                            .font(.caption).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                        }
                }
            }
            .chartXSelection(value: $selectedActivityDate)
            .chartYScale(domain: 0...max(1, (days.map(\.duration).max() ?? 0) / 60 * 1.12))
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            if let plotFrame = proxy.plotFrame {
                                // Chart coordinates are relative to the plot, not the full card.
                                selectedActivityDate = proxy.value(atX: location.x - geometry[plotFrame].minX, as: Date.self)
                            }
                        case .ended: selectedActivityDate = nil
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                    AxisValueLabel { if let minutes = value.as(Double.self) { Text("\(minutes.formatted(.number.precision(.fractionLength(0)))) \(String(localized: .Library.minutesShort))") } }
                }
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 7)) }
            .frame(height: 126)
            .onChange(of: activityDayCount) { selectedActivityDate = nil }
        }
    }

    private func activityHeatmap(_ statistics: GameActivityStatistics) -> some View {
        let days = Array(statistics.days.suffix(84))
        let maximum = days.map(\.duration).max() ?? 0
        return activityCard(.Library.activityHeatmap, minimumHeight: 180) {
            HStack(alignment: .center, spacing: 16) {
                VStack(spacing: 8) {
                    HStack {
                        Text(days.first?.date.formatted(.dateTime.month(.abbreviated)) ?? "")
                        Spacer()
                        Text(days[days.count / 2].date.formatted(.dateTime.month(.abbreviated)))
                        Spacer()
                        Text(days.last?.date.formatted(.dateTime.month(.abbreviated)) ?? "")
                    }.font(.caption2).foregroundStyle(.secondary)
                    // Twelve columns represent consecutive weeks, read top to bottom.
                    HStack(spacing: 3) {
                        ForEach(0..<12, id: \.self) { week in
                            VStack(spacing: 3) {
                                ForEach(0..<7, id: \.self) { weekday in
                                    let day = days[week * 7 + weekday]
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(heatmapColor(for: day.duration, maximum: maximum))
                                        .frame(maxWidth: .infinity).frame(height: 12)
                                        .help("\(day.date.formatted(date: .abbreviated, time: .omitted)): \(formatDuration(day.duration))")
                                        .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted))
                                        .accessibilityValue(formatDuration(day.duration))
                                }
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    ForEach([4, 2, 1, 0], id: \.self) { level in
                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 2).fill(heatmapColor(for: Double(level), maximum: 4)).frame(width: 10, height: 10)
                            activityLevelLabel(level)
                        }
                    }
                }.font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            .frame(height: 126)
        }
    }

    @ViewBuilder
    private func activityLevelLabel(_ level: Int) -> some View {
        switch level {
        case 0: Text(.Library.noActivity)
        case 1: Text(.Library.littleActivity)
        case 2: Text(.Library.someActivity)
        case 4: Text(.Library.moreActivity)
        default: EmptyView()
        }
    }

    private func activityHistory(_ sessions: [GamePlaySession]) -> some View {
        let sortedSessions = sessions.sorted { $0.startedAt > $1.startedAt }
        let visibleSessions = showsAllActivitySessions ? sortedSessions : Array(sortedSessions.prefix(5))

        return activityCard(.Library.sessionHistory, sessionCount: sessions.count) {
            if sessions.isEmpty {
                Text(.Library.noSessionsDescription)
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 18)
            } else {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                        GridRow {
                            Text(.Library.date).frame(maxWidth: .infinity, alignment: .leading)
                            Text(.Library.startTime).frame(maxWidth: .infinity, alignment: .leading)
                            Text(.Library.endTime).frame(maxWidth: .infinity, alignment: .leading)
                            Text(.Library.duration).frame(maxWidth: .infinity, alignment: .leading)
                            Text(.Library.status).frame(maxWidth: .infinity, alignment: .leading)
                        }.font(.caption2).foregroundStyle(.secondary)
                        ForEach(visibleSessions) { session in
                            Divider().gridCellUnsizedAxes(.horizontal)
                            GridRow {
                                HStack(spacing: 9) {
                                    Circle().fill(session.isActive ? Color.accentColor : Color.green).frame(width: 7, height: 7)
                                    Text(session.startedAt.formatted(date: .abbreviated, time: .omitted))
                                }
                                Text(session.startedAt.formatted(date: .omitted, time: .shortened))
                                Text(session.endedAt?.formatted(date: .omitted, time: .shortened) ?? "—")
                                Text(formatDuration(session.duration)).monospacedDigit()
                                Text(session.isActive ? .Library.playingNow : .Library.completed)
                            }.font(.callout)
                        }
                    }.frame(width: max(560, activityWidth - 28), alignment: .leading)
                }
                .scrollIndicators(.automatic)

                if sessions.count > 5 {
                    HStack {
                        Spacer()
                        Button(
                            showsAllActivitySessions ? .Library.showRecentSessions : .Library.showAllSessions,
                            systemImage: showsAllActivitySessions ? "chevron.up" : "chevron.down"
                        ) {
                            withAnimation(motion.stateChange) {
                                showsAllActivitySessions.toggle()
                            }
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func activityCard<Content: View>(
        _ title: LocalizedStringResource, minimumHeight: CGFloat = 0,
        showsPeriod: Bool = false, sessionCount: Int? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if showsPeriod {
                    Picker(.Library.period, selection: $activityDayCount) {
                        ForEach([7, 30, 90, 365], id: \.self) { days in
                            Text(days == 365 ? "1Y" : "\(days)D")
                                .accessibilityLabel(days == 365 ? "1 year" : "\(days) days")
                                .tag(days)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if let sessionCount {
                    HStack(spacing: 4) {
                        Text("\(sessionCount)")
                        Text(.Library.sessions)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 30)
            content()
        }
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .topLeading)
    }

    private var activitySessions: [GamePlaySession] {
        var sessions = currentGame.completedPlaySessions
        if var active = currentGame.activePlaySession,
           let elapsed = store.activePlaySessionElapsed(for: currentGame) {
            active.measuredDurationSeconds = elapsed
            if active.meetsRecordingMinimum { sessions.append(active) }
        }
        return sessions
    }

    private func heatmapColor(for duration: TimeInterval, maximum: TimeInterval) -> Color {
        guard duration > 0, maximum > 0 else { return .secondary.opacity(0.12) }
        let level = min(1, max(0.2, duration / maximum))
        return Color.accentColor.opacity(0.25 + level * 0.75)
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let hoursUnit = String(localized: .Library.hoursShort)
        let minutesUnit = String(localized: .Library.minutesShort)
        if hours > 0 { return String(format: "%d %@ %02d %@", hours, hoursUnit, minutes, minutesUnit) }
        if minutes > 0 { return "\(minutes) \(minutesUnit)" }
        return "\(seconds) \(String(localized: .Library.secondsShort))"
    }

    private var formattedDownloadSize: String {
        guard let bytes = currentGame.sizeEstimate?.downloadBytes, bytes > 0 else { return String(localized: .Library.notProvided) }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var requiredStorageTitle: LocalizedStringResource {
        store.installedSize(for: currentGame).map { $0 > 0 } == true ? .Library.onDisk : .Library.requiredSpace
    }

    private var formattedRequiredStorage: String {
        if let bytes = store.installedSize(for: currentGame), bytes > 0 {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        guard let estimate = currentGame.sizeEstimate,
              let bytes = estimate.installedBytes, bytes > 0 else { return String(localized: .Library.notProvided) }
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return estimate.source.isExactManifest ? formatted : "≈ \(formatted)"
    }

    private var installationLocation: String {
        guard let path = store.installedLocation(for: currentGame)?.path else { return "Not installed" }
        return URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
    }

    private var storeOperation: StoreGameOperationState? {
        store.storeGameOperation(for: game)
    }

    private func operationProgress(_ progress: StoreGameOperationProgress) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(progress.phase.title) \(game.name)")
                        .font(.headline)
                        .lineLimit(1)
                    Text(progress.phase.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let fraction = progress.clampedFraction {
                    BorealPercentText(fraction: fraction)
                        .font(.title3.bold())
                }
            }
            if let fraction = progress.clampedFraction {
                ProgressView(value: fraction)
                    .progressViewStyle(BorealDownloadProgressStyle(isActive: storeOperation?.isCancellable == true))
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }

            if !progressSummary(progress).isEmpty {
                Text(progressSummary(progress))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if case .paused(_, let reason) = storeOperation {
                Label(reason, systemImage: "pause.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if progress.rawDetail != nil || storeOperation?.isCancellable == true || storeOperation?.isResumable == true {
                HStack(alignment: .firstTextBaseline) {
                    if let rawDetail = progress.rawDetail {
                        DisclosureGroup("Details", isExpanded: $showsProgressDetails) {
                            Text(rawDetail)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 7)
                        }
                        .font(.callout)
                    }
                    Spacer()
                    if storeOperation?.isCancellable == true {
                        Button("Pause") {
                            store.cancelStoreGameOperation(game)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Pause and keep downloaded files")
                    } else if storeOperation?.isResumable == true {
                        Button("Remove from Queue", role: .destructive) {
                            store.clearStoreGameOperation(for: game)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        Button("Resume") {
                            store.resumeStoreGameOperation(game)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(18)
        .frame(minHeight: 124, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(progress.phase.title) \(game.name), \(progress.phase.detail)")
    }

    private func progressSummary(_ progress: StoreGameOperationProgress) -> String {
        var values: [String] = []
        if let transferredBytes = progress.transferredBytes,
           let totalBytes = progress.totalBytes {
            values.append("\(StoreGameOperationProgress.byteCountString(transferredBytes)) of \(StoreGameOperationProgress.byteCountString(totalBytes))")
            values.append("\(StoreGameOperationProgress.byteCountString(max(0, totalBytes - transferredBytes))) left")
        } else if let transferred = progress.transferred, let total = progress.total {
            values.append("\(transferred) of \(total)")
        } else if let total = progress.total {
            values.append("Total: \(total)")
        }
        if let rate = progress.transferRate { values.append(rate) }
        if let remaining = progress.estimatedTimeRemaining {
            values.append("About \(remaining) remaining")
        } else if let remainingBytes = progress.remainingBytes,
                  remainingBytes > 0,
                  let speed = progress.networkBytesPerSecond,
                  speed > 0 {
            let seconds = max(1, Int((Double(remainingBytes) / speed).rounded()))
            let eta = seconds >= 3_600
                ? "\(seconds / 3_600)h \((seconds % 3_600) / 60)m"
                : seconds >= 60 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds)s"
            values.append("About \(eta) remaining")
        }
        return values.joined(separator: "  •  ")
    }

    @ViewBuilder private func mediaSection(width: CGFloat) -> some View {
        let screenshots = currentGame.screenshotURLs ?? []
        let videos = currentGame.videos ?? []
        let galleryURLs = screenshots.compactMap(URL.init(string:))
        let mediaItems = galleryURLs.map(StoreMediaItem.screenshot) + videos.map(StoreMediaItem.video)
        let visibleCount: CGFloat = width >= 1150 ? 5 : (width >= 850 ? 4 : (width >= 620 ? 3 : 2))
        let thumbnailWidth = max(156, (width - 28 - (visibleCount - 1) * 10) / visibleCount)
        if !mediaItems.isEmpty {
            detailCard(.Library.mediaTitle, actionTitle: .Library.viewAllMedia, action: {
                selectedMedia = StoreMediaSelection(items: mediaItems, initialIndex: 0)
            }) {
                ScrollView(.horizontal) {
                    // The padding keeps a raised picture inside the scroll view.
                    LazyHStack(spacing: 10) {
                        ForEach(Array(mediaItems.enumerated()), id: \.element.id) { index, item in
                            Button {
                                selectedMedia = StoreMediaSelection(items: mediaItems, initialIndex: index)
                            } label: {
                                mediaThumbnail(item, width: thumbnailWidth)
                            }
                            .buttonStyle(.plain)
                            .borealHoverLift()
                            .help(item.isVideo ? item.accessibilityTitle : "Open screenshot \(index + 1)")
                            .accessibilityLabel(item.isVideo ? item.accessibilityTitle : "Open screenshot \(index + 1) of \(mediaItems.count)")
                        }
                    }
                    .padding(6)
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .contentMargins(.horizontal, -6, for: .scrollContent)
                .scrollIndicators(.automatic)
            }
        }
    }

    private func mediaThumbnail(_ item: StoreMediaItem, width: CGFloat) -> some View {
        StoreMediaThumbnail(item: item, width: width)
    }

    private var detailsSidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            let installationState = store.installation(for: currentGame)?.state
            let installationIsReady = installationState == .installed
            if currentGame.provider == .gog {
                gogContentSystemSection
            }
            if store.installedLocation(for: currentGame) != nil || store.installedSize(for: currentGame) != nil || currentGame.sizeEstimate != nil {
                railCard(.Library.installationTitle) {
                    Label {
                        Text(installationState == .volumeUnavailable
                            ? "Volume unavailable"
                            : (installationIsReady ? String(localized: .Library.installed) : String(localized: .Library.notInstalled)))
                    } icon: {
                        Image(systemName: installationState == .volumeUnavailable
                            ? "externaldrive.badge.xmark"
                            : (installationIsReady ? "checkmark.circle.fill" : "arrow.down.circle"))
                    }
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(installationState == .volumeUnavailable ? Color.orange : (installationIsReady ? Color.green : Color.secondary))
                    Divider()
                    metric(requiredStorageTitle, value: formattedRequiredStorage)
                    if let environment = linkedEnvironment {
                        metric(.Library.prefix, value: store.formattedBytes(environment.storageBytes))
                    }
                    if store.installedLocation(for: currentGame) != nil {
                        Divider()
                        VStack(alignment: .leading, spacing: 5) {
                            Text(.Library.location).font(.caption).foregroundStyle(.secondary)
                            Text(installationLocation).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                                .help(store.installedLocation(for: currentGame)?.path ?? installationLocation)
                        }
                    }
                    if currentGame.sizeEstimate?.downloadBytes != nil {
                        metric(.Library.download, value: formattedDownloadSize)
                    }
                    if store.installedLocation(for: currentGame) != nil {
                        Button(.Library.manageFiles, systemImage: "arrow.right") { selectedTab = .files }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                }
            }
            if let environment = linkedEnvironment {
                railCard(.Library.environmentTitle) {
                    metric(.Library.runtime, value: environment.runtime)
                    metric(.Library.graphics, value: environment.graphics)
                    metric(.Library.windowsVersion, value: environment.windowsVersion)
                    metric(.Library.architecture, value: environment.architecture)
                    if let application = linkedApplication {
                        metric(.Library.components, value: componentStatus(for: environment, application: application))
                        Button(.Library.configure, systemImage: "arrow.right") { compatibilityApplication = application }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                }
            }
            if let application = linkedApplication,
               !application.isInstallerOnly,
               store.compatibilityProfile(for: application).temporalUpscaling.optiScaler.frameGenerationEnabled
            {
                FrameGenerationStatusView(
                    applicationID: application.id
                )
            }
            railCard(.Library.actionsTitle) {
                if store.installedLocation(for: currentGame) != nil {
                    Button(.Library.openGameFolder, systemImage: "folder") { showGameFiles() }
                        .buttonStyle(BorealRailActionButtonStyle())
                }
                if !store.isInstalled(currentGame) && linkedApplication == nil {
                    Button(.Library.locateInstalledGame, systemImage: "folder.badge.plus") { locateInstalledGame() }
                        .buttonStyle(BorealRailActionButtonStyle())
                }
                if currentGame.provider == .steam {
                    Button(.Library.viewSteamStorePage, systemImage: "arrow.up.right.square") { openStorePage() }
                        .buttonStyle(BorealRailActionButtonStyle())
                }
                if store.isInstalled(currentGame), store.supportsStoreGameUpdate(currentGame) {
                    Button(.Library.checkForUpdates, systemImage: "arrow.triangle.2.circlepath") {
                        store.updateStoreGame(currentGame)
                    }
                    .buttonStyle(BorealRailActionButtonStyle())
                    .disabled(storeOperation != nil || !currentGame.resolvedEntitlementState.isUsable)
                }
                if store.isInstalled(currentGame), store.supportsStoreGameVerification(currentGame) {
                    Button(.Library.verifyGameFiles, systemImage: "checkmark.shield") {
                        store.verifyStoreGame(currentGame)
                    }
                    .buttonStyle(BorealRailActionButtonStyle())
                    .disabled(storeOperation != nil || !currentGame.resolvedEntitlementState.isUsable)
                }
                if store.isInstalled(currentGame) || linkedApplication != nil {
                    Divider()
                    Button(.Library.uninstall, systemImage: "trash", role: .destructive) {
                        showsUninstallConfirmation = true
                    }
                    .buttonStyle(BorealRailActionButtonStyle())
                }
            }
        }
    }

    private func componentStatus(for environment: WindowsEnvironment, application: WindowsApplication) -> LocalizedStringResource {
        let required = store.dependencyStatuses(for: environment.id, application: application)
            .filter { $0.recommendation == .required }
        if required.isEmpty { return .Library.noneRequired }
        return required.allSatisfy { $0.state.satisfiesDependency } ? .Library.ready : .Library.requiresAttention
    }

    private var installationFilesSection: some View {
        detailCard(.Library.installationTitle) {
            if let path = store.installedLocation(for: currentGame)?.path {
                metric(.Library.location, value: path)
                Button(.Library.openInstallationFolder, systemImage: "folder") { showGameFiles() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
            if let application = linkedApplication {
                metric(.Library.executable, value: URL(fileURLWithPath: application.executablePath).lastPathComponent)
            }
            diskStorageCard
        }
    }

    private var diskStorageCard: some View {
        let report = store.gameDiskReport(for: currentGame)
        return detailCard(.Library.diskUsageTitle) {
            ForEach(GameDiskStorageCategory.allCases, id: \.self) { category in
                let item = report?.item(category)
                metric(diskStorageTitle(category), value: item?.bytes.map(store.formattedBytes) ?? String(localized: .Library.unavailable))
            }
            Divider()
            Text(.Library.shaderCache).font(.subheadline.weight(.semibold))
            HStack {
                Text(.Library.cacheWarning)
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(.Library.clear) { diskStorageCategory = .shaders; showsDiskStorageConfirmation = true }
                    .disabled(report?.item(.shaders)?.bytes == nil)
                Button(.Library.rebuild) { store.rebuildShaderCache(for: currentGame) }
                    .disabled(report?.item(.shaders)?.bytes == nil)
            }
            .buttonStyle(.bordered)
            HStack {
                clearButton(.downloads, title: .Library.removeDownloads, report: report)
                clearButton(.snapshots, title: .Library.deleteOldSnapshots, report: report)
            }
        }
    }

    private func clearButton(_ category: GameDiskStorageCategory, title: LocalizedStringResource, report: GameDiskStorageReport?) -> some View {
        Button(title) { diskStorageCategory = category; showsDiskStorageConfirmation = true }
            .disabled(report?.item(category)?.bytes == nil)
    }

    private func diskStorageTitle(_ category: GameDiskStorageCategory) -> LocalizedStringResource {
        switch category {
        case .gameFiles: .Library.gameFiles
        case .prefix: .Library.prefix
        case .shaders: .Library.shaders
        case .downloads: .Library.download
        case .snapshots: .Library.snapshots
        }
    }

    /// A titled block on the page background.
    private func detailCard<Content: View>(_ title: LocalizedStringResource, actionTitle: LocalizedStringResource? = nil, action: @escaping () -> Void = {}, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            BorealSectionHeader(title) {
                if let actionTitle {
                    Button(actionTitle, action: action).buttonStyle(.link)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The same block in the side column, on its own surface.
    private func railCard<Content: View>(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
    }

    private var linkedApplication: WindowsApplication? {
        customApplicationID.flatMap { store.application(id: $0) } ?? store.linkedApplication(for: game)
    }

    private var diskReportTaskID: String {
        "disk-\(game.id.uuidString)-\(store.installedLocation(for: currentGame)?.path ?? "uninstalled")"
    }

    private var linkedEnvironment: WindowsEnvironment? {
        guard let application = linkedApplication else { return nil }
        return store.environment(id: application.environmentID)
    }

    private var preferredPlatformName: String {
        store.preferredStoreInstallationPlatform(for: currentGame) == .nativeMacOS ? "macOS" : "Windows"
    }

    private var installButtonTitle: LocalizedStringResource {
        store.preferredStoreInstallationPlatform(for: currentGame) == .nativeMacOS
            ? .Library.installNativeMacVersion
            : .Library.installWindowsVersion
    }

    private var compatibilitySection: some View {
        VStack(alignment: .leading, spacing: 13) {
            BorealSectionHeader(.Library.macCompatibility)
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: compatibilityRating.symbol)
                    .font(.title2)
                    .foregroundStyle(compatibilityRating.tone.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(compatibilityRating.localizedTitle)
                        .font(.title3.weight(.semibold))
                    Text("Game compatibility")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Label(localReadinessTitle, systemImage: localReadinessSymbol)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(localReadinessTint)
                    Text("Local configuration")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Divider().opacity(0.45)
            HStack(spacing: 18) {
                Label(communityReportSummary, systemImage: "person.2.fill")
                if let score = currentGame.compatibility?.scoreText {
                    Label("ProtonDB \(score)", systemImage: "star.fill")
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            if let profile = currentGame.compatibility {
                Text(compatibilitySummary(profile))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let discoveryGame, !discoveryGame.availableRatings.isEmpty {
                Text("Assessment based on available AppleGamingWiki community methods.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(.Library.noCompatibilityResult)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var launchPlanSection: some View {
        let application = linkedApplication!
        let profile = application.resolvedCompatibilityProfile
        let resolution = store.lastCompatibilityResolutions[application.id]
        let backend = resolution?.recommendedGraphicsStack.backend ?? profile.graphicsBackend
        let prefix = resolution?.recommendedPrefixMode ?? profile.prefixMode ?? .wow64
        return detailCard("Launch plan", actionTitle: "Configure", action: { compatibilityApplication = application }) {
            HStack {
                Text("The configuration Boreal will use when starting this game.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Label(localReadinessTitle, systemImage: localReadinessSymbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(localReadinessTint)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), alignment: .leading)], alignment: .leading, spacing: 14) {
                launchPlanItem("Graphics", value: backend.displayName, source: recommendationSourceLabel(resolution?.recommendedGraphicsStack.source ?? (profile.graphicsBackend == .automatic ? .runtimeCapabilities : .userProfile)), symbol: "display")
                launchPlanGameAPIItem(application: application, profile: profile, detectedAPI: resolution?.detectedDirectX.api)
                launchPlanItem("Runtime", value: linkedEnvironment?.runtime ?? String(localized: "Not configured"), source: resolution?.runtimeRecommendation.runtimeID == nil ? String(localized: "Current environment") : String(localized: "Selected automatically"), symbol: "shippingbox")
                launchPlanItem("Windows", value: (resolution?.recommendedWindowsVersion ?? profile.windowsVersion).displayName, source: String(localized: "Current profile"), symbol: "window.ceiling")
                launchPlanItem("Prefix", value: prefix.displayName, source: profile.prefixMode == nil ? String(localized: "Automatic") : String(localized: "Manual override"), symbol: "externaldrive")
                launchPlanItem("Mode", value: profile.overlayCompatibleFullscreen ? String(localized: "Virtual desktop") : String(localized: "Direct launch"), source: profile.overlayCompatibleFullscreen ? String(localized: "Overlay compatible") : String(localized: "Manual override"), symbol: "rectangle.on.rectangle")
                launchPlanItem("Boreal overlay", value: profile.overlayCompatibleFullscreen ? String(localized: "Enabled") : String(localized: "Unavailable in direct mode"), source: profile.overlayCompatibleFullscreen ? String(localized: "Active") : String(localized: "Disabled"), symbol: "rectangle.inset.filled")
                launchPlanItem("Upscaling", value: profile.temporalUpscaling.mode == .disabled ? String(localized: "Disabled") : profile.temporalUpscaling.mode.displayName, source: profile.temporalUpscaling.mode == .disabled ? String(localized: "No active path") : String(localized: "Configured"), symbol: "arrow.up.left.and.arrow.down.right")
            }
        }
    }

    private var requiredActionsSection: some View {
        let environmentID = linkedEnvironment!.id
        let statuses = store.dependencyStatuses(for: environmentID, application: linkedApplication)
        let actions = statuses.filter { $0.recommendation == .required && !$0.state.satisfiesDependency }
        return detailCard("Required actions") {
            if actions.isEmpty {
                Label("No action is required before launch.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                ForEach(actions) { status in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: dependencySymbol(status.state)).foregroundStyle(dependencyColor(status.state))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(status.dependency.displayName).font(.callout.weight(.semibold))
                            Text(status.detail ?? String(localized: "Required by this game"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if status.state == .installing { ProgressView().controlSize(.small) }
                        else {
                            Button((status.state == .failed || status.state == .partial || status.state == .broken) ? .Library.retry : .Library.install) {
                                store.installDependency(status.dependency, for: environmentID)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var knownIssuesSection: some View {
        if let application = linkedApplication {
            let resolution = store.lastCompatibilityResolutions[application.id]
            let warnings = resolution?.warnings ?? []
            detailCard("Known issues") {
                if resolution == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Analyzing local compatibility…").foregroundStyle(.secondary)
                    }
                } else if warnings.isEmpty {
                    Label("No significant local compatibility issues detected.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    ForEach(warnings) { warning in
                        compatibilityExplanation(warning.title, detail: warning.detail, symbol: "exclamationmark.triangle.fill", tint: .orange)
                    }
                }
            }
        }
    }

    @ViewBuilder private var configurationReasonsSection: some View {
        if let application = linkedApplication, let resolution = store.lastCompatibilityResolutions[application.id] {
            detailCard("Why this configuration?") {
                if let api = resolution.detectedDirectX.api {
                    compatibilityExplanation("The game uses \(api.displayName).", detail: resolution.detectedDirectX.evidence.first?.detail, symbol: "checkmark.circle.fill", tint: .green)
                }
                compatibilityExplanation("Boreal selected \(resolution.recommendedGraphicsStack.backend.displayName).", detail: resolution.recommendedGraphicsStack.reason, symbol: "checkmark.circle.fill", tint: .green)
                compatibilityExplanation("Prefix: \(resolution.recommendedPrefixMode.displayName).", detail: "Matched to the executable architecture and installed runtime capabilities.", symbol: "checkmark.circle.fill", tint: .green)
                compatibilityExplanation("Runtime selected for this launch plan.", detail: resolution.runtimeRecommendation.reason, symbol: "checkmark.circle.fill", tint: .green)
            }
        }
    }

    private func launchPlanItem(_ title: LocalizedStringResource, value: String, source: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.callout.weight(.semibold)).lineLimit(2)
                Text(source).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func launchPlanGameAPIItem(
        application: WindowsApplication,
        profile: WineCompatibilityProfile,
        detectedAPI: GraphicsAPI?
    ) -> some View {
        let gameProfile = GameGraphicsProfiles.profile(for: application)
        let enforcedAPI = gameProfile?.enforcedAPI.flatMap { $0 == .automatic ? nil : $0 }
        let userAPI = profile.graphicsAPI.flatMap { $0 == .automatic ? nil : $0 }
        let selectedAPI = userAPI ?? enforcedAPI
        let profileAPI: GraphicsAPI? = if let defaultAPI = gameProfile?.defaultAPI,
                                          defaultAPI != .automatic {
            defaultAPI
        } else {
            nil
        }
        let effectiveAPI = selectedAPI ?? detectedAPI ?? profileAPI
        let source: String = if userAPI != nil {
            String(localized: "Renderer target")
        } else if enforcedAPI != nil {
            String(localized: "Game profile")
        } else if detectedAPI != nil {
            String(localized: "Detected in game")
        } else if profileAPI != nil {
            String(localized: "Game profile")
        } else {
            String(localized: "Automatic")
        }
        let apiOptions = GraphicsAPI.allCases.filter { $0 != .automatic }
        Menu {
            Button {
                selectGameAPI(.automatic, for: application)
            } label: {
                if userAPI == nil { Label("Automatic", systemImage: "checkmark") }
                else { Text("Automatic") }
            }
            Divider()
            ForEach(apiOptions) { api in
                Button {
                    selectGameAPI(api, for: application)
                } label: {
                    if userAPI == api { Label(api.displayName, systemImage: "checkmark") }
                    else { Text(api.displayName) }
                }
            }
        }
        label: {
            launchPlanGameAPILabel(value: effectiveAPI?.displayName ?? String(localized: "Not detected"), source: source)
        }
        .menuStyle(.borderlessButton)
        .disabled(application.status == .running || application.status.isBusy)
    }

    private func launchPlanGameAPILabel(value: String, source: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "square.3.layers.3d").foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text("Game API").font(.caption).foregroundStyle(.secondary)
                Text(value).font(.callout.weight(.semibold)).lineLimit(2)
                Text(source).font(.caption).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func selectGameAPI(_ api: GraphicsAPI, for application: WindowsApplication) {
        var profile = store.compatibilityProfile(for: application)
        profile.graphicsAPI = api
        store.updateCompatibilityProfile(for: application.id, profile: profile)
    }

    private func compatibilityExplanation(_ title: String, detail: String?, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private var localReadinessTitle: String {
        guard linkedEnvironment != nil, let application = linkedApplication else { return String(localized: "Not configured") }
        if hasMissingRequiredDependencies { return String(localized: "Needs attention") }
        switch application.status {
        case .ready, .running: return String(localized: "Ready to launch")
        case .preparing, .starting, .installing: return String(localized: "Preparing")
        case .needsAttention: return String(localized: "Needs attention")
        case .unavailable: return String(localized: "Unavailable")
        }
    }

    private var localReadinessSymbol: String {
        guard let application = linkedApplication else { return "circle.dashed" }
        if hasMissingRequiredDependencies { return "exclamationmark.triangle.fill" }
        switch application.status {
        case .ready, .running: return "checkmark.circle.fill"
        case .preparing, .starting, .installing: return "arrow.triangle.2.circlepath"
        case .needsAttention: return "exclamationmark.triangle.fill"
        case .unavailable: return "xmark.octagon.fill"
        }
    }

    private var localReadinessTint: Color {
        guard let application = linkedApplication else { return .secondary }
        if hasMissingRequiredDependencies { return .orange }
        switch application.status {
        case .ready, .running: return .green
        case .preparing, .starting, .installing: return .accentColor
        case .needsAttention: return .orange
        case .unavailable: return .red
        }
    }

    private var hasMissingRequiredDependencies: Bool {
        guard let environment = linkedEnvironment else { return false }
        return store.dependencyStatuses(for: environment.id, application: linkedApplication)
            .contains { $0.recommendation == .required && !$0.state.satisfiesDependency }
    }

    private var communityReportSummary: String {
        if let profile = currentGame.compatibility { return "\(profile.reportCount.formatted()) \(String(localized: .Compatibility.reports))" }
        if let discoveryGame { return "\(discoveryGame.availableRatings.count) \(String(localized: .Compatibility.methods))" }
        return String(localized: "No community reports")
    }

    private func recommendationSourceLabel(_ source: CompatibilityRecommendationSource) -> String {
        switch source {
        case .executableImports, .relatedGameFiles: String(localized: "Detected in game")
        case .gameProfile: String(localized: "Recommended by Boreal")
        case .storeMetadata: String(localized: "Store metadata")
        case .userProfile: String(localized: "Manual override")
        case .runtimeCapabilities: String(localized: "Selected automatically")
        case .fallback: String(localized: "Fallback")
        }
    }

    private func compatibilitySummary(_ profile: CommunityCompatibility) -> String {
        var parts = [String(localized: profile.tier.localizedTitle)]
        if profile.reportCount > 0 { parts.append("\(profile.reportCount.formatted()) \(String(localized: .Compatibility.reports))") }
        if let confidence = profile.confidence {
            parts.append("\(localizedConfidence(confidence)) \(String(localized: .Compatibility.confidence))")
        }
        if let trending = profile.trendingTier, trending != profile.tier { parts.append("\(String(localized: .Compatibility.trending)): \(String(localized: trending.localizedTitle))") }
        if let date = profile.sourceUpdatedAt, profile.score != nil {
            parts.append("\(String(localized: .Compatibility.updated)) \(date.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: " · ")
    }

    private func localizedConfidence(_ confidence: String) -> String {
        switch confidence.lowercased() {
        case "high", "strong", "good": String(localized: .Compatibility.highConfidence)
        case "medium", "moderate": String(localized: .Compatibility.mediumConfidence)
        case "low", "weak", "inadequate": String(localized: .Compatibility.lowConfidence)
        default: confidence.capitalized
        }
    }

    private func metric(_ title: LocalizedStringResource, value: String) -> some View {
        metricRow(title, value: Text(value))
    }

    private func metric(_ title: LocalizedStringResource, value: LocalizedStringResource) -> some View {
        metricRow(title, value: Text(value))
    }

    private func metricRow(_ title: LocalizedStringResource, value: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            value
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func showGameFiles() {
        guard let installPath = store.installedLocation(for: currentGame)?.path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: installPath)])
    }

    private func chooseCustomCover() {
        let source: (data: Data, crop: ArtworkCrop)? = {
            if let originalPath = currentGame.customArtworkOriginalPath,
               let data = try? Data(contentsOf: URL(fileURLWithPath: originalPath)),
               NSImage(data: data) != nil {
                return (data, currentGame.customArtworkCrop ?? .centered)
            }
            if let processedPath = currentGame.customArtworkPath,
               let data = try? Data(contentsOf: URL(fileURLWithPath: processedPath)),
               NSImage(data: data) != nil {
                return (data, .centered)
            }
            return nil
        }()
        if let source {
            coverEditorState = StoreGameCoverEditorState(
                gameID: currentGame.id,
                sourceData: source.data,
                crop: source.crop
            )
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Change Cover"
        panel.message = "Select an image to crop for this game's cover."
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return }
        coverEditorState = StoreGameCoverEditorState(gameID: currentGame.id, sourceData: data, crop: .centered)
    }

    private func openSteam() {
        let action = store.isInstalled(currentGame) ? "rungameid" : (store.usesSteamOnM1Wine || currentGame.supportsNativeMacOS == true ? "install" : "store")
        if !store.usesSteamOnM1Wine, action == "rungameid", store.installedPlatform(for: currentGame) == .nativeMacOS, let path = store.installedLocation(for: currentGame)?.path {
            GameOverlayController.shared.expectNativeGame(
                name: currentGame.name,
                installationURL: URL(fileURLWithPath: path, isDirectory: true),
                artworkURL: currentGame.portraitImageURL ?? currentGame.headerImageURL,
                storeURL: currentGame.discordStorePageURL
            )
        }
        if let url = URL(string: "steam://\(action)/\(game.externalID)") {
            store.openSteam(url, launchArguments: linkedApplication?.resolvedCompatibilityProfile.parsedLaunchArguments ?? [])
        }
    }

    private func openNativeInstallation() {
        guard let path = store.installedLocation(for: currentGame)?.path else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        if let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let candidate as URL in enumerator {
                if candidate.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                    GameOverlayController.shared.expectNativeGame(name: currentGame.name, installationURL: candidate, artworkURL: currentGame.portraitImageURL ?? currentGame.headerImageURL, storeURL: currentGame.discordStorePageURL)
                    NSWorkspace.shared.open(candidate)
                    return
                }
            }
        }
        NSWorkspace.shared.open(root)
    }

    private func locateInstalledGame() {
        let panel = NSOpenPanel()
        panel.title = "Locate \(game.name)"
        panel.message = store.preferredStoreInstallationPlatform(for: currentGame) == .nativeMacOS
            ? "Choose the installed macOS .app or the main Windows .exe file."
            : "Choose the installed game’s main Windows .exe file."
        panel.prompt = "Add to Boreal"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types = [UTType(filenameExtension: "exe") ?? .data]
        if store.preferredStoreInstallationPlatform(for: currentGame) == .nativeMacOS { types.append(.applicationBundle) }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.registerExistingGame(game, at: url)
    }

    private func selectWindowsInstaller(for application: WindowsApplication) {
        let panel = NSOpenPanel()
        panel.title = "Install Patch or DLC for \(application.name)"
        panel.message = "Choose a Windows installer to run inside \(application.name)’s existing environment."
        panel.prompt = "Run Installer"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "exe") ?? .data,
            UTType(filenameExtension: "msi") ?? .data,
        ]
        guard panel.runModal() == .OK, let installer = panel.url else { return }
        store.runWindowsInstaller(installer, for: application.id)
    }

    private func selectMainExecutable(for application: WindowsApplication) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Change Main Executable")
        panel.message = String(localized: "Choose the Windows executable Boreal should start with the main Play action.")
        panel.prompt = String(localized: "Use as Main")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe") ?? .data]
        panel.directoryURL = URL(fileURLWithPath: application.executablePath).deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
        store.setPrimaryExecutable(url, for: application.id)
    }

    private func selectDLSSUnlockerArchive(for application: WindowsApplication) {
        let panel = NSOpenPanel()
        panel.title = "Install GTA SA DLSS Unlocker"
        panel.message = "Choose the ZIP downloaded from the linked mod page. Boreal will validate and install only the unlocker files."
        panel.prompt = "Install Unlocker"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let archive = panel.url else { return }
        store.installDLSSUnlocker(archive, for: application.id)
    }

    private func openStorePage() {
        if let url = URL(string: "https://store.steampowered.com/app/\(game.externalID)") { NSWorkspace.shared.open(url) }
    }

    private var uninstallConfirmationMessage: String {
        if game.provider == .steam {
            return "Steam will manage removal of the game. Boreal will open Steam’s uninstall screen."
        }
        if linkedApplication != nil {
            return game.provider == .gog
                ? "This removes the installed game and its Boreal Windows environment. The game files are moved to the Trash."
                : "This removes the installed game and its Boreal Windows environment. Legendary also clears its installation record."
        }
        return game.provider == .gog
            ? "The installed game will be moved to the Trash. Your GOG library ownership is not affected."
            : "Legendary will remove the installed game. Your Epic Games library ownership is not affected."
    }

    private func uninstallGame() {
        if let application = linkedApplication, application.usesStoreMetadataOnly {
            store.removeApplication(application.id)
        } else if game.provider == .steam {
            if let url = URL(string: "steam://uninstall/\(game.externalID)") { store.openSteam(url) }
        } else {
            store.uninstallStoreGame(currentGame)
        }
    }

}

private struct StoreGameCoverEditorState: Identifiable {
    let gameID: UUID
    let sourceData: Data
    let crop: ArtworkCrop

    var id: UUID { gameID }
}
