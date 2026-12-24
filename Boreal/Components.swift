import Foundation
import SwiftUI
import AppKit

struct FavoriteButton: View {
    let isFavorite: Bool
    let isHovered: Bool
    let revealsOnHover: Bool
    let showsBackground: Bool
    let favoriteColor: Color
    let inactiveColor: Color
    let helpText: String
    let accessibilityText: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool
    private var motion: BorealMotionEnvironment {
        BorealMotionEnvironment(reduceMotion: reduceMotion)
    }

    private var targetOpacity: Double {
        guard revealsOnHover, !isFavorite else { return 1 }
        return isHovered || isFocused ? 0.75 : 0
    }

    init(
        isFavorite: Bool,
        isHovered: Bool = true,
        revealsOnHover: Bool = false,
        showsBackground: Bool = true,
        favoriteColor: Color = .red,
        inactiveColor: Color = .white,
        helpText: String,
        accessibilityText: String,
        action: @escaping () -> Void
    ) {
        self.isFavorite = isFavorite
        self.isHovered = isHovered
        self.revealsOnHover = revealsOnHover
        self.showsBackground = showsBackground
        self.favoriteColor = favoriteColor
        self.inactiveColor = inactiveColor
        self.helpText = helpText
        self.accessibilityText = accessibilityText
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if showsBackground {
                    Circle()
                        .fill(.black.opacity(0.34))
                }

                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(isFavorite ? favoriteColor : inactiveColor)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isFavorite)
                    .symbolEffectsRemoved(reduceMotion)
            }
            .font(.title3.weight(.semibold))
            .frame(width: 34, height: 34)
            .padding(5)
            .shadow(color: .black.opacity(0.7), radius: 3)
            .overlay {
                if !reduceMotion { BorealBurstRing(color: favoriteColor, trigger: isFavorite) }
            }
        }
        .buttonStyle(FavoriteFeedbackStyle())
        .focused($isFocused)
        .contentShape(Circle())
        .opacity(targetOpacity)
        .animation(motion.hover, value: isHovered)
        .animation(motion.hover, value: isFocused)
        .animation(motion.control, value: isFavorite)
        .allowsHitTesting(isFavorite || !revealsOnHover || isHovered || isFocused)
        .help(Text(helpText))
        .accessibilityLabel(Text(accessibilityText))
        .accessibilityAddTraits(isFavorite ? .isSelected : [])
    }

}

private struct FavoriteFeedbackStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let motion = BorealMotionEnvironment(reduceMotion: reduceMotion)
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.86 : 1)
            .animation(motion.lift, value: configuration.isPressed)
    }
}

struct BorealActivityPulse: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .opacity(isActive && !reduceMotion && isPulsing ? 0.72 : 1)
            .overlay {
                Circle()
                    .stroke(.green.opacity(0.62), lineWidth: 1.5)
                    .opacity(isPulsing ? 0.18 : (isActive && !reduceMotion ? 0.62 : 0))
                    .allowsHitTesting(false)
            }
            .animation(
                isVisible && isActive && !reduceMotion ? BorealMotion.activity.repeatForever(autoreverses: true) : nil,
                value: isPulsing
            )
            .onAppear {
                isVisible = true
                isPulsing = isActive && !reduceMotion
            }
            .onDisappear {
                isVisible = false
                isPulsing = false
            }
            .onChange(of: isActive) { _, value in
                isPulsing = value && !reduceMotion
            }
            .onChange(of: reduceMotion) { _, value in
                isPulsing = isActive && !value
            }
    }
}

extension View {
    func borealActivityPulse(isActive: Bool) -> some View {
        modifier(BorealActivityPulse(isActive: isActive))
    }
}

struct ControllerConsoleModeDialog: View {
    let confirm: () -> Void
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Controller detected")
                            .font(.title2.weight(.semibold))
                        Text("Start console mode?")
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Console mode switches Boreal to fullscreen and makes the library easier to control with a controller.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Spacer()
                    Button("Not now", action: dismiss)
                        .keyboardShortcut(.cancelAction)
                    Button("Start console mode", action: confirm)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(28)
            .frame(width: 500)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(.white.opacity(0.18), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.28), radius: 28, y: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand(perform: dismiss)
    }
}

struct AppIconView: View {
    let symbol: String
    var size: CGFloat = 88

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                .fill(Color.primary.opacity(0.09))
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum ArtworkKind: Sendable {
    case cover
    case hero
}

enum ArtworkDisplayMode: Sendable {
    case automatic
    case fill
    case fit
}

struct GameArtworkView: View {
    let game: StoreLibraryGame
    var width: CGFloat = 156
    var height: CGFloat = 218
    var cornerRadius: CGFloat = 16
    var usesCustomArtwork = true
    var kind: ArtworkKind = .cover
    var displayMode: ArtworkDisplayMode = .automatic
    var showsChrome = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var remoteImage: NSImage?
    @State private var remoteImageSource: [URL] = []
    @State private var remoteLoadFinished = false

    var body: some View {
        Group {
            if showsChrome {
                artworkSurface
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                    }
            } else {
                artworkSurface
                    .frame(width: width, height: height)
                    .clipped()
            }
        }
        .task(id: remoteArtworkTaskID) {
            await loadRemoteArtwork()
        }
        .accessibilityHidden(true)
    }

    private var artworkSurface: some View {
        ZStack {
            Color(nsColor: .controlBackgroundColor)
            content
        }
    }

    @ViewBuilder private var content: some View {
        if let image = localImage ?? remoteImage ?? cachedRemoteImage {
            renderedArtwork(image).transition(.opacity)
        } else if !remoteURLs.isEmpty && !remoteLoadFinished {
            loadingPlaceholder
        } else {
            placeholder.overlay {
                if !remoteURLs.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .padding(8)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// A filled picture is larger than its frame, and clipping hides the rest
    /// without stopping it from taking clicks meant for the views around it.
    /// The surface behind the picture receives them instead.
    private func renderedArtwork(_ image: NSImage) -> some View {
        artworkImage(image).allowsHitTesting(false)
    }

    @ViewBuilder private func artworkImage(_ image: NSImage) -> some View {
        switch resolvedDisplayMode(for: image) {
        case .fill, .automatic:
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .fit:
            ZStack {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: 22)
                    .scaleEffect(1.12)
                    .opacity(0.72)

                Color.black.opacity(0.18)

                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var localImage: NSImage? {
        if usesCustomArtwork,
           let image = ArtworkImageCache.customImage(
               processedPath: game.customArtworkPath,
               originalPath: game.customArtworkOriginalPath
           ) {
            return image
        }
        if kind == .hero, !remoteURLs.isEmpty {
            return nil
        }
        if let path = game.artworkPath, let image = ArtworkImageCache.image(at: path) {
            return image
        }
        return nil
    }

    private var remoteURLs: [URL] {
        let values: [String?]
        switch kind {
        case .cover:
            values = [game.portraitImageURL, game.headerImageURL, game.backgroundImageURL]
        case .hero:
            values = [game.backgroundImageURL, game.headerImageURL, game.portraitImageURL]
        }
        var seen = Set<URL>()
        return values.compactMap { $0.flatMap(URL.init(string:)) }
            .filter { seen.insert($0).inserted }
    }

    /// The preferred picture in any size, until the task delivers the right
    /// one. Other pictures would only flash before the preferred one.
    private var cachedRemoteImage: NSImage? {
        guard let url = remoteURLs.first else { return nil }
        for size in [remotePixelSize, 1600, 800] {
            if let image = BorealArtworkImagePipeline.shared.cachedImage(for: url, maxPixelSize: size) { return image }
        }
        return nil
    }

    private var remoteArtworkTaskID: String {
        remoteURLs.map(\.absoluteString).joined(separator: "|") + "@\(remotePixelSize)"
    }

    /// Covers are decoded at the size a Retina screen can show. Wide artwork
    /// fills whole pages and keeps the full resolution.
    private var remotePixelSize: Int {
        kind == .cover && max(width, height) <= 400 ? 800 : 1600
    }

    private func resolvedDisplayMode(for image: NSImage) -> ArtworkDisplayMode {
        switch displayMode {
        case .fill, .fit:
            return displayMode
        case .automatic:
            guard kind == .cover,
                  let aspectRatio = imageAspectRatio(for: image) else { return .fill }
            return abs(aspectRatio - (2.0 / 3.0)) < 0.12 ? .fill : .fit
        }
    }

    private func imageAspectRatio(for image: NSImage) -> CGFloat? {
        let representation = image.representations.max {
            ($0.pixelsWide * $0.pixelsHigh) < ($1.pixelsWide * $1.pixelsHigh)
        }
        let width = CGFloat(representation?.pixelsWide ?? Int(image.size.width))
        let height = CGFloat(representation?.pixelsHigh ?? Int(image.size.height))
        guard width > 0, height > 0 else { return nil }
        return width / height
    }

    @MainActor
    private func loadRemoteArtwork() async {
        let urls = remoteURLs
        // The same picture stays visible while a sharper copy loads or when a
        // cover scrolls back into view.
        if remoteImageSource != urls {
            remoteImage = nil
            remoteImageSource = urls
        }
        guard localImage == nil, !urls.isEmpty else {
            remoteLoadFinished = true
            return
        }
        if remoteImage == nil { remoteLoadFinished = false }
        let startedAt = Date.now
        for url in urls {
            let image = await BorealArtworkImagePipeline.shared.image(for: url, maxPixelSize: remotePixelSize)
            guard !Task.isCancelled else { return }
            if let image {
                // Pictures from the memory cache appear at once.
                let isImmediate = remoteImage != nil || Date.now.timeIntervalSince(startedAt) < 0.08
                withAnimation(isImmediate ? nil : BorealMotionEnvironment(reduceMotion: reduceMotion).artwork) {
                    remoteImage = image
                }
                break
            }
        }
        remoteLoadFinished = true
    }

    private var loadingPlaceholder: some View {
        BorealArtworkPlaceholder(symbolSize: 0, isLoading: true)
            .overlay {
                if reduceMotion { ProgressView().controlSize(.small) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading artwork")
    }

    private var placeholder: some View {
        BorealArtworkPlaceholder(
            title: min(width, height) >= 110 && kind == .cover ? game.name : nil,
            symbolSize: min(56, min(width, height) * 0.3)
        )
    }
}

struct StorePlatformBadge: View {
    let game: StoreLibraryGame

    var body: some View {
        if game.supportsNativeMacOS == true {
            NativeMacOSBadge()
        } else if game.supportsWindows == true {
            Label("Windows via Boreal", systemImage: "wineglass")
                .foregroundStyle(game.compatibility?.tier.rating == .unsupported ? Color.red : Color.primary)
                .accessibilityLabel("Windows version can run through Boreal compatibility")
        } else {
            Label("Platform unknown", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
    }
}

struct NativeMacOSBadge: View {
    var compact = false

    var body: some View {
        Label { Text(.Compatibility.nativeTitle) } icon: { Image(systemName: "apple.logo") }
            .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
    }
}

struct StoreRatingBadge: View {
    let rating: StoreRating?

    var body: some View {
        if let rating, let score = rating.displayScore {
            HStack(spacing: 5) {
                Image(systemName: "star.fill")
                Text(score)
                // A percentage means little without the number of votes behind it.
                if rating.positivePercent != nil, let count = rating.reviewCount {
                    Text("(\(count.formatted(.number.notation(.compactName))))").opacity(0.75)
                }
            }
            .font(.callout.weight(.medium))
            .accessibilityElement(children: .combine)
            .help(rating.localizedLabel ?? String(localized: "Store rating"))
        }
    }
}

struct MacCompatibilityBadge: View {
    let rating: CompatibilityRating
    var compact = false

    var body: some View {
        Label {
            if compact {
                Text(rating.localizedTitle)
            } else {
                HStack(spacing: 4) {
                    Text(.Compatibility.macViaWine)
                    Text(rating.localizedTitle)
                }
            }
        } icon: {
            Image(systemName: rating.symbol)
        }
            .font(compact ? .caption2.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, compact ? 4 : 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay { Capsule().stroke(color.opacity(0.45), lineWidth: 1) }
            .shadow(color: .black.opacity(compact ? 0.25 : 0), radius: 5, y: 2)
            .accessibilityLabel(Text("\(String(localized: .Compatibility.macViaWine)): \(String(localized: rating.localizedTitle))"))
    }

    private var color: Color {
        switch rating {
        case .excellent: .green
        case .good: .teal
        case .limited: .orange
        case .unknown: .secondary
        case .unsupported: .red
        }
    }
}

struct ApplicationStatusLabel: View {
    let status: ApplicationStatus
    var subtle = false

    var body: some View {
        Label {
            Text(status.rawValue)
        } icon: {
            if status.isBusy {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: subtle ? 7 : 9, weight: .bold))
            }
        }
        .font(subtle ? .caption : .callout)
        .foregroundStyle(color)
        .accessibilityLabel("Status: \(status.rawValue)")
    }

    private var symbol: String {
        switch status {
        case .running: "circle.fill"
        case .needsAttention: "exclamationmark.triangle.fill"
        case .unavailable: "xmark.circle.fill"
        default: "circle.fill"
        }
    }

    private var color: Color {
        switch status {
        case .running: .green
        case .needsAttention: .orange
        case .unavailable: .red
        case .preparing, .starting, .installing: .accentColor
        case .ready: .secondary
        }
    }
}

struct BorealErrorSheet: View {
    let issue: BorealIssue
    var retry: (() -> Void)?
    let dismiss: () -> Void
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 7) {
                    Text(issue.title).font(.title2).fontWeight(.semibold)
                    Text(issue.stage).foregroundStyle(.secondary)
                    Text(issue.recovery)
                }
            }
            DisclosureGroup("Details", isExpanded: $showsDetails) {
                Text(issue.technicalDetails)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            }
            HStack {
                if let retry {
                    Button("Try Again", systemImage: "arrow.clockwise") {
                        dismiss()
                        retry()
                    }
                }
                Spacer()
                Button("Done", action: dismiss)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 500)
    }
}

struct DetailRow: View {
    let title: String
    let value: String
    var symbol: String
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(LocalizedStringKey(title))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }
}

struct BorealEmptyState: View {
    let action: () -> Void
    let steamAction: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label("Boreal", systemImage: "sparkles.rectangle.stack")
        } description: {
            VStack(spacing: 6) {
                Text("Windows apps. At home on your Mac.")
                Text("Import your Steam Library or install a Windows app.")
            }
        } actions: {
            HStack {
                Button("Import Steam Library", systemImage: "arrow.triangle.2.circlepath", action: steamAction)
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Install App", systemImage: "plus", action: action).controlSize(.large)
            }
            Text("You can also drop an .exe or .msi file here").font(.caption).foregroundStyle(.secondary)
        }
    }
}
