import SwiftUI

/// Problems to solve, shown first so they are not lost among working games.
struct LibraryAttentionSection: View {
    let items: [LibraryItem]
    let select: (LibraryItem) -> Void
    let showAll: () -> Void

    private let limit = 3

    var body: some View {
        let visible = Array(items.prefix(limit))
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(.Library.needsAttention, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Spacer()
                if items.count > limit {
                    Button(.Library.showAllCount(items.count), action: showAll)
                        .buttonStyle(.borderless)
                }
            }
            VStack(spacing: 0) {
                ForEach(visible) { item in
                    Button { select(item) } label: {
                        HStack(spacing: 12) {
                            LibraryItemThumbnail(item: item, width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).fontWeight(.medium).lineLimit(1)
                                Text(item.displayStatus).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if item.id != visible.last?.id { Divider().padding(.leading, 46) }
                }
            }
            .background(.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.orange.opacity(0.22))
                    .allowsHitTesting(false)
            }
        }
    }
}

/// The last played game with a direct action, and a few earlier ones next to it.
struct LibraryContinueSection: View {
    let items: [LibraryItem]
    let select: (LibraryItem) -> Void
    let quickAction: (LibraryItem) -> Void

    private let height: CGFloat = 220

    var body: some View {
        if let featured = items.first {
            let others = Array(items.dropFirst().prefix(3))
            VStack(alignment: .leading, spacing: 12) {
                Text(.Library.jumpBackIn).font(.title2.weight(.bold))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        card(featured).frame(minWidth: 420, idealWidth: 420, maxWidth: .infinity)
                        if !others.isEmpty {
                            VStack(spacing: 8) {
                                ForEach(others) { row($0).frame(maxHeight: 68) }
                                if others.count < 3 { Spacer(minLength: 0) }
                            }
                            .frame(width: 250, height: height)
                        }
                    }
                    card(featured)
                }
            }
        }
    }

    private func card(_ item: LibraryItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            Button { select(item) } label: {
                artwork(item).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(.Library.continueGame(item.name)))

            LinearGradient(
                colors: [.clear, .black.opacity(0.32), .black.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.name).font(.title2.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                    metadata(item).font(.callout).foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                }
                .allowsHitTesting(false)
                Spacer(minLength: 12)
                Button { quickAction(item) } label: {
                    Label(item.quickActionTitle, systemImage: item.quickActionSymbol).foregroundStyle(.black)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.white)
                .fixedSize()
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }

    private func row(_ item: LibraryItem) -> some View {
        Button { select(item) } label: {
            HStack(spacing: 11) {
                LibraryItemThumbnail(item: item, width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.callout.weight(.semibold)).lineLimit(1)
                    if let lastUsed = item.lastUsed {
                        Text(lastUsed, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .borealSurface(cornerRadius: 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func metadata(_ item: LibraryItem) -> some View {
        HStack(spacing: 6) {
            Text(item.source.title)
            if item.playtimeMinutes != nil {
                Text(verbatim: "·")
                Text(item.formattedPlaytime)
            }
            Text(verbatim: "·")
            Text(item.displayStatus)
        }
    }

    @ViewBuilder private func artwork(_ item: LibraryItem) -> some View {
        switch item.kind {
        case .application(let app):
            if let image = ArtworkImageCache.customImage(
                processedPath: app.customArtworkPath,
                originalPath: app.customArtworkOriginalPath
            ) {
                Color.clear.overlay { Image(nsImage: image).resizable().scaledToFill() }.clipped()
            } else {
                LinearGradient(colors: [.indigo.opacity(0.9), .cyan.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay {
                        Image(systemName: app.iconSymbol).font(.system(size: 92)).foregroundStyle(.white.opacity(0.22))
                    }
            }
        case .storeGame(let game):
            GeometryReader { geometry in
                GameArtworkView(
                    game: game,
                    width: geometry.size.width,
                    height: geometry.size.height,
                    usesCustomArtwork: false,
                    kind: .hero,
                    displayMode: .fill,
                    showsChrome: false
                )
            }
        }
    }
}
