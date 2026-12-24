import SwiftUI

/// Header of a game page: cover, name, key facts and the actions.
extension StoreGameDetailView {
    func hero(width: CGFloat) -> some View {
        let isCompact = width < 620
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: isCompact ? 16 : 24) {
                heroCover(width: isCompact ? 82 : 132, height: isCompact ? 123 : 198)
                VStack(alignment: .leading, spacing: 10) {
                    heroIdentity
                    if !isCompact {
                        heroPills
                        heroActions.padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(entrance(offset: 14))
            }
            if isCompact {
                VStack(alignment: .leading, spacing: 14) {
                    heroPills
                    heroActions
                }
                .modifier(entrance(offset: 12))
            }
        }
        .padding(isCompact ? 16 : 22)
        .frame(maxWidth: .infinity, minHeight: isCompact ? 0 : 242, alignment: .leading)
        .background { heroBackground }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.white.opacity(0.13))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }

    private var heroBackground: some View {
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
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .overlay {
                LinearGradient(
                    colors: [.black.opacity(0.92), .black.opacity(0.68), .black.opacity(0.15)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .opacity(transitionContentVisible ? 1 : 0)
            .scaleEffect(transitionContentVisible ? 1 : 1.035)
            .animation(motion.panel?.delay(reduceMotion ? 0 : 0.04), value: transitionPhase)
        }
        .background(.black)
    }

    @ViewBuilder private func heroCover(width: CGFloat, height: CGFloat) -> some View {
        let artwork = GameArtworkView(
            game: currentGame,
            width: width,
            height: height,
            cornerRadius: isTransitioning ? 20 : 12
        )
        if let transitionNamespace, transitionPhase == .opening || transitionPhase == .closing {
            artwork.matchedGeometryEffect(id: game.id, in: transitionNamespace, isSource: transitionPhase == .closing)
        } else {
            artwork
        }
    }

    private var heroIdentity: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                if discoveryGame == nil, linkedApplication?.usesStoreMetadataOnly == true {
                    Text(.Library.importedGames)
                } else {
                    Text(verbatim: currentGame.provider.rawValue)
                }
                Text(verbatim: "·")
                Text(discoveryGame == nil ? .Library.inYourLibrary : .Library.discoveryLabel)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.7))
            Text(verbatim: currentGame.name)
                .font(.largeTitle.bold())
                .foregroundStyle(.white)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let developer = currentGame.developer, !developer.isEmpty {
                Button { onSelectProducer(developer) } label: {
                    Text(verbatim: developer)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .help(Text(.Library.showGamesByDeveloper(developer)))
            }
        }
    }

    // MARK: Facts

    private var heroPills: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { heroPillContent }.fixedSize()
            VStack(alignment: .leading, spacing: 6) { heroPillContent }
        }
    }

    @ViewBuilder private var heroPillContent: some View {
        if currentGame.supportsNativeMacOS == true {
            GameDetailPill(title: Text(.Compatibility.nativeTitle), symbol: "apple.logo", tint: .mint)
        } else if currentGame.supportsWindows == true {
            GameDetailPill(title: Text(.Library.windowsViaBoreal), symbol: "wineglass")
        }
        if let rating = currentGame.storeRating, let score = rating.localizedScore {
            GameDetailPill(title: Text(verbatim: score), symbol: "star.fill", tint: .yellow)
        }
        if gogUpdateAvailable {
            GameDetailPill(
                title: Text(LocalizedStringResource("Update available", defaultValue: "Update available", table: "Library")),
                symbol: "arrow.down.circle.fill",
                tint: .orange
            )
        }
        if discoveryGame == nil, currentGame.provider == .gog, linkedApplication != nil {
            cloudSavePill
        }
    }

    @ViewBuilder private var cloudSavePill: some View {
        switch store.cloudSaveStatus(for: currentGame).state {
        case .synced:
            GameDetailPill(title: Text(.Library.savesSynced), symbol: "icloud.fill", tint: .green)
        case .syncing:
            GameDetailPill(title: Text(.Library.savesSyncing), symbol: "icloud.and.arrow.up")
        case .conflict:
            GameDetailPill(title: Text(.Library.savesConflict), symbol: "exclamationmark.icloud", tint: .orange)
        case .reauthenticationRequired:
            GameDetailPill(title: Text(.Library.savesSignInRequired), symbol: "person.crop.circle.badge.exclamationmark", tint: .orange)
        case .unavailable, .needsConfiguration, .checking, .failed:
            EmptyView()
        }
    }

    // MARK: Actions

    private var heroActions: some View {
        HStack(spacing: 10) {
            primaryAction
            if discoveryGame == nil || isInLibrary {
                favoriteButton
                moreActionsMenu
            }
        }
        .frame(minHeight: 44)
        .tint(.blue)
    }

    private var favoriteKey: String { "\(currentGame.provider.rawValue):\(currentGame.externalID)" }

    private var favoriteButton: some View {
        let isFavorite = store.isFavorite(key: favoriteKey)
        let title: LocalizedStringResource = isFavorite ? .Library.removeFromFavorites : .Library.addToFavorites
        return Button { store.toggleFavorite(key: favoriteKey) } label: {
            GameDetailHeroIcon(symbol: isFavorite ? "heart.fill" : "heart", tint: isFavorite ? .red : .white)
        }
        .buttonStyle(.plain)
        .help(Text(title))
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isFavorite ? .isSelected : [])
    }

    private var isInLibrary: Bool {
        store.storeGames.contains {
            $0.provider == currentGame.provider && $0.externalID == currentGame.externalID
        }
    }

    @ViewBuilder private var primaryAction: some View {
        let isInstalled = store.isInstalled(currentGame)
        if let discoveryGame, !isInLibrary {
            GamePrimaryActionButton(title: Text(.Library.addToLibrary), symbol: "plus", state: .ready) {
                store.addDiscoveryGameToLibrary(discoveryGame, details: currentGame)
            }
        } else if let storeOperation {
            operationAction(storeOperation)
        } else if game.provider == .steam, let application = linkedApplication {
            launchAction(for: application)
        } else if game.provider == .steam, store.usesSteamOnM1Wine {
            steamAction(isInstalled: isInstalled)
        } else if store.installation(for: currentGame)?.state == .volumeUnavailable {
            statusButton(.Library.volumeUnavailable, symbol: "externaldrive.badge.xmark")
        } else if game.provider == .steam {
            if isInstalled, store.installedPlatform(for: currentGame) == .nativeMacOS, store.installedLocation(for: currentGame) != nil {
                GamePrimaryActionButton(title: Text(.Library.play), symbol: "play.fill", state: .ready, action: openNativeInstallation)
            } else if currentGame.supportsNativeMacOS == true {
                steamAction(isInstalled: isInstalled)
            } else if currentGame.supportsWindows == true {
                installAction(title: .Library.installWindowsVersion)
            } else {
                GamePrimaryActionButton(title: Text(.Library.openInSteam), symbol: "arrow.up.right.square", state: .ready, action: openSteam)
            }
        } else if currentGame.resolvedEntitlementState == .accountDisconnected, linkedApplication == nil {
            statusButton(.Library.reconnectAccount, symbol: "person.crop.circle.badge.exclamationmark")
        } else if isInstalled {
            if let application = linkedApplication {
                launchAction(for: application)
            } else if store.usesManagedRuntime(for: currentGame) {
                statusButton(.Library.preparingCompatibility, symbol: "gearshape.2.fill")
            } else if store.installedPlatform(for: currentGame) == .nativeMacOS {
                GamePrimaryActionButton(title: Text(.Library.play), symbol: "play.fill", state: .ready, action: openNativeInstallation)
            } else {
                runtimePreparationMenu
            }
        } else {
            installAction(title: store.preferredStoreInstallationPlatform(for: currentGame) == .nativeMacOS
                ? .Library.installNativeMacVersion
                : .Library.installWindowsVersion)
        }
    }

    private func installAction(title: LocalizedStringResource) -> some View {
        GamePrimaryActionButton(title: Text(title), symbol: "arrow.down.circle.fill", state: .ready) {
            showsInstallationOptions = true
        }
    }

    private func steamAction(isInstalled: Bool) -> some View {
        GamePrimaryActionButton(
            title: Text(isInstalled ? .Library.play : .Library.install),
            symbol: isInstalled ? "play.fill" : "arrow.down.circle.fill",
            state: .ready,
            action: openSteam
        )
    }

    private func statusButton(
        _ title: LocalizedStringResource,
        symbol: String,
        state: GamePrimaryActionState = .preparing
    ) -> some View {
        GamePrimaryActionButton(title: Text(title), symbol: symbol, state: state) {}
            .disabled(true)
    }

    @ViewBuilder private func launchAction(for application: WindowsApplication) -> some View {
        switch application.status {
        case .ready:
            GamePrimaryActionButton(title: Text(.Library.play), symbol: "play.fill", state: .ready) {
                store.toggleRunning(application.id)
            }
        case .running:
            GamePrimaryActionButton(title: Text(.Library.stop), symbol: "stop.fill", state: .running) {
                store.toggleRunning(application.id)
            }
        case .needsAttention:
            GamePrimaryActionButton(title: Text(.Library.retry), symbol: "arrow.clockwise", state: .failed) {
                store.retry(application.id)
            }
        case .preparing:
            statusButton(.Library.preparing, symbol: "gearshape.2.fill")
        case .starting:
            statusButton(.Library.starting, symbol: "play.circle.fill", state: .starting)
        case .installing:
            statusButton(.Library.installing, symbol: "shippingbox.fill", state: .installing)
        case .unavailable:
            statusButton(.Library.unavailable, symbol: "xmark.octagon.fill", state: .failed)
        }
    }

    @ViewBuilder private func operationAction(_ operation: StoreGameOperationState) -> some View {
        switch operation {
        case .installing(let progress):
            // The exact progress is in the card right below the header.
            statusButton(progress.phase.localizedTitle, symbol: progress.phase.symbol, state: .installing)
        case .preparingEnvironment:
            statusButton(.Library.preparing, symbol: "gearshape.2.fill")
        case .paused:
            GamePrimaryActionButton(title: Text(.Library.resume), symbol: "play.circle.fill", state: .preparing) {
                store.resumeStoreGameOperation(currentGame)
            }
        case .awaitingProvider:
            statusButton(.Library.queued, symbol: "clock.fill")
        case .failed:
            GamePrimaryActionButton(title: Text(.Library.retry), symbol: "arrow.clockwise", state: .failed) {
                if store.canResumeStoreGameOperation(currentGame) {
                    store.resumeStoreGameOperation(currentGame)
                } else {
                    store.clearStoreGameOperation(for: currentGame)
                    showsInstallationOptions = true
                }
            }
        }
    }

    private var runtimePreparationMenu: some View {
        Menu {
            let recommended = store.recommendedRuntimeEngine(for: currentGame)
            Button(.Library.recommendedRuntime(recommended.displayName), systemImage: "star") {
                store.prepareStoreGame(currentGame, runtimeEngine: recommended)
            }
            Divider()
            ForEach([RuntimeEngine.gamePortingToolkit, .wine], id: \.self) { engine in
                Button { store.prepareStoreGame(currentGame, runtimeEngine: engine) } label: {
                    Label { runtimeName(engine) } icon: { Image(systemName: runtimeSymbol(engine)) }
                }
            }
        } label: {
            Label(.Library.prepareToPlay, systemImage: "wand.and.stars")
                .padding(.horizontal, 10)
        }
        .menuStyle(.button)
        .buttonStyle(BorealPrimaryActionButtonStyle())
        .fixedSize()
    }

    private func runtimeName(_ engine: RuntimeEngine) -> Text {
        Text(verbatim: "\(engine.displayName) (\(engine.graphicsName))")
    }

    private func runtimeSymbol(_ engine: RuntimeEngine) -> String {
        engine == .gamePortingToolkit ? "cpu" : "shippingbox"
    }

    // MARK: More actions

    private var moreActionsMenu: some View {
        Menu {
            if let application = linkedApplication {
                applicationActions(application)
            }
            Section {
                if store.installedLocation(for: currentGame) != nil {
                    Button(.Library.showGameFiles, systemImage: "folder", action: showGameFiles)
                }
                if !store.isInstalled(currentGame), linkedApplication == nil {
                    Button(.Library.locateInstalledGame, systemImage: "folder.badge.plus", action: locateInstalledGame)
                }
                if currentGame.provider == .steam {
                    Button(.Library.viewSteamStorePage, systemImage: "arrow.up.right.square", action: openStorePage)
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
            }
            Section {
                let hasCustomCover = currentGame.customArtworkPath != nil || currentGame.customArtworkOriginalPath != nil
                Button(hasCustomCover ? .Library.editCover : .Library.changeCover, systemImage: "photo.on.rectangle", action: chooseCustomCover)
                if hasCustomCover {
                    Button(.Library.resetCover, systemImage: "arrow.uturn.backward") {
                        store.resetCustomArtwork(forStoreGameID: currentGame.id)
                    }
                }
            }
            if store.isInstalled(currentGame) || linkedApplication != nil {
                Section {
                    Button(.Library.uninstall, systemImage: "trash", role: .destructive) { showsUninstallConfirmation = true }
                }
            }
        } label: {
            GameDetailHeroIcon(symbol: "ellipsis", tint: .white)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text(.Library.moreActions))
        .accessibilityLabel(Text(.Library.moreActions))
    }

    @ViewBuilder private func applicationActions(_ application: WindowsApplication) -> some View {
        let isBusy = application.status == .running || application.status.isBusy || storeOperation != nil
        let isGame = !application.isInstallerOnly && !application.isSteamRuntimeHost
        Section {
            Button(.Library.compatibilitySettings, systemImage: "slider.horizontal.3") {
                compatibilityApplication = application
            }
            if application.usesStoreMetadataOnly {
                Button(.Library.renameGame, systemImage: "pencil") {
                    renameValue = application.name
                    showsRenameDialog = true
                }
            }
            if isGame {
                Button(.Library.changeMainExecutable, systemImage: "doc.badge.gearshape") {
                    GameFilePanels.selectMainExecutable(for: application, store: store)
                }
                .disabled(isBusy)
                Button(.Library.installPatchOrDLC, systemImage: "shippingbox.and.arrow.backward") {
                    GameFilePanels.selectWindowsInstaller(for: application, store: store)
                }
                .disabled(isBusy)
            }
            if GameLaunchCompatibility.supportsDLSSUnlocker(for: application) {
                if store.dlssUnlockerInstalled(for: application) {
                    Button(.Library.removeUnlockerAction, systemImage: "arrow.uturn.backward", role: .destructive) {
                        showsDLSSUnlockerUninstallConfirmation = true
                    }
                    .disabled(isBusy)
                } else {
                    Button(.Library.installUnlockerAction, systemImage: "arrow.down.app") {
                        GameFilePanels.selectDLSSUnlockerArchive(for: application, store: store)
                    }
                    .disabled(isBusy)
                }
            }
        }
        GameAuxiliaryExecutablesSection(application: application, isDisabled: isBusy)
        if [.epic, .gog].contains(application.storeProvider) {
            Section {
                ForEach([RuntimeEngine.gamePortingToolkit, .wine], id: \.self) { engine in
                    runtimeButton(engine, for: application)
                }
            } header: {
                Text(.Library.runtime)
            }
        }
    }

    private func runtimeButton(_ engine: RuntimeEngine, for application: WindowsApplication) -> some View {
        let isCurrent = store.runtimeEngine(for: application) == engine
        return Button {
            store.recreateEnvironment(application.id, with: engine)
        } label: {
            Label { runtimeName(engine) } icon: { Image(systemName: isCurrent ? "checkmark" : runtimeSymbol(engine)) }
        }
        .disabled(isCurrent
            || (engine == .gamePortingToolkit && store.runtimeCompatibilityIssue(for: application, engine: engine) != nil))
    }
}

/// Icon button on top of the header artwork.
struct GameDetailHeroIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 44, height: 40)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.16)) }
            .contentShape(Rectangle())
    }
}

/// Launchers and tools found next to the game.
struct GameAuxiliaryExecutablesSection: View {
    @Environment(BorealStore.self) private var store
    let application: WindowsApplication
    let isDisabled: Bool

    var body: some View {
        let executables = store.auxiliaryExecutables(for: application)
        if !executables.isEmpty {
            Section {
                ForEach(executables) { executable in
                    Menu {
                        Button(.Library.run, systemImage: "play.fill") {
                            store.runAuxiliaryExecutable(executable, for: application.id)
                        }
                        Button(.Library.useAsMainExecutable, systemImage: "star") {
                            store.setPrimaryExecutable(URL(fileURLWithPath: executable.executablePath), for: application.id)
                        }
                    } label: {
                        Label { Text(verbatim: executable.displayName) } icon: { Image(systemName: executable.role.symbol) }
                    }
                    .disabled(isDisabled)
                }
            } header: {
                Text(.Library.gameActions)
            }
        }
    }
}
