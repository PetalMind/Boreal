import SwiftUI

/// Preview of trailers and screenshots on a game page. The first item is the
/// largest, and the last visible one says how many more there are.
struct StoreMediaGallery: View {
    let items: [StoreMediaItem]
    let width: CGFloat
    let open: (Int) -> Void

    private let spacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(.Library.mediaTitle).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if items.count > 1 {
                    Button { open(0) } label: { Text(.Library.showAllCount(items.count)) }
                        .buttonStyle(.link)
                }
            }
            layout
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Tile widths are chosen so that the 16:9 tiles on the right add up to the height of the first one.
    @ViewBuilder private var layout: some View {
        let gap = spacing * 16 / 9
        if width >= 860, items.count >= 5 {
            let small = (width - 2 * spacing - gap) / 4
            HStack(alignment: .top, spacing: spacing) {
                tile(0, width: 2 * small + gap)
                VStack(spacing: spacing) {
                    HStack(spacing: spacing) { tile(1, width: small); tile(2, width: small) }
                    HStack(spacing: spacing) { tile(3, width: small); tile(4, width: small, isLast: true) }
                }
            }
        } else if width >= 520, items.count >= 3 {
            let small = (width - spacing - gap) / 3
            HStack(alignment: .top, spacing: spacing) {
                tile(0, width: 2 * small + gap)
                VStack(spacing: spacing) {
                    tile(1, width: small)
                    tile(2, width: small, isLast: true)
                }
            }
        } else if items.count == 1 {
            tile(0, width: min(width, 620))
        } else {
            let tileWidth = (width - spacing) / 2
            HStack(spacing: spacing) {
                tile(0, width: tileWidth)
                tile(1, width: tileWidth, isLast: true)
            }
        }
    }

    private func tile(_ index: Int, width: CGFloat, isLast: Bool = false) -> some View {
        let item = items[index]
        let hiddenCount = isLast ? items.count - index - 1 : 0
        return Button { open(index) } label: {
            StoreMediaThumbnail(item: item, width: max(width, 0))
                .overlay {
                    if hiddenCount > 0 {
                        ZStack {
                            Color.black.opacity(0.55)
                            Text(verbatim: "+\(hiddenCount)")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: StoreMediaThumbnail.cornerRadius))
                    }
                }
        }
        .buttonStyle(LibraryPressButtonStyle())
        .borealHoverLift()
        .help(Text(item.accessibilityTitle))
        .accessibilityLabel(Text(item.accessibilityTitle))
        .accessibilityValue(Text(.Library.mediaPosition(index + 1, items.count)))
    }
}

extension StoreLibraryGame {
    /// Trailers first, then screenshots.
    var mediaItems: [StoreMediaItem] {
        (videos ?? []).map(StoreMediaItem.video)
            + (screenshotURLs ?? []).compactMap(URL.init(string:)).map(StoreMediaItem.screenshot)
    }
}
