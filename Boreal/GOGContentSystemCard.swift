import SwiftUI

/// The build check of one GOG game.
///
/// Lives outside the page's own state. The check changes several times, and only
/// the views that show it are redrawn, not the whole page.
@Observable
final class GOGBuildCheck {
    private(set) var gameID: UUID?
    private(set) var build: GOGContentSystemBuild?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var files: [GOGContentSystemFile]?
    private(set) var isLoadingFiles = false
    private(set) var filesError: String?
    /// Results of a replaced request are ignored.
    @ObservationIgnored private var request = UUID()

    func load(_ game: StoreLibraryGame, from store: BorealStore, force: Bool = false) async {
        guard force || gameID != game.id else { return }
        let request = UUID()
        self.request = request
        isLoading = true
        error = nil
        defer { if self.request == request { isLoading = false } }
        do {
            let build = try await store.loadGOGContentSystemBuild(for: game)
            guard !Task.isCancelled, self.request == request else { return }
            self.build = build
            files = nil
            filesError = nil
        } catch {
            guard !Task.isCancelled, self.request == request else { return }
            if gameID != game.id { build = nil }
            self.error = error.localizedDescription
        }
        gameID = game.id
    }

    func loadFiles(of game: StoreLibraryGame, from store: BorealStore) async {
        guard gameID == game.id, let build, !isLoadingFiles else { return }
        isLoadingFiles = true
        filesError = nil
        defer { isLoadingFiles = false }
        do {
            let files = try await store.loadGOGContentSystemFiles(for: game, buildID: build.buildID)
            guard gameID == game.id else { return }
            self.files = files
        } catch {
            guard gameID == game.id else { return }
            filesError = error.localizedDescription
        }
    }
}

/// The result of the check among the facts below the game's name.
struct GOGBuildBadge: View {
    let check: GOGBuildCheck
    let gameID: UUID

    var body: some View {
        if check.gameID == gameID, let build = check.build { badge(build) }
    }

    private func badge(_ build: GOGContentSystemBuild) -> some View {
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
}

struct GOGContentSystemCard: View {
    @Environment(BorealStore.self) private var store
    let check: GOGBuildCheck
    let game: StoreLibraryGame
    @State private var showsFiles = false

    var body: some View {
        HStack {
            Text(LocalizedStringResource("Public build", defaultValue: "Public build", table: "Library"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button {
                Task { await check.load(game, from: store, force: true) }
            } label: {
                Label(.Library.refresh, systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(check.isLoading)
        }

        if check.isLoading || check.gameID != game.id {
            ProgressView(LocalizedStringResource("Checking GOG build…", defaultValue: "Checking GOG build…", table: "Library"))
                .controlSize(.small)
        } else if let error = check.error {
            Label {
                Text(error)
                    .font(.caption)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        } else if let build = check.build {
            RailMetric(
                title: LocalizedStringResource("Installed build", defaultValue: "Installed build", table: "Library"),
                value: Text(build.installedBuildID ?? (store.isInstalled(game) ? "Unavailable" : "Not installed"))
            )
            RailMetric(
                title: LocalizedStringResource("Latest version", defaultValue: "Latest version", table: "Library"),
                value: Text(build.versionName ?? build.buildID)
            )
            RailMetric(
                title: LocalizedStringResource("Build ID", defaultValue: "Build ID", table: "Library"),
                value: Text(build.buildID)
            )
            if let publishedAt = build.publishedAt {
                RailMetric(
                    title: LocalizedStringResource("Published", defaultValue: "Published", table: "Library"),
                    value: Text(publishedAt)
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
                showsFiles.toggle()
                if showsFiles, check.files == nil {
                    Task { await check.loadFiles(of: game, from: store) }
                }
            } label: {
                Label(
                    showsFiles
                        ? LocalizedStringResource("Hide manifest files", defaultValue: "Hide manifest files", table: "Library")
                        : LocalizedStringResource("Inspect manifest files", defaultValue: "Inspect manifest files", table: "Library"),
                    systemImage: "doc.text.magnifyingglass"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            if showsFiles {
                if check.isLoadingFiles {
                    ProgressView(LocalizedStringResource("Loading manifest files…", defaultValue: "Loading manifest files…", table: "Library"))
                        .controlSize(.small)
                } else if let error = check.filesError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } else if let files = check.files {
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

/// One line of a card in the side column.
struct RailMetric: View {
    let title: LocalizedStringResource
    let value: Text

    var body: some View {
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
}
