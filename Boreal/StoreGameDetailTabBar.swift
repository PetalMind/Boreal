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
                StoreGameDetailTabRow(tabs: tabs, visibleCount: count, selection: $selection, title: title)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct StoreGameDetailTabRow<Tab: Hashable>: View {
    let tabs: [Tab]
    let visibleCount: Int
    @Binding var selection: Tab
    let title: (Tab) -> LocalizedStringResource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    var body: some View {
        let overflow = Array(tabs.dropFirst(visibleCount))
        HStack(spacing: 24) {
            ForEach(Array(tabs.prefix(visibleCount)), id: \.self) { tab in
                BorealTabButton(title: title(tab), isSelected: selection == tab, underline: underline) { selection = tab }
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
                    Text(isSelected ? title(selection) : .Library.moreSections)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if isSelected {
                                Capsule()
                                    .fill(.primary)
                                    .frame(height: 2)
                                    .matchedGeometryEffect(id: "underline", in: underline)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
        .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).selection, value: selection)
    }
}
