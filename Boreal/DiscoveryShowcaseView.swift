import SwiftUI

/// Names of the main genres in the language of the interface. Other Steam tags
/// keep their original name.
nonisolated enum DiscoveryGenre {
    static func title(_ name: String) -> String {
        switch name {
        case "Action": String(localized: "genre.action", defaultValue: "Action")
        case "Adventure": String(localized: "genre.adventure", defaultValue: "Adventure")
        case "RPG": String(localized: "genre.rpg", defaultValue: "RPG")
        case "Strategy": String(localized: "genre.strategy", defaultValue: "Strategy")
        case "Simulation": String(localized: "genre.simulation", defaultValue: "Simulation")
        case "Shooter": String(localized: "genre.shooter", defaultValue: "Shooter")
        case "Puzzle": String(localized: "genre.puzzle", defaultValue: "Puzzle")
        case "Platformer": String(localized: "genre.platformer", defaultValue: "Platformer")
        case "Racing": String(localized: "genre.racing", defaultValue: "Racing")
        case "Sports": String(localized: "genre.sports", defaultValue: "Sports")
        case "Horror": String(localized: "genre.horror", defaultValue: "Horror")
        case "Casual": String(localized: "genre.casual", defaultValue: "Casual")
        case "Indie": String(localized: "genre.indie", defaultValue: "Indie")
        default: name
        }
    }
}

/// The recommended page: today's picks, shelves and genres.
struct DiscoveryShowcaseView: View {
    @Environment(BorealStore.self) private var store
    let showcase: DiscoveryShowcase
    let width: CGFloat
    /// Page margin that shelves may scroll into.
    let inset: CGFloat
    let open: (AppleGamingWikiGame) -> Void
    let showAll: (DiscoveryFilters) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: BorealSpacing.section) {
            if !showcase.featured.isEmpty {
                DiscoverySpotlight(games: showcase.featured, width: width, open: open)
                    .borealEntrance()
            }
            if !store.savedDiscoveryGames.isEmpty {
                // The latest addition is the one the user looks for.
                DiscoveryShelfView(
                    title: Text("Saved for later"),
                    games: store.savedDiscoveryGames.reversed(),
                    width: width,
                    inset: inset,
                    open: open
                )
                .task(id: store.savedDiscoveryGames.count) { await store.refreshSavedDiscoveryPrices() }
            }
            ForEach(showcase.shelves) { shelf in
                DiscoveryShelfView(
                    title: title(shelf.kind),
                    games: shelf.games,
                    filters: shelf.filters,
                    width: width,
                    inset: inset,
                    showAll: { showAll(shelf.filters) },
                    open: open
                )
            }
            if !showcase.genres.isEmpty { genres }
        }
    }

    private func title(_ kind: DiscoveryShelf.Kind) -> Text {
        switch kind {
        case .native: Text("Native on Mac")
        case .windows: Text("Windows games that run well")
        case .genre(let name): Text(verbatim: DiscoveryGenre.title(name))
        case .mac: Text("Games with a Mac version")
        }
    }

    private var genres: some View {
        VStack(alignment: .leading, spacing: 14) {
            BorealSectionHeader("Browse by genre")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 14) {
                ForEach(showcase.genres) { genre in
                    DiscoveryGenreTile(genre: genre) {
                        showAll(DiscoveryFilters(scope: .all, genre: .named(genre.name)))
                    }
                }
            }
        }
    }
}

// MARK: - Today's picks

/// One pick on wide artwork, the others beside it. It changes only on request.
private struct DiscoverySpotlight: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let games: [AppleGamingWikiGame]
    let width: CGFloat
    let open: (AppleGamingWikiGame) -> Void
    @State private var selectedID: String?
    @State private var isHovered = false

    private var motion: BorealMotionEnvironment { BorealMotionEnvironment(reduceMotion: reduceMotion) }
    private var isWide: Bool { width >= 860 }

    var body: some View {
        if let game = games.first(where: { $0.id == selectedID }) ?? games.first {
            VStack(alignment: .leading, spacing: 14) {
                BorealSectionHeader("Today’s picks")
                if isWide {
                    HStack(spacing: 14) {
                        card(game, height: 360)
                        if games.count > 1 {
                            VStack(spacing: 6) {
                                ForEach(games) { pick($0, isSelected: $0.id == game.id) }
                                if games.count < 5 { Spacer(minLength: 0) }
                            }
                            .frame(width: min(320, width * 0.3), height: 360)
                        }
                    }
                } else {
                    card(game, height: 280)
                    if games.count > 1 {
                        HStack(spacing: 10) {
                            ForEach(games) { thumbnail($0, isSelected: $0.id == game.id) }
                        }
                    }
                }
            }
        }
    }

    private func card(_ game: AppleGamingWikiGame, height: CGFloat) -> some View {
        Button { open(game) } label: {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .overlay {
                    DiscoveryArtwork(
                        sources: store.discoveryArtworkSources(for: game, isWide: true),
                        title: game.title,
                        showsTitle: false,
                        maxPixelSize: 1600
                    )
                    .scaleEffect(isHovered && !reduceMotion ? 1.03 : 1)
                    .animation(motion.zoom, value: isHovered)
                    .id(game.id)
                    .transition(.opacity)
                }
                .overlay { BorealArtworkScrim(strength: 0.88) }
                .overlay(alignment: .bottomLeading) { caption(game) }
                .clipShape(RoundedRectangle(cornerRadius: BorealRadius.feature, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: BorealRadius.feature, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .overlay(alignment: .topTrailing) { DiscoverySaveButton(game: game).padding(8) }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 14) {
                DiscoveryPriceLabel(game: game)
                Button("Show details") { open(game) }
                    .buttonStyle(BorealPrimaryActionButtonStyle())
            }
            .environment(\.colorScheme, .dark)
            .padding(20)
        }
        .modifier(DiscoveryGameData(game: game, needsSummary: true))
    }

    private func caption(_ game: AppleGamingWikiGame) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DiscoveryReportLabel(game: game, isOverArtwork: true)
            Text(verbatim: game.title)
                .font(.largeTitle.weight(.bold))
                .lineLimit(2)
            if let summary = store.discoveryMetadata(for: game)?.summary, !summary.isEmpty {
                Text(verbatim: summary)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(2)
                    .frame(maxWidth: 560, alignment: .leading)
            } else if let genres = store.discoveryGenreText(for: game) {
                Text(verbatim: genres).font(.body).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
            }
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(.white)
        .padding(.leading, 24)
        .padding(.bottom, 22)
        // Leaves room for the price and the button above this label.
        .padding(.trailing, 250)
    }

    private func pick(_ game: AppleGamingWikiGame, isSelected: Bool) -> some View {
        Button { select(game) } label: {
            HStack(spacing: 12) {
                DiscoveryArtwork(sources: store.discoveryArtworkSources(for: game), title: game.title, showsTitle: false)
                    .frame(width: 104, height: 49)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: game.title).font(.callout.weight(.semibold)).lineLimit(1)
                    DiscoveryReportLabel(game: game)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(maxHeight: games.count == 5 ? .infinity : 67)
            .background(
                .primary.opacity(isSelected ? 0.09 : 0),
                in: RoundedRectangle(cornerRadius: BorealRadius.surface, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func thumbnail(_ game: AppleGamingWikiGame, isSelected: Bool) -> some View {
        Button { select(game) } label: {
            DiscoveryArtwork(sources: store.discoveryArtworkSources(for: game), title: game.title, showsTitle: false)
                .aspectRatio(DiscoveryArtwork.headerRatio, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: BorealRadius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: BorealRadius.control, style: .continuous)
                        .strokeBorder(.primary.opacity(isSelected ? 0.9 : 0.1), lineWidth: isSelected ? 2 : 1)
                }
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: game.title))
        .accessibilityLabel(Text(verbatim: game.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func select(_ game: AppleGamingWikiGame) {
        withAnimation(motion.stateChange) { selectedID = game.id }
    }
}

// MARK: - Shelf

/// A sideways list with buttons for a mouse without a horizontal wheel.
struct DiscoveryShelfView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: Text
    let games: [AppleGamingWikiGame]
    var filters = DiscoveryFilters()
    let width: CGFloat
    let inset: CGFloat
    var showAll: (() -> Void)?
    let open: (AppleGamingWikiGame) -> Void
    @State private var leadingID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            BorealSectionHeader(title: title) {
                HStack(spacing: 14) {
                    if let showAll {
                        Button("Show all", action: showAll)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                    if games.count > pageLength {
                        HStack(spacing: 2) {
                            stepButton("Previous", symbol: "chevron.left", target: leadingIndex - pageLength)
                                .disabled(leadingIndex == 0)
                            stepButton("Next", symbol: "chevron.right", target: leadingIndex + pageLength)
                                .disabled(leadingIndex + pageLength >= games.count)
                        }
                    }
                }
            }
            DiscoveryShelfScroll(inset: inset, leadingID: $leadingID) {
                ForEach(games) { game in
                    DiscoveryGameTile(game: game, filters: filters) { open(game) }
                        .frame(width: DiscoveryGameTile.shelfWidth)
                }
            }
        }
    }

    /// Games that fit completely, so a step never skips one.
    private var pageLength: Int {
        max(1, Int((width + BorealSpacing.group) / (DiscoveryGameTile.shelfWidth + BorealSpacing.group)))
    }

    private var leadingIndex: Int { games.firstIndex { $0.id == leadingID } ?? 0 }

    private func stepButton(_ title: LocalizedStringKey, symbol: String, target: Int) -> some View {
        Button {
            let index = min(max(0, target), max(0, games.count - pageLength))
            withAnimation(BorealMotionEnvironment(reduceMotion: reduceMotion).scroll) { leadingID = games[index].id }
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.callout.weight(.semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(title)
    }
}

// MARK: - Genre

private struct DiscoveryGenreTile: View {
    @Environment(BorealStore.self) private var store
    let genre: DiscoveryGenreSummary
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 88)
                .overlay {
                    if let cover = genre.cover {
                        DiscoveryArtwork(sources: store.discoveryArtworkSources(for: cover), title: genre.name, showsTitle: false)
                    }
                }
                .overlay { Color.black.opacity(0.58) }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: DiscoveryGenre.title(genre.name)).font(.body.weight(.semibold))
                        Text(verbatim: genre.count.formatted()).font(.callout).monospacedDigit().opacity(0.8)
                    }
                    .foregroundStyle(.white)
                    .padding(12)
                }
                .clipShape(RoundedRectangle(cornerRadius: BorealRadius.surface, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: BorealRadius.surface, style: .continuous))
        }
        .buttonStyle(.plain)
        .borealHoverLift()
    }
}
