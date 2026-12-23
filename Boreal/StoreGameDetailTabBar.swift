import SwiftUI

/// The same sections remain available when the detail pane becomes narrow.
struct StoreGameDetailTabBar<Tab: Hashable>: View {
    let tabs: [Tab]
    @Binding var selection: Tab
    let title: (Tab) -> LocalizedStringResource

    var body: some View {
        BorealTabStrip(tabs: tabs, selection: $selection, title: title)
            .overlay(alignment: .bottom) { Divider() }
    }
}
