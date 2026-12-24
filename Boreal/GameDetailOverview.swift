import SwiftUI

/// First section of a game page: key numbers, media, description and facts.
struct GameDetailOverview: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let application: WindowsApplication?
    let discoveryGame: AppleGamingWikiGame?
    let compatibility: CompatibilityRating
    let readiness: GameReadiness
    let visibleTabs: [GameDetailTab]
    let width: CGFloat
    let openTab: (GameDetailTab) -> Void
    let openMedia: (Int) -> Void
    let onSelectProducer: (String) -> Void

    @State private var showsFullDescription = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                GameDetailStatStrip(stats: stats, width: width)
                if priceSummary != nil {
                    Text(.Library.pricesByItad).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !game.mediaItems.isEmpty {
                StoreMediaGallery(items: game.mediaItems, width: width, open: openMedia)
            }
            ratings
            let isWide = width >= 820
            let layout = isWide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                : AnyLayout(VStackLayout(spacing: 16))
            layout {
                about
                facts.frame(maxWidth: isWide ? 340 : .infinity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Key numbers

    private var stats: [GameDetailStat] {
        var stats: [GameDetailStat] = []
        if discoveryGame == nil {
            let isPlaying = store.activePlaySessionStart(for: game) != nil
            let playtime = store.totalPlaytime(for: game)
            stats.append(GameDetailStat(
                id: "playtime",
                title: .Library.playtime,
                value: playtime > 0 ? GameDurationText.string(playtime) : String(localized: .Library.notPlayed),
                caption: isPlaying ? String(localized: .Library.playingNow) : lastPlayedCaption,
                symbol: "clock",
                tint: isPlaying ? .green : .secondary,
                action: open(.activity)
            ))
        } else if let price = priceSummary {
            stats.append(GameDetailStat(
                id: "price",
                title: .Library.bestPrice,
                value: price.bestOffer?.price.formatted ?? "—",
                caption: price.isAtHistoricalLow
                    ? String(localized: "Lowest price ever")
                    : price.bestOffer.map { [$0.shop.name, $0.discountLabel].compactMap(\.self).joined(separator: " · ") }
                        ?? String(localized: .Library.noCurrentOffers),
                symbol: "tag",
                tint: price.bestOffer?.discountLabel == nil ? .secondary : .green,
                action: open(.offers)
            ))
        }
        stats.append(compatibilityStat)
        if let storage = storageStat { stats.append(storage) }
        return stats
    }

    private var compatibilityStat: GameDetailStat {
        if game.supportsNativeMacOS == true {
            return GameDetailStat(
                id: "compatibility",
                title: .Library.compatibilityTitle,
                value: String(localized: .Compatibility.nativeTitle),
                symbol: "apple.logo",
                tint: .mint
            )
        }
        let caption: LocalizedStringResource = if readiness != .notConfigured {
            readiness.title
        } else if let discoveryGame, discoveryGame.isTested {
            .Library.testedMethods(discoveryGame.availableRatings.count)
        } else if let reports = game.compatibility?.reportCount, reports > 0 {
            .Library.communityReports(reports)
        } else {
            .Library.noReports
        }
        return GameDetailStat(
            id: "compatibility",
            title: .Library.compatibilityTitle,
            value: String(localized: compatibility.localizedTitle),
            caption: String(localized: caption),
            symbol: compatibility.symbol,
            tint: compatibility.tint,
            action: open(.compatibility)
        )
    }

    private var storageStat: GameDetailStat? {
        if let bytes = store.installedSize(for: game), bytes > 0 {
            return GameDetailStat(
                id: "storage",
                title: .Library.onDisk,
                value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file),
                caption: installationCaption,
                symbol: "internaldrive",
                action: open(.installation)
            )
        }
        guard let estimate = game.sizeEstimate, let bytes = estimate.installedBytes, bytes > 0 else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let download = estimate.downloadBytes.flatMap { $0 > 0 ? $0 : nil }.map {
            String(localized: .Library.downloadSize(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)))
        }
        return GameDetailStat(
            id: "storage",
            title: .Library.requiredSpace,
            value: estimate.source.isExactManifest ? size : "≈ \(size)",
            caption: download ?? installationCaption,
            symbol: "internaldrive"
        )
    }

    private var installationCaption: String {
        let state = store.installation(for: game)?.state
        if state == .volumeUnavailable { return String(localized: .Library.volumeUnavailable) }
        return String(localized: store.isInstalled(game) ? .Library.installed : .Library.notInstalled)
    }

    private var lastPlayedCaption: String? {
        game.lastPlayed.map { String(localized: .Library.lastPlayedValue($0.formatted(date: .abbreviated, time: .omitted))) }
    }

    private var priceSummary: DiscoveryPriceSummary? {
        discoveryGame.flatMap { store.discoveryPriceSummary(for: $0) }
    }

    private func open(_ tab: GameDetailTab) -> (() -> Void)? {
        visibleTabs.contains(tab) ? { openTab(tab) } : nil
    }

    // MARK: Ratings

    @ViewBuilder private var ratings: some View {
        let scores = GameScore.make(
            rating: game.storeRating,
            provider: game.provider,
            steamAppID: discoveryGame?.steamAppID ?? (game.provider == .steam ? game.externalID : nil),
            reviews: discoveryGame.flatMap { store.discoveryReviews[$0.id] } ?? []
        )
        if !scores.isEmpty {
            GameDetailCard("Ratings", symbol: "star") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 24, alignment: .topLeading)], alignment: .leading, spacing: 16) {
                    ForEach(scores) { score in
                        VStack(alignment: .leading, spacing: 3) {
                            if let url = score.url {
                                Link(score.source, destination: url)
                            } else {
                                Text(verbatim: score.source).foregroundStyle(.secondary)
                            }
                            Text(verbatim: score.value).font(.title2.weight(.semibold)).monospacedDigit()
                            if let detail = score.detail, !detail.isEmpty {
                                Text(verbatim: detail).foregroundStyle(.secondary)
                            }
                        }
                        .font(.callout)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    // MARK: Description and facts

    private var about: some View {
        GameDetailCard(.Library.aboutThisGameTitle, symbol: "doc.text") {
            if let summary = game.summary, !summary.isEmpty {
                Text(verbatim: summary)
                    .lineSpacing(3)
                    .lineLimit(showsFullDescription ? nil : 8)
                    .textSelection(.enabled)
                    .frame(maxWidth: 720, alignment: .leading)
                if summary.count > 480 {
                    Button(showsFullDescription ? .Library.showLess : .Library.readMore) { showsFullDescription.toggle() }
                        .buttonStyle(.link)
                }
            } else {
                Text(.Library.noStoreDescription).foregroundStyle(.secondary)
            }
        }
    }

    private var facts: some View {
        GameDetailCard(.Library.details, symbol: "info.circle") {
            if let developer = game.developer, !developer.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Label(.Library.developer, systemImage: "person.2").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(developer) { onSelectProducer(developer) }
                        .buttonStyle(.link)
                        .multilineTextAlignment(.trailing)
                }
                .font(.callout)
            }
            GameDetailFact(.Library.store, value: game.provider.rawValue, symbol: "bag")
            if let platforms {
                GameDetailFact(.Library.platforms, value: platforms, symbol: "desktopcomputer")
            }
            if let players = game.currentPlayerCount, players > 0 {
                GameDetailFact(.Library.currentPlayers, value: players.formatted(), symbol: "person.3")
            }
            if let discoveryGame { gogRevived(for: discoveryGame) }
        }
    }

    private var platforms: String? {
        let names = [game.supportsNativeMacOS == true ? "macOS" : nil, game.supportsWindows == true ? "Windows" : nil].compactMap(\.self)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    @ViewBuilder private func gogRevived(for discoveryGame: AppleGamingWikiGame) -> some View {
        Divider()
        switch store.gogRevivedAvailability(for: discoveryGame) {
        case .available(let entry):
            if let url = URL(string: entry.pageURL) {
                Link(destination: url) { Label(.Library.openOnGogRevived, systemImage: "arrow.up.right.square") }
                    .help(Text(verbatim: entry.title))
            }
        case .unknown, .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(.Library.checkingGogRevived)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        case .notFound:
            Label(.Library.notListedOnGogRevived, systemImage: "minus.circle").font(.callout).foregroundStyle(.secondary)
        case .unavailable:
            Label(.Library.gogStatusUnavailable, systemImage: "questionmark.circle").font(.callout).foregroundStyle(.secondary)
        }
    }
}
