import SwiftUI

/// Scope and refinements of Discovery. The bar stays above the scrolling page.
struct DiscoveryFilterBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var filters: DiscoveryFilters
    @Binding var listLayout: Bool
    let genres: [String]
    /// Order and layout mean nothing for the picks and shelves.
    let showsListControls: Bool

    private var motion: BorealMotionEnvironment { BorealMotionEnvironment(reduceMotion: reduceMotion) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    scopes
                    Spacer(minLength: 12)
                    controls
                }
                VStack(alignment: .leading, spacing: 0) {
                    scopes
                    controls.frame(minHeight: 36)
                }
            }
            .frame(minHeight: 44)
            Divider()
            if !tokens.isEmpty {
                tokenRow.transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
            }
        }
        .animation(motion.control, value: tokens.map(\.id))
    }

    private var scopes: some View {
        BorealTabRow(
            tabs: DiscoveryScope.allCases,
            selection: Binding { filters.scope } set: { filters.select($0) }
        ) { $0.title }
    }

    // MARK: Menus

    private var controls: some View {
        HStack(spacing: 18) {
            genreMenu
            compatibilityMenu
            moreMenu
            if showsListControls {
                sortMenu
                layoutPicker
            }
        }
        .menuStyle(.borderlessButton)
        .foregroundStyle(.secondary)
        .fixedSize()
    }

    private var genreMenu: some View {
        let main = DiscoveryShowcaseRequest.mainGenres.filter(genres.contains)
        let others = genres.filter { !main.contains($0) }
        return Menu {
            Toggle("All genres", isOn: option(\.genre, .any, otherwise: .any))
            Divider()
            ForEach(main, id: \.self) { genreOption($0) }
            if !others.isEmpty {
                Menu("Other tags") {
                    ForEach(others, id: \.self) { genreOption($0) }
                }
            }
            Divider()
            Toggle("Genre not provided", isOn: option(\.genre, .missing, otherwise: .any))
        } label: {
            Text("Genre")
        }
    }

    private func genreOption(_ name: String) -> some View {
        Toggle(isOn: option(\.genre, .named(name), otherwise: .any)) {
            Text(verbatim: DiscoveryGenre.title(name))
        }
    }

    private var compatibilityMenu: some View {
        Menu {
            Toggle("All ratings", isOn: option(\.compatibility, .any, otherwise: .any))
            Toggle("Runs well", isOn: option(\.compatibility, .playable, otherwise: .any))
            Divider()
            ForEach(AppleGamingWikiRating.allCases.filter { $0 != .notApplicable }, id: \.self) { rating in
                Toggle(isOn: option(\.compatibility, .rating(rating), otherwise: .any)) {
                    Text(verbatim: rating.displayName)
                }
            }
        } label: {
            Text("Compatibility")
        }
        .help("Community reports from AppleGamingWiki. These are not tests performed by Boreal.")
    }

    private var moreMenu: some View {
        Menu {
            if !filters.availableMethods.isEmpty {
                Picker("Way to play", selection: refinement(\.method)) {
                    Text("All ways to play").tag(AppleGamingWikiPlatform.all)
                    ForEach(filters.availableMethods, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.inline)
            }
            Picker("Store", selection: refinement(\.storefront)) {
                ForEach(DiscoveryStoreFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Has compatibility report", isOn: refinement(\.hasCompatibilityReportOnly))
        } label: {
            Text("Filters")
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: $filters.sortOrder) {
                ForEach(DiscoverySortOrder.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(filters.sortOrder.title)
        }
        .help("Sort by")
        .accessibilityLabel("Sort by")
        .accessibilityValue(Text(filters.sortOrder.title))
    }

    private var layoutPicker: some View {
        Picker("View", selection: $listLayout) {
            Image(systemName: "square.grid.2x2").tag(false)
            Image(systemName: "list.bullet").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        .frame(width: 76)
        .help("Choose grid or list view")
        .accessibilityLabel("View layout")
    }

    private func refinement<Value>(_ keyPath: WritableKeyPath<DiscoveryFilters, Value>) -> Binding<Value> {
        Binding {
            filters[keyPath: keyPath]
        } set: { value in
            filters.refine { $0[keyPath: keyPath] = value }
        }
    }

    private func option<Value: Equatable>(
        _ keyPath: WritableKeyPath<DiscoveryFilters, Value>,
        _ value: Value,
        otherwise: Value
    ) -> Binding<Bool> {
        Binding {
            filters[keyPath: keyPath] == value
        } set: { isOn in
            filters.refine { $0[keyPath: keyPath] = isOn ? value : otherwise }
        }
    }

    // MARK: Active filters

    private struct Token: Identifiable {
        let id: String
        let title: String
        let remove: () -> Void
    }

    private var tokens: [Token] {
        var result: [Token] = []
        switch filters.genre {
        case .any: break
        case .missing:
            result.append(Token(id: "genre", title: String(localized: "Genre not provided")) { filters.genre = .any })
        case .named(let name):
            result.append(Token(id: "genre", title: DiscoveryGenre.title(name)) { filters.genre = .any })
        }
        switch filters.compatibility {
        case .any: break
        case .playable:
            result.append(Token(id: "rating", title: String(localized: "Runs well")) { filters.compatibility = .any })
        case .rating(let rating):
            result.append(Token(id: "rating", title: rating.displayName) { filters.compatibility = .any })
        }
        if filters.method != .all {
            result.append(Token(id: "method", title: filters.method.title) { filters.method = .all })
        }
        if filters.storefront != .any {
            let title = String(localized: filters.storefront.title)
            result.append(Token(id: "store", title: title) { filters.storefront = .any })
        }
        if filters.hasCompatibilityReportOnly {
            let title = String(localized: "Has compatibility report")
            result.append(Token(id: "report", title: title) { filters.hasCompatibilityReportOnly = false })
        }
        return result
    }

    private var tokenRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tokens) { token in
                    Button(action: token.remove) {
                        Label { Text(verbatim: token.title) } icon: { Image(systemName: "xmark") }
                            .labelStyle(BorealTokenLabelStyle())
                    }
                    .buttonStyle(.plain)
                    .help("Remove active filter")
                }
                if tokens.count > 1 {
                    Button("Reset filters") { filters.clearRefinements() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .padding(.vertical, 10)
        }
    }
}

extension DiscoveryStoreFilter {
    var title: LocalizedStringResource {
        switch self {
        case .any: "All stores"
        case .steam: "Steam"
        case .other: "Other / unknown"
        }
    }
}

extension DiscoverySortOrder {
    var title: LocalizedStringResource {
        switch self {
        case .recommended: "Recommended"
        case .nameAscending: "Name A–Z"
        case .nameDescending: "Name Z–A"
        }
    }
}
