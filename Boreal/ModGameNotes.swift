import SwiftUI

/// Components GTA San Andreas needs before it can load mods.
struct GTAModRuntimeCard: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let runtime: ModRuntimeState

    var body: some View {
        GameDetailCard(.Mods.runtimeTitle, symbol: "wrench.and.screwdriver") {
            Label(runtime.compatibility.localizedTitle, systemImage: runtime.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(runtime.isReady ? .green : .orange)
            component("ASI Loader", isInstalled: runtime.asiLoaderInstalled)
            component("Mod Loader", isInstalled: runtime.modLoaderInstalled)
            component("CLEO", isInstalled: runtime.cleoInstalled)
            if let explanation {
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !runtime.asiLoaderInstalled || !runtime.modLoaderInstalled {
                Text(.Mods.runtimeRepairHint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let hash = runtime.executableHash {
                DisclosureGroup {
                    Text(verbatim: "SHA-256: \(hash)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                } label: {
                    Text(.Library.technicalDetails).font(.callout)
                }
            }
            Button(.Mods.runtimeRepair, systemImage: "wrench.and.screwdriver") { store.repairModdingRuntime(for: game) }
                .disabled(store.isModOperationActive(for: game))
        }
    }

    private var explanation: LocalizedStringResource? {
        if runtime.executablePath == nil { return .Mods.runtimeNoExecutable }
        return runtime.executableVersion == nil ? .Mods.runtimeVersionHint : nil
    }

    private func component(_ name: String, isInstalled: Bool) -> some View {
        HStack {
            Text(verbatim: name)
            Spacer()
            Label(isInstalled ? .Mods.componentInstalled : .Mods.componentMissing, systemImage: isInstalled ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isInstalled ? .green : .secondary)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// How Boreal orders The Witcher 3 mods, and what it leaves to the player.
struct Witcher3LoadOrderCard: View {
    var body: some View {
        GameDetailCard(.Mods.witcherOrderTitle, symbol: "arrow.triangle.branch") {
            Group {
                Text(.Mods.witcherOrderMessage)
                Text(.Mods.witcherScripts)
                Text(.Mods.witcherWorkshop)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            ScriptMergerLink()
        }
    }
}

/// GTA IV gets one compatibility patch instead of a mod library.
struct GTAIVCompatibilityPatchCard: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame

    var body: some View {
        let status = store.gtaIVXLiveLessStatus(for: game)
        let isBusy = store.isModOperationActive(for: game)
        let isGameActive = store.linkedApplication(for: game).map { $0.status == .running || $0.status.isBusy } ?? false
        GameDetailNotice(title: Text(.Mods.xliveWarningTitle), message: Text(.Mods.xliveWarning), symbol: "exclamationmark.triangle.fill")
        GameDetailCard(.Mods.xliveTitle, symbol: "wrench.and.screwdriver") {
            Text(.Mods.xliveMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if status == .checking {
                ProgressView { Text(.Mods.xliveChecking) }.controlSize(.small)
            } else {
                Label(status.message, systemImage: status.symbol)
                    .foregroundStyle(status.tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isBusy {
                ProgressView { Text(.Mods.xliveInstalling) }.controlSize(.small)
            }
            if isGameActive {
                Text(.Mods.closeGameFirst).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button(status == .installed ? .Mods.xliveReinstall : .Mods.xliveInstall, systemImage: "arrow.down.circle") {
                    store.installGTAIVXLiveLess(for: game)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isGameActive || isBusy || !status.allowsInstallation)
                if status == .installed {
                    Button(.Mods.restoreOriginal, systemImage: "arrow.uturn.backward") {
                        store.restoreOriginalGTAIVXLiveLess(for: game)
                    }
                    .disabled(isGameActive || isBusy)
                }
                Spacer(minLength: 0)
                if let url = URL(string: "https://appdb.winehq.org/objectManager.php?sClass=application&iId=8757") {
                    Link(destination: url) { Text(verbatim: "WineHQ AppDB") }.font(.callout)
                }
            }
        }
    }
}

extension GTAIVXLiveLessStatus {
    var allowsInstallation: Bool {
        switch self {
        case .notInstalled, .installed, .missingFile: true
        case .checking, .unavailable, .externallyModified, .invalidReceipt: false
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .checking: .Mods.xliveChecking
        case .unavailable: .Mods.xliveUnavailable
        case .notInstalled: .Mods.xliveNotInstalled
        case .installed: .Mods.xliveInstalled
        case .missingFile: .Mods.xliveMissing
        case .externallyModified: .Mods.xliveModified
        case .invalidReceipt: .Mods.xliveNoRecord
        }
    }

    var symbol: String {
        switch self {
        case .checking: "arrow.triangle.2.circlepath"
        case .unavailable: "folder.badge.questionmark"
        case .notInstalled: "circle"
        case .installed: "checkmark.circle.fill"
        case .missingFile, .externallyModified, .invalidReceipt: "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .installed: .green
        case .checking, .unavailable, .notInstalled: .secondary
        case .missingFile, .externallyModified, .invalidReceipt: .orange
        }
    }
}
