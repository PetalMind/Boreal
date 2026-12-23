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

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(source.brandGradient)
            if let assetName = source.brandAssetName {
                Image(assetName)
                    .resizable()
                    .scaledToFit()
                    .padding(source == .epic ? 3 : 4)
            } else {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 20, height: 20)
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
