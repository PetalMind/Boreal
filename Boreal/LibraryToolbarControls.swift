import SwiftUI

enum LibraryCardSize: String, CaseIterable {
    case small, medium, large

    var title: LocalizedStringResource {
        switch self {
        case .small: .Library.cardSizeSmall
        case .medium: .Library.cardSizeMedium
        case .large: .Library.cardSizeLarge
        }
    }

    var minimumWidth: CGFloat {
        switch self {
        case .small: 148
        case .medium: 176
        case .large: 220
        }
    }

    var spacing: CGFloat { self == .small ? 14 : 18 }
}

/// Controls how the library is presented. Filters live in `LibraryFilterBar`.
struct LibraryToolbarControls: View {
    @Binding var style: ContentView.LibraryStyle
    @Binding var sort: LibrarySort
    @Binding var reversed: Bool
    @Binding var grouping: LibraryGrouping
    @Binding var cardSize: LibraryCardSize

    var body: some View {
        Picker(selection: $style) {
            Label(.Library.grid, systemImage: "square.grid.2x2").tag(ContentView.LibraryStyle.grid)
            Label(.Library.list, systemImage: "list.bullet").tag(ContentView.LibraryStyle.list)
        } label: {
            Text(.Library.viewLayout)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .help(Text(.Library.viewLayout))

        Menu {
            Picker(selection: naturalSort) {
                ForEach(LibrarySort.allCases, id: \.self) { value in
                    Label(value.title, systemImage: value.symbol).tag(value)
                }
            } label: {
                Text(.Library.sortBy)
            }
            .pickerStyle(.inline)
            Toggle(isOn: $reversed) { Text(.Library.reverseOrder) }

            // The list is flat and has its own row height.
            if style == .grid {
                Picker(selection: $grouping) {
                    ForEach(LibraryGrouping.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                } label: {
                    Text(.Library.groupBy)
                }
                .pickerStyle(.inline)

                Picker(selection: $cardSize) {
                    ForEach(LibraryCardSize.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                } label: {
                    Text(.Library.cardSize)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label(.Library.viewOptions, systemImage: "arrow.up.arrow.down")
        }
        .help(Text(.Library.sortGroupHelp))
    }

    /// Choosing another order starts from its natural direction.
    private var naturalSort: Binding<LibrarySort> {
        Binding(
            get: { sort },
            set: { value in
                sort = value
                reversed = false
            }
        )
    }
}
