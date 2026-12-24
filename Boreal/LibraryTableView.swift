import SwiftUI

/// List layout with native selection, sortable headers and row menus.
struct LibraryTableView<MenuContent: View>: View {
    let items: [LibraryItem]
    let favorites: Set<String>
    @Binding var sort: LibrarySort
    @Binding var reversed: Bool
    let open: (LibraryItem) -> Void
    let quickAction: (LibraryItem) -> Void
    @ViewBuilder let menu: (LibraryItem) -> MenuContent

    @State private var selection: LibraryItem.ID?

    var body: some View {
        Table(items, selection: $selection, sortOrder: sortOrder) {
            TableColumn(Text(.Library.name), sortUsing: LibraryColumnComparator(.name)) { item in
                nameCell(item)
            }
            .width(min: 200, ideal: 280)

            TableColumn(Text(.Library.status), sortUsing: LibraryColumnComparator(.status)) { item in
                HStack(spacing: 7) {
                    if item.running {
                        BorealStatusDot(tone: .positive, isActive: true)
                    } else {
                        Image(systemName: item.statusSymbol).accessibilityHidden(true)
                    }
                    Text(item.displayStatus)
                }
                .foregroundStyle(item.statusColor)
            }
            .width(min: 105, ideal: 135)

            TableColumn(Text(.Library.compatibilityTitle), sortUsing: LibraryColumnComparator(.compatibility)) { item in
                Label(item.localizedCompatibilityText, systemImage: item.compatibilitySymbol)
                    .foregroundStyle(item.compatibilityColor)
            }
            .width(min: 105, ideal: 130)

            TableColumn(Text(.Library.lastUsed), sortUsing: LibraryColumnComparator(.lastUsed)) { item in
                if let lastUsed = item.lastUsed {
                    Text(lastUsed, format: Date.FormatStyle(date: .abbreviated))
                } else {
                    Text(.Library.never).foregroundStyle(.secondary)
                }
            }
            .width(min: 90, ideal: 105)

            TableColumn(Text(.Library.playtime), sortUsing: LibraryColumnComparator(.playtime)) { item in
                Text(item.formattedPlaytime).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 85)

            TableColumn(Text(.Library.sortRating), sortUsing: LibraryColumnComparator(.rating)) { item in
                Text(verbatim: item.formattedRating ?? "—").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 70)

            TableColumn(Text(.Library.sortSize), sortUsing: LibraryColumnComparator(.size)) { item in
                Text(verbatim: item.formattedStorage ?? "—").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 75, ideal: 90)

            TableColumn(Text(.Library.actionsTitle)) { item in
                Button {
                    quickAction(item)
                } label: {
                    Label(item.quickActionTitle, systemImage: item.quickActionSymbol)
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(Text(item.quickActionTitle))
            }
            .width(min: 50, ideal: 56, max: 72)
        }
        .contextMenu(forSelectionType: LibraryItem.ID.self) { ids in
            if let item = item(in: ids) { menu(item) }
        } primaryAction: { ids in
            if let item = item(in: ids) { open(item) }
        }
    }

    private func nameCell(_ item: LibraryItem) -> some View {
        HStack(spacing: 10) {
            LibraryItemThumbnail(item: item)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.name).fontWeight(.medium).lineLimit(1)
                    if favorites.contains(item.favoriteKey) {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .accessibilityLabel(Text(.Navigation.favoritesTitle))
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: item.source.symbol).accessibilityHidden(true)
                    Text(item.source.title)
                    if !item.subtitle.isEmpty {
                        Text(verbatim: "· \(item.subtitle)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private var sortOrder: Binding<[LibraryColumnComparator]> {
        Binding(
            get: { [LibraryColumnComparator(sort: sort, reversed: reversed)] },
            set: { order in
                guard let comparator = order.first else { return }
                sort = comparator.sort
                reversed = comparator.isReversed
            }
        )
    }

    private func item(in ids: Set<LibraryItem.ID>) -> LibraryItem? {
        guard let id = ids.first else { return nil }
        return items.first { $0.id == id }
    }
}
