import SwiftUI

/// Labels, symbols and colors shared by the grid, the list and the highlights,
/// so one game never shows two different states.
extension LibraryItem {
    var displayStatus: LocalizedStringResource {
        status == .available ? .Library.notInstalled : localizedStatusText
    }

    var statusSymbol: String {
        if needsAttention { return "exclamationmark.triangle.fill" }
        if running { return "circle.fill" }
        if isInstallerOnly { return "shippingbox.fill" }
        if readyToPlay { return "play.circle.fill" }
        if installed { return "checkmark.circle.fill" }
        return "icloud.and.arrow.down"
    }

    var statusColor: Color {
        if needsAttention { return .orange }
        if readyToPlay { return .green }
        return .secondary
    }

    var hasKnownCompatibility: Bool {
        supportsNativeMacOS || compatibility != .unknown
    }

    var compatibilitySymbol: String {
        supportsNativeMacOS ? "apple.logo" : compatibility.symbol
    }

    var compatibilityColor: Color {
        supportsNativeMacOS ? .mint : compatibility.tint
    }

    var quickActionTitle: LocalizedStringResource {
        if running { return .Library.stop }
        if needsAttention { return .Library.details }
        if isInstallerOnly { return .Library.runInstaller }
        if readyToPlay { return .Library.play }
        if installed { return .Library.prepare }
        return .Library.install
    }

    var quickActionSymbol: String {
        if running { return "stop.fill" }
        if needsAttention { return "exclamationmark.triangle.fill" }
        if isInstallerOnly { return "shippingbox.fill" }
        if readyToPlay { return "play.fill" }
        if installed { return "wand.and.stars" }
        return "arrow.down.circle.fill"
    }

    var formattedStorage: String? {
        guard let storageBytes, storageBytes > 0 else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file)
        return storageIsEstimate ? "≈ \(size)" : size
    }

    var formattedRating: String? {
        guard case .storeGame(let game) = kind else { return nil }
        if let percent = game.storeRating?.positivePercent { return "\(percent)%" }
        return game.storeRating?.criticScore.map { "\($0)/100" }
    }

    var formattedPlaytime: LocalizedStringResource {
        guard let playtimeMinutes else { return .Library.emDash }
        if playtimeMinutes == 0 { return .Library.notPlayed }
        if playtimeMinutes < 60 { return .Library.playtimeMinutesValue(playtimeMinutes) }
        let hours = (Double(playtimeMinutes) / 60).formatted(.number.precision(.fractionLength(1)))
        return .Library.playtimeHoursValue(hours)
    }
}

extension LibrarySourceFilter {
    init(_ provider: GameLibraryProvider) {
        switch provider {
        case .steam: self = .steam
        case .epic: self = .epic
        case .gog: self = .gog
        }
    }

    var provider: GameLibraryProvider? {
        switch self {
        case .boreal: nil
        case .steam: .steam
        case .epic: .epic
        case .gog: .gog
        }
    }
}

/// Small cover used by list rows and highlights.
struct LibraryItemThumbnail: View {
    let item: LibraryItem
    var width: CGFloat = 28

    var body: some View {
        artwork
            .frame(width: width, height: width * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var artwork: some View {
        switch item.kind {
        case .application(let app):
            if let image = ArtworkImageCache.customImage(
                processedPath: app.customArtworkPath,
                originalPath: app.customArtworkOriginalPath
            ) {
                Image(nsImage: image).resizable().scaledToFill().allowsHitTesting(false)
            } else {
                BorealArtworkPlaceholder(symbol: app.iconSymbol, symbolSize: width * 0.5)
            }
        case .storeGame(let game):
            GameArtworkView(game: game, width: width, height: width * 1.5, showsChrome: false)
        }
    }
}
