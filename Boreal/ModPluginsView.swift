import SwiftUI

/// Skyrim plugin load order, which is separate from the priority of mod files.
struct ModPluginsView: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: StoreLibraryGame
    let snapshot: ModLibrarySnapshot

    private var isBusy: Bool { store.isModOperationActive(for: game) }

    var body: some View {
        let plugins = snapshot.state.plugins.sorted { $0.loadOrder < $1.loadOrder }
        VStack(alignment: .leading, spacing: 10) {
            if plugins.isEmpty {
                ContentUnavailableView {
                    Label(.Mods.noPluginsTitle, systemImage: "list.number")
                } description: {
                    Text(.Mods.noPluginsMessage)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .borealSurface(cornerRadius: 12)
            } else {
                list(plugins)
                Text(.Mods.pluginsHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func list(_ plugins: [BethesdaPlugin]) -> some View {
        let problems = Set(snapshot.validation.missingMasters.map(\.plugin) + snapshot.validation.invalidPluginHeaders)
        return List {
            ForEach(plugins) { plugin in
                row(plugin, hasProblem: problems.contains(plugin.filename))
            }
            .onMove { offsets, destination in
                withAnimation(BorealMotionEnvironment(reduceMotion: reduceMotion).reorder) {
                    store.movePlugin(from: offsets, to: destination, for: game)
                }
            }
            .moveDisabled(isBusy)
        }
        .listStyle(.inset)
        .frame(height: min(520, max(180, CGFloat(plugins.count) * 44 + 24)))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .borealSurface(cornerRadius: 12)
    }

    private func row(_ plugin: BethesdaPlugin, hasProblem: Bool) -> some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { store.modState(for: game)?.plugins.first { $0.id == plugin.id }?.enabled ?? plugin.enabled },
                set: { store.setPluginEnabled($0, pluginID: plugin.id, for: game) }
            )) {
                Text(verbatim: plugin.filename)
            }
            .labelsHidden()
            .disabled(isBusy)
            Text(plugin.loadOrder + 1, format: .number)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: plugin.filename).fontWeight(.medium).lineLimit(1)
                HStack(spacing: 4) {
                    Text(plugin.classification.localizedTitle)
                    if plugin.modID == nil {
                        Text(verbatim: "·")
                        Text(.Mods.gamePlugin)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if hasProblem {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .accessibilityLabel(Text(.Mods.pluginProblem))
                    .help(Text(.Mods.pluginProblem))
            }
            if !plugin.masters.isEmpty {
                Label(plugin.masters.count.formatted(), systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(.Mods.requires(plugin.masters.joined(separator: ", "))))
                    .help(Text(.Mods.requires(plugin.masters.joined(separator: ", "))))
            }
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 3)
    }
}
