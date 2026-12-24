import SwiftUI

/// Where the cover under the pointer sits in the window. A plain reference, so
/// scrolling the library never redraws it. A click always follows a hover.
@MainActor
final class LibraryCoverLocator {
    private var gameID: UUID?
    private var frame = CGRect.zero

    func record(_ frame: CGRect, for gameID: UUID) {
        self.gameID = gameID
        self.frame = frame
    }

    func frame(for gameID: UUID) -> CGRect? {
        self.gameID == gameID && frame.width > 0 ? frame : nil
    }
}

/// Drives a game page that opens above the library.
///
/// The work is spread over moments at which nothing moves: first the header is
/// built, then the cover flies, and only after it has landed the rest of the
/// page appears. The state lives outside the views, so a step of the animation
/// redraws the few modifiers that read it and not the library or the page.
@MainActor
@Observable
final class GamePagePresentation {
    struct Flight: Equatable {
        let scale: CGFloat
        let offset: CGSize
    }

    let gameID: UUID
    private(set) var isOpen = false
    private(set) var hasLanded = false
    /// Moves the cover of the page onto the cover in the library.
    private(set) var flight: Flight?
    /// The page shows the only copy of the cover, so the library hides its own.
    private(set) var carriesCover = false
    @ObservationIgnored private let sourceFrame: CGRect?
    @ObservationIgnored private var coverFrame = CGRect.zero
    @ObservationIgnored private var paneSize = CGSize.zero
    @ObservationIgnored private var openingPaneSize = CGSize.zero
    @ObservationIgnored private var isClosing = false

    init(gameID: UUID, sourceFrame: CGRect?) {
        self.gameID = gameID
        self.sourceFrame = sourceFrame
    }

    func updateCoverFrame(_ frame: CGRect) {
        coverFrame = frame
        guard !isOpen, !isClosing else { return }
        flight = makeFlight()
        carriesCover = flight != nil
    }

    func updatePaneSize(_ size: CGSize) {
        paneSize = size
        if !isOpen, !isClosing { openingPaneSize = size }
    }

    func open(with motion: BorealMotionEnvironment) {
        guard !isOpen, !isClosing else { return }
        withAnimation(motion.hero, completionCriteria: .logicallyComplete) {
            isOpen = true
        } completion: {
            guard !self.isClosing else { return }
            self.hasLanded = true
        }
    }

    func close(with motion: BorealMotionEnvironment, completion: @escaping () -> Void) {
        guard !isClosing else { return }
        isClosing = true
        // The library may have been laid out again behind the page, and a
        // header that scrolled away has no cover to send back.
        flight = paneSize == openingPaneSize && coverFrame.maxY > 0 ? makeFlight() : nil
        carriesCover = flight != nil
        withAnimation(motion.pageClosing, completionCriteria: .logicallyComplete) {
            isOpen = false
        } completion: {
            completion()
        }
    }

    private func makeFlight() -> Flight? {
        guard let sourceFrame, coverFrame.width > 0 else { return nil }
        return Flight(
            scale: sourceFrame.width / coverFrame.width,
            offset: CGSize(width: sourceFrame.minX - coverFrame.minX, height: sourceFrame.minY - coverFrame.minY)
        )
    }
}

/// Carries the cover between the library and the header. It only transforms the
/// finished picture, so no frame of the flight needs a new layout.
struct GameCoverFlight: ViewModifier {
    let presentation: GamePagePresentation?

    func body(content: Content) -> some View {
        let isOpen = presentation?.isOpen ?? true
        let flight = isOpen ? nil : presentation?.flight
        content
            .scaleEffect(flight?.scale ?? 1, anchor: .topLeading)
            .offset(flight?.offset ?? .zero)
            .opacity(isOpen || flight != nil ? 1 : 0)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                presentation?.updateCoverFrame(frame)
            }
    }
}

/// Hides the cover in the library while the page above carries it. Only the
/// opened game observes the presentation; the other covers stay untouched.
struct LibraryCoverHandover: ViewModifier {
    let presentation: GamePagePresentation?
    let gameID: UUID?

    func body(content: Content) -> some View {
        let isAway = presentation.map { $0.gameID == gameID && $0.carriesCover } ?? false
        content.opacity(isAway ? 0 : 1)
    }
}

/// Fades one part of the game page in and out around the flight of the cover.
struct GamePageReveal: ViewModifier {
    let presentation: GamePagePresentation?
    var step = 0
    var distance: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isVisible = presentation?.isOpen ?? true
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible || reduceMotion ? 0 : distance)
            .animation(
                BorealMotionEnvironment(reduceMotion: reduceMotion).reveal(step: step, isVisible: isVisible),
                value: isVisible
            )
    }
}
