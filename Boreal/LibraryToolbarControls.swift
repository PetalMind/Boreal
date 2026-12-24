import SwiftUI

/// Cover width in the grid, shared by the presets, the pinch and the View menu.
enum LibraryCoverSize {
    static let storageKey = "libraryCoverSize"
    static let standard = 168.0
    static let range = 132.0...260.0
    static let step = 24.0

    static func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }
}

enum LibraryCardSize: CaseIterable {
    case small, medium, large

    var title: LocalizedStringResource {
        switch self {
        case .small: .Library.cardSizeSmall
        case .medium: .Library.cardSizeMedium
        case .large: .Library.cardSizeLarge
        }
    }

    var width: Double {
        switch self {
        case .small: 144
        case .medium: LibraryCoverSize.standard
        case .large: 216
        }
    }
}

/// Controls how the library is presented. Filters live in `LibraryFilterBar`.
struct LibraryToolbarControls: View {
    @Binding var style: ContentView.LibraryStyle
    @Binding var sort: LibrarySort
    @Binding var reversed: Bool
    @Binding var grouping: LibraryGrouping
    @Binding var coverSize: Double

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

                Picker(selection: $coverSize) {
                    // Pinching picks a width between the presets, and then none is checked.
                    ForEach(LibraryCardSize.allCases, id: \.self) { value in
                        Text(value.title).tag(value.width)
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
