import AppKit
import SwiftUI

/// The list of extras stays loaded while the page is open.
@Observable final class GOGAdditionalContentModel {
    private(set) var groups: [GOGAdditionalContentGroup] = []
    private(set) var loadedGameID: UUID?
    private(set) var isLoading = false
    private(set) var error: String?
    private var requestID: UUID?

    func load(for game: StoreLibraryGame, from store: BorealStore, force: Bool = false) async {
        guard force || loadedGameID != game.id else { return }
        let request = UUID()
        requestID = request
        isLoading = true
        error = nil
        defer { if requestID == request { isLoading = false } }
        do {
            let content = try await store.additionalGOGContent(for: game)
            guard !Task.isCancelled, requestID == request else { return }
            groups = content
            loadedGameID = game.id
        } catch {
            guard !Task.isCancelled, requestID == request else { return }
            self.error = error.localizedDescription
        }
    }
}

/// DLC, patches, language packs and bonus files of a GOG game.
struct GameDetailAdditionalContent: View {
    private enum Filter: String, CaseIterable, Identifiable {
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
    let game: StoreLibraryGame
    let model: GOGAdditionalContentModel

    @State private var search = ""
    @State private var filter: Filter = .all
    @State private var collapsedGroups: Set<String> = []

    private var filteredContent: [GOGAdditionalContentGroup] {
        let order = ["dlc", "patches", "language_packs", "bonus_content"]
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.groups.sorted {
            (order.firstIndex(of: $0.id) ?? order.count) < (order.firstIndex(of: $1.id) ?? order.count)
        }.compactMap { group in
            let items = group.items.filter { item in
                guard query.isEmpty || item.name.localizedStandardContains(query) else { return false }
                switch filter {
                case .all: return true
                case .available:
                    return !store.isGOGAdditionalContentDownloaded(for: game, groupID: group.id, item: item)
                        && !(group.id == "dlc" && isDLCInstalled(item) == true)
                case .downloaded:
                    return store.isGOGAdditionalContentDownloaded(for: game, groupID: group.id, item: item)
                case .installed: return group.id == "dlc" && isDLCInstalled(item) == true
                }
            }
            return items.isEmpty ? nil : GOGAdditionalContentGroup(id: group.id, items: items)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(LocalizedStringResource("Content from GOG", table: "Library"), systemImage: "shippingbox")
                    .font(.title3.weight(.semibold))
                Spacer()
                if model.isLoading {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text(LocalizedStringResource("Loading additional content…", table: "Library")))
                }
                Button {
                    Task { await model.load(for: game, from: store, force: true) }
                } label: {
                    Label(.Library.refresh, systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(model.isLoading)
            }

            if let error = model.error {
                loadError(error)
            }

            if model.loadedGameID != game.id {
                if model.isLoading || model.error == nil {
                    ProgressView {
                        Text(LocalizedStringResource("Loading additional content…", table: "Library"))
                    }
                    .padding(.vertical, 10)
                }
            } else if model.groups.isEmpty {
                GameDetailCard(LocalizedStringResource("No additional content", table: "Library"), symbol: "shippingbox") {
                    Text(LocalizedStringResource(
                        "GOG has no DLC, language packs, patches, or bonus files listed for this game.", table: "Library"
                    ))
                    .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                toolbar
                let groups = filteredContent
                if groups.isEmpty {
                    GameDetailCard(LocalizedStringResource("No matching content", table: "Library"), symbol: "magnifyingglass") {
                        Text(LocalizedStringResource("Change the search or filter to see more content.", table: "Library"))
                            .font(.callout).foregroundStyle(.secondary)
                        Button(.Library.clearSearchAndFilters) {
                            search = ""
                            filter = .all
                        }
                        .buttonStyle(.bordered)
                    }
                }
                ForEach(groups) { group in
                    groupCard(group)
                }
                .onChange(of: search) { collapsedGroups = [] }
                .onChange(of: filter) { collapsedGroups = [] }
            }
        }
        .task(id: game.id) { await model.load(for: game, from: store) }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                searchField.frame(minWidth: 180, maxWidth: 320)
                Spacer(minLength: 0)
                filterPicker
            }
            VStack(alignment: .leading, spacing: 10) {
                searchField
                filterPicker
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(text: $search) {
                Text(LocalizedStringResource("Search additional content", table: "Library"))
            }
            .textFieldStyle(.plain)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringResource("Clear search", table: "Library")))
            }
        }
        .padding(9)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    private var filterPicker: some View {
        Picker(selection: $filter) {
            ForEach(Filter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        } label: {
            Text(LocalizedStringResource("Content status", table: "Library"))
        }
        .pickerStyle(.menu)
        .fixedSize()
    }

    private func loadError(_ error: String) -> some View {
        GameDetailCard(LocalizedStringResource("Couldn’t load additional content", table: "Library"), symbol: "exclamationmark.triangle") {
            if model.loadedGameID == game.id {
                Text(LocalizedStringResource("The list could not be refreshed. Previously loaded content is still shown.", table: "Library"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            DisclosureGroup {
                Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } label: {
                Text(LocalizedStringResource("Error details", table: "Library"))
            }
            Button(LocalizedStringResource("Try again", table: "Library"), systemImage: "arrow.clockwise") {
                Task { await model.load(for: game, from: store, force: true) }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(model.isLoading)
        }
    }

    private func groupCard(_ group: GOGAdditionalContentGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DisclosureGroup(isExpanded: Binding(
                get: { !collapsedGroups.contains(group.id) },
                set: { expanded in
                    if expanded { collapsedGroups.remove(group.id) }
                    else { collapsedGroups.insert(group.id) }
                }
            )) {
                VStack(spacing: 0) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().opacity(0.45) }
                        row(groupID: group.id, item: item)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Label(groupTitle(group.id), systemImage: groupSymbol(group.id))
                        .font(.headline)
                    Text(group.items.count.formatted())
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface(cornerRadius: 12)
    }

    private func row(groupID: String, item: GOGAdditionalContentItem) -> some View {
        let localFiles = store.downloadedGOGAdditionalContentFiles(for: game, groupID: groupID, item: item)
        let isComplete = store.isGOGAdditionalContentDownloaded(for: game, groupID: groupID, item: item)
        let downloadState = store.gogAdditionalContentDownloadState(for: game, groupID: groupID, item: item)
        let installed = groupID == "dlc" && isDLCInstalled(item) == true
        let installers = installerFiles(groupID: groupID, files: localFiles)
        let installationReason = installationBlockReason
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    summary(item: item, installed: installed, isComplete: isComplete,
                                             hasLocalFiles: !localFiles.isEmpty, hasInstaller: !installers.isEmpty, state: downloadState)
                    Spacer(minLength: 12)
                    actions(groupID: groupID, item: item, localFiles: localFiles,
                                                isComplete: isComplete, installed: installed, installers: installers,
                                                installationReason: installationReason, downloadState: downloadState)
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 10) {
                    summary(item: item, installed: installed, isComplete: isComplete,
                                             hasLocalFiles: !localFiles.isEmpty, hasInstaller: !installers.isEmpty, state: downloadState)
                    actions(groupID: groupID, item: item, localFiles: localFiles,
                                                isComplete: isComplete, installed: installed, installers: installers,
                                                installationReason: installationReason, downloadState: downloadState)
                }
            }
            if let state = downloadState, state.phase == .downloading {
                downloadProgress(state)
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
            packageFiles(item, localFiles: localFiles, isComplete: isComplete)
        }
        .padding(.vertical, 12)
    }

    private func summary(item: GOGAdditionalContentItem, installed: Bool, isComplete: Bool,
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

    @ViewBuilder private func packageFiles(_ item: GOGAdditionalContentItem, localFiles: [URL], isComplete: Bool) -> some View {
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

    @ViewBuilder private func actions(
        groupID: String, item: GOGAdditionalContentItem, localFiles: [URL], isComplete: Bool,
        installed: Bool, installers: [URL], installationReason: LocalizedStringResource?,
        downloadState: GOGAdditionalContentDownloadState?
    ) -> some View {
        HStack(spacing: 8) {
            if downloadState?.phase == .downloading {
                Button(LocalizedStringResource("cancelAdditionalContentDownload", defaultValue: "Cancel download", table: "Library"), systemImage: "xmark") {
                    store.cancelGOGAdditionalContentDownload(for: game, groupID: groupID, item: item)
                }
                .buttonStyle(.bordered)
            } else if isComplete && !installed && !installers.isEmpty {
                if installers.count == 1, let installer = installers.first {
                    Button(.Library.install, systemImage: "shippingbox.and.arrow.backward") {
                        store.installGOGAdditionalContent(installer, for: game)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(installationReason != nil)
                } else {
                    Menu {
                        ForEach(installers, id: \.self) { installer in
                            Button(installer.lastPathComponent) {
                                store.installGOGAdditionalContent(installer, for: game)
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
                    store.downloadGOGAdditionalContent(item, groupID: groupID, for: game)
                } label: {
                    Label(downloadTitle(installed: installed, hasLocalFiles: !localFiles.isEmpty, state: downloadState),
                          systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
            }
            if !localFiles.isEmpty {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting(localFiles)
                } label: {
                    Label(.Library.showInFinder, systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func downloadTitle(installed: Bool, hasLocalFiles: Bool,
                                                state: GOGAdditionalContentDownloadState?) -> LocalizedStringResource {
        if state?.phase == .failed { return LocalizedStringResource("Try again", table: "Library") }
        if hasLocalFiles { return LocalizedStringResource("downloadRemainingAdditionalContent", defaultValue: "Download missing files", table: "Library") }
        if installed { return LocalizedStringResource("Download installer", table: "Library") }
        return LocalizedStringResource("downloadAdditionalContent", defaultValue: "Download", table: "Library")
    }

    private func downloadProgress(_ state: GOGAdditionalContentDownloadState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let total = state.totalBytes, total > 0 {
                ProgressView(value: Double(min(state.transferredBytes, total)), total: Double(total))
            } else {
                ProgressView().controlSize(.small)
            }
            Text(progressText(state)).font(.caption.monospacedDigit())
            if let detail = progressDetail(state) {
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func installerFiles(groupID: String, files: [URL]) -> [URL] {
        guard ["patches", "language_packs", "dlc"].contains(groupID) else { return [] }
        return files.filter { ["exe", "msi"].contains($0.pathExtension.lowercased()) }
    }

    private var installationBlockReason: LocalizedStringResource? {
        guard store.isInstalled(game) else {
            return LocalizedStringResource("Install the game before installing this content.", table: "Library")
        }
        guard store.installedPlatform(for: game) == .windows else {
            return LocalizedStringResource("Automatic installation is available for Windows game installations only. Open the files in Finder for manual installation.", table: "Library")
        }
        guard let application = store.linkedApplication(for: game),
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

    private func progressText(_ state: GOGAdditionalContentDownloadState) -> String {
        let transferred = ByteCountFormatter.string(fromByteCount: state.transferredBytes, countStyle: .file)
        guard let total = state.totalBytes, total > 0 else { return transferred }
        let percent = Int((Double(min(state.transferredBytes, total)) / Double(total) * 100).rounded())
        return "\(percent)% · \(transferred) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
    }

    private func progressDetail(_ state: GOGAdditionalContentDownloadState) -> String? {
        var details: [String] = []
        if let total = state.totalBytes, total > state.transferredBytes {
            let remaining = ByteCountFormatter.string(
                fromByteCount: total - state.transferredBytes,
                countStyle: .file
            )
            details.append(String(localized: LocalizedStringResource("Remaining: \(remaining)", table: "Library")))
            if let speed = state.networkBytesPerSecond, speed > 0 {
                details.append(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
                details.append("~\(GameDurationText.string(Double(total - state.transferredBytes) / speed))")
            }
        } else if let speed = state.networkBytesPerSecond, speed > 0 {
            details.append(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
        }
        return details.isEmpty ? nil : details.joined(separator: " · ")
    }
    private func isDLCInstalled(_ item: GOGAdditionalContentItem) -> Bool? {
        guard let installationURL = store.installedLocation(for: game) else { return nil }
        return GOGInstalledGameDetector.isDLCInstalled(
            productID: item.id,
            installationURL: installationURL
        )
    }

    private func groupTitle(_ groupID: String) -> LocalizedStringResource {
        switch groupID {
        case "bonus_content": LocalizedStringResource("Bonus content", defaultValue: "Bonus content", table: "Library")
        case "language_packs": LocalizedStringResource("Language packs", defaultValue: "Language packs", table: "Library")
        case "patches": LocalizedStringResource("Patches", defaultValue: "Patches", table: "Library")
        case "dlc": LocalizedStringResource("DLC", defaultValue: "DLC", table: "Library")
        default: LocalizedStringResource("Additional content", defaultValue: "Additional content", table: "Library")
        }
    }

    private func groupSymbol(_ groupID: String) -> String {
        switch groupID {
        case "bonus_content": "gift"
        case "language_packs": "character.bubble"
        case "patches": "arrow.down.circle"
        case "dlc": "square.stack.3d.up"
        default: "shippingbox"
        }
    }
}
