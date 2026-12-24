import SwiftUI

/// Details of one mod next to the list.
struct ModInspector: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let mod: InstalledMod
    let snapshot: ModLibrarySnapshot
    let isBusy: Bool
    @Binding var isEnabled: Bool
    let move: (ModPriorityMove?) -> Void
    let remove: () -> Void

    @State private var version = ""

    var body: some View {
        let conflicts = snapshot.conflicts(of: mod.id)
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            versionEditor
            facts
            if !mod.requirements.isEmpty {
                list(.Mods.requirements, values: mod.requirements, symbol: "link")
            }
            if !mod.warnings.isEmpty {
                list(.Mods.warnings, values: mod.warnings, symbol: "exclamationmark.triangle.fill")
            }
            if !conflicts.isEmpty { conflictSection(conflicts) }
            if mod.isExternallyDetected {
                Text(snapshot.canChange(mod) ? .Mods.externalWitcher : .Mods.externalReadOnly)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    Button(.Mods.openFiles, systemImage: "folder") { store.openModFiles(mod.id, for: game) }
                    Button(.Mods.removeAction, systemImage: "trash", role: .destructive, action: remove)
                }
                .disabled(isBusy)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface(cornerRadius: 12)
        .onChange(of: mod.version, initial: true) { _, newVersion in version = newVersion ?? "" }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: mod.contentType.symbol)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: mod.name)
                    .font(.headline)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Text(mod.contentType.localizedTitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Toggle(isOn: $isEnabled) { Text(.Mods.enabledToggle) }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isBusy || !snapshot.canChange(mod))
        }
    }

    @ViewBuilder private var versionEditor: some View {
        if mod.isExternallyDetected {
            if let version = mod.version { GameDetailFact(.Mods.version, value: version, symbol: "number") }
        } else {
            HStack(spacing: 8) {
                Label(.Mods.version, systemImage: "number")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField(text: $version, prompt: Text(verbatim: "1.0.0")) { Text(.Mods.version) }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveVersion)
                if version.trimmingCharacters(in: .whitespacesAndNewlines) != (mod.version ?? "") {
                    Button(.Mods.save, action: saveVersion)
                }
            }
            .disabled(isBusy)
        }
    }

    private func saveVersion() {
        store.setModVersion(version, modID: mod.id, for: game)
    }

    @ViewBuilder private var facts: some View {
        GameDetailFact(.Mods.source, value: mod.installationSource.localizedTitle, symbol: "externaldrive")
        GameDetailFact(.Mods.placement, value: mod.deployStrategy.localizedTitle, symbol: "arrow.down.app")
        GameDetailFact(.Mods.files, value: mod.files.count.formatted(), symbol: "doc.on.doc")
        if !mod.plugins.isEmpty {
            GameDetailFact(.Mods.plugins, value: mod.plugins.count.formatted(), symbol: "list.number")
        }
        if let archive = mod.archiveRelativePath {
            GameDetailFact(.Mods.archive, value: archive, symbol: "archivebox")
        }
        if !mod.isExternallyDetected {
            GameDetailFact(.Mods.installed, value: mod.installedAt.formatted(date: .abbreviated, time: .shortened), symbol: "calendar")
        }
    }

    private func list(_ title: LocalizedStringResource, values: [String], symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            ForEach(values, id: \.self) { value in
                Text(verbatim: value)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Conflicts

    private func conflictSection(_ conflicts: [ModConflict]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(.Mods.conflictFiles(conflicts.count), systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            ForEach(conflicts.prefix(4)) { conflict in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: conflict.relativePath)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(Text(verbatim: conflict.relativePath))
                    outcome(of: conflict)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if conflicts.count > 4 {
                Text(.Mods.moreFiles(conflicts.count - 4)).font(.caption).foregroundStyle(.secondary)
            }
            if let step = winningStep(conflicts) {
                let priorityMove = ModPriorityMove(step, for: mod, in: snapshot)
                Button(.Mods.makeWinner, systemImage: "arrow.up.to.line") { move(priorityMove) }
                    .disabled(isBusy || priorityMove == nil)
                Text(.Mods.makeWinnerHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if conflicts.contains(where: { $0.resolutionStrategy == .scriptMerger }) { ScriptMergerLink() }
        }
    }

    private func outcome(of conflict: ModConflict) -> Text {
        switch conflict.resolutionStrategy {
        case .priorityFirst, .priorityLast:
            if conflict.winnerModID == mod.id { return Text(.Mods.conflictThisWins) }
            let winner = snapshot.state.mods.first { $0.id == conflict.winnerModID }?.name
            return Text(.Mods.conflictWinner(winner ?? String(localized: .Mods.unknownMod)))
        case .scriptMerger: return Text(.Mods.conflictScriptMerger)
        case .manual: return Text(.Mods.conflictManual)
        }
    }

    /// Offered only when one direction settles every conflict that depends on priority.
    private func winningStep(_ conflicts: [ModConflict]) -> ModPriorityMove.Step? {
        let byPriority = conflicts.filter { [.priorityFirst, .priorityLast].contains($0.resolutionStrategy) }
        guard byPriority.contains(where: { $0.winnerModID != mod.id }),
              Set(byPriority.map(\.resolutionStrategy)).count == 1 else { return nil }
        return byPriority.first?.resolutionStrategy == .priorityFirst ? .first : .last
    }
}

struct ScriptMergerLink: View {
    var body: some View {
        if let url = URL(string: "https://www.nexusmods.com/witcher3/mods/484") {
            Link(.Mods.openScriptMerger, destination: url).font(.callout)
        }
    }
}
