import SwiftUI

/// What is wrong with the deployed files, and what each problem means.
struct ModDeploymentProblemsNotice: View {
    let health: ModDeploymentHealth
    /// Opens the plugin list when it is not on screen.
    let showPlugins: (() -> Void)?

    var body: some View {
        let validation = health.validation
        GameDetailNotice(title: Text(.Mods.problemsTitle), symbol: "exclamationmark.triangle.fill") {
            VStack(alignment: .leading, spacing: 10) {
                if !health.externalChanges.isEmpty {
                    problem(.Mods.problemExternal(health.externalChanges.count), files: health.externalChanges)
                }
                if !health.pluginsSynchronized { problem(.Mods.problemPlugins) }
                if !health.vanillaFilesProtected { problem(.Mods.problemBackup) }
                if !validation.missingMasters.isEmpty {
                    problem(
                        .Mods.problemMasters(validation.missingMasters.count),
                        files: validation.missingMasters.map { String(localized: .Mods.masterRequired($0.plugin, $0.master)) }
                    )
                }
                if !validation.invalidPluginHeaders.isEmpty {
                    problem(.Mods.problemHeaders(validation.invalidPluginHeaders.count), files: validation.invalidPluginHeaders)
                }
                if validation.exceedsFullPluginLimit {
                    problem(.Mods.problemFullLimit(validation.fullPluginCount, ModValidationReport.fullPluginLimit))
                }
                if validation.exceedsLightPluginLimit {
                    problem(.Mods.problemLightLimit(validation.lightPluginCount, ModValidationReport.lightPluginLimit))
                }
                if validation.isBlocking, let showPlugins {
                    Button(.Mods.showPlugins, systemImage: "list.number", action: showPlugins)
                }
            }
        }
    }

    @ViewBuilder private func problem(_ title: LocalizedStringResource, files: [String] = []) -> some View {
        if files.isEmpty {
            Text(title).font(.callout).fixedSize(horizontal: false, vertical: true)
        } else {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(files.prefix(50), id: \.self) { file in
                        Text(verbatim: file)
                    }
                    if files.count > 50 { Text(.Mods.moreFiles(files.count - 50)) }
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            } label: {
                Text(title).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
