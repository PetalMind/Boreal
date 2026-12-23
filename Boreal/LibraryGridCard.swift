import SwiftUI
import UniformTypeIdentifiers

/// Cover card used in the library grid. Hover or keyboard focus reveals its actions.
struct LibraryGridCard<MenuContent: View>: View {
    let item: LibraryItem
    let isFavorite: Bool
    /// Non-nil while this card takes part in the artwork transition to details.
    let transitionNamespace: Namespace.ID?
    let transitionPhase: GameDetailsTransitionPhase
    let isTransitionSource: Bool
    let select: () -> Void
    let quickAction: () -> Void
    let toggleFavorite: () -> Void
    let dropArtwork: ([NSItemProvider]) -> Bool
    @ViewBuilder let menu: () -> MenuContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    private var motion: BorealMotionEnvironment { BorealMotionEnvironment(reduceMotion: reduceMotion) }
    private var showsActions: Bool { transitionPhase == .library && (isHovered || isFocused) }
    private var cornerRadius: CGFloat { isTransitionSource ? 20 : 14 }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    var body: some View {
        ZStack {
            Button(action: select) {
                transitionableArtwork
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(LibraryPressButtonStyle())
            .focused($isFocused)
            .accessibilityLabel(Text(item.name))
            .accessibilityValue(Text(item.displayStatus))
            .accessibilityHint(Text(.Library.showDetails))
            .onDrop(of: [UTType.image.identifier, UTType.fileURL.identifier], isTargeted: nil, perform: dropArtwork)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.40),
                    .init(color: .black.opacity(0.45), location: 0.62),
                    .init(color: .black.opacity(0.92), location: 0.88),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            // Artwork stays dark in both appearances, and so does everything on top of it.
            overlay.environment(\.colorScheme, .dark)
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(showsActions ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: showsActions ? 2 : 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(showsActions ? 0.30 : 0.18), radius: showsActions ? 12 : 6, y: 4)
        .scaleEffect(motion.interactionScale(isHovered: showsActions))
        .animation(motion.hover, value: showsActions)
        .contentShape(shape)
        .onHover { isHovered = $0 }
        .contextMenu { menu() }
        .accessibilityElement(children: .contain)
    }

    private var overlay: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                // An unrated game has nothing to announce; the filter still finds it.
                if item.hasKnownCompatibility {
                    Label(item.localizedCompatibilityText, systemImage: item.compatibilitySymbol)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.compatibilityColor)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.62), in: Capsule())
                }
                Spacer(minLength: 4)
                FavoriteButton(
                    isFavorite: isFavorite,
                    isHovered: showsActions,
                    revealsOnHover: true,
                    helpText: String(localized: isFavorite ? .Library.removeFromFavorites : .Library.addToFavorites),
                    accessibilityText: String(
                        localized: isFavorite ? .Library.removeItemFromFavorites(item.name) : .Library.addItemToFavorites(item.name)
                    ),
                    action: toggleFavorite
                )
            }

            Spacer(minLength: 12)

            summary.allowsHitTesting(false)

            if showsActions {
                actions
                    .padding(.top, 10)
                    .transition(.opacity)
            }
        }
        .padding(12)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.name)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    statusLabel
                    Spacer(minLength: 4)
                    if let storage = item.formattedStorage {
                        Text(storage).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                    }
                }
                statusLabel
            }
            .font(.caption.weight(.medium))
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
        .accessibilityHidden(true)
    }

    private var statusLabel: some View {
        Label(item.displayStatus, systemImage: item.statusSymbol)
            .foregroundStyle(item.statusColor)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button(action: quickAction) {
                Label(item.quickActionTitle, systemImage: item.quickActionSymbol)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(LibraryPressButtonStyle())

            Menu {
                menu()
            } label: {
                Label(.Library.moreActions, systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .font(.callout.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.18), in: Circle())
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text(.Library.moreActions))
        }
    }

    @ViewBuilder private var transitionableArtwork: some View {
        if let transitionNamespace, case .storeGame(let game) = item.kind,
            transitionPhase == .opening || transitionPhase == .closing
        {
            artwork.matchedGeometryEffect(id: game.id, in: transitionNamespace, isSource: transitionPhase != .closing)
        } else {
            artwork
        }
    }

    @ViewBuilder private var artwork: some View {
        switch item.kind {
        case .application(let app):
            if let image = ArtworkImageCache.customImage(
                processedPath: app.customArtworkPath,
                originalPath: app.customArtworkOriginalPath
            ) {
                // The card's proposed size, not the bitmap, decides the layout.
                Color.clear.overlay { Image(nsImage: image).resizable().scaledToFill() }.clipped()
            } else {
                LinearGradient(
                    colors: [.indigo.opacity(0.95), .cyan.opacity(0.58)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay {
                    Image(systemName: app.iconSymbol)
                        .font(.system(size: 72, weight: .medium))
                        .foregroundStyle(.white.opacity(0.32))
                }
            }
        case .storeGame(let game):
            GeometryReader { geometry in
                GameArtworkView(
                    game: game,
                    width: geometry.size.width,
                    height: geometry.size.height,
                    cornerRadius: cornerRadius,
                    showsChrome: false
                )
            }
        }
    }
}

struct LibraryPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let motion = BorealMotionEnvironment(reduceMotion: reduceMotion)
        configuration.label
            .scaleEffect(motion.interactionScale(isPressed: configuration.isPressed))
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(motion.instant, value: configuration.isPressed)
    }
}
