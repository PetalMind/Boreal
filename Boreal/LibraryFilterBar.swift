import SwiftUI

/// One row with every library filter and the number of games behind it.
struct LibraryFilterBar: View {
    let scope: LibraryScope
    let facets: LibraryFacets
    let inset: CGFloat
    @Binding var refinements: LibraryRefinements

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        availabilityChip(
                            title: .Library.all,
                            count: facets.anyAvailability,
                            selected: refinements.availability.isEmpty
                        ) {
                            refinements.availability = []
                        }
                        ForEach(scope.availabilityFilters, id: \.self) { filter in
                            let selected = refinements.availability.contains(filter)
                            let count = facets.availability[filter] ?? 0
                            availabilityChip(title: filter.title, count: count, selected: selected) {
                                refinements.availability = selected ? refinements.availability.subtracting([filter]) : [filter]
                            }
                            .disabled(count == 0 && !selected)
                        }
                    }
                    .padding(.leading, inset)
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)

                HStack(spacing: 6) {
                    if !refinements.producer.isEmpty { producerChip }
                    if showsSourceMenu { sourceMenu }
                    compatibilityMenu
                    if !refinements.isEmpty {
                        Button {
                            refinements = LibraryRefinements()
                        } label: {
                            Label(.Library.clearFilters, systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .help(Text(.Library.clearFilters))
                    }
                }
                .fixedSize()
                .padding(.trailing, inset)
            }
            Divider()
        }
        .background(.bar)
    }

    private func availabilityChip(
        title: LocalizedStringResource,
        count: Int,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                Text(count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(LibraryChipButtonStyle(selected: selected))
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(.Library.gameCount(count)))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var producerChip: some View {
        Button {
            refinements.producer = ""
        } label: {
            Label(.Library.producerFilter(refinements.producer), systemImage: "xmark")
                .lineLimit(1)
                .frame(maxWidth: 200)
        }
        .buttonStyle(LibraryChipButtonStyle(selected: true))
        .help(Text(.Library.removeFilter))
    }

    private var showsSourceMenu: Bool {
        if case .source = scope { return false }
        return true
    }

    private var sourceMenu: some View {
        filterMenu(
            title: .Library.source,
            symbol: "square.stack.3d.up",
            values: LibrarySourceFilter.allCases,
            selection: $refinements.sources,
            count: { facets.sources[$0] ?? 0 },
            label: { ($0.title, $0.symbol) }
        )
    }

    private var compatibilityMenu: some View {
        filterMenu(
            title: .Library.compatibilityTitle,
            symbol: "checkmark.seal",
            values: LibraryCompatibilityFilter.allCases,
            selection: $refinements.compatibility,
            count: { facets.compatibility[$0] ?? 0 },
            label: { ($0.title, $0.symbol) }
        )
    }

    private func filterMenu<Value: Hashable>(
        title: LocalizedStringResource,
        symbol: String,
        values: [Value],
        selection: Binding<Set<Value>>,
        count: @escaping (Value) -> Int,
        label: @escaping (Value) -> (title: LocalizedStringResource, symbol: String)
    ) -> some View {
        let selected = selection.wrappedValue
        return Menu {
            ForEach(values, id: \.self) { value in
                let isSelected = selected.contains(value)
                Toggle(isOn: Binding(
                    get: { selection.wrappedValue.contains(value) },
                    set: { isOn in
                        if isOn { selection.wrappedValue.insert(value) } else { selection.wrappedValue.remove(value) }
                    }
                )) {
                    Label(label(value).title, systemImage: label(value).symbol)
                }
                .badge(count(value))
                .disabled(count(value) == 0 && !isSelected)
            }
            if !selected.isEmpty {
                Divider()
                Button(.Library.clear) { selection.wrappedValue = [] }
            }
        } label: {
            if selected.count > 1 {
                Label(.Library.selectedFilterCount(selected.count), systemImage: symbol)
            } else if let only = selected.first {
                Label(label(only).title, systemImage: label(only).symbol)
            } else {
                Label(title, systemImage: symbol)
            }
        }
        .menuStyle(.button)
        .buttonStyle(LibraryChipButtonStyle(selected: !selected.isEmpty))
        .help(Text(title))
        .accessibilityLabel(Text(title))
    }
}

struct LibraryChipButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06), in: Capsule())
            .overlay {
                Capsule().strokeBorder(
                    selected
                        ? Color.accentColor.opacity(contrast == .increased ? 1 : 0.55)
                        : Color.primary.opacity(contrast == .increased ? 0.4 : 0)
                )
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}
