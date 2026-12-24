import AVKit
import AppKit
import SwiftUI

enum StoreMediaItem: Hashable, Identifiable {
    case screenshot(URL)
    case video(StoreVideo)

    var id: String {
        switch self {
        case .screenshot(let url): "screenshot:\(url.absoluteString)"
        case .video(let video): "video:\(video.id)"
        }
    }

    var thumbnailURL: URL? {
        switch self {
        case .screenshot(let url): url
        case .video(let video): video.thumbnailURL.flatMap(URL.init(string:))
        }
    }

    /// The file or stream behind the item, for opening outside Boreal.
    var sourceURL: URL? {
        switch self {
        case .screenshot(let url): url
        case .video(let video): URL(string: video.videoURL)
        }
    }

    var accessibilityTitle: LocalizedStringResource {
        switch self {
        case .screenshot: .Library.openScreenshot
        case .video(let video): .Library.playVideo(video.name)
        }
    }

    var isVideo: Bool {
        if case .video = self { return true }
        return false
    }
}

struct StoreMediaSelection: Identifiable {
    let items: [StoreMediaItem]
    let initialIndex: Int
    var id: String { "\(items.map(\.id).joined(separator: "|"))#\(initialIndex)" }
}

/// Loads store media through the shared cache and offers a retry when that fails.
private struct StoreMediaImage: View {
    let url: URL?
    let maxPixelSize: Int
    let contentMode: ContentMode
    var showsRetry = false

    @State private var image: NSImage?
    @State private var didFail = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if let image = image ?? cachedImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
                    // A filling picture is larger than its frame and would take
                    // the clicks meant for the views around it.
                    .allowsHitTesting(false)
            } else if didFail {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title2)
                    if showsRetry {
                        Text(.Library.imageUnavailable)
                        Button(.Library.retry, systemImage: "arrow.clockwise") { attempt += 1 }
                    }
                }
                .foregroundStyle(.secondary)
            } else if contentMode == .fill {
                BorealArtworkPlaceholder(symbolSize: 0, isLoading: true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(attempt)|\(url?.absoluteString ?? "")") {
            image = nil
            didFail = false
            guard let url else {
                didFail = true
                return
            }
            let loaded = await BorealArtworkImagePipeline.shared.image(for: url, maxPixelSize: maxPixelSize)
            guard !Task.isCancelled else { return }
            withAnimation(BorealMotion.artwork) {
                image = loaded
                didFail = loaded == nil
            }
        }
    }

    /// Shows a picture loaded before in the first frame, without a placeholder.
    private var cachedImage: NSImage? {
        url.flatMap { BorealArtworkImagePipeline.shared.cachedImage(for: $0, maxPixelSize: maxPixelSize) }
    }
}

struct StoreMediaThumbnail: View {
    static let cornerRadius: CGFloat = 10

    let item: StoreMediaItem
    let width: CGFloat

    var body: some View {
        StoreMediaImage(url: item.thumbnailURL, maxPixelSize: width > 320 ? 1_280 : 800, contentMode: .fill)
            .frame(width: width, height: width * 9 / 16)
            .background(.background.secondary)
            .overlay {
                if item.isVideo {
                    Image(systemName: "play.fill")
                        .font(.system(size: width > 320 ? 24 : 15, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(width > 320 ? 16 : 9)
                        .background(.black.opacity(0.55), in: Circle())
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius)
                    .strokeBorder(Color.primary.opacity(0.10))
            }
            .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
    }
}

/// Gallery window: one image or trailer, with every other item in the strip below.
struct StoreMediaViewer: View {
    /// Enough for a 5K display; larger originals are scaled down.
    private static let viewerPixelSize = 5_120

    let selection: StoreMediaSelection
    let game: StoreLibraryGame
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentIndex: Int
    @State private var movesForward = true
    @State private var player = AVPlayer()
    @State private var hidesPanels = false
    @State private var actionError: String?

    init(selection: StoreMediaSelection, game: StoreLibraryGame, onDismiss: @escaping () -> Void) {
        self.selection = selection
        self.game = game
        self.onDismiss = onDismiss
        _currentIndex = State(initialValue: min(max(selection.initialIndex, 0), max(selection.items.count - 1, 0)))
    }

    private var motion: BorealMotionEnvironment { BorealMotionEnvironment(reduceMotion: reduceMotion) }
    private var hasSeveralItems: Bool { selection.items.count > 1 }
    private var currentItem: StoreMediaItem? {
        selection.items.indices.contains(currentIndex) ? selection.items[currentIndex] : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if !hidesPanels {
                header
                Divider()
            }
            stage
            if !hidesPanels, hasSeveralItems {
                Divider()
                filmstrip
            }
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .frame(minWidth: 720, idealWidth: 1_180, minHeight: 480, idealHeight: 800)
        .animation(motion.stateChange, value: hidesPanels)
        .onAppear(perform: preparePlayer)
        .onChange(of: currentIndex) { preparePlayer() }
        .onDisappear {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        .task(id: currentIndex) { await preloadNeighbours() }
        .onExitCommand {
            if hidesPanels { hidesPanels = false } else { onDismiss() }
        }
        .background { keyboardShortcuts }
        .alert(Text(.Library.mediaActionFailed), isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button(.Library.ok, role: .cancel) { actionError = nil }
        } message: {
            Text(verbatim: actionError ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: game.name).font(.headline).lineLimit(1)
                Group {
                    if case .video(let video) = currentItem {
                        Text(verbatim: video.name)
                    } else {
                        Text(.Library.screenshot)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 16)

            Text(.Library.mediaPosition(currentIndex + 1, selection.items.count))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)

            itemMenu

            Button { hidesPanels = true } label: {
                Label(.Library.mediaHidePanels, systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help(Text(.Library.mediaHidePanels))

            Button(action: onDismiss) {
                Label(.Library.close, systemImage: "xmark")
            }
            .help(Text(.Library.close))
        }
        .labelStyle(.iconOnly)
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var itemMenu: some View {
        Menu {
            if case .screenshot(let url) = currentItem {
                Button(.Library.saveImage, systemImage: "square.and.arrow.down") { saveImage(url) }
                Button(.Library.copyImage, systemImage: "doc.on.doc") { copyImage(url) }
                Divider()
            }
            if let url = currentItem?.sourceURL {
                Button(.Library.openInBrowser, systemImage: "safari") { NSWorkspace.shared.open(url) }
            }
        } label: {
            Label(.Library.moreActions, systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text(.Library.moreActions))
    }

    private var stage: some View {
        ZStack {
            Color.black
            if let currentItem {
                Group {
                    switch currentItem {
                    case .screenshot(let url):
                        StoreMediaImage(url: url, maxPixelSize: Self.viewerPixelSize, contentMode: .fit, showsRetry: true)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { hidesPanels.toggle() }
                            .accessibilityLabel(Text(.Library.screenshot))
                    case .video:
                        VideoPlayer(player: player)
                    }
                }
                .id(currentItem.id)
                .transition(mediaTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay {
            if hasSeveralItems {
                HStack {
                    navigationButton(.Library.previousMedia, symbol: "chevron.left") { step(-1) }
                    Spacer()
                    navigationButton(.Library.nextMedia, symbol: "chevron.right") { step(1) }
                }
                .padding(.horizontal, 16)
            }
        }
        .overlay(alignment: .topTrailing) {
            // The way back stays visible when the panels are hidden.
            if hidesPanels {
                navigationButton(.Library.mediaShowPanels, symbol: "arrow.down.right.and.arrow.up.left") { hidesPanels = false }
                    .padding(16)
            }
        }
    }

    private func navigationButton(_ title: LocalizedStringResource, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.55), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.2)) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(Text(title))
        .accessibilityLabel(Text(title))
    }

    private var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(Array(selection.items.enumerated()), id: \.element.id) { index, item in
                        let isCurrent = index == currentIndex
                        Button { select(index) } label: {
                            StoreMediaThumbnail(item: item, width: 124)
                                .overlay {
                                    RoundedRectangle(cornerRadius: StoreMediaThumbnail.cornerRadius)
                                        .strokeBorder(isCurrent ? Color.accentColor : .clear, lineWidth: 3)
                                }
                                .opacity(isCurrent ? 1 : 0.65)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(item.accessibilityTitle))
                        .accessibilityValue(Text(.Library.mediaPosition(index + 1, selection.items.count)))
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .frame(height: 94)
            .onAppear { scrollToCurrentItem(proxy) }
            .onChange(of: currentIndex) { withAnimation(motion.instant) { scrollToCurrentItem(proxy) } }
        }
    }

    private var keyboardShortcuts: some View {
        Group {
            Button { step(-1) } label: { Text(.Library.previousMedia) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button { step(1) } label: { Text(.Library.nextMedia) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button(action: togglePlayback) { Text(.Library.playOrPause) }.keyboardShortcut(.space, modifiers: [])
            Button { hidesPanels.toggle() } label: { Text(.Library.mediaHidePanels) }.keyboardShortcut("f", modifiers: [])
        }
        .hidden()
        .accessibilityHidden(true)
    }

    /// The next picture arrives from the side the user is moving towards.
    private var mediaTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: movesForward ? 48 : -48)),
            removal: .opacity
        )
    }

    private func select(_ index: Int, forward: Bool? = nil) {
        guard selection.items.indices.contains(index), index != currentIndex else { return }
        movesForward = forward ?? (index > currentIndex)
        withAnimation(motion.panel) { currentIndex = index }
    }

    private func step(_ offset: Int) {
        guard hasSeveralItems else { return }
        select((currentIndex + offset + selection.items.count) % selection.items.count, forward: offset > 0)
    }

    private func scrollToCurrentItem(_ proxy: ScrollViewProxy) {
        guard let currentItem else { return }
        proxy.scrollTo(currentItem.id, anchor: .center)
    }

    private func preparePlayer() {
        player.pause()
        guard case .video(let video) = currentItem, let url = URL(string: video.videoURL) else {
            player.replaceCurrentItem(with: nil)
            return
        }
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.play()
    }

    /// Reads the player itself, because its own controls can change playback too.
    private func togglePlayback() {
        guard currentItem?.isVideo == true else { return }
        if player.timeControlStatus == .paused { player.play() } else { player.pause() }
    }

    private func preloadNeighbours() async {
        guard hasSeveralItems else { return }
        let count = selection.items.count
        for index in [(currentIndex + 1) % count, (currentIndex - 1 + count) % count] {
            guard !Task.isCancelled, case .screenshot(let url) = selection.items[index] else { continue }
            _ = await BorealArtworkImagePipeline.shared.image(for: url, maxPixelSize: Self.viewerPixelSize)
        }
    }

    private func saveImage(_ url: URL) {
        let panel = NSSavePanel()
        let name = game.name.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: " ")
        let fileExtension = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
        panel.nameFieldStringValue = "\(name) \(currentIndex + 1).\(fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                    throw URLError(.badServerResponse)
                }
                try data.write(to: destination, options: .atomic)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func copyImage(_ url: URL) {
        Task {
            guard let image = await BorealArtworkImagePipeline.shared.image(for: url, maxPixelSize: Self.viewerPixelSize) else {
                actionError = String(localized: .Library.imageUnavailable)
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        }
    }
}
