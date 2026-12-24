import SwiftUI

/// What an archive contains and the choices of its installer, before anything is installed.
struct ModInstallPreviewSheet: View {
    let preview: ModInstallPreview
    let onCancel: () -> Void
    let onInstall: (FomodSelectionState) -> Void
    @State private var selection: FomodSelectionState

    init(preview: ModInstallPreview, onCancel: @escaping () -> Void, onInstall: @escaping (FomodSelectionState) -> Void) {
        self.preview = preview
        self.onCancel = onCancel
        self.onInstall = onInstall
        _selection = State(initialValue: preview.fomodSelection)
    }

    /// The installer asks questions, so the final list of files is not known yet.
    private var hasChoices: Bool { preview.fomodPlan?.steps.isEmpty == false }

    var body: some View {
        let issue = preview.fomodPlan?.selectionIssue(for: selection)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    notices
                    if let plan = preview.fomodPlan { installer(plan) }
                    contents
                    Text(outcome)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 12) {
                if let issue {
                    Label { Text(verbatim: issue) } icon: { Image(systemName: "exclamationmark.circle.fill") }
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
                Button(.Library.cancel, role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(preview.isUpdate ? .Mods.update : .Mods.install) { onInstall(selection) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!preview.canInstallAutomatically || issue != nil)
            }
            .padding(16)
        }
        .frame(minWidth: 480, idealWidth: 620, minHeight: 420, idealHeight: 620)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(preview.isUpdate ? .Mods.updateTitle : .Mods.installTitle)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: preview.archiveName)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(verbatim: preview.archiveName))
        }
    }

    @ViewBuilder private var notices: some View {
        if !preview.canInstallAutomatically {
            GameDetailNotice(
                title: Text(.Mods.cannotInstallTitle),
                message: Text(.Mods.cannotInstallMessage),
                symbol: "xmark.octagon.fill",
                tint: .red
            )
        }
        if !preview.requirements.isEmpty {
            GameDetailNotice(
                title: Text(.Mods.requirements),
                message: Text(verbatim: preview.requirements.joined(separator: "\n")),
                symbol: "link"
            )
        }
        if !preview.warnings.isEmpty {
            GameDetailNotice(
                title: Text(.Mods.warnings),
                message: Text(verbatim: preview.warnings.joined(separator: "\n")),
                symbol: "exclamationmark.triangle.fill"
            )
        }
        if preview.isUpdate {
            GameDetailNotice(
                title: Text(.Mods.replacesTitle),
                message: Text(.Mods.replacesMessage),
                symbol: "arrow.triangle.2.circlepath",
                tint: .blue
            )
        }
    }

    private var contents: some View {
        GameDetailCard(.Mods.contents, symbol: "shippingbox") {
            GameDetailFact(.Mods.type, value: preview.contentType.localizedTitle, symbol: preview.contentType.symbol)
            if !hasChoices {
                GameDetailFact(.Mods.files, value: preview.fileCount.formatted(), symbol: "doc.on.doc")
                if preview.pluginCount > 0 {
                    GameDetailFact(.Mods.plugins, value: preview.pluginCount.formatted(), symbol: "list.number")
                }
                if preview.totalSize > 0 {
                    GameDetailFact(
                        .Mods.size,
                        value: ByteCountFormatter.string(fromByteCount: preview.totalSize, countStyle: .file),
                        symbol: "internaldrive"
                    )
                }
            }
            GameDetailFact(.Mods.placement, value: preview.deployStrategy.localizedTitle, symbol: "arrow.down.app")
            GameDetailFact(.Mods.archive, value: archiveFormat, symbol: "archivebox")
            GameDetailFact(
                .Mods.detectedRoot,
                value: preview.contentType == .skyrimScriptExtender ? preview.detectedRoot : "/\(preview.detectedRoot)",
                symbol: "folder"
            )
        }
    }

    private var archiveFormat: String {
        let isDazip = preview.adapter == .dragonAgeOrigins && preview.archiveName.lowercased().hasSuffix(".dazip")
        return isDazip ? "DAZIP" : preview.format.rawValue.uppercased()
    }

    private var outcome: LocalizedStringResource {
        if preview.adapter == .gtaSanAndreasDefinitiveEdition { return .Mods.outcomePak }
        if preview.contentType == .skyrimScriptExtender { return .Mods.outcomeScriptExtender }
        if preview.isUpdate { return .Mods.outcomeUpdate }
        return preview.deploysImmediately ? .Mods.outcomeDeploysNow : .Mods.outcomeInstall
    }

    // MARK: Installer choices

    @ViewBuilder private func installer(_ plan: FomodInstallPlan) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: plan.moduleName).font(.title3.weight(.semibold))
            Text(plan.steps.isEmpty ? .Mods.noChoices : .Mods.chooseOptions)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        ForEach(plan.presentedSteps(for: selection)) { step in
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: step.step.name).font(.headline)
                if !step.step.description.isEmpty {
                    Text(verbatim: step.step.description).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(step.groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: group.group.name).font(.callout.weight(.semibold))
                        ForEach(group.options) { option in
                            self.option(option, group: group.group, plan: plan)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .borealSurface(cornerRadius: 12)
                }
            }
        }
    }

    private func option(_ option: FomodResolvedOption, group: FomodGroup, plan: FomodInstallPlan) -> some View {
        Button {
            selection = plan.toggled(optionID: option.id, in: selection)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: symbol(for: option, in: group))
                    .foregroundStyle(option.type.isUsable && option.isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: option.option.name).fontWeight(.medium)
                        Spacer(minLength: 8)
                        Text(option.type.localizedTitle).font(.caption).foregroundStyle(.secondary)
                    }
                    if !option.option.description.isEmpty {
                        Text(verbatim: option.option.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!option.type.isUsable || option.type.isRequired || group.type == .selectAll)
        .accessibilityAddTraits(option.isSelected ? .isSelected : [])
    }

    private func symbol(for option: FomodResolvedOption, in group: FomodGroup) -> String {
        if !option.type.isUsable { return "xmark.circle" }
        if group.type == .selectExactlyOne || group.type == .selectAtMostOne {
            return option.isSelected ? "largecircle.fill.circle" : "circle"
        }
        return option.isSelected ? "checkmark.square.fill" : "square"
    }
}
