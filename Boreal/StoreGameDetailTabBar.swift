import SwiftUI

/// One row of sections. Those that do not fit move to a menu at the end of the
/// row, which shows the name of the open section when it holds it.
struct StoreGameDetailTabBar<Tab: Hashable>: View {
    let tabs: [Tab]
    @Binding var selection: Tab
    let title: (Tab) -> LocalizedStringResource

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: tabs.count, through: 1, by: -1)), id: \.self) { count in
                row(visibleCount: count)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func row(visibleCount: Int) -> some View {
        let overflow = Array(tabs.dropFirst(visibleCount))
        return HStack(spacing: 4) {
            ForEach(Array(tabs.prefix(visibleCount)), id: \.self) { tab in
                Button { selection = tab } label: {
                    tabLabel(Text(title(tab)), isSelected: selection == tab)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
            if !overflow.isEmpty {
                let isSelected = overflow.contains(selection)
                Menu {
                    Picker(selection: $selection) {
                        ForEach(overflow, id: \.self) { tab in Text(title(tab)).tag(tab) }
                    } label: {
                        Text(.Library.moreSections)
                    }
                    .pickerStyle(.inline)
                } label: {
                    tabLabel(isSelected ? Text(title(selection)) : Text(.Library.moreSections), isSelected: isSelected)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
    }

    private func tabLabel(_ text: Text, isSelected: Bool) -> some View {
        text
            .font(.callout.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .overlay(alignment: .bottom) {
                Capsule().fill(isSelected ? Color.accentColor : .clear).frame(height: 3)
            }
            .contentShape(Rectangle())
    }
}
