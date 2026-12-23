import AppKit
import SwiftUI

struct StorageSettingsView: View {
    @Environment(BorealStore.self) private var store
    @AppStorage(BorealStore.gameInstallationRootDefaultsKey) private var customGameLocation = ""
    @AppStorage(ApplicationDataLocation.pendingPathKey) private var pendingDataLocation = ""
    @State private var locationError: String?
    @State private var report: BorealStorageReport?
    @State private var isScanning = false
    @State private var scanAgainWhenFinished = false

    private let categories: [BorealStorageCategory] = [.games, .environments, .runtimes, .caches, .downloads, .logs, .snapshots, .saveBackups]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                applicationDataLocationCard
                gameLocationCard
                overviewCard
                automaticCleanupCard
                if let report {
                    categoryCards(report)
                    safetyCard
                } else if isScanning {
                    loadingCard
                } else {
                    emptyCard
                }
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await scan() }
        .onChange(of: store.automaticStorageMaintenanceSummary) { _, _ in
            Task { await scan() }
        }
        .alert("Couldn’t change the data location", isPresented: Binding(
            get: { locationError != nil },
            set: { if !$0 { locationError = nil } }
        )) {
            Button("OK") { locationError = nil }
        } message: {
            Text(locationError ?? "")
        }
    }

    private var applicationDataLocationCard: some View {
        SettingsCard("Application Data Location", subtitle: "Choose where Boreal stores its managed data.", symbol: "folder.badge.gearshape") {
            Text(ApplicationDataLocation.currentRoot.path)
                .font(.caption.monospaced())
                .textSelection(.enabled)
            Text("Includes the library, Wine environments, runtimes, downloads, logs, backups and games in the default location. Games in custom folders and Steam libraries keep their own locations. macOS preferences and Keychain credentials stay in the system.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Choose…") { chooseApplicationDataLocation() }
                    .buttonStyle(.borderedProminent)
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.open(ApplicationDataLocation.currentRoot)
                }
                .buttonStyle(.bordered)
                Spacer()
            }
            if !pendingDataLocation.isEmpty {
                Divider()
                Text("After restarting Boreal, data will be moved to:")
                    .font(.callout)
                Text(pendingDataLocation)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Text("Close games and installers before quitting. Moving data can take time and requires enough free space for a copy. The original data is removed only after the move succeeds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Cancel Location Change") { ApplicationDataLocation.cancel() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func chooseApplicationDataLocation() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Application Data Location")
        panel.prompt = String(localized: "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = ApplicationDataLocation.currentRoot.deletingLastPathComponent()
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        do { try ApplicationDataLocation.schedule(parent: selected) }
        catch { locationError = error.localizedDescription }
    }

    private var gameLocationCard: some View {
        let location = store.gameInstallationBaseRoot
        return SettingsCard(
            .Settings.gameInstallationLocationTitle,
            subtitle: .Settings.gameInstallationLocationSubtitle,
            symbol: "externaldrive.fill"
        ) {
            HStack(spacing: 12) {
                Image(systemName: locationIsAvailable ? "externaldrive.fill.badge.checkmark" : "externaldrive.badge.exclamationmark")
                    .foregroundStyle(locationIsAvailable ? .green : .orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(location.lastPathComponent)
                        .fontWeight(.medium)
                    Text(location.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    if !locationIsAvailable {
                        Text("This location is unavailable. Connect the disk before installing a game.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 12)
                Button("Choose…") { chooseGameLocation() }
                    .buttonStyle(.borderedProminent)
                Button("Use Default") {
                    customGameLocation = ""
                }
                .buttonStyle(.bordered)
                .disabled(!hasCustomGameLocation)
            }
            Text("Boreal creates separate Epic and GOG folders here. Steam games use the library selected inside Steam.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !store.gamesNeedingRelocation.isEmpty || store.gameRelocationProgress != nil {
                Divider()
                HStack {
                    if let progress = store.gameRelocationProgress {
                        ProgressView().controlSize(.small)
                        Text(progress).foregroundStyle(.secondary)
                    } else {
                        Text("\(store.gamesNeedingRelocation.count) installed game(s) are still in the previous location.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Move") { store.moveInstalledGamesToPreferredLocation() }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.gameRelocationProgress != nil || !locationIsAvailable)
                }
            }
        }
    }

    private var hasCustomGameLocation: Bool {
        !customGameLocation.isEmpty
    }

    private var locationIsAvailable: Bool {
        BorealStore.gameInstallationDestinationIsAvailable(store.gameInstallationBaseRoot)
    }

    private func chooseGameLocation() {
        let panel = NSOpenPanel()
        panel.title = "Choose Game Installation Location"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = store.gameInstallationBaseRoot
        if panel.runModal() == .OK, let selected = panel.url {
            customGameLocation = selected.standardizedFileURL.path
        }
    }

    private var overviewCard: some View {
        SettingsCard(.Settings.storageOverviewTitle, subtitle: .Settings.storageOverviewSubtitle, symbol: "internaldrive.fill") {
            if let report {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Boreal-managed data")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(formatted(report.totalBytes))
                            .font(.system(size: 30, weight: .semibold, design: .rounded))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("Last scanned")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(report.scannedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.callout.monospacedDigit())
                    }
                }
                StorageUsageBar(report: report, categories: categories)
                    .frame(height: 12)
                    .padding(.vertical, 8)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(categories) { category in
                        storageSummaryRow(category, bytes: report.bytes(for: category))
                    }
                }
            } else {
                HStack {
                    ProgressView()
                    Text(isScanning ? "Scanning Boreal-managed locations…" : "Storage has not been scanned yet.")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }

            Divider().padding(.vertical, 4)
            HStack {
                Text("Managed location")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 16)
                Text(store.managedStorageLayout.rootURL.resolvingSymlinksInPath().path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.open(store.managedStorageLayout.rootURL)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack {
                Spacer()
                Button("Scan Storage", systemImage: "arrow.clockwise") {
                    Task { await scan() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isScanning)
            }
        }
    }

    private func categoryCards(_ report: BorealStorageReport) -> some View {
        ForEach(categories) { category in
            let items = report.items(for: category)
            SettingsCard(storageCategoryTitle(category), subtitle: storageCategorySubtitle(category), symbol: category.symbol) {
                if items.isEmpty {
                    Text("No measured data in this category.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(Array(items.prefix(8))) { item in
                        StorageItemRow(item: item, formatted: formatted(item.bytes))
                        if item.id != items.prefix(8).last?.id { Divider() }
                    }
                    if items.count > 8 {
                        Text("Showing the 8 largest locations.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 7)
                    }
                }
            }
        }
    }

    private var safetyCard: some View {
        SettingsCard(.Settings.storageSafetyTitle, subtitle: .Settings.storageSafetySubtitle, symbol: "checkmark.shield.fill") {
            StorageRiskRow(title: "Safe", description: "Downloads and logs can be recreated or removed without deleting a game or prefix.", color: .green)
            Divider()
            StorageRiskRow(title: "Regeneratable", description: "Shader and metadata caches may be rebuilt; the next launch can take longer.", color: .orange)
            Divider()
            StorageRiskRow(title: "Protected", description: "Installed games, linked environments, selected runtimes and installed mods are preserved. Boreal trims older restore points and removes only stale failed or duplicate environments.", color: .green)
        }
    }

    private var automaticCleanupCard: some View {
        SettingsCard("Automatic cleanup", subtitle: "Runs in the background after Boreal checks the library and running sessions.", symbol: "sparkles") {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(.secondary)
                Text(store.automaticStorageMaintenanceSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Text("Keeps up to 2 recent snapshots per environment, with an 8 GB total target. Orphaned snapshots are kept for 7 days before removal.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Unlinked failed or incomplete environments are eligible after 24 hours once Wine reports them inactive; old duplicate game environments after 7 days use the same inactivity check. Unused older runtime versions are eligible after 30 days, while the newest version of each runtime engine stays installed.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("New manually created environments, installed mod archives, game files, prefixes, and runtimes selected by game profiles are kept.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var loadingCard: some View {
        SettingsCard(.Settings.scanningStorageTitle, subtitle: .Settings.scanningStorageSubtitle, symbol: "magnifyingglass") {
            ProgressView().controlSize(.small)
        }
    }

    private var emptyCard: some View {
        SettingsCard(.Settings.storageEmptyTitle, subtitle: .Settings.storageEmptySubtitle, symbol: "internaldrive") {
            Text("No scan has been completed yet.").foregroundStyle(.secondary)
        }
    }

    private func storageCategoryTitle(_ category: BorealStorageCategory) -> LocalizedStringResource {
        switch category {
        case .games: .Settings.storageGamesTitle
        case .environments: .Settings.storageEnvironmentsTitle
        case .runtimes: .Settings.storageRuntimesTitle
        case .caches: .Settings.storageCachesTitle
        case .downloads: .Settings.storageDownloadsTitle
        case .logs: .Settings.storageLogsTitle
        case .snapshots: "Environment snapshots"
        case .saveBackups: "Save backups"
        }
    }

    private func storageCategorySubtitle(_ category: BorealStorageCategory) -> LocalizedStringResource {
        switch category {
        case .games: .Settings.storageGamesSubtitle
        case .environments: .Settings.storageEnvironmentsSubtitle
        case .runtimes: .Settings.storageRuntimesSubtitle
        case .caches: .Settings.storageCachesSubtitle
        case .downloads: .Settings.storageDownloadsSubtitle
        case .logs: .Settings.storageLogsSubtitle
        case .snapshots: "Restore points created before compatibility changes."
        case .saveBackups: "Detected save locations copied before destructive operations."
        }
    }

    private func storageSummaryRow(_ category: BorealStorageCategory, bytes: Int64) -> some View {
        HStack(spacing: 8) {
            Image(systemName: category.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(category.title)
                .font(.callout)
            Spacer(minLength: 6)
            Text(formatted(bytes))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func scan() async {
        guard !isScanning else {
            scanAgainWhenFinished = true
            return
        }
        isScanning = true
        let value = await store.storageReport()
        report = value
        isScanning = false
        if scanAgainWhenFinished {
            scanAgainWhenFinished = false
            await scan()
        }
    }

    private func formatted(_ bytes: Int64) -> String {
        store.formattedBytes(bytes)
    }
}

private struct StorageUsageBar: View {
    let report: BorealStorageReport
    let categories: [BorealStorageCategory]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 2) {
                ForEach(categories) { category in
                    let fraction = report.totalBytes > 0 ? CGFloat(report.bytes(for: category)) / CGFloat(report.totalBytes) : 0
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color(for: category))
                        .frame(width: max(fraction > 0 ? 4 : 0, geometry.size.width * fraction))
                }
                if report.totalBytes == 0 { RoundedRectangle(cornerRadius: 4).fill(.quaternary) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    private func color(for category: BorealStorageCategory) -> Color {
        switch category {
        case .games: .cyan
        case .environments: .indigo
        case .runtimes: .purple
        case .caches: .orange
        case .downloads: .green
        case .logs: .gray
        case .snapshots: .pink
        case .saveBackups: .brown
        }
    }
}

private struct StorageItemRow: View {
    let item: BorealStorageItem
    let formatted: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.category.symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                if let detail = item.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            Text(item.isEstimated ? "≈ \(formatted)" : formatted)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 7)
    }
}

private struct StorageRiskRow: View {
    let title: String
    let description: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(color).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(description).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 7)
    }
}
