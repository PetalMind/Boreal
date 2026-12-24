import AppKit
import SwiftUI

/// A game in a shelf or in the grid: artwork, name, best report and price.
struct DiscoveryGameTile: View {
    static let shelfWidth: CGFloat = 240

    @Environment(BorealStore.self) private var store
    let game: AppleGamingWikiGame
    /// Decides which reports count, for example only Wine.
    var filters = DiscoveryFilters()
    var isOwned = false
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                DiscoveryArtwork(sources: store.discoveryArtworkSources(for: game), title: game.title)
                    .aspectRatio(DiscoveryArtwork.headerRatio, contentMode: .fit)
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 6) {
                            DiscoveryDiscountBadge(game: game)
                            if isOwned { DiscoveryOwnedBadge() }
                        }
                        .padding(8)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: BorealRadius.artwork, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: BorealRadius.artwork, style: .continuous)
                            .strokeBorder(.primary.opacity(isHovered ? 0.3 : 0.08))
                    }
                    .borealHoverLift()

                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: game.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        DiscoveryReportLabel(game: game, filters: filters)
                        Spacer(minLength: 0)
                        DiscoveryPriceLabel(game: game)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: game.title))
        .overlay(alignment: .topTrailing) {
            DiscoverySaveButton(game: game, isRevealed: isHovered)
        }
        .onHover { isHovered = $0 }
        .contextMenu { DiscoveryGameMenu(game: game, open: open) }
        .modifier(DiscoveryGameData(game: game))
    }
}

/// The same game as one line of the list.
struct DiscoveryGameRow: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: AppleGamingWikiGame
    var filters = DiscoveryFilters()
    var isOwned = false
    /// Narrow windows show the report below the name instead of beside it.
    var showsReportColumn = true
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HStack(spacing: 14) {
                    DiscoveryArtwork(sources: store.discoveryArtworkSources(for: game), title: game.title, showsTitle: false)
                        .frame(width: 120, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: game.title).font(.body.weight(.semibold)).lineLimit(1)
                        if showsReportColumn {
                            if let genres { Text(verbatim: genres).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                        } else {
                            DiscoveryReportLabel(game: game, filters: filters)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if isOwned { DiscoveryOwnedBadge() }
                    if showsReportColumn {
                        DiscoveryReportLabel(game: game, filters: filters)
                            .frame(width: 190, alignment: .leading)
                    }
                    HStack(spacing: 6) {
                        DiscoveryDiscountBadge(game: game)
                        DiscoveryPriceLabel(game: game)
                    }
                    .frame(width: 130, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            DiscoverySaveButton(game: game, isRevealed: isHovered, isOverArtwork: false)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            .primary.opacity(isHovered ? 0.06 : 0),
            in: RoundedRectangle(cornerRadius: BorealRadius.control, style: .continuous)
        )
        .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).hover, value: isHovered)
        .onHover { isHovered = $0 }
        .contextMenu { DiscoveryGameMenu(game: game, open: open) }
        .modifier(DiscoveryGameData(game: game))
    }

    private var genres: String? { store.discoveryGenreText(for: game) }
}

/// A sideways list with room around its tiles, so its edge does not cut one that
/// is raised. The list keeps its place and may reach into the page margin.
struct DiscoveryShelfScroll<Content: View>: View {
    private static var room: CGFloat { 12 }

    var inset: CGFloat = 12
    var leadingID: Binding<String?> = .constant(nil)
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: BorealSpacing.group) { content }
                .scrollTargetLayout()
                .padding(.vertical, Self.room)
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: leadingID, anchor: .leading)
        .contentMargins(.horizontal, inset, for: .scrollContent)
        .padding(.vertical, -Self.room)
        .padding(.horizontal, -inset)
    }
}

// MARK: - Parts

/// The best community report and the way to play it describes.
struct DiscoveryReportLabel: View {
    let game: AppleGamingWikiGame
    var filters = DiscoveryFilters()
    /// Text over artwork stays white; the symbol keeps its meaning.
    var isOverArtwork = false

    var body: some View {
        let report = filters.bestReport(for: game)
        Label {
            Text(verbatim: title(report)).lineLimit(1)
        } icon: {
            Image(systemName: report?.rating.symbol ?? "questionmark.circle")
                .foregroundStyle(isOverArtwork ? Color.white : report?.rating.color ?? Color.secondary)
        }
        .labelStyle(DiscoveryCompactLabelStyle())
        .font(.callout)
        .foregroundStyle(isOverArtwork ? Color.white : Color.secondary)
    }

    private func title(_ report: AppleGamingWikiRatingEntry?) -> String {
        if let report { return "\(report.rating.displayName) · \(String(localized: report.localizedTitle))" }
        // A listed Mac version says nothing about how well it runs.
        if game.macOSStoreSupport == true { return "macOS · \(String(localized: "no reports"))" }
        return String(localized: "No compatibility data")
    }
}

private struct DiscoveryCompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// Stays empty without a price. The reason is given on the page of the game.
struct DiscoveryPriceLabel: View {
    @Environment(BorealStore.self) private var store
    let game: AppleGamingWikiGame

    var body: some View {
        let summary = store.discoveryPriceSummary(for: game)
        if let offer = summary?.bestOffer {
            let isLowest = summary?.isAtHistoricalLow == true
            Text(verbatim: offer.price.formatted)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isLowest ? Color.green : Color.primary)
                .fixedSize()
                .help(Text(verbatim: isLowest ? "\(offer.shop.name) · \(String(localized: "Lowest price ever"))" : offer.shop.name))
        }
    }
}

private struct DiscoveryDiscountBadge: View {
    @Environment(BorealStore.self) private var store
    let game: AppleGamingWikiGame

    var body: some View {
        if let discount = store.discoveryPriceSummary(for: game)?.bestOffer?.discountLabel {
            Text(verbatim: discount)
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.black)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(.green, in: Capsule())
        }
    }
}

private struct DiscoveryOwnedBadge: View {
    var body: some View {
        Label("In your library", systemImage: "checkmark")
            .labelStyle(DiscoveryCompactLabelStyle())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(.black.opacity(0.65), in: Capsule())
            .fixedSize()
    }
}

/// Appears under the pointer or with keyboard focus and stays for saved games.
struct DiscoverySaveButton: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: AppleGamingWikiGame
    var isRevealed = true
    var isOverArtwork = true
    @FocusState private var isFocused: Bool

    var body: some View {
        let motion = BorealMotionEnvironment(reduceMotion: reduceMotion)
        let isSaved = store.isDiscoveryGameSaved(game)
        let isVisible = isRevealed || isSaved || isFocused
        Button {
            store.toggleDiscoveryGame(game)
        } label: {
            Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .symbolEffect(.bounce, value: isSaved)
                .symbolEffectsRemoved(reduceMotion)
                .font(.callout.weight(.semibold))
                .foregroundStyle(isOverArtwork ? Color.white : Color.primary)
                .frame(width: 30, height: 30)
                .background(.black.opacity(isOverArtwork ? 0.6 : 0), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .opacity(isVisible ? 1 : 0)
        .animation(motion.hover, value: isVisible)
        .animation(motion.control, value: isSaved)
        .help(isSaved ? "Remove from saved games" : "Save to Discovery")
        .accessibilityLabel(isSaved ? "Saved" : "Save")
        .accessibilityAddTraits(isSaved ? .isSelected : [])
    }
}

private struct DiscoveryGameMenu: View {
    @Environment(BorealStore.self) private var store
    let game: AppleGamingWikiGame
    let open: () -> Void

    var body: some View {
        let isSaved = store.isDiscoveryGameSaved(game)
        Button("Show details", systemImage: "info.circle", action: open)
        Button(
            isSaved ? "Remove from saved games" : "Save to Discovery",
            systemImage: isSaved ? "bookmark.slash" : "bookmark"
        ) {
            store.toggleDiscoveryGame(game)
        }
        Divider()
        if let url = store.discoverySteamPageURL(for: game) {
            Link(destination: url) { Label("Open Steam store page", systemImage: "bag") }
        }
        // Games found only on Steam have no other source page.
        if let url = URL(string: game.pageURL), url.host() != "store.steampowered.com" {
            Link(destination: url) { Label("Open source page", systemImage: "arrow.up.right.square") }
        }
    }
}

/// Loads what the catalog does not know about a visible game.
struct DiscoveryGameData: ViewModifier {
    @Environment(BorealStore.self) private var store
    @State private var itadCredentials = ITADCredentials.shared
    @AppStorage(ITADPriceService.countryCodeDefaultsKey) private var itadCountryCode = ""
    let game: AppleGamingWikiGame
    /// Descriptions are only worth a request where they are shown.
    var needsSummary = false

    func body(content: Content) -> some View {
        content.task(id: "\(game.id)-\(itadCredentials.apiKey)-\(itadCountryCode)") {
            // Games that only pass by while scrolling are not worth a request.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if needsSummary || game.steamAppID == nil || game.genres?.isEmpty != false {
                await store.ensureDiscoveryMetadata(for: game)
            }
            guard !Task.isCancelled else { return }
            if !itadCredentials.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await store.ensureDiscoveryPrice(for: game)
            }
        }
    }
}

// MARK: - Artwork

/// Fills the space it is offered with the first picture that loads.
struct DiscoveryArtwork: View {
    /// Proportions of the store header, which exists for every Steam game.
    static let headerRatio: CGFloat = 460.0 / 215.0

    let sources: [String]
    let title: String
    var showsTitle = true
    var maxPixelSize = 560
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedImage: NSImage?
    @State private var loadedSources: [String] = []
    @State private var attemptedLoad = false

    var body: some View {
        // The layout follows the proposed size, never the size of the bitmap.
        Color.clear
            .overlay {
                if let loadedImage {
                    // A filled picture is larger than its frame and must not
                    // take clicks meant for the views around it.
                    Image(nsImage: loadedImage)
                        .resizable()
                        .scaledToFill()
                        .allowsHitTesting(false)
                } else if !attemptedLoad {
                    BorealArtworkPlaceholder(symbolSize: 0, isLoading: true)
                } else {
                    BorealArtworkPlaceholder(title: showsTitle ? title : nil, symbolSize: showsTitle ? 28 : 20)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .task(id: sources) { await load() }
    }

    private func load() async {
        // The current picture stays until a better address has delivered another.
        guard loadedImage == nil || loadedSources != sources else { return }
        let startedAt = Date.now
        for source in sources {
            guard let url = URL(string: source) else { continue }
            let image = await DiscoveryImagePipeline.shared.image(for: url, maxPixelSize: maxPixelSize)
            guard !Task.isCancelled else { return }
            if let image {
                // Pictures from the memory cache appear at once.
                let isImmediate = Date.now.timeIntervalSince(startedAt) < 0.08
                withAnimation(isImmediate ? nil : BorealMotionEnvironment(reduceMotion: reduceMotion).artwork) {
                    loadedImage = image
                }
                break
            }
        }
        loadedSources = sources
        attemptedLoad = true
    }
}

extension BorealStore {
    func discoverySteamAppID(for game: AppleGamingWikiGame) -> String? {
        game.steamAppID ?? discoveryMetadata(for: game)?.steamAppID
    }

    func discoverySteamPageURL(for game: AppleGamingWikiGame) -> URL? {
        discoverySteamAppID(for: game).flatMap { URL(string: "https://store.steampowered.com/app/\($0)/") }
    }

    /// Addresses in the order in which they should be tried.
    func discoveryArtworkSources(for game: AppleGamingWikiGame, isWide: Bool = false) -> [String] {
        let steam = discoverySteamAppID(for: game).map { id in
            (isWide ? ["library_hero", "capsule_616x353", "header"] : ["header"]).map {
                "https://cdn.cloudflare.steamstatic.com/steam/apps/\(id)/\($0).jpg"
            }
        } ?? []
        var seen = Set<String>()
        return (steam + [discoveryMetadata(for: game)?.coverImageURL, game.coverURL].compactMap { $0 })
            .filter { seen.insert($0).inserted }
    }

    func discoveryGenreText(for game: AppleGamingWikiGame) -> String? {
        let genres = game.genres?.isEmpty == false ? game.genres : discoveryMetadata(for: game)?.genres
        guard let genres, !genres.isEmpty else { return nil }
        return genres.prefix(3).map(DiscoveryGenre.title).joined(separator: " · ")
    }
}
