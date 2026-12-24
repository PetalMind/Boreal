import AppKit
import SwiftUI

/// The mods of a profile with search, filters and details of the selection.
struct ModLibraryView: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: StoreLibraryGame
    let snapshot: ModLibrarySnapshot
    let width: CGFloat
    @Binding var query: ModLibraryQuery
    let importMod: () -> Void

    @State private var selection: Set<UUID> = []
    @State private var modToRemove: InstalledMod?

    private var isBusy: Bool { store.isModOperationActive(for: game) }

    var body: some View {
        let mods = snapshot.mods(matching: query)
        VStack(alignment: .leading, spacing: 10) {
            if snapshot.state.mods.isEmpty {
                emptyLibrary
            } else {
                searchRow(mods)
                filterRow
                if mods.isEmpty {
                    noResults
                } else if width >= 880 {
                    HStack(alignment: .top, spacing: 16) {
                        list(mods)
                        inspector(mods).frame(width: 300)
                    }
                } else {
                    list(mods)
                    inspector(mods)
                }
            }
        }
        .onChange(of: mods.map(\.id), initial: true) { _, ids in
            selection.formIntersection(ids)
            if selection.isEmpty, let first = ids.first { selection = [first] }
        }
        .confirmationDialog(
            Text(.Mods.removeTitle(modToRemove?.name ?? "")),
            isPresented: Binding(get: { modToRemove != nil }, set: { if !$0 { modToRemove = nil } })
        ) {
            Button(.Mods.remove, role: .destructive) {
                if let modToRemove { store.removeMod(modToRemove.id, for: game) }
                modToRemove = nil
            }
            Button(.Library.cancel, role: .cancel) { modToRemove = nil }
        } message: {
            Text(.Mods.removeMessage)
        }
    }

    // MARK: Search and filters

    private func searchRow(_ mods: [InstalledMod]) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(text: $query.text) { Text(.Mods.search) }
                    .textFieldStyle(.plain)
                if !query.text.isEmpty {
                    Button { query.text = "" } label: {
                        Label(.Library.clear, systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: 280)
            Spacer(minLength: 0)
            listedModsMenu(mods)
            Menu {
                Picker(selection: $query.sort) {
                    ForEach(ModLibrarySort.allCases, id: \.self) { sort in
                        Text(sort.title).tag(sort)
                    }
                } label: {
                    Text(.Mods.sort)
                }
                .pickerStyle(.inline)
            } label: {
                Label(query.sort.title, systemImage: "arrow.up.arrow.down")
            }
            .fixedSize()
            .help(Text(.Mods.sort))
        }
    }

    private func listedModsMenu(_ mods: [InstalledMod]) -> some View {
        let changeable = mods.filter(snapshot.canChange)
        return Menu {
            Button(.Mods.enableAll, systemImage: "checkmark.circle") { setEnabled(true, mods: changeable) }
                .disabled(changeable.allSatisfy(\.enabled))
            Button(.Mods.disableAll, systemImage: "circle") { setEnabled(false, mods: changeable) }
                .disabled(!changeable.contains(where: \.enabled))
        } label: {
            Label(.Mods.listedMods, systemImage: "checklist")
        }
        .fixedSize()
        .disabled(isBusy || changeable.isEmpty)
        .help(Text(.Mods.listedModsHelp))
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(ModLibraryFilter.allCases, id: \.self, content: filterChip)
                }
            }
            .scrollIndicators(.hidden)
            if snapshot.contentTypes.count > 1 { typeMenu }
        }
    }

    private func filterChip(_ filter: ModLibraryFilter) -> some View {
        let count = snapshot.count(of: filter, in: query)
        let isSelected = query.filter == filter
        return Button {
            query.filter = filter
        } label: {
            HStack(spacing: 5) {
                Text(filter.title)
                Text(count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(ModFilterButtonStyle(selected: isSelected))
        .disabled(count == 0 && !isSelected && filter != .all)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var typeMenu: some View {
        Menu {
            Picker(selection: $query.contentType) {
                Text(.Mods.anyType).tag(ModContentType?.none)
                ForEach(snapshot.contentTypes, id: \.self) { type in
                    Label(type.localizedTitle, systemImage: type.symbol).tag(ModContentType?.some(type))
                }
            } label: {
                Text(.Mods.type)
            }
            .pickerStyle(.inline)
        } label: {
            Label(query.contentType?.localizedTitle ?? .Mods.type, systemImage: query.contentType?.symbol ?? "square.stack.3d.up")
        }
        .menuStyle(.button)
        .buttonStyle(ModFilterButtonStyle(selected: query.contentType != nil))
        .fixedSize()
    }

    // MARK: List

    private func list(_ mods: [InstalledMod]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            table(mods)
            Text(orderHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var orderHint: LocalizedStringResource {
        guard query.sort == .priority else { return .Mods.orderNeedsPriority }
        return snapshot.state.adapter.firstModWins ? .Mods.orderFirstWins : .Mods.orderLastWins
    }

    private func table(_ mods: [InstalledMod]) -> some View {
        Table(of: InstalledMod.self, selection: $selection) {
            TableColumn(Text(.Mods.columnOn), content: { (mod: InstalledMod) in
                Toggle(isOn: enabledBinding(for: mod)) { Text(verbatim: mod.name) }
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(isBusy || !snapshot.canChange(mod))
            })
            .width(min: 44, ideal: 48, max: 60)

            TableColumn(Text(verbatim: "#"), content: { (mod: InstalledMod) in
                Text(mod.priority + 1, format: .number)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            })
            .width(min: 30, ideal: 36, max: 50)

            TableColumn(Text(.Mods.columnMod), content: { (mod: InstalledMod) in nameCell(mod) })
                .width(min: 180, ideal: 300)

            TableColumn(Text(.Mods.version), content: { (mod: InstalledMod) in
                Text(verbatim: mod.version ?? "—").foregroundStyle(.secondary).lineLimit(1)
            })
            .width(min: 60, ideal: 80, max: 120)

            TableColumn(Text(.Mods.columnConflicts), content: { (mod: InstalledMod) in
                let count = snapshot.conflicts(of: mod.id).count
                if count > 0 {
                    Label(count.formatted(), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(Text(.Mods.conflictFiles(count)))
                } else {
                    Text(verbatim: "—").foregroundStyle(.tertiary)
                }
            })
            .width(min: 60, ideal: 75, max: 100)
        } rows: {
            ForEach(mods) { mod in
                TableRow(mod)
                    .itemProvider {
                        guard query.sort == .priority, !isBusy, snapshot.canChange(mod) else { return nil }
                        return NSItemProvider(object: "\(dragPrefix)\(mod.id.uuidString)" as NSString)
                    }
            }
            .dropDestination(for: String.self) { destination, items in
                reorder(items, to: destination, among: mods)
            }
        }
        .tableStyle(.inset)
        .contextMenu(forSelectionType: UUID.self) { ids in
            menu(for: mods.filter { ids.contains($0.id) })
        }
        .frame(height: min(520, max(200, CGFloat(mods.count) * 44 + 48)))
        .clipShape(RoundedRectangle(cornerRadius: BorealRadius.surface))
        .borealSurface()
    }

    private func nameCell(_ mod: InstalledMod) -> some View {
        HStack(spacing: 9) {
            Image(systemName: mod.contentType.symbol)
                .foregroundStyle(mod.enabled ? Color.accentColor : Color.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: mod.name).fontWeight(.medium).lineLimit(1)
                Group {
                    if mod.isExternallyDetected {
                        Text(.Mods.sourceExternal).foregroundStyle(.orange)
                    } else if !mod.requirements.isEmpty {
                        Text(.Mods.requires(mod.requirements.map(ModNote.localized).joined(separator: ", "))).foregroundStyle(.orange)
                    } else {
                        Text(mod.contentType.localizedTitle).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .opacity(mod.enabled ? 1 : 0.65)
    }

    @ViewBuilder private func menu(for mods: [InstalledMod]) -> some View {
        let changeable = mods.filter(snapshot.canChange)
        if !changeable.isEmpty {
            Button(.Mods.enable, systemImage: "checkmark.circle") { setEnabled(true, mods: changeable) }
                .disabled(isBusy || changeable.allSatisfy(\.enabled))
            Button(.Mods.disable, systemImage: "circle") { setEnabled(false, mods: changeable) }
                .disabled(isBusy || !changeable.contains(where: \.enabled))
        }
        if mods.count == 1, let mod = mods.first {
            Divider()
            stepButton(.up, title: .Mods.moveUp, symbol: "arrow.up", mod: mod)
            stepButton(.down, title: .Mods.moveDown, symbol: "arrow.down", mod: mod)
            if let page = snapshot.state.adapter.nexusPage(for: mod) {
                Divider()
                Button(.Mods.openModPage, systemImage: "safari") { NSWorkspace.shared.open(page) }
            }
            if !mod.isExternallyDetected {
                Divider()
                Button(.Mods.openFiles, systemImage: "folder") { store.openModFiles(mod.id, for: game) }
                Button(.Mods.removeAction, systemImage: "trash", role: .destructive) { modToRemove = mod }
                    .disabled(isBusy)
            }
        }
    }

    private func stepButton(
        _ step: ModPriorityMove.Step,
        title: LocalizedStringResource,
        symbol: String,
        mod: InstalledMod
    ) -> some View {
        let move = ModPriorityMove(step, for: mod, in: snapshot)
        return Button(title, systemImage: symbol) { apply(move) }
            .disabled(isBusy || move == nil)
    }

    // MARK: Details

    @ViewBuilder private func inspector(_ mods: [InstalledMod]) -> some View {
        let selected = mods.filter { selection.contains($0.id) }
        if selected.count > 1 {
            let changeable = selected.filter(snapshot.canChange)
            ModCard(.Mods.selectedCount(selected.count)) {
                HStack(spacing: 10) {
                    Button(.Mods.enable) { setEnabled(true, mods: changeable) }
                        .disabled(changeable.allSatisfy(\.enabled))
                    Button(.Mods.disable) { setEnabled(false, mods: changeable) }
                        .disabled(!changeable.contains(where: \.enabled))
                }
                .disabled(isBusy)
            }
        } else if let mod = selected.first {
            ModInspector(
                game: game,
                mod: mod,
                snapshot: snapshot,
                isBusy: isBusy,
                isEnabled: enabledBinding(for: mod),
                move: apply,
                remove: { modToRemove = mod }
            )
            .id(mod.id)
        }
    }

    // MARK: Empty states

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label(.Mods.emptyTitle, systemImage: "shippingbox")
        } description: {
            Text(.Mods.emptyMessage(snapshot.state.adapter.acceptedFormats))
        } actions: {
            Button(.Mods.importMod, systemImage: "arrow.down.to.line", action: importMod)
                .disabled(isBusy)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
        .borealSurface()
    }

    private var noResults: some View {
        ContentUnavailableView {
            Label(.Mods.noResultsTitle, systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text(.Mods.noResultsMessage)
        } actions: {
            Button(.Library.clearFilters) { query = ModLibraryQuery(sort: query.sort) }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .borealSurface()
    }

    // MARK: Changes

    private func enabledBinding(for mod: InstalledMod) -> Binding<Bool> {
        Binding(
            get: { store.modState(for: game)?.mods.first { $0.id == mod.id }?.enabled ?? mod.enabled },
            set: { setEnabled($0, mods: [mod]) }
        )
    }

    private func setEnabled(_ enabled: Bool, mods: [InstalledMod]) {
        store.setModsEnabled(enabled, modIDs: Set(mods.map(\.id)), for: game)
    }

    private var dragPrefix: String { "boreal-mod:\(game.id.uuidString):\(snapshot.state.profileID):" }

    private func reorder(_ items: [String], to destination: Int, among mods: [InstalledMod]) {
        let ids = items.compactMap { $0.hasPrefix(dragPrefix) ? UUID(uuidString: String($0.dropFirst(dragPrefix.count))) : nil }
        // The profile may have changed while the row was being dragged.
        guard query.sort == .priority,
              ids.count == items.count,
              let current = store.modState(for: game),
              current.profileID == snapshot.state.profileID,
              current.mods.map(\.id) == snapshot.state.mods.map(\.id) else { return }
        apply(ModPriorityMove(moving: Set(ids), to: destination, among: mods, in: snapshot))
    }

    private func apply(_ move: ModPriorityMove?) {
        guard let move, !isBusy else { return }
        withAnimation(BorealMotionEnvironment(reduceMotion: reduceMotion).reorder) {
            store.moveMod(from: move.offsets, to: move.destination, for: game)
        }
    }
}
