import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
            let width = max(0, geometry.size.width - inset * 2)
            ScrollView {
                VStack(alignment: .leading, spacing: BorealSpacing.section) {
                    header(isCompact: width < 560)
                    if app.status == .needsAttention { attentionCard }
                    if !app.isInstallerOnly,
                       store.compatibilityProfile(for: app).temporalUpscaling.optiScaler.frameGenerationEnabled {
                        FrameGenerationStatusView(applicationID: app.id)
                    }
                    stats(columns: width >= 700 ? 4 : (width >= 340 ? 2 : 1))
                    if width >= 900 {
                        HStack(alignment: .top, spacing: 44) {
                            configurationSection
                            VStack(alignment: .leading, spacing: BorealSpacing.section) {
                                activitySection
                                environmentSection
                            }
                        }
                    } else {
                        configurationSection
                        activitySection
                        environmentSection
                    }
                }
                .padding(.horizontal, inset)
                .padding(.vertical, BorealSpacing.section)
                .frame(maxWidth: 1200, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .confirmationDialog("Remove \(app.name)?", isPresented: $showsRemoveConfirmation) {
            Button("Remove App and Environment", role: .destructive) { store.removeApplication(app.id); didRemove() }
            Button("Cancel", role: .cancel) { }
        } message: { Text("This removes the app from Boreal. The original setup file is not deleted.") }
        .confirmationDialog("Remove GTA SA DLSS Unlocker?", isPresented: $showsDLSSUnlockerUninstallConfirmation) {
            Button("Remove Unlocker", role: .destructive) { store.uninstallDLSSUnlocker(for: app.id) }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Boreal will disable the signature override and restore the original DLLs saved before installation.")
        }
        .alert("Rename Game", isPresented: $showsRenameDialog) {
            TextField("Game name", text: $renameValue)
            Button("Cancel", role: .cancel) { renameValue = "" }
            Button("Rename") {
                store.renameCustomApplication(app.id, to: renameValue)
                renameValue = ""
            }
            .disabled(renameValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Boreal will search Steam, Epic Games and GOG for artwork, description and other game details.")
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

    private func header(isCompact: Bool) -> some View {
        HStack(alignment: .center, spacing: isCompact ? 16 : 24) {
            AppIconView(symbol: app.iconSymbol, size: isCompact ? 72 : 112)
            VStack(alignment: .leading, spacing: 6) {
                Text(app.name)
                    .font(.system(size: isCompact ? 24 : 34, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(app.publisher).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    ApplicationStatusLabel(status: app.status)
                    if app.isInstallerOnly {
                        Label("Installer only", systemImage: "shippingbox")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }
                HStack(spacing: 10) {
                    primaryAction.buttonStyle(BorealPrimaryActionButtonStyle())
                    moreMenu
                }
                .padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
    }

    private var moreMenu: some View {
        Menu {
                Button("Compatibility Settings…", systemImage: "slider.horizontal.3") { showsCompatibilityConfigurator = true }
                if !app.isInstallerOnly, !app.isSteamRuntimeHost {
                    Button("Change Main Executable…", systemImage: "doc.badge.gearshape") {
                        selectMainExecutable()
                    }
                    .disabled(app.status == .running || app.status.isBusy)
                }
                if !app.isInstallerOnly {
                    Button("Saves…", systemImage: "externaldrive.badge.timemachine") { showsSaves = true }
                    Button("Per-game Overrides…", systemImage: "gearshape.2") { showsAdvancedGameConfiguration = true }
                }
                if !app.isInstallerOnly, !app.isSteamRuntimeHost {
                    Button("Install Patch or DLC…", systemImage: "shippingbox.and.arrow.backward") {
                        selectWindowsInstaller()
                    }
                    .disabled(app.status == .running || app.status.isBusy)
                }
                if GameLaunchCompatibility.supportsDLSSUnlocker(for: app) {
                    Divider()
                    if store.dlssUnlockerInstalled(for: app) {
                        Button("Remove GTA SA DLSS Unlocker", systemImage: "arrow.uturn.backward", role: .destructive) {
                            showsDLSSUnlockerUninstallConfirmation = true
                        }
                        .disabled(app.status == .running || app.status.isBusy)
                    } else {
                        Button("Install GTA SA DLSS Unlocker…", systemImage: "arrow.down.app") {
                            selectDLSSUnlockerArchive()
                        }
                        .disabled(app.status == .running || app.status.isBusy)
                    }
                }
                let gameActions = store.auxiliaryExecutables(for: app)
                if !gameActions.isEmpty {
                    Divider()
                    Section("Game Actions") {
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
                            .disabled(app.status == .running || app.status.isBusy)
                        }
                    }
                }
                Divider()
                Button("Show in Finder", systemImage: "folder") { revealExecutable() }
                if isCustomInstalled {
                    Button("Rename Game…", systemImage: "pencil") {
                        renameValue = app.name
                        showsRenameDialog = true
                    }
                }
                if app.status == .running {
                    Button("Force Quit", systemImage: "xmark.octagon", role: .destructive) { store.forceQuit(app.id) }
                }
                if developerMode, let environment = store.environment(id: app.environmentID) {
                    Divider()
                    Button("Environment Inspector…", systemImage: "stethoscope") { showsEnvironmentInspector = true }
                    Button("Open C: Drive", systemImage: "externaldrive") { openCDrive(environment) }
                    Button("View Logs", systemImage: "doc.text.magnifyingglass") { openLogs(environment) }
                }
                Divider()
                Button("Remove App…", systemImage: "trash", role: .destructive) { showsRemoveConfirmation = true }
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

    private func stats(columns: Int) -> some View {
        let isAvailable = store.environment(id: app.environmentID) != nil
        return BorealStatRow(columns: columns) {
            BorealStat(
                title: "Compatibility",
                value: String(localized: app.compatibility.localizedTitle),
                detail: compatibilityDetail,
                tone: app.compatibility.tone,
                symbol: app.compatibility.symbol
            )
            BorealStat(
                title: "Environment",
                value: app.windowsVersion,
                detail: isAvailable ? String(localized: "Ready") : String(localized: "Unavailable"),
                tone: isAvailable ? .neutral : .critical,
                symbol: isAvailable ? nil : "xmark.circle.fill"
            )
            BorealStat(title: "Graphics", value: app.graphics, detail: graphicsSummary)
            BorealStat(
                title: "Storage",
                value: store.formattedBytes(app.storageBytes),
                detail: String(localized: "Application and environment data")
            )
        }
    }

    private var compatibilityDetail: String {
        if let profile = app.communityCompatibility { return "Wine · \(profile.tier.title)" }
        return app.compatibility == .unknown
            ? String(localized: "No unambiguous compatibility result found.")
            : String(localized: "Configuration verified by Boreal.")
    }

    private var configurationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            BorealSectionHeader("Configuration") {
                Button("Configure Wine…") { showsCompatibilityConfigurator = true }
                    .disabled(app.status == .running || app.status.isBusy)
            }
            VStack(spacing: 0) {
                DetailRow(title: "Windows version", value: app.windowsVersion, symbol: "rectangle.on.rectangle")
                DetailRow(title: "Graphics", value: app.graphics, symbol: "display")
                DetailRow(title: "Environment", value: store.environment(id: app.environmentID)?.name ?? "Unavailable", symbol: "externaldrive")
                DetailRow(title: app.isInstallerOnly ? "Installer" : String(localized: "Main executable"), value: URL(fileURLWithPath: app.executablePath).lastPathComponent, symbol: app.isInstallerOnly ? "shippingbox" : "doc.badge.gearshape")
                ForEach(store.auxiliaryExecutables(for: app)) { action in
                    DetailRow(
                        title: action.role.displayName,
                        value: URL(fileURLWithPath: action.executablePath).lastPathComponent,
                        symbol: action.role.symbol
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isCustomInstalled: Bool {
        !app.isSteamRuntimeHost && (app.storeProvider == nil || app.usesStoreMetadataOnly)
    }

    private func selectWindowsInstaller() {
        let panel = NSOpenPanel()
        panel.title = "Install Patch or DLC for \(app.name)"
        panel.message = "Choose a Windows installer to run inside \(app.name)’s existing environment."
        panel.prompt = "Run Installer"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "exe") ?? .data,
            UTType(filenameExtension: "msi") ?? .data,
        ]
        guard panel.runModal() == .OK, let installer = panel.url else { return }
        store.runWindowsInstaller(installer, for: app.id)
    }

    private func selectMainExecutable() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Change Main Executable")
        panel.message = String(localized: "Choose the Windows executable Boreal should start with the main Play action.")
        panel.prompt = String(localized: "Use as Main")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe") ?? .data]
        panel.directoryURL = URL(fileURLWithPath: app.executablePath).deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
        store.setPrimaryExecutable(url, for: app.id)
    }

    private func selectDLSSUnlockerArchive() {
        let panel = NSOpenPanel()
        panel.title = "Install GTA SA DLSS Unlocker"
        panel.message = "Choose the ZIP downloaded from the linked mod page. Boreal will validate and install only the unlocker files."
        panel.prompt = "Install Unlocker"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let archive = panel.url else { return }
        store.installDLSSUnlocker(archive, for: app.id)
    }

    @ViewBuilder private var primaryAction: some View {
        switch app.status {
        case .running:
            Button("Stop", systemImage: "stop.fill") { store.toggleRunning(app.id) }
                .keyboardShortcut(.space, modifiers: [.command])
        case .preparing, .starting, .installing:
            Button(app.status == .starting ? "Starting…" : "Preparing…", systemImage: "hourglass") { }
                .disabled(true)
        case .needsAttention:
            Button("Try Again", systemImage: "arrow.clockwise") { store.retry(app.id) }
                .keyboardShortcut(.defaultAction)
        case .unavailable:
            Button("Unavailable", systemImage: "xmark.circle") { }.disabled(true)
        case .ready:
            Button(app.isInstallerOnly ? "Run Installer" : "Open", systemImage: "play.fill") { store.toggleRunning(app.id) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private var attentionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("\(app.name) couldn’t open")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.headline)
            Text("Boreal prepared the Windows environment, but the application exited unexpectedly.")
            HStack {
                Button("Try Again", systemImage: "arrow.clockwise") { store.retry(app.id) }
                    .buttonStyle(.borderedProminent)
                if canRecreateWithGPTK {
                    Button("Recreate Environment with GPTK", systemImage: "arrow.triangle.2.circlepath") {
                        store.recreateEnvironment(app.id, with: .gamePortingToolkit)
                    }
                }
                if let detail = app.lastErrorDetail {
                    DisclosureGroup("Details") {
                        Text(detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding(.top, 6)
                    }
                }
            }
            if let diagnosis = store.lastLaunchDiagnoses[app.id] {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Likely cause: \(diagnosis.summary)")
                        .font(.subheadline.weight(.medium))
                    Text("\(diagnosis.category.rawValue) · \(diagnosis.confidence.rawValue) confidence")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let evidence = diagnosis.evidence.first {
                        Text("Evidence: \(evidence.detail)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
    }

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            BorealSectionHeader("Activity")
            VStack(spacing: 0) {
                DetailRow(title: "Last opened", value: app.lastOpened?.formatted(date: .abbreviated, time: .shortened) ?? "Never", symbol: "clock")
                DetailRow(title: "Last result", value: app.lastResult ?? "No activity yet", symbol: "checkmark.circle")
                DetailRow(title: "Runtime", value: store.environment(id: app.environmentID)?.runtime ?? "Unavailable", symbol: "gearshape.2")
                if let code = app.lastExitCode, developerMode {
                    DetailRow(title: "Exit code", value: String(code), symbol: "terminal")
                }
            }
            if developerMode, let launchPlan = store.launchPlanDiagnostics(for: app.id) {
                DisclosureGroup("Last LaunchPlan") {
                    ScrollView(.horizontal) {
                        Text(launchPlan)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.top, 5)
                    }
                    .frame(maxHeight: 180)
                }
            }
        }
    }

    @ViewBuilder private var environmentSection: some View {
        if let environment = store.environment(id: app.environmentID) { environmentDetails(environment) }
    }

    private func environmentDetails(_ environment: WindowsEnvironment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            BorealSectionHeader("Environment")
            VStack(spacing: 0) {
                DetailRow(title: "Windows", value: environment.windowsVersion, symbol: "rectangle.on.rectangle")
                DetailRow(title: "Status", value: "Ready", symbol: "checkmark.circle")
                DetailRow(title: "Created", value: environment.createdAt.formatted(date: .abbreviated, time: .omitted), symbol: "calendar")
                DetailRow(title: "Storage", value: store.formattedBytes(environment.storageBytes), symbol: "internaldrive")
            }
            ViewThatFits(in: .horizontal) {
                HStack { environmentActions(environment) }
                VStack(alignment: .leading) { environmentActions(environment) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func environmentActions(_ environment: WindowsEnvironment) -> some View {
        Button("Open C: Drive", systemImage: "folder") { openCDrive(environment) }
        if canRecreateWithGPTK {
            Button("Recreate Environment with GPTK", systemImage: "arrow.triangle.2.circlepath") {
                store.recreateEnvironment(app.id, with: .gamePortingToolkit)
            }
        }
        if developerMode {
            Button("Reveal Environment in Finder", systemImage: "finder") {
                if let root = environment.rootPath { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)]) }
            }
            Button("View Logs", systemImage: "doc.text.magnifyingglass") { openLogs(environment) }
        }
    }

    private var canRecreateWithGPTK: Bool {
        app.storeProvider == .gog
            && app.storeExternalID == "2022341186"
            && store.runtimeEngine(for: app) != .gamePortingToolkit
            && app.status != .running
            && !app.status.isBusy
    }

    private var graphicsSummary: String {
        let profile = store.compatibilityProfile(for: app)
        let api = profile.graphicsAPI ?? GameGraphicsProfiles.profile(for: app)?.defaultAPI ?? .automatic
        return "\(api.displayName) · \(profile.graphicsBackend.displayName) translation"
    }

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
