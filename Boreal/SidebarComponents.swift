import SwiftUI

struct BorealStoreSidebarRow: View {
    let source: LibrarySourceFilter

    var body: some View {
        Label {
            Text(source.title)
        } icon: {
            BorealStoreMark(source: source)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct BorealStoreMark: View {
    let source: LibrarySourceFilter
    var size: CGFloat = 20

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size / 4, style: .continuous)
                .fill(source.brandGradient)
            if let assetName = source.brandAssetName {
                Image(assetName)
                    .resizable()
                    .scaledToFit()
                    .padding(size * (source == .epic ? 0.15 : 0.2))
            } else {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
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

    var brandGradient: LinearGradient {
        switch self {
        case .boreal:
            LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .steam:
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.18, blue: 0.29), Color(red: 0.10, green: 0.55, blue: 0.78)], startPoint: .topLeading,
                endPoint: .bottomTrailing)
        case .epic:
            LinearGradient(colors: [Color(red: 0.18, green: 0.18, blue: 0.20), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .gog:
            LinearGradient(
                colors: [Color(red: 0.39, green: 0.18, blue: 0.56), Color(red: 0.74, green: 0.32, blue: 0.77)], startPoint: .topLeading,
                endPoint: .bottomTrailing)
        }
    }
}
