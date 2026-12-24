import AppKit
import SwiftUI

/// Page of an app added by hand, without details from a store.
struct AppDetailView: View {
    @Environment(BorealStore.self) private var store
    let app: WindowsApplication
    let didRemove: () -> Void
    @State private var showsRemoveConfirmation = false
    @State private var showsRenameDialog = false
    @State private var renameValue = ""
    @State private var showsCompatibilityConfigurator = false
    @State private var showsEnvironmentInspector = false
    @State private var showsSaves = false
    @State private var showsAdvancedGameConfiguration = false
    @State private var showsDLSSUnlockerUninstallConfirmation = false
    @AppStorage("developerMode") private var developerMode = false

    var body: some View {
        GeometryReader { geometry in
            let inset = BorealSpacing.pageInset(for: geometry.size.width)
            let width = min(max(0, geometry.size.width - inset * 2), 980)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header.borealEntrance()
                    if store.showsLaunchProblem(for: app) {
                        GameLaunchProblemView(application: app) { showsEnvironmentInspector = true }
                    }
                    GameDetailStatStrip(stats: stats, width: width).borealEntrance(step: 1)
                    launchCard.borealEntrance(step: 2)
                    if isGame, store.compatibilityProfile(for: app).temporalUpscaling.optiScaler.frameGenerationEnabled {
                        FrameGenerationStatusView(applicationID: app.id)
                    }
                    if let environment { environmentCard(environment).borealEntrance(step: 3) }
                    if developerMode { diagnosticsCard }
                }
                .frame(width: width, alignment: .leading)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
        }
        .confirmationDialog(Text(.Library.removeApplication(app.name)), isPresented: $showsRemoveConfirmation) {
            Button(.Library.removeAppAndEnvironment, role: .destructive) {
                store.removeApplication(app.id)
                didRemove()
            }
            Button(.Library.cancel, role: .cancel) {}
        } message: {
            Text(.Library.removeAppMessage)
        }
        .confirmationDialog(Text(.Library.removeUnlockerTitle), isPresented: $showsDLSSUnlockerUninstallConfirmation) {
            Button(.Library.removeUnlocker, role: .destructive) { store.uninstallDLSSUnlocker(for: app.id) }
            Button(.Library.cancel, role: .cancel) {}
        } message: {
            Text(.Library.removeUnlockerMessage)
        }
        .alert(Text(.Library.renameGameTitle), isPresented: $showsRenameDialog) {
            TextField(text: $renameValue) { Text(.Library.gameName) }
            Button(.Library.cancel, role: .cancel) { renameValue = "" }
            Button(.Library.rename) {
                store.renameCustomApplication(app.id, to: renameValue)
                renameValue = ""
            }
            .disabled(renameValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text(.Library.renameGameMessage)
        }
        .sheet(isPresented: $showsCompatibilityConfigurator) {
            WineCompatibilityConfigurator(application: store.application(id: app.id) ?? app)
        }
        .sheet(isPresented: $showsEnvironmentInspector) {
            EnvironmentInspectorView(application: store.application(id: app.id) ?? app)
        }
        .sheet(isPresented: $showsSaves) {
            GameSavesView(application: store.application(id: app.id) ?? app)
        }
        .sheet(isPresented: $showsAdvancedGameConfiguration) {
            GameAdvancedConfigurationView(application: store.application(id: app.id) ?? app)
        }
    }

    private var environment: WindowsEnvironment? { store.environment(id: app.environmentID) }

    /// Neither a setup file nor the hidden host of the Windows Steam client.
    private var isGame: Bool { !app.isInstallerOnly && !app.isSteamRuntimeHost }

    private var isBusy: Bool { app.status == .running || app.status.isBusy }

    private var isCustomInstalled: Bool {
        !app.isSteamRuntimeHost && (app.storeProvider == nil || app.usesStoreMetadataOnly)
    }

    /// The one GOG game known to need the Game Porting Toolkit instead of Wine.
    private var canRecreateWithGPTK: Bool {
        app.storeProvider == .gog
            && app.storeExternalID == "2022341186"
            && store.runtimeEngine(for: app) != .gamePortingToolkit
            && !isBusy
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 22) {
            AppIconView(symbol: app.iconSymbol, size: 104)
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: app.name)
                    .font(.largeTitle.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if !app.publisher.isEmpty { Text(verbatim: app.publisher).foregroundStyle(.secondary) }
                if app.isInstallerOnly {
                    Label(.Library.installerOnly, systemImage: "shippingbox.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ApplicationStatusLabel(status: app.status)
                }
                HStack(spacing: 10) {
                    primaryAction
                        .buttonStyle(BorealPrimaryActionButtonStyle())
                    moreActionsMenu
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var primaryAction: some View {
        switch app.status {
        case .running:
            Button(.Library.stop, systemImage: "stop.fill") { store.toggleRunning(app.id) }
        case .preparing, .installing:
            Button(.Library.preparing, systemImage: "hourglass") {}.disabled(true)
        case .starting:
            Button(.Library.starting, systemImage: "hourglass") {}.disabled(true)
        case .needsAttention:
            Button(.Library.retry, systemImage: "arrow.clockwise") { store.retry(app.id) }
                .keyboardShortcut(.defaultAction)
        case .unavailable:
            Button(.Library.unavailable, systemImage: "xmark.circle") {}.disabled(true)
        case .ready:
            Button(app.isInstallerOnly ? .Library.runInstaller : .Library.play, systemImage: "play.fill") { store.toggleRunning(app.id) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private var moreActionsMenu: some View {
        Menu {
            Section {
                Button(.Library.compatibilitySettings, systemImage: "slider.horizontal.3") { showsCompatibilityConfigurator = true }
                if !app.isInstallerOnly {
                    Button(.Library.savesAction, systemImage: "externaldrive.badge.timemachine") { showsSaves = true }
                    Button(.Library.perGameOverrides, systemImage: "gearshape.2") { showsAdvancedGameConfiguration = true }
                }
                if isGame {
                    Button(.Library.changeMainExecutable, systemImage: "doc.badge.gearshape") {
                        GameFilePanels.selectMainExecutable(for: app, store: store)
                    }
                    .disabled(isBusy)
                    Button(.Library.installPatchOrDLC, systemImage: "shippingbox.and.arrow.backward") {
                        GameFilePanels.selectWindowsInstaller(for: app, store: store)
                    }
                    .disabled(isBusy)
                }
                if GameLaunchCompatibility.supportsDLSSUnlocker(for: app) {
                    if store.dlssUnlockerInstalled(for: app) {
                        Button(.Library.removeUnlockerAction, systemImage: "arrow.uturn.backward", role: .destructive) {
                            showsDLSSUnlockerUninstallConfirmation = true
                        }
                        .disabled(isBusy)
                    } else {
                        Button(.Library.installUnlockerAction, systemImage: "arrow.down.app") {
                            GameFilePanels.selectDLSSUnlockerArchive(for: app, store: store)
                        }
                        .disabled(isBusy)
                    }
                }
            }
            GameAuxiliaryExecutablesSection(application: app, isDisabled: isBusy)
            Section {
                Button(.Library.showInFinder, systemImage: "folder", action: revealExecutable)
                if isCustomInstalled {
                    Button(.Library.renameGame, systemImage: "pencil") {
                        renameValue = app.name
                        showsRenameDialog = true
                    }
                }
                if developerMode, environment != nil {
                    Button(.Library.environmentInspector, systemImage: "stethoscope") { showsEnvironmentInspector = true }
                }
            }
            Section {
                if app.status == .running {
                    Button(.Library.forceQuit, systemImage: "xmark.octagon", role: .destructive) { store.forceQuit(app.id) }
                }
                Button(.Library.removeApp, systemImage: "trash", role: .destructive) { showsRemoveConfirmation = true }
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

    // MARK: Content

    private var stats: [GameDetailStat] {
        [
            GameDetailStat(
                id: "compatibility",
                title: .Library.compatibilityTitle,
                value: String(localized: app.compatibility.localizedTitle),
                caption: app.communityCompatibility.map { String(localized: $0.tier.localizedTitle) },
                symbol: app.compatibility.symbol,
                tint: app.compatibility.tint
            ),
            GameDetailStat(
                id: "opened",
                title: .Library.lastPlayed,
                value: app.lastOpened?.formatted(date: .abbreviated, time: .omitted) ?? String(localized: .Library.never),
                caption: app.lastOpened?.formatted(date: .omitted, time: .shortened),
                symbol: "clock"
            ),
            GameDetailStat(
                id: "storage",
                title: .Library.onDisk,
                value: store.formattedBytes(app.storageBytes),
                symbol: "internaldrive"
            ),
        ]
    }

    private var launchCard: some View {
        let profile = store.compatibilityProfile(for: app)
        let api = profile.graphicsAPI ?? GameGraphicsProfiles.profile(for: app)?.defaultAPI ?? .automatic
        return GameDetailCard(
            .Library.launchPlanTitle,
            symbol: "slider.horizontal.3",
            actionTitle: isBusy ? nil : .Library.changeSettings,
            action: { showsCompatibilityConfigurator = true }
        ) {
            GameDetailFact(
                app.isInstallerOnly ? .Library.installerFile : .Library.executable,
                value: URL(fileURLWithPath: app.executablePath).lastPathComponent,
                symbol: app.isInstallerOnly ? "shippingbox" : "doc"
            )
            GameDetailFact(.Library.runtime, value: environment?.runtime ?? String(localized: .Library.unavailable), symbol: "gearshape.2")
            GameDetailFact(.Library.windowsVersion, value: app.windowsVersion, symbol: "window.ceiling")
            GameDetailFact(.Library.graphics, value: "\(app.graphics) · \(profile.graphicsBackend.displayName)", symbol: "display")
            GameDetailFact(
                .Library.gameAPI,
                value: api == .automatic ? String(localized: .Library.automatic) : api.displayName,
                symbol: "square.3.layers.3d"
            )
        }
    }

    private func environmentCard(_ environment: WindowsEnvironment) -> some View {
        GameDetailCard(.Library.windowsEnvironment, symbol: "shippingbox") {
            GameDetailFact(.Library.environmentName, value: environment.name, symbol: "tag")
            GameDetailFact(.Library.onDisk, value: store.formattedBytes(environment.storageBytes), symbol: "internaldrive")
            GameDetailFact(.Library.created, value: environment.createdAt.formatted(date: .abbreviated, time: .omitted), symbol: "calendar")
            HStack(spacing: 10) {
                Button(.Library.openCDrive, systemImage: "externaldrive") { openCDrive(environment) }
                if canRecreateWithGPTK {
                    Button(.Library.recreateWithGPTK, systemImage: "arrow.triangle.2.circlepath") {
                        store.recreateEnvironment(app.id, with: .gamePortingToolkit)
                    }
                }
                if developerMode {
                    Button(.Library.showInFinder, systemImage: "folder") {
                        if let root = environment.rootPath {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)])
                        }
                    }
                    Button(.Library.viewLogs, systemImage: "doc.text.magnifyingglass") { openLogs(environment) }
                }
            }
        }
    }

    private var diagnosticsCard: some View {
        GameDetailCard(.Library.diagnostics, symbol: "stethoscope") {
            GameDetailFact(.Library.lastResult, value: app.lastResult ?? "—", symbol: "flag.checkered")
            if let code = app.lastExitCode {
                GameDetailFact(.Library.exitCode, value: String(code), symbol: "terminal")
            }
            if let launchPlan = store.launchPlanDiagnostics(for: app.id) {
                DisclosureGroup {
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: launchPlan)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(.top, 6)
                    }
                    .frame(maxHeight: 220)
                } label: {
                    Text(.Library.lastLaunchPlan)
                }
            }
        }
    }

    // MARK: Files

    private func revealExecutable() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.executablePath)])
    }

    private func openCDrive(_ environment: WindowsEnvironment) {
        guard let prefix = environment.prefixPath else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: prefix).appending(path: "drive_c"))
    }

    private func openLogs(_ environment: WindowsEnvironment) {
        guard let logs = environment.logsPath else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: logs))
    }
}
