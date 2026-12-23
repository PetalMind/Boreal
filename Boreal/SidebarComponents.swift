import SwiftUI

/// Every row of the main sidebar. Library rows are saved filter combinations,
/// the remaining rows open their own screen.
enum SidebarItem: Hashable {
    case discovery
    case library
    case installed
    case favorites
    case source(LibrarySourceFilter)
    case downloads
    case accounts
    case controllers
    case environments
    case settings
}

struct SidebarCounts {
    let total: Int
    let installed: Int
    let favorites: Int
    let sources: [LibrarySourceFilter: Int]

    init(items: [LibraryItem], favoriteKeys: Set<String>) {
        total = items.count
        installed = items.lazy.filter(\.installed).count
        favorites = items.lazy.filter { favoriteKeys.contains($0.favoriteKey) }.count
        sources = items.reduce(into: [:]) { $0[$1.source, default: 0] += 1 }
    }
}

struct BorealSidebarRow: View {
    let title: LocalizedStringResource
    let symbol: String
    var assetName: String?
    var count: Int?
    /// The symbol answers when the number changes, for example a new download.
    var bouncesOnChange = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var badgeText: Text? {
        guard let count, count > 0 else { return nil }
        return Text(count.formatted()).monospacedDigit()
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            if let assetName {
                BorealStoreMark(assetName: assetName)
            } else {
                Image(systemName: symbol)
                    .symbolEffect(.bounce, value: bouncesOnChange && !reduceMotion ? count ?? 0 : 0)
            }
        }
        .badge(badgeText)
    }
}

/// Store logos are single-colour templates, so they follow the text colour.
struct BorealStoreMark: View {
    let assetName: String
    var size: CGFloat = 16

    var body: some View {
        Image(assetName)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension LibrarySourceFilter {
    var brandAssetName: String? {
        switch self {
        case .boreal: nil
        case .steam: "SteamLogo"
        case .epic: "EpicGamesLogo"
        case .gog: "GOGLogo"
        }
    }
}
