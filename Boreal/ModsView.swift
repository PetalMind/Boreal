import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ModsView: View {
    private enum Tab: String, CaseIterable {
        case mods
        case plugins
    }

    private enum ModFilter: Hashable {
        case all
        case enabled
        case disabled
        case conflicts
        case content(ModContentType)

        var title: String {
            switch self {
            case .all: String(localized: "All Mods")
            case .enabled: String(localized: "Enabled")
            case .disabled: String(localized: "Disabled")
            case .conflicts: String(localized: "Conflicts")
            case .content(let type): type.displayName
            }
        }

        var symbol: String {
            switch self {
            case .all: "shippingbox"
            case .enabled: "checkmark.circle"
            case .disabled: "circle"
            case .conflicts: "exclamationmark.triangle"
            case .content(let type):
                switch type {
                case .modLoader: "shippingbox"
                case .asiPlugin: "puzzlepiece.extension"
                case .cleo: "curlybraces.square"
                case .coreComponent: "gearshape.2"
                case .rootOverlay: "folder"
                case .unrealPak: "shippingbox.fill"
                case .config: "slider.horizontal.3"
                case .dragonAgeOverride: "folder.badge.gearshape"
                case .dragonAgeDazip: "archivebox"
                case .witcher2CookedPC: "folder"
                case .witcher2UserContent: "person.crop.folder"
                case .witcher3Mod: "shippingbox"
                case .witcher3DLC: "folder.badge.plus"
                case .witcher3GameFiles: "doc.badge.gearshape"
                case .skyrimData: "square.stack.3d.up"
                case .skyrimScriptExtender: "bolt.horizontal.circle"
                case .manual: "hand.raised"
                case .unknown: "questionmark.square"
                }
            }
        }
    }

    private enum ModSort: String, CaseIterable, Identifiable {
        case priority
        case name
        case recentlyInstalled

        var id: String { rawValue }

        var title: String {
            switch self {
            case .priority: String(localized: "Priority")
            case .name: String(localized: "Name")
            case .recentlyInstalled: String(localized: "Recently installed")
            }
        }
    }

    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: StoreLibraryGame
    @State private var tab: Tab = .mods
    @State private var showsImporter = false
    @State private var installPreview: ModInstallPreview?
    /// Archives waiting for their turn: each one is checked and confirmed separately.
    @State private var importQueue: [URL] = []
    @State private var isInspectingImport = false
    @State private var isDropTarget = false
    @State private var showsNewProfile = false
    @State private var newProfileName = ""
    @State private var modToRemove: InstalledMod?
    @State private var searchText = ""
    @State private var selectedFilter: ModFilter = .all
    @State private var sort = ModSort.priority
    @State private var selectedModIDs = Set<UUID>()
    @State private var versionDraft = ""

    private var motion: BorealMotionEnvironment {
        BorealMotionEnvironment(reduceMotion: reduceMotion)
    }

    private var state: ModGameState? { store.modState(for: game) }
    private var isGTAIVGame: Bool { GTAIVModAdapter.supports(game: game) }
    private var isUnsupportedDefinitiveEdition: Bool {
        GTASAModLoaderAdapter.isDefinitiveEdition(game: game) && !store.supportsMods(for: game)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !isGTAIVGame,
               state != nil,
               let operationMessage = store.modOperationMessage(for: game) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(operationMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityLabel(operationMessage)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .borealSurface(cornerRadius: BorealRadius.artwork)
            }
            if isGTAIVGame {
                gtaIVXLiveLessSection
            } else if isUnsupportedDefinitiveEdition {
                definitiveEditionNotice
            } else if let state {
                if state.adapter == .witcher3 {
                    witcher3Guide
                    if let installationRoot = store.installedLocation(for: game),
                       let gameRoot = Witcher3Adapter.gameRoot(installationRoot: installationRoot, executable: nil) {
                        Witcher3GraphicsFixSection(
                            gameRoot: gameRoot,
                            isD3DMetalEnabled: store.isWitcher3GraphicsFixReady(for: game),
                            isGameActive: store.linkedApplication(for: game).map {
                                $0.status == .running || $0.status.isBusy
                            } ?? false,
                            isModOperationActive: store.isModOperationActive(for: game)
                        )
                    }
                }
                profileControls(state)
                if state.adapter == .gtaSanAndreas, let runtime = state.runtime {
                    gtaRuntime(runtime)
                }
                deploymentHealth(state)
                if state.adapter == .skyrimSpecialEdition {
                    Picker("Mod content", selection: $tab) {
                        Text("Mods").tag(Tab.mods)
                        Text("Plugins").tag(Tab.plugins)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)
                }

                if state.pendingChanges {
                    pendingChanges
                }

                if isGTAAdapter(state.adapter) {
                    modsList(state)
                } else {
                    switch tab {
                    case .mods:
                        modsList(state)
                    case .plugins:
                        pluginsList(state)
                    }
                }
            } else if store.isModOperationActive(for: game) {
                ProgressView(store.modOperationMessage(for: game) ?? "Preparing mod library…")
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                ContentUnavailableView(
                    "Mods unavailable",
                    systemImage: "shippingbox",
                    description: Text("The installed game folder is not available right now.")
                )
                .frame(maxWidth: .infinity, minHeight: 240)
            }
        }
        .padding(22)
        .task(id: game.id) {
            tab = .mods
            selectedModIDs = []
            selectedFilter = .all
            searchText = ""
            sort = .priority
            versionDraft = ""
            importQueue = []
            if isGTAIVGame {
                store.refreshGTAIVXLiveLess(for: game)
            } else {
                store.refreshMods(for: game)
            }
        }
        .onChange(of: store.modState(for: game)?.mods.map(\.id) ?? []) { _, _ in
            synchronizeSelection()
        }
        .onChange(of: selectedFilter) { _, _ in
            synchronizeSelection()
        }
        .onChange(of: searchText) { _, _ in
            synchronizeSelection()
        }
        .onChange(of: selectedModIDs) { _, _ in
            synchronizeVersionDraft()
        }
        .onChange(of: store.modState(for: game)?.profileID) { _, _ in
            synchronizeVersionDraft()
        }
        .animation(
            motion.stateChange,
            value: store.modState(for: game)?.pendingChanges ?? false
        )
        .fileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: Self.archiveTypes,
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            enqueueImports(urls)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard acceptsArchives else { return false }
            let archives = urls.filter { url in
                Self.archiveTypes.contains { UTType(filenameExtension: url.pathExtension)?.conforms(to: $0) == true }
            }
            enqueueImports(archives)
            return !archives.isEmpty
        } isTargeted: { isDropTarget = $0 && acceptsArchives }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: BorealRadius.surface, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: store.isModOperationActive(for: game)) { _, isActive in
            if !isActive { inspectNextImport() }
        }
        .onChange(of: installPreview?.id) { _, _ in inspectNextImport() }
        .sheet(item: $installPreview) { preview in
            ModInstallPreviewSheet(
                preview: preview,
                onCancel: {
                    store.discardModInstallPreview(preview)
                    installPreview = nil
                },
                onInstall: { selection in
                    store.installMod(preview.applyingFomodSelection(selection), for: game)
                    installPreview = nil
                }
            )
            .frame(minWidth: 460, minHeight: 390)
        }
        .alert("New mod profile", isPresented: $showsNewProfile) {
            TextField("Profile name", text: $newProfileName)
            Button("Create") {
                let name = newProfileName
                newProfileName = ""
                store.createModProfile(named: name, for: game)
            }
            Button("Cancel", role: .cancel) {
                newProfileName = ""
            }
        } message: {
            Text("The new profile reuses the existing mod library and starts with the current staged selection.")
        }
        .alert("Remove mod?", isPresented: Binding(
            get: { modToRemove != nil },
            set: { if !$0 { modToRemove = nil } }
        )) {
            Button("Remove", role: .destructive) {
                if let modToRemove {
                    store.removeMod(modToRemove.id, for: game)
                }
                modToRemove = nil
            }
            Button("Cancel", role: .cancel) {
                modToRemove = nil
            }
        } message: {
            Text("\(modToRemove?.name ?? "This mod") will be removed from the Boreal library. Already deployed files remain until you deploy the updated profile.")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Mods")
                    .font(.title2.weight(.semibold))
                Text(isGTAIVGame
                    ? "Install the Wine compatibility patch for \(game.name)."
                    : isUnsupportedDefinitiveEdition
                    ? "Definitive Edition detected; a verified mod runtime is not available."
                    : "Manage modifications for \(game.name). Stage changes safely, then deploy them to the game.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !isUnsupportedDefinitiveEdition && !isGTAIVGame {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search mods…", text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(width: 190)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .borealSurface(cornerRadius: 8)
            }
            if !isGTAIVGame {
                Button("Import Mod…", systemImage: "arrow.down.to.line") {
                    showsImporter = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    isUnsupportedDefinitiveEdition
                        || state == nil
                        || store.isModOperationActive(for: game)
                )
            }
            if let nexusURL = state?.adapter.nexusURL {
                Button("Nexus Mods", systemImage: "safari") {
                    NSWorkspace.shared.open(nexusURL)
                }
                .buttonStyle(.bordered)
                .help("Browse mods for this game on Nexus Mods. Download archives, then drop them here.")
            }
        }
    }

    private var gtaIVXLiveLessSection: some View {
        let status = store.gtaIVXLiveLessStatus(for: game)
        let gameIsActive = store.linkedApplication(for: game).map {
            $0.status == .running || $0.status.isBusy
        } ?? false

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 5) {
                    Text("XLiveLess for GTA IV")
                        .font(.headline)
                    Text("Games for Windows — LIVE is not supported by Wine. XLiveLess removes the GFWL dependency so the game can launch.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Label("GFWL and online play will be disabled. This also prevents using the patch to cheat online.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            switch status {
            case .checking:
                ProgressView("Checking the GTA IV installation…")
                    .font(.callout)
            case .unavailable:
                Label("Install GTA IV or locate its game folder before installing this patch.", systemImage: "folder.badge.questionmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .notInstalled:
                Label("XLiveLess is not installed. Any existing xlive.dll will be backed up before replacement.", systemImage: "circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .installed:
                Label("XLiveLess is installed and its xlive.dll matches Boreal’s installation record.", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
            case .missingFile:
                Label("The installed xlive.dll is missing. You can reinstall the patch; Boreal will keep the original backup.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            case .externallyModified:
                Label("xlive.dll changed outside Boreal. The patch was left untouched; review or restore the file before continuing.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            case .invalidReceipt:
                Label("Boreal’s installation record or original backup is unavailable. The game file was left untouched.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                Button(status == .installed ? "Reinstall XLiveLess" : "Install XLiveLess", systemImage: "arrow.down.circle") {
                    store.installGTAIVXLiveLess(for: game)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    gameIsActive
                        || store.isModOperationActive(for: game)
                        || [.checking, .unavailable, .externallyModified, .invalidReceipt].contains(status)
                )

                if status == .installed {
                    Button("Restore Original", systemImage: "arrow.uturn.backward") {
                        store.restoreOriginalGTAIVXLiveLess(for: game)
                    }
                    .buttonStyle(.bordered)
                    .disabled(gameIsActive || store.isModOperationActive(for: game))
                }

                Spacer()
                if let sourceURL = URL(string: "https://appdb.winehq.org/objectManager.php?sClass=application&iId=8757") {
                    Link("WineHQ AppDB", destination: sourceURL)
                        .font(.callout)
                }
            }

            if store.isModOperationActive(for: game) {
                ProgressView("Downloading, checking, and installing xlive.dll…")
                    .font(.callout)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface(cornerRadius: 12)
    }

    private var witcher3Guide: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.triangle.branch")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 5) {
                Text("The Witcher 3 load order")
                    .font(.headline)
                Text("Boreal installs Mods and DLC folders, backs up replaced game files, and writes mod enablement and priority to Documents/The Witcher 3/mods.settings. Priority 1 wins file conflicts between Mods folders. Script and bundle conflicts need review in Script Merger; Boreal does not merge them automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let scriptMergerURL = URL(string: "https://www.nexusmods.com/witcher3/mods/484") {
                    Link("Open Script Merger on Nexus Mods", destination: scriptMergerURL)
                        .font(.callout)
                }
                Text("Steam Workshop files are stored outside the game’s Mods folder and are not included in Boreal’s conflict scan yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
        }
        .padding(13)
        .borealSurface()
    }

    private var definitiveEditionNotice: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Definitive Edition mod runtime unavailable")
                        .font(.headline)
                    Text("This installation is the Unreal Engine Definitive Edition. The manager described for classic GTA San Andreas uses ASI Loader and San Andreas Mod Loader, which are not verified for this executable.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Label("Classic GTA SA / Enhanced Edition management is available only when Boreal detects gta_sa.exe and a compatible Mod Loader runtime.", systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                if let installation = store.installedLocation(for: game) {
                    Button("Open Game Files", systemImage: "folder") {
                        NSWorkspace.shared.open(installation)
                    }
                }
                Spacer()
                Text("No files were copied or changed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
    }

    private func gtaRuntime(_ runtime: ModRuntimeState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: runtime.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(runtime.isReady ? .green : .orange)
                Text("Modding Runtime")
                    .font(.headline)
                Spacer()
                Button("Repair Modding Runtime", systemImage: "wrench.and.screwdriver") {
                    store.repairModdingRuntime(for: game)
                }
                .buttonStyle(.bordered)
                .disabled(store.isModOperationActive(for: game))
            }
            HStack(spacing: 14) {
                runtimeItem("ASI Loader", installed: runtime.asiLoaderInstalled)
                runtimeItem("GTA SA Mod Loader", installed: runtime.modLoaderInstalled)
                runtimeItem("CLEO", installed: runtime.cleoInstalled)
                Spacer()
            }
            Text(runtime.compatibility.displayName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(runtime.isReady ? .green : .orange)
            if let executableHash = runtime.executableHash {
                Text("Executable SHA-256: \(executableHash.prefix(12))…")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            if runtime.executableVersion == nil, runtime.executablePath != nil {
                Text("The executable version is not verified. Mod Loader compatibility is primarily documented for GTA SA 1.0 US/EU.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if runtime.executablePath == nil {
                Text("Boreal could not locate gta_sa.exe in the installed game folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !runtime.asiLoaderInstalled || !runtime.modLoaderInstalled {
                Text("Repair prepares Boreal-owned folders, but does not invent or download missing ASI Loader/Mod Loader binaries.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(13)
        .borealSurface()
    }

    private func runtimeItem(_ title: String, installed: Bool) -> some View {
        Label(title, systemImage: installed ? "checkmark.circle.fill" : "circle")
            .font(.caption)
            .foregroundStyle(installed ? .green : .secondary)
    }

    private func profileControls(_ state: ModGameState) -> some View {
        HStack(spacing: 10) {
            Label("Profile", systemImage: "person.crop.square")
                .foregroundStyle(.secondary)
            Picker("Profile", selection: Binding(
                get: { store.modState(for: game)?.profileID ?? state.profileID },
                set: { store.switchModProfile(to: $0, for: game) }
            )) {
                ForEach(store.modProfiles(for: game)) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 220)
            Button("New Profile", systemImage: "plus") {
                showsNewProfile = true
            }
            .buttonStyle(.bordered)
            .disabled(store.isModOperationActive(for: game))
            Spacer()
        }
    }

    private func deploymentHealth(_ state: ModGameState) -> some View {
        let health = store.modDeploymentHealth(for: game)
        return Group {
            if let health {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        Image(systemName: health.needsAttention ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(health.needsAttention ? .orange : .green)
                        Text(health.needsAttention ? "Deployment needs attention" : "Mod Deployment")
                            .font(.headline)
                        Spacer()
                        if health.pendingChanges {
                            Text("Deployment pending")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }
                    HStack(spacing: 16) {
                        healthItem("\(health.deployedModCount) mods deployed", symbol: "shippingbox")
                        healthItem("\(health.managedFileCount) managed files", symbol: "doc.on.doc")
                        healthItem(
                            state.adapter == .gtaSanAndreas
                                ? "Mod Loader profile synchronized"
                                : state.adapter == .gtaSanAndreasDefinitiveEdition
                                    ? "Pak profile synchronized"
                                : state.adapter == .witcher2
                                    ? "Witcher 2 roots synchronized"
                                : state.adapter == .witcher3
                                    ? "Witcher 3 load order synchronized"
                                : health.pluginsSynchronized ? "Plugins synchronized" : "Plugins out of sync",
                            symbol: state.adapter == .gtaSanAndreas || state.adapter == .gtaSanAndreasDefinitiveEdition
                                ? "shippingbox"
                                : state.adapter == .witcher2 || state.adapter == .witcher3 ? "folder" : "list.number"
                        )
                        healthItem(health.vanillaFilesProtected ? "Original files protected" : "Original files at risk", symbol: "lock.shield")
                    }
                    if !health.externalChanges.isEmpty {
                        Text("\(health.externalChanges.count) managed files changed externally")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if !health.validation.missingMasters.isEmpty {
                        Text("\(health.validation.missingMasters.count) plugin dependencies are missing or disabled")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if health.validation.exceedsFullPluginLimit || health.validation.exceedsLightPluginLimit {
                        Text("Plugin limit exceeded — deployment is blocked")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    HStack {
                        if let lastDeployment = health.lastDeployment {
                            Text("Last deployment \(lastDeployment.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if health.needsAttention {
                            Button("Review Problems") {
                                tab = state.adapter == .skyrimSpecialEdition ? .plugins : .mods
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(13)
                .borealSurface()
            }
        }
    }

    private func healthItem(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var pendingChanges: some View {
        HStack(spacing: 10) {
            Image(systemName: "circle.dotted")
                .foregroundStyle(.orange)
            Text("Changes are staged and have not been copied into the game yet.")
                .font(.callout)
            Spacer()
            Button {
                store.deployMods(for: game)
            } label: {
                Label("Deploy Changes", systemImage: "arrow.down.app")
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isModOperationActive(for: game))
        }
        .padding(12)
        .borealSurface()
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func modsList(_ state: ModGameState) -> some View {
        let visibleMods = filteredMods(from: state)

        return HStack(alignment: .top, spacing: 12) {
            modFilterSidebar(state)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("Modifications")
                        .font(.headline)
                    Text("\(visibleMods.count) of \(state.mods.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Label(
                        state.adapter == .witcher3
                            ? "Lower priority number wins Mods-folder conflicts"
                            : "Higher priority number wins file conflicts",
                        systemImage: "arrow.down"
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        Button("Enable all", systemImage: "checkmark.circle") {
                            store.setModsEnabled(true, modIDs: Set(visibleMods.map(\.id)), for: game)
                        }
                        .disabled(!visibleMods.contains { !$0.enabled })
                        Button("Disable all", systemImage: "circle") {
                            store.setModsEnabled(false, modIDs: Set(visibleMods.map(\.id)), for: game)
                        }
                        .disabled(!visibleMods.contains(where: \.enabled))
                    } label: {
                        Label("Listed mods", systemImage: "checklist")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Applies to the mods that match the current filter and search.")
                    .disabled(visibleMods.isEmpty || store.isModOperationActive(for: game))
                    Menu {
                        ForEach(ModSort.allCases) { value in
                            Button {
                                sort = value
                            } label: {
                                Label(value.title, systemImage: sort == value ? "checkmark" : "arrow.up.arrow.down")
                            }
                        }
                    } label: {
                        Label("Sort: \(sort.title)", systemImage: "arrow.up.arrow.down")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                if visibleMods.isEmpty {
                    ContentUnavailableView(
                        state.mods.isEmpty ? "No mods installed" : "No mods match this filter",
                        systemImage: state.mods.isEmpty ? "shippingbox" : "line.3.horizontal.decrease.circle",
                        description: Text(state.mods.isEmpty
                            ? "Import a GTA SA:DE .pak file, ZIP, RAR, 7z or Dragon Age DAZIP archive to add its files to the mod profile."
                            : "Try another filter or search term.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 320)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else {
                    modTable(visibleMods, state: state)
                    Text(sort == .priority
                        ? "Drag rows to change mod priority. The profile is deployed automatically after reordering."
                        : "Sort by Priority to change mod order by dragging rows.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 450, maxWidth: .infinity, alignment: .topLeading)

            if let selectedMod = selectedMod(in: state) {
                modDetails(selectedMod, state: state)
            } else {
                modDetailsPlaceholder
            }
        }
        .onAppear { synchronizeSelection() }
        .onChange(of: visibleMods.map(\.id)) { _, _ in synchronizeSelection() }
    }

    private func modFilterSidebar(_ state: ModGameState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Library")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

            filterButton(.all, count: state.mods.count)
            filterButton(.enabled, count: state.mods.filter(\.enabled).count)
            filterButton(.disabled, count: state.mods.filter { !$0.enabled }.count)
            filterButton(.conflicts, count: conflictedModIDs(in: state).count)

            Divider()
                .padding(.vertical, 8)

            Text("Content type")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

            ForEach(ModContentType.allCases.filter { type in
                state.mods.contains { $0.contentType == type }
            }, id: \.self) { type in
                filterButton(.content(type), count: state.mods.filter { $0.contentType == type }.count)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(minWidth: 170, idealWidth: 170, maxWidth: 170, minHeight: 360, maxHeight: 520, alignment: .topLeading)
        .borealSurface(cornerRadius: 11)
    }

    private func filterButton(_ filter: ModFilter, count: Int) -> some View {
        Button {
            selectedFilter = filter
        } label: {
            HStack(spacing: 9) {
                Image(systemName: filter.symbol)
                    .frame(width: 16)
                Text(filter.title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(selectedFilter == filter ? .primary : .secondary)
            }
            .font(.callout)
            .foregroundStyle(.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(selectedFilter == filter ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(count == 0 && selectedFilter != filter)
    }

    private func modTable(_ mods: [InstalledMod], state: ModGameState) -> some View {
        Table(of: InstalledMod.self, selection: $selectedModIDs) {
            TableColumn("Priority", content: { (mod: InstalledMod) in
                Text("\(mod.priority + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            })
            .width(min: 54, ideal: 60, max: 70)

            TableColumn("Modification", content: { (mod: InstalledMod) in
                HStack(spacing: 9) {
                    Image(systemName: mod.contentType == .unknown ? "shippingbox" : ModFilter.content(mod.contentType).symbol)
                        .foregroundStyle(mod.enabled ? Color.accentColor : .secondary)
                        .frame(width: 20, height: 20)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mod.name)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        if mod.isExternallyDetected {
                            Text("Detected outside Boreal")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        if !mod.requirements.isEmpty {
                            Text("Requires \(mod.requirements.joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                    }
                }
                .contextMenu {
                    Button("Move Up", systemImage: "arrow.up") {
                        moveMod(mod, direction: -1, state: state)
                    }
                    .disabled(mod.isExternallyDetected && state.adapter != .witcher3)
                    Button("Move Down", systemImage: "arrow.down") {
                        moveMod(mod, direction: 1, state: state)
                    }
                    .disabled(mod.isExternallyDetected && state.adapter != .witcher3)
                    Divider()
                    if let page = state.adapter.nexusPage(for: mod) {
                        Button("Open mod page", systemImage: "safari") { NSWorkspace.shared.open(page) }
                    }
                    Button("Open Files", systemImage: "folder") {
                        store.openModFiles(mod.id, for: game)
                    }
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        modToRemove = mod
                    }
                    .disabled(mod.isExternallyDetected)
                }
            })
            .width(min: 220, ideal: 280)

            TableColumn("Version", content: { (mod: InstalledMod) in
                Text(mod.version ?? "—")
                    .font(.caption)
                    .foregroundStyle(mod.version == nil ? .tertiary : .secondary)
            })
            .width(min: 65, ideal: 80, max: 110)

            TableColumn("Type", content: { (mod: InstalledMod) in
                Text(mod.contentType.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            })
            .width(min: 105, ideal: 125, max: 160)

            TableColumn("Files", content: { (mod: InstalledMod) in
                Text("\(mod.files.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            })
            .width(min: 48, ideal: 58, max: 70)

            TableColumn("Installed", content: { (mod: InstalledMod) in
                Text(mod.isExternallyDetected
                    ? "Detected"
                    : mod.installedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            })
            .width(min: 120, ideal: 145, max: 180)

            TableColumn("Status", content: { (mod: InstalledMod) in
                let conflicts = state.conflicts.filter { $0.modIDs.contains(mod.id) }.count
                Label(
                    conflicts == 0 ? "Ready" : "\(conflicts) conflicts",
                    systemImage: conflicts == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(conflicts == 0 ? .green : .orange)
                .lineLimit(1)
            })
            .width(min: 82, ideal: 105, max: 125)

            TableColumn("Enabled", content: { (mod: InstalledMod) in
                Toggle("", isOn: enabledBinding(for: mod))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled((mod.isExternallyDetected && state.adapter != .witcher3) || store.isModOperationActive(for: game))
            })
            .width(min: 68, ideal: 74, max: 85)
        } rows: {
            ForEach(mods) { mod in
                TableRow(mod)
                    .itemProvider {
                        guard sort == .priority,
                              !store.isModOperationActive(for: game),
                              !mod.isExternallyDetected || state.adapter == .witcher3 else { return nil }
                        return NSItemProvider(object: "\(modDragPrefix(profileID: state.profileID))\(mod.id.uuidString)" as NSString)
                    }
            }
            .dropDestination(for: String.self) { destination, items in
                reorderMods(items, to: destination, visibleMods: mods, profileID: state.profileID)
            }
        }
        .tableStyle(.inset)
        .frame(minHeight: 360, idealHeight: 450, maxHeight: 520)
        .borealSurface(cornerRadius: 11)
    }

    private func modDetails(_ mod: InstalledMod, state: ModGameState) -> some View {
        let conflicts = state.conflicts.filter { $0.modIDs.contains(mod.id) }
        let priorityStrategies = Set(conflicts.compactMap { conflict -> ModConflictResolutionStrategy? in
            switch conflict.resolutionStrategy {
            case .priorityFirst, .priorityLast: return conflict.resolutionStrategy
            case .scriptMerger, .manual: return nil
            }
        })
        let priorityStrategy = priorityStrategies.count == 1 ? priorityStrategies.first : nil
        let shouldOfferPriorityRepair = priorityStrategy != nil && conflicts.contains {
            $0.resolutionStrategy == priorityStrategy && $0.winnerModID != mod.id
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 11) {
                    Image(systemName: "shippingbox.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(Color.accentColor.opacity(0.68), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(mod.name)
                            .font(.headline)
                            .lineLimit(2)
                        Label(mod.enabled ? "Enabled" : "Disabled", systemImage: mod.enabled ? "checkmark.circle.fill" : "pause.circle")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(mod.enabled ? .green : .secondary)
                    }
                }

                Toggle("Enabled", isOn: enabledBinding(for: mod))
                    .toggleStyle(.switch)
                    .disabled((mod.isExternallyDetected && state.adapter != .witcher3) || store.isModOperationActive(for: game))

                Divider()

                DetailRow(title: "Source", value: mod.installationSource.displayName, symbol: "externaldrive")
                modVersionEditor(for: mod)
                if let page = state.adapter.nexusPage(for: mod) {
                    Link("Check for a newer version on Nexus Mods", destination: page).font(.callout)
                }
                DetailRow(title: "Content", value: mod.contentType.displayName, symbol: "square.stack.3d.up")
                DetailRow(title: "Deployment", value: mod.deployStrategy.displayName, symbol: "arrow.down.app")
                DetailRow(title: "Files", value: "\(mod.files.count)", symbol: "doc.on.doc")
                if !mod.plugins.isEmpty {
                    DetailRow(title: "Plugins", value: "\(mod.plugins.count)", symbol: "list.number")
                }
                if let archive = mod.archiveRelativePath {
                    DetailRow(title: "Archive", value: archive, symbol: "archivebox")
                }
                DetailRow(
                    title: mod.isExternallyDetected ? "Detected" : "Installed",
                    value: mod.isExternallyDetected ? "In the installed game files" : mod.installedAt.formatted(date: .abbreviated, time: .shortened),
                    symbol: mod.isExternallyDetected ? "externaldrive" : "calendar"
                )

                if !mod.requirements.isEmpty {
                    detailList(title: "Requirements", values: mod.requirements, symbol: "link", tint: .orange)
                }
                if !mod.warnings.isEmpty {
                    detailList(title: "Warnings", values: mod.warnings, symbol: "exclamationmark.triangle.fill", tint: .orange)
                }
                if !conflicts.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Label("Conflicts (\(conflicts.count))", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        ForEach(conflicts.prefix(4)) { conflict in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(conflict.relativePath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                switch conflict.resolutionStrategy {
                                case .priorityFirst, .priorityLast:
                                    let winnerName = state.mods.first(where: { $0.id == conflict.winnerModID })?.name ?? "Unknown mod"
                                    let title = conflict.resolutionStrategy == .priorityFirst
                                        ? "Mods-folder winner"
                                        : "Deployed-file winner"
                                    Text("\(title): \(winnerName)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                case .scriptMerger:
                                    Text("Review in Script Merger; Boreal does not merge this file automatically.")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                case .manual:
                                    Text("Manual review required; the winning contents cannot be predicted safely.")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        if conflicts.count > 4 {
                            Text("and \(conflicts.count - 4) more…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if shouldOfferPriorityRepair, let priorityStrategy {
                            Button(
                                priorityStrategy == .priorityFirst
                                    ? "Make this mod win mod-folder conflicts"
                                    : "Make this mod win direct file conflicts",
                                systemImage: "arrow.up.to.line"
                            ) {
                                moveModToWinningPriority(mod, strategy: priorityStrategy, state: state)
                            }
                            .buttonStyle(.bordered)
                            .disabled(store.isModOperationActive(for: game))
                            Text("This changes the mod’s global priority. Review its other conflicts, then deploy the staged changes.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if conflicts.contains(where: { $0.resolutionStrategy == .scriptMerger }),
                           let scriptMergerURL = URL(string: "https://www.nexusmods.com/witcher3/mods/484") {
                            Link("Open Script Merger on Nexus Mods", destination: scriptMergerURL)
                                .font(.caption)
                        }
                    }
                    .padding(10)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    Button("Open Files", systemImage: "folder") {
                        store.openModFiles(mod.id, for: game)
                    }
                    .buttonStyle(.bordered)
                    .disabled(mod.isExternallyDetected || store.isModOperationActive(for: game))
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        modToRemove = mod
                    }
                    .buttonStyle(.bordered)
                    .disabled(mod.isExternallyDetected || store.isModOperationActive(for: game))
                }
            }
            .padding(15)
        }
        .frame(minWidth: 270, idealWidth: 270, maxWidth: 270, minHeight: 360, maxHeight: 520, alignment: .topLeading)
        .borealSurface(cornerRadius: 11)
    }

    private var modDetailsPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "sidebar.right")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("Select a mod")
                .font(.headline)
            Text("Choose a row to inspect its files, status and deployment details.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(22)
        .frame(minWidth: 270, idealWidth: 270, maxWidth: 270, minHeight: 360, maxHeight: 520)
        .borealSurface(cornerRadius: 11)
    }

    private func detailList(title: String, values: [String], symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            ForEach(values, id: \.self) { value in
                Text(value)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func modVersionEditor(for mod: InstalledMod) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Version", systemImage: "number")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField("e.g. 1.0.0", text: $versionDraft)
                    .textFieldStyle(.roundedBorder)
                    .disabled(mod.isExternallyDetected || store.isModOperationActive(for: game))
                    .onSubmit { saveVersion(for: mod) }

                Button("Save") {
                    saveVersion(for: mod)
                }
                .buttonStyle(.bordered)
                .disabled(mod.isExternallyDetected || store.isModOperationActive(for: game))

                if mod.version != nil || !versionDraft.isEmpty {
                    Button("Clear") {
                        versionDraft = ""
                        store.setModVersion(nil, modID: mod.id, for: game)
                    }
                    .buttonStyle(.borderless)
                    .disabled(mod.isExternallyDetected || store.isModOperationActive(for: game))
                }
            }

            if mod.isExternallyDetected {
                Text(state?.adapter == .witcher3
                    ? "Detected files stay in place. Boreal can update this mod’s enabled state and priority in mods.settings."
                    : "External mods are read-only in Boreal.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Text("Filled in from Nexus Mods file names. You can also enter it yourself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var acceptsArchives: Bool {
        !isGTAIVGame && !isUnsupportedDefinitiveEdition && state != nil
    }

    private func enqueueImports(_ urls: [URL]) {
        importQueue.append(contentsOf: urls)
        inspectNextImport()
    }

    private func inspectNextImport() {
        guard installPreview == nil, !isInspectingImport, !importQueue.isEmpty,
              !store.isModOperationActive(for: game) else { return }
        let url = importQueue.removeFirst()
        let gameID = game.id
        isInspectingImport = true
        Task { @MainActor in
            let preview = await store.inspectModArchive(url, for: game)
            isInspectingImport = false
            if let preview, preview.gameID == gameID {
                installPreview = preview
            } else {
                // The store has already reported the unreadable archive.
                inspectNextImport()
            }
        }
    }

    private func saveVersion(for mod: InstalledMod) {
        let normalized = versionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        versionDraft = normalized
        store.setModVersion(normalized.isEmpty ? nil : normalized, modID: mod.id, for: game)
    }

    private func filteredMods(from state: ModGameState) -> [InstalledMod] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let conflictIDs = conflictedModIDs(in: state)
        let filtered = state.mods.filter { mod in
            let matchesFilter: Bool
            switch selectedFilter {
            case .all: matchesFilter = true
            case .enabled: matchesFilter = mod.enabled
            case .disabled: matchesFilter = !mod.enabled
            case .conflicts: matchesFilter = conflictIDs.contains(mod.id)
            case .content(let type): matchesFilter = mod.contentType == type
            }
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            return mod.name.localizedCaseInsensitiveContains(query)
                || mod.contentType.displayName.localizedCaseInsensitiveContains(query)
                || mod.deployStrategy.displayName.localizedCaseInsensitiveContains(query)
                || mod.version?.localizedCaseInsensitiveContains(query) == true
        }

        switch sort {
        case .priority:
            return filtered.sorted { $0.priority < $1.priority }
        case .name:
            return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .recentlyInstalled:
            return filtered.sorted { $0.installedAt > $1.installedAt }
        }
    }

    private func selectedMod(in state: ModGameState) -> InstalledMod? {
        guard let id = selectedModIDs.first else { return nil }
        return state.mods.first { $0.id == id }
    }

    private func conflictedModIDs(in state: ModGameState) -> Set<UUID> {
        Set(state.conflicts.flatMap(\.modIDs))
    }

    private func enabledBinding(for mod: InstalledMod) -> Binding<Bool> {
        Binding(
            get: { store.modState(for: game)?.mods.first(where: { $0.id == mod.id })?.enabled ?? mod.enabled },
            set: { store.setModEnabled($0, modID: mod.id, for: game) }
        )
    }

    private func synchronizeSelection() {
        guard let state = store.modState(for: game) else {
            selectedModIDs = []
            return
        }
        let visibleIDs = Set(filteredMods(from: state).map(\.id))
        selectedModIDs = selectedModIDs.intersection(visibleIDs)
        if selectedModIDs.isEmpty, let first = filteredMods(from: state).first {
            selectedModIDs = [first.id]
        }
        synchronizeVersionDraft()
    }

    private func synchronizeVersionDraft() {
        guard let state = store.modState(for: game),
              let selectedMod = selectedMod(in: state) else {
            versionDraft = ""
            return
        }
        versionDraft = selectedMod.version ?? ""
    }

    private func modDragPrefix(profileID: String) -> String {
        "boreal-mod:\(game.id.uuidString):\(profileID):"
    }

    private func reorderMods(_ items: [String], to visibleDestination: Int, visibleMods: [InstalledMod], profileID: String) {
        guard sort == .priority,
              !store.isModOperationActive(for: game),
              let state = store.modState(for: game),
              state.profileID == profileID,
              filteredMods(from: state).map(\.id) == visibleMods.map(\.id),
              (0...visibleMods.count).contains(visibleDestination),
              !items.isEmpty else { return }

        let prefix = modDragPrefix(profileID: profileID)
        let ids = items.compactMap { item -> UUID? in
            guard item.hasPrefix(prefix) else { return nil }
            return UUID(uuidString: String(item.dropFirst(prefix.count)))
        }
        guard ids.count == items.count else { return }
        let draggedIDs = Set(ids)
        let visibleIDs = Set(visibleMods.map(\.id))
        guard draggedIDs.isSubset(of: visibleIDs) else { return }

        let ordered = state.mods.sorted { $0.priority < $1.priority }
        let offsets = IndexSet(ordered.indices.filter { draggedIDs.contains(ordered[$0].id) })
        guard offsets.count == draggedIDs.count,
              !offsets.contains(where: { ordered[$0].isExternallyDetected && state.adapter != .witcher3 }) else { return }

        // Table insertion positions refer to visible rows; persistence uses the full profile.
        let destination: Int
        if visibleDestination < visibleMods.count {
            guard let index = ordered.firstIndex(where: { $0.id == visibleMods[visibleDestination].id }) else { return }
            destination = index
        } else {
            guard let last = visibleMods.last,
                  let index = ordered.firstIndex(where: { $0.id == last.id }) else { return }
            destination = index + 1
        }

        withAnimation(motion.reorder) {
            store.moveMod(from: offsets, to: destination, for: game)
        }
    }

    private func moveMod(_ mod: InstalledMod, direction: Int, state: ModGameState) {
        guard !store.isModOperationActive(for: game) else { return }
        guard !mod.isExternallyDetected || state.adapter == .witcher3 else { return }
        let ordered = state.mods.sorted { $0.priority < $1.priority }
        guard let index = ordered.firstIndex(where: { $0.id == mod.id }) else { return }
        if direction < 0 {
            guard index > 0 else { return }
            withAnimation(motion.reorder) {
                store.moveMod(from: IndexSet(integer: index), to: index, for: game)
            }
        } else {
            guard index < ordered.count - 1 else { return }
            withAnimation(motion.reorder) {
                store.moveMod(from: IndexSet(integer: index), to: index + 2, for: game)
            }
        }
    }

    private func moveModToWinningPriority(
        _ mod: InstalledMod,
        strategy: ModConflictResolutionStrategy,
        state: ModGameState
    ) {
        guard !store.isModOperationActive(for: game) else { return }
        guard strategy == .priorityFirst || strategy == .priorityLast else { return }
        let ordered = state.mods.sorted { $0.priority < $1.priority }
        guard let index = ordered.firstIndex(where: { $0.id == mod.id }) else { return }
        let destination = strategy == .priorityFirst ? 0 : ordered.count
        switch strategy {
        case .priorityFirst:
            guard index > 0 else { return }
        case .priorityLast:
            guard index < ordered.count - 1 else { return }
        default:
            return
        }
        withAnimation(motion.reorder) {
            store.moveMod(from: IndexSet(integer: index), to: destination, for: game)
        }
    }

    private func pluginsList(_ state: ModGameState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Plugin load order is independent from file priority. Boreal writes the enabled order to Skyrim’s plugins.txt during deployment; the profile remains the source of truth.")
                .font(.callout)
                .foregroundStyle(.secondary)
            pluginLimits(state.validation)
            if !state.validation.missingMasters.isEmpty || !state.validation.invalidPluginHeaders.isEmpty {
                validationProblems(state.validation)
            }
            if state.plugins.isEmpty {
                ContentUnavailableView("No plugins detected", systemImage: "list.number")
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                List {
                    Section("Manual load order") {
                        ForEach(state.plugins.sorted { $0.loadOrder < $1.loadOrder }) { plugin in
                            PluginRow(
                                plugin: plugin,
                                isBusy: store.isModOperationActive(for: game),
                                enabled: Binding(
                                    get: { store.modState(for: game)?.plugins.first(where: { $0.id == plugin.id })?.enabled ?? plugin.enabled },
                                    set: { store.setPluginEnabled($0, pluginID: plugin.id, for: game) }
                                )
                            )
                        }
                        .onMove { offsets, destination in
                            withAnimation(motion.reorder) {
                                store.movePlugin(from: offsets, to: destination, for: game)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .frame(minHeight: 260)
            }
        }
    }

    private func pluginLimits(_ validation: ModValidationReport) -> some View {
        HStack(spacing: 14) {
            Label("Full \(validation.fullPluginCount) / \(ModValidationReport.fullPluginLimit)", systemImage: "square.stack.3d.up")
                .foregroundStyle(validation.exceedsFullPluginLimit ? .red : .secondary)
            Label("Light \(validation.lightPluginCount) / \(ModValidationReport.lightPluginLimit)", systemImage: "square.stack.3d.up.fill")
                .foregroundStyle(validation.exceedsLightPluginLimit ? .red : .secondary)
        }
        .font(.caption.weight(.medium))
    }

    private func validationProblems(_ validation: ModValidationReport) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !validation.missingMasters.isEmpty {
                Label("Missing masters", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                ForEach(validation.missingMasters) { item in
                    Text("\(item.plugin) requires \(item.master)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            if !validation.invalidPluginHeaders.isEmpty {
                Label("Unreadable plugin headers", systemImage: "doc questionmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                Text(validation.invalidPluginHeaders.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private static var archiveTypes: [UTType] {
        [
            .archive,
            UTType(filenameExtension: "zip") ?? .archive,
            UTType(filenameExtension: "7z") ?? .archive,
            UTType(filenameExtension: "rar") ?? .archive,
            UTType(filenameExtension: "dazip") ?? .archive,
            UTType(filenameExtension: "dzip") ?? .data,
            UTType(filenameExtension: "pak") ?? .data
        ]
    }

    private func isGTAAdapter(_ adapter: ModGameAdapter) -> Bool {
        adapter == .gtaSanAndreas || adapter == .gtaSanAndreasDefinitiveEdition
    }
}

private struct PluginRow: View {
    let plugin: BethesdaPlugin
    let isBusy: Bool
    @Binding var enabled: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $enabled)
                .labelsHidden()
                .disabled(isBusy)
            Text("\(plugin.loadOrder + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.filename).font(.body.monospaced())
                Text(plugin.modID == nil ? "Game plugin · \(plugin.displayType)" : plugin.displayType)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !plugin.masters.isEmpty {
                Label("\(plugin.masters.count) masters", systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .help("Drag to change plugin load order")
        }
        .padding(.vertical, 3)
    }
}

private struct ModInstallPreviewSheet: View {
    let preview: ModInstallPreview
    let onCancel: () -> Void
    let onInstall: (FomodSelectionState) -> Void
    @State private var selection: FomodSelectionState

    init(preview: ModInstallPreview, onCancel: @escaping () -> Void, onInstall: @escaping (FomodSelectionState) -> Void) {
        self.preview = preview
        self.onCancel = onCancel
        self.onInstall = onInstall
        _selection = State(initialValue: preview.fomodSelection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(preview.isUpdate ? "Update Mod" : "Install Mod")
                            .font(.title2.weight(.semibold))
                        Text(preview.archiveName)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    GroupBox("Detected structure") {
                        VStack(alignment: .leading, spacing: 11) {
                            Label("\(preview.adapter.displayName) · \(preview.contentType.displayName)", systemImage: preview.canInstallAutomatically ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(preview.canInstallAutomatically ? .green : .orange)
                            if preview.fomodPlan?.steps.isEmpty ?? true {
                                previewRow("Files", value: "\(preview.fileCount)")
                                previewRow("Plugins", value: "\(preview.pluginCount)")
                            } else {
                                previewRow("Installer", value: "FOMOD")
                            }
                            previewRow("Deployment", value: preview.deployStrategy.displayName)
                            previewRow(
                                "Archive",
                                value: preview.adapter == .dragonAgeOrigins
                                    && preview.archiveName.lowercased().hasSuffix(".dazip")
                                    ? "DAZIP"
                                    : preview.format.rawValue.uppercased()
                            )
                            previewRow(
                                "Installation root",
                                value: preview.contentType == .skyrimScriptExtender
                                    ? preview.detectedRoot
                                    : "/\(preview.detectedRoot)"
                            )
                            if preview.totalSize > 0 && (preview.fomodPlan?.steps.isEmpty ?? true) {
                                previewRow("Selected files", value: ByteCountFormatter.string(fromByteCount: preview.totalSize, countStyle: .file))
                            }
                        }
                        .padding(.vertical, 5)
                    }

                    if let plan = preview.fomodPlan { fomodInstaller(plan) }

                    if !preview.requirements.isEmpty {
                        Label("Requires: \(preview.requirements.joined(separator: ", "))", systemImage: "link")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(preview.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }

                    if let version = preview.archiveDetails.version {
                        previewRow("Version", value: version)
                    }

                    if preview.isUpdate {
                        Label(
                            "An installed mod with the same name will be replaced. Its UUID, load order and enabled state will be kept.",
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }

                    Group {
                        if preview.adapter == .gtaSanAndreasDefinitiveEdition {
                            Text(preview.format == .loosePak
                                ? "Boreal will keep the .pak in its mod library, stage it safely and deploy it to the GTA SA:DE ~mods folder."
                                : "Boreal will keep the archive in its mod library, stage its PAK files safely and deploy them to the GTA SA:DE ~mods folder.")
                        } else if preview.contentType == .skyrimScriptExtender {
                            Text("Boreal will keep the archive, install the matching SKSE loader beside SkyrimSE.exe and place SKSE scripts in Data. Choose Deploy Changes before launching the game.")
                        } else if preview.isUpdate {
                            Text("Boreal will replace the staged files and automatically deploy the updated mod to the game.")
                        } else {
                            Text("Boreal will keep the archive in its mod library and stage the files separately. Nothing is copied into the game until you choose Deploy Changes.")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button("Cancel", role: .cancel, action: onCancel)
                Spacer()
                Button(preview.isUpdate ? "Update" : "Install") { onInstall(selection) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canInstall)
            }
        }
        .padding(24)
        .frame(minHeight: 390)
    }

    private var canInstall: Bool {
        preview.canInstallAutomatically && preview.fomodPlan?.selectionIssue(for: selection) == nil
    }

    @ViewBuilder
    private func fomodInstaller(_ plan: FomodInstallPlan) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label(plan.moduleName, systemImage: "slider.horizontal.3")
                    .font(.headline)
                Text(plan.steps.isEmpty ? "This installer has no optional choices." : "Choose the options to install.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(plan.presentedSteps(for: selection)) { step in
                VStack(alignment: .leading, spacing: 12) {
                    Text(step.step.name)
                        .font(.title3.weight(.semibold))
                    if !step.step.description.isEmpty {
                        Text(step.step.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(step.groups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.group.name)
                                .font(.subheadline.weight(.semibold))
                            ForEach(group.options) { option in
                                fomodOption(option, group: group.group, plan: plan)
                            }
                        }
                        .padding(12)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(.top, 4)
            }

            if let issue = plan.selectionIssue(for: selection) {
                Label(issue, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func fomodOption(_ resolved: FomodResolvedOption, group: FomodGroup, plan: FomodInstallPlan) -> some View {
        let isRadio = group.type == .selectExactlyOne || group.type == .selectAtMostOne
        let symbol: String
        if !resolved.type.isUsable {
            symbol = "xmark.circle"
        } else if isRadio {
            symbol = resolved.isSelected ? "largecircle.fill.circle" : "circle"
        } else {
            symbol = resolved.isSelected ? "checkmark.circle.fill" : "circle"
        }
        return Button {
            selection = plan.toggled(optionID: resolved.id, in: selection)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: symbol)
                    .foregroundStyle(resolved.type.isUsable && resolved.isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(resolved.option.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(resolved.type.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !resolved.option.description.isEmpty {
                        Text(resolved.option.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!resolved.type.isUsable || resolved.type.isRequired || group.type == .selectAll)
        .accessibilityLabel("\(resolved.option.name), \(resolved.type.displayName), \(resolved.isSelected ? "selected" : "not selected")")
    }

    private func previewRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.body.monospaced())
        }
    }
}
