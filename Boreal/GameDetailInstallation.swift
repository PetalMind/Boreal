import AppKit
import SwiftUI

/// Files of the game, the space they take, its GOG build and its language.
struct GameDetailInstallation: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let application: WindowsApplication?
    let gogBuild: GOGBuildModel
    let hasActiveOperation: Bool
    let uninstall: () -> Void

    @State private var categoryToClear: GameDiskStorageCategory?
    @State private var showsClearConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if location != nil || application != nil { files }
            if location != nil || application != nil { diskUsage }
            if store.supportsGOGAudioLanguages(for: game) {
                GOGLanguageCard(game: game, application: application, hasActiveOperation: hasActiveOperation)
            }
            if game.provider == .gog { GOGBuildCard(game: game, model: gogBuild) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(game.id)|\(location?.path ?? "")") { store.refreshGameDiskStorage(for: game) }
        .confirmationDialog(clearTitle, isPresented: $showsClearConfirmation) {
            Button(.Library.clear, role: .destructive) {
                if let categoryToClear { store.clearGameDiskStorage(categoryToClear, for: game) }
            }
            Button(.Library.cancel, role: .cancel) {}
        } message: {
            if let categoryToClear { Text(categoryToClear.clearMessage) }
        }
    }

    private var location: URL? { store.installedLocation(for: game) }

    // MARK: Files

    private var files: some View {
        GameDetailCard(.Library.gameFiles, symbol: "folder") {
            if let location {
                GameDetailFact(.Library.location, value: location.path, symbol: "folder")
            }
            if let application {
                GameDetailFact(
                    .Library.executable,
                    value: URL(fileURLWithPath: application.executablePath).lastPathComponent,
                    symbol: "doc"
                )
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { fileActions(alignsUninstall: true) }
                VStack(alignment: .leading, spacing: 10) { fileActions(alignsUninstall: false) }
            }
        }
    }

    @ViewBuilder private func fileActions(alignsUninstall: Bool) -> some View {
        let canMaintain = !hasActiveOperation && game.resolvedEntitlementState.isUsable
        if let location {
            Button(.Library.showInFinder, systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([location])
            }
        }
        if store.isInstalled(game), store.supportsStoreGameUpdate(game) {
            Button(.Library.checkForUpdates, systemImage: "arrow.triangle.2.circlepath") { store.updateStoreGame(game) }
                .disabled(!canMaintain)
        }
        if store.isInstalled(game), store.supportsStoreGameVerification(game) {
            Button(.Library.verifyGameFiles, systemImage: "checkmark.shield") { store.verifyStoreGame(game) }
                .disabled(!canMaintain)
        }
        if alignsUninstall { Spacer(minLength: 0) }
        Button(.Library.uninstall, systemImage: "trash", role: .destructive, action: uninstall)
    }

    // MARK: Disk usage

    @ViewBuilder private var diskUsage: some View {
        let report = store.gameDiskReport(for: game)
        GameDetailCard(.Library.diskUsageTitle, symbol: "internaldrive") {
            if let report {
                VStack(spacing: 0) {
                    ForEach(GameDiskStorageCategory.allCases, id: \.self) { category in
                        if category != GameDiskStorageCategory.allCases.first { Divider() }
                        diskUsageRow(category, bytes: report.item(category)?.bytes)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(.Library.measuringDiskUsage).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func diskUsageRow(_ category: GameDiskStorageCategory, bytes: Int64?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: category.symbol).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.localizedTitle)
                Text(category.explanation).font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Text(verbatim: bytes.map(store.formattedBytes) ?? "—")
                .fontWeight(.medium)
                .monospacedDigit()
            if category.isDisposable {
                Button(.Library.clear) {
                    categoryToClear = category
                    showsClearConfirmation = true
                }
                .accessibilityLabel(Text(.Library.clearCategory(String(localized: category.localizedTitle))))
                .disabled(bytes == nil || !canClear(category))
            }
        }
        .font(.callout)
        .padding(.vertical, 9)
    }

    /// The download folder belongs to every game, so nothing may be using it.
    private func canClear(_ category: GameDiskStorageCategory) -> Bool {
        !store.diskStorageOperationIDs.contains(game.id)
            && (category != .downloads || store.activeStoreGameOperations.isEmpty)
    }

    private var clearTitle: Text {
        Text(.Library.clearCategoryTitle(categoryToClear.map { String(localized: $0.localizedTitle) } ?? ""))
    }
}

extension GameDiskStorageCategory {
    var isDisposable: Bool { self != .gameFiles && self != .prefix }

    var symbol: String {
        switch self {
        case .gameFiles: "gamecontroller"
        case .prefix: "shippingbox"
        case .shaders: "sparkles"
        case .downloads: "arrow.down.circle"
        case .snapshots: "clock.arrow.circlepath"
        }
    }

    var localizedTitle: LocalizedStringResource {
        switch self {
        case .gameFiles: .Library.gameFiles
        case .prefix: .Library.windowsEnvironment
        case .shaders: .Library.shaderCache
        case .downloads: .Library.sharedDownloads
        case .snapshots: .Library.snapshots
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .gameFiles: .Library.gameFilesExplanation
        case .prefix: .Library.windowsEnvironmentExplanation
        case .shaders: .Library.shaderCacheExplanation
        case .downloads: .Library.sharedDownloadsExplanation
        case .snapshots: .Library.snapshotsExplanation
        }
    }

    var clearMessage: LocalizedStringResource {
        switch self {
        case .downloads: .Library.clearDownloadsMessage
        case .snapshots: .Library.clearSnapshotsMessage
        case .shaders, .gameFiles, .prefix: .Library.cacheWarning
        }
    }
}

// MARK: - GOG build

/// Loaded for the whole page, because the header shows when an update is available.
@Observable final class GOGBuildModel {
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var files: [GOGContentSystemFile]?
    private(set) var filesError: String?
    private(set) var isLoadingFiles = false
    private var value: GOGContentSystemBuild?
    private var gameID: UUID?
    private var requestID: UUID?

    func build(for game: StoreLibraryGame) -> GOGContentSystemBuild? { gameID == game.id ? value : nil }

    func load(for game: StoreLibraryGame, from store: BorealStore) async {
        let request = UUID()
        requestID = request
        isLoading = true
        error = nil
        defer { if requestID == request { isLoading = false } }
        do {
            let build = try await store.loadGOGContentSystemBuild(for: game)
            guard !Task.isCancelled, requestID == request else { return }
            value = build
            gameID = game.id
            files = nil
            filesError = nil
        } catch {
            guard !Task.isCancelled, requestID == request else { return }
            self.error = error.localizedDescription
        }
    }

    func loadFiles(for game: StoreLibraryGame, from store: BorealStore) async {
        guard let build = build(for: game), files == nil, !isLoadingFiles else { return }
        isLoadingFiles = true
        filesError = nil
        defer { isLoadingFiles = false }
        do {
            let loaded = try await store.loadGOGContentSystemFiles(for: game, buildID: build.buildID)
            if self.build(for: game)?.buildID == build.buildID { files = loaded }
        } catch {
            filesError = error.localizedDescription
        }
    }
}

private struct GOGBuildCard: View {
    private static let visibleFileCount = 150

    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let model: GOGBuildModel
    @State private var showsDetails = false

    var body: some View {
        GameDetailCard(.Library.gogVersion, symbol: "shippingbox", actionTitle: .Library.refresh, action: { Task { await model.load(for: game, from: store) } }) {
            if let build = model.build(for: game) {
                status(of: build)
                GameDetailFact(
                    LocalizedStringResource("Latest version", defaultValue: "Latest version", table: "Library"),
                    value: build.versionName ?? build.buildID,
                    symbol: "arrow.down.circle"
                )
                if let publishedAt = build.publishedAt {
                    GameDetailFact(
                        LocalizedStringResource("Published", defaultValue: "Published", table: "Library"),
                        value: publishedAt,
                        symbol: "calendar"
                    )
                }
                DisclosureGroup(isExpanded: $showsDetails) {
                    details(of: build).padding(.top, 10)
                } label: {
                    Text(.Library.technicalDetails)
                }
            }
            if model.isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(LocalizedStringResource("Checking GOG build…", defaultValue: "Checking GOG build…", table: "Library"))
                        .foregroundStyle(.secondary)
                }
            } else if let error = model.error {
                Label { Text(verbatim: error).textSelection(.enabled) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
        .font(.callout)
    }

    @ViewBuilder private func status(of build: GOGContentSystemBuild) -> some View {
        if build.updateAvailable == true {
            Label(LocalizedStringResource("Update available", defaultValue: "Update available", table: "Library"), systemImage: "arrow.down.circle.fill")
                .fontWeight(.semibold)
                .foregroundStyle(.orange)
        } else if build.updateAvailable == false {
            Label(LocalizedStringResource("Installed build is current", defaultValue: "Installed build is current", table: "Library"), systemImage: "checkmark.circle.fill")
                .fontWeight(.semibold)
                .foregroundStyle(.green)
        } else if build.installedBuildID != nil {
            Label(LocalizedStringResource("Update status unavailable", defaultValue: "Update status unavailable", table: "Library"), systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func details(of build: GOGContentSystemBuild) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GameDetailFact(
                LocalizedStringResource("Installed build", defaultValue: "Installed build", table: "Library"),
                value: build.installedBuildID ?? String(localized: store.isInstalled(game) ? .Library.unavailable : .Library.notInstalled),
                symbol: "internaldrive"
            )
            GameDetailFact(
                LocalizedStringResource("Public build", defaultValue: "Public build", table: "Library"),
                value: build.buildID,
                symbol: "number"
            )
            if let files = model.files {
                Text(LocalizedStringResource("\(files.count) files in the latest build", table: "Library"))
                    .fontWeight(.medium)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(files.prefix(Self.visibleFileCount))) { file in
                            HStack(alignment: .top, spacing: 8) {
                                Text(verbatim: file.path)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Spacer(minLength: 4)
                                if let size = file.sizeBytes {
                                    Text(verbatim: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .font(.caption.monospaced())
                        }
                    }
                }
                .frame(maxHeight: 240)
                if files.count > Self.visibleFileCount {
                    Text(LocalizedStringResource("Showing the first 150 files.", defaultValue: "Showing the first 150 files.", table: "Library"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if model.isLoadingFiles {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(LocalizedStringResource("Loading manifest files…", defaultValue: "Loading manifest files…", table: "Library"))
                        .foregroundStyle(.secondary)
                }
            } else {
                Button(LocalizedStringResource("Inspect manifest files", defaultValue: "Inspect manifest files", table: "Library"), systemImage: "doc.text.magnifyingglass") {
                    Task { await model.loadFiles(for: game, from: store) }
                }
                if let error = model.filesError {
                    Text(verbatim: error).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: - GOG language

private struct GOGLanguageCard: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let application: WindowsApplication?
    let hasActiveOperation: Bool

    @State private var languages: [String] = []
    @State private var selection = ""
    @State private var isLoading = true
    @State private var loadError: String?

    var body: some View {
        GameDetailCard(.Library.gameLanguage, symbol: "character.bubble") {
            Text(LocalizedStringResource(
                "GOG uses one language build for the game files; changing it may affect on-screen text as well as voice audio.",
                defaultValue: "GOG uses one language build for the game files; changing it may affect on-screen text as well as voice audio.",
                table: "Library"
            ))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(LocalizedStringResource("Loading GOG languages…", defaultValue: "Loading GOG languages…", table: "Library"))
                        .foregroundStyle(.secondary)
                }
            } else if let loadError {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(LocalizedStringResource("Couldn’t load GOG languages", defaultValue: "Couldn’t load GOG languages", table: "Library"))
                        Text(verbatim: loadError).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            } else if languages.isEmpty {
                Text(LocalizedStringResource(
                    "GOG did not report any voice languages for this build.",
                    defaultValue: "GOG did not report any voice languages for this build.",
                    table: "Library"
                ))
                .foregroundStyle(.secondary)
            } else {
                picker
            }
        }
        .font(.callout)
        .task(id: "\(game.id)|\(store.isInstalled(game))") { await load() }
    }

    @ViewBuilder private var picker: some View {
        let installed = store.installation(for: game)?.language
        HStack(spacing: 12) {
            Picker(selection: $selection) {
                ForEach(languages, id: \.self) { code in
                    Text(verbatim: name(of: code)).tag(code)
                }
            } label: {
                Text(LocalizedStringResource("Voice language", defaultValue: "Voice language", table: "Library"))
            }
            .frame(maxWidth: 360)
            Button(LocalizedStringResource("Install selected GOG language", defaultValue: "Install selected GOG language", table: "Library"), systemImage: "arrow.down.circle") {
                store.installGOGAudioLanguage(selection, for: game)
            }
            .disabled(hasActiveOperation
                || application?.status.isBusy == true
                || !game.resolvedEntitlementState.isUsable
                || selection.isEmpty
                || installed == selection)
        }
        if let installed {
            HStack(spacing: 5) {
                Text(LocalizedStringResource("Installed GOG language", defaultValue: "Installed GOG language", table: "Library"))
                Text(verbatim: name(of: installed)).fontWeight(.semibold)
            }
            .foregroundStyle(.secondary)
        }
        Text(LocalizedStringResource(
            "GOG will keep this language selected for future updates. Files available only in the previous language may be removed.",
            defaultValue: "GOG will keep this language selected for future updates. Files available only in the previous language may be removed.",
            table: "Library"
        ))
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func name(of code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }

    private func load() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let available = try await store.availableGOGAudioLanguages(for: game)
            guard !Task.isCancelled else { return }
            languages = available
            let preferred = [store.installation(for: game)?.language, "pl-PL"].compactMap(\.self).first(where: available.contains)
            selection = preferred ?? available.first ?? ""
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }
}
