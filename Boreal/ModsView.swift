import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Mods section of a game page: profile, deployment and the mod library.
struct ModsView: View {
    private enum Section: Hashable { case mods, plugins }

    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: StoreLibraryGame
    let width: CGFloat

    @State private var section: Section = .mods
    @State private var query = ModLibraryQuery()
    @State private var snapshots = ModLibrarySnapshotCache()
    @State private var showsImporter = false
    @State private var installPreview: ModInstallPreview?
    /// Archives waiting for their turn: each one is checked and confirmed separately.
    @State private var importQueue: [URL] = []
    @State private var isInspectingImport = false
    @State private var isDropTarget = false
    @State private var showsNewProfile = false
    @State private var newProfileName = ""

    private var state: ModGameState? { store.modState(for: game) }
    private var isBusy: Bool { store.isModOperationActive(for: game) }

    var body: some View {
        let snapshot = state.map(snapshots.snapshot)
        VStack(alignment: .leading, spacing: BorealSpacing.group) {
            if isGTAIV {
                GTAIVCompatibilityPatchCard(game: game)
            } else if GTASAModLoaderAdapter.isDefinitiveEdition(game: game), !store.supportsMods(for: game) {
                unsupportedEditionNotice
            } else if let snapshot {
                library(snapshot)
            } else if isBusy {
                ProgressView { Text(verbatim: store.modOperationMessage(for: game) ?? String(localized: .Mods.loading)) }
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                unavailable
            }
        }
        .task(id: game.id) {
            section = .mods
            query = ModLibraryQuery()
            importQueue = []
            refresh()
        }
        .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).stateChange, value: snapshot?.pendingChanges ?? false)
        .fileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: importedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            enqueueImports(urls)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard acceptsArchives else { return false }
            let archives = urls.filter { url in
                guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
                return importedContentTypes.contains { type.conforms(to: $0) }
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
        .onChange(of: isBusy) { _, isBusy in
            if !isBusy { inspectNextImport() }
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
        }
        .alert(Text(.Mods.newProfileTitle), isPresented: $showsNewProfile) {
            TextField(text: $newProfileName) { Text(.Mods.profileName) }
            Button(.Library.cancel, role: .cancel) { newProfileName = "" }
            Button(.Mods.create) {
                store.createModProfile(named: newProfileName, for: game)
                newProfileName = ""
            }
            .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text(.Mods.newProfileMessage)
        }
    }

    private var isGTAIV: Bool { GTAIVModAdapter.supports(game: game) }

    private func refresh() {
        if isGTAIV {
            store.refreshGTAIVXLiveLess(for: game)
        } else {
            store.refreshMods(for: game)
        }
    }

    // MARK: Import

    private var importedContentTypes: [UTType] { state?.adapter.importedContentTypes ?? [.archive] }

    private var acceptsArchives: Bool { !isGTAIV && state != nil }

    private func enqueueImports(_ urls: [URL]) {
        importQueue.append(contentsOf: urls)
        inspectNextImport()
    }

    private func inspectNextImport() {
        guard installPreview == nil, !isInspectingImport, !importQueue.isEmpty, !isBusy else { return }
        let url = importQueue.removeFirst()
        let inspectedGame = game
        isInspectingImport = true
        Task {
            let preview = await store.inspectModArchive(url, for: inspectedGame)
            isInspectingImport = false
            if let preview, inspectedGame.id == game.id {
                installPreview = preview
            } else {
                if let preview { store.discardModInstallPreview(preview) }
                // The store has already reported an unreadable archive.
                inspectNextImport()
            }
        }
    }

    // MARK: Library

    @ViewBuilder private func library(_ snapshot: ModLibrarySnapshot) -> some View {
        let state = snapshot.state
        let health = store.modDeploymentHealth(for: game)
        toolbar(state)
        if let message = store.modOperationMessage(for: game) { progress(message) }
        stats(snapshot, health: health)
        if let health, health.hasProblems {
            ModDeploymentProblemsNotice(
                health: health,
                showPlugins: state.adapter == .skyrimSpecialEdition && section != .plugins ? { section = .plugins } : nil
            )
        }
        if snapshot.pendingChanges { pendingChanges(snapshot) }
        if let runtime = state.runtime, state.adapter == .gtaSanAndreas, runtime.lacksComponents {
            GTAModRuntimeCard(game: game, runtime: runtime)
        }
        if state.adapter == .skyrimSpecialEdition {
            Picker(selection: $section) {
                Text(.Mods.title).tag(Section.mods)
                Text(.Mods.plugins).tag(Section.plugins)
            } label: {
                Text(.Mods.sectionPicker)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
        }
        if section == .plugins, state.adapter == .skyrimSpecialEdition {
            ModPluginsView(game: game, snapshot: snapshot)
        } else {
            ModLibraryView(game: game, snapshot: snapshot, width: width, query: $query) { showsImporter = true }
        }
        notes(state)
    }

    private func toolbar(_ state: ModGameState) -> some View {
        HStack(spacing: 10) {
            Menu {
                Picker(selection: Binding(
                    get: { state.profileID },
                    set: { store.switchModProfile(to: $0, for: game) }
                )) {
                    ForEach(store.modProfiles(for: game)) { profile in
                        Text(verbatim: profile.name).tag(profile.id)
                    }
                } label: {
                    Text(.Mods.profile)
                }
                .pickerStyle(.inline)
                Divider()
                Button(.Mods.newProfile, systemImage: "plus") { showsNewProfile = true }
            } label: {
                Label(.Mods.profileMenu(state.profileName), systemImage: "person.crop.square")
                    .lineLimit(1)
            }
            .fixedSize()
            .disabled(isBusy)
            .help(Text(.Mods.profileHelp))
            Spacer(minLength: 0)
            if let nexusURL = state.adapter.nexusURL {
                Button { NSWorkspace.shared.open(nexusURL) } label: {
                    Label { Text(verbatim: "Nexus Mods") } icon: { Image(systemName: "safari") }
                }
                .help(Text(.Mods.nexusHelp))
            }
            Button(.Mods.importMod, systemImage: "arrow.down.to.line") { showsImporter = true }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy)
        }
    }

    private func progress(_ message: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(verbatim: message).font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func stats(_ snapshot: ModLibrarySnapshot, health: ModDeploymentHealth?) -> some View {
        let state = snapshot.state
        let status = ModDeploymentStatus(snapshot: snapshot, health: health)
        let conflicted = snapshot.conflictedModCount
        return BorealStatRow(columns: width >= 700 ? 4 : (width >= 340 ? 2 : 1)) {
            BorealStat(title: .Mods.enabledMods, value: String(localized: .Mods.enabledOfTotal(state.activeModCount, state.mods.count)))
            BorealStat(
                title: .Mods.deployment,
                value: String(localized: status.title),
                detail: state.deployment.deployedAt?.formatted(date: .abbreviated, time: .shortened),
                tone: status.tone,
                symbol: status.symbol
            )
            BorealStat(
                title: .Mods.modsInConflict,
                value: conflicted.formatted(),
                detail: conflicted > 0 ? String(localized: .Mods.conflictFiles(snapshot.conflictFileCount)) : nil,
                tone: .attention,
                symbol: conflicted > 0 ? "exclamationmark.triangle.fill" : nil
            )
            if state.adapter == .skyrimSpecialEdition {
                let validation = snapshot.validation
                let exceeds = validation.exceedsFullPluginLimit || validation.exceedsLightPluginLimit
                BorealStat(
                    title: .Mods.plugins,
                    value: "\(validation.fullPluginCount) / \(ModValidationReport.fullPluginLimit)",
                    detail: String(localized: .Mods.lightPlugins(validation.lightPluginCount, ModValidationReport.lightPluginLimit)),
                    tone: .critical,
                    symbol: exceeds ? "exclamationmark.triangle.fill" : nil
                )
            } else {
                BorealStat(title: .Mods.managedFiles, value: health?.managedFileCount.formatted() ?? "—")
            }
        }
    }

    private func pendingChanges(_ snapshot: ModLibrarySnapshot) -> some View {
        // Skyrim refuses to deploy until its plugin problems are solved.
        let isBlocked = snapshot.state.adapter == .skyrimSpecialEdition && snapshot.validation.isBlocking
        return ModNotice(
            .Mods.pendingTitle,
            message: Text(isBlocked ? .Mods.pendingBlocked : .Mods.pendingMessage),
            symbol: "circle.dotted"
        ) {
            Button(.Mods.deploy, systemImage: "arrow.down.app") { store.deployMods(for: game) }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy || isBlocked)
        }
        .transition(.opacity)
    }

    @ViewBuilder private func notes(_ state: ModGameState) -> some View {
        if let runtime = state.runtime, state.adapter == .gtaSanAndreas, !runtime.lacksComponents {
            GTAModRuntimeCard(game: game, runtime: runtime)
        }
        if state.adapter == .witcher3 {
            if let installationRoot = store.installedLocation(for: game),
               let gameRoot = Witcher3Adapter.gameRoot(installationRoot: installationRoot, executable: nil) {
                Witcher3GraphicsFixSection(
                    gameRoot: gameRoot,
                    isD3DMetalEnabled: store.isWitcher3GraphicsFixReady(for: game),
                    isGameActive: store.linkedApplication(for: game).map { $0.status == .running || $0.status.isBusy } ?? false,
                    isModOperationActive: isBusy
                )
            }
            Witcher3LoadOrderCard()
        }
    }

    // MARK: Unavailable

    private var unsupportedEditionNotice: some View {
        ModNotice(
            .Mods.definitiveTitle,
            message: Text(.Mods.definitiveMessage),
            symbol: "exclamationmark.triangle.fill"
        ) {
            if let installation = store.installedLocation(for: game) {
                Button(.Mods.openGameFiles, systemImage: "folder") { NSWorkspace.shared.open(installation) }
            }
        }
    }

    private var unavailable: some View {
        ContentUnavailableView {
            Label(.Mods.unavailableTitle, systemImage: "shippingbox")
        } description: {
            Text(.Mods.unavailableMessage)
        } actions: {
            Button(.Library.retry, systemImage: "arrow.clockwise", action: refresh)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }
}
