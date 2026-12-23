import SwiftUI

// Reusable motion. Every effect ends at the plain layout and stands still when
// the user reduces motion. Endless animations exist only while something runs.

/// Lets the first covers of a page arrive one after another. Covers created
/// later, while scrolling, are shown at once.
@MainActor
final class BorealEntranceGate {
    private static let window: TimeInterval = 0.6
    private static let longestQueue = 14
    private var openedAt: Date?
    private var count = 0

    var isOpen: Bool {
        guard let openedAt else { return true }
        return Date.now.timeIntervalSince(openedAt) < Self.window
    }

    func nextDelay() -> TimeInterval {
        if openedAt == nil { openedAt = .now }
        defer { count += 1 }
        return Double(min(count, Self.longestQueue)) * BorealMotion.entranceStep
    }
}

private struct BorealEntrance: ViewModifier {
    let offset: CGSize
    let nextDelay: () -> TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown: Bool
    @State private var delay: TimeInterval = 0

    init(offset: CGSize, startsHidden: Bool, nextDelay: @escaping () -> TimeInterval) {
        self.offset = offset
        self.nextDelay = nextDelay
        _isShown = State(initialValue: !startsHidden)
    }

    func body(content: Content) -> some View {
        let isSettled = isShown || reduceMotion
        content
            .opacity(isSettled ? 1 : 0)
            .offset(isSettled ? .zero : offset)
            .animation(
                BorealMotionEnvironment(reduceMotion: reduceMotion).entrance?.delay(delay),
                value: isShown
            )
            .onAppear {
                guard !isShown else { return }
                delay = nextDelay()
                isShown = true
            }
    }
}

extension View {
    /// Fades the view in from a small offset the first time it appears.
    func borealEntrance(step: Int = 0, x: CGFloat = 0, y: CGFloat = 12) -> some View {
        modifier(
            BorealEntrance(offset: CGSize(width: x, height: y), startsHidden: true) {
                Double(step) * BorealMotion.entranceStep
            }
        )
    }

    func borealEntrance(gate: BorealEntranceGate) -> some View {
        modifier(
            BorealEntrance(offset: CGSize(width: 0, height: 18), startsHidden: gate.isOpen) {
                gate.nextDelay()
            }
        )
    }

    /// Tilts a cover towards the pointer and lets light follow it.
    func borealCoverTilt(isActive: Bool, cornerRadius: CGFloat = BorealRadius.artwork) -> some View {
        modifier(BorealCoverTilt(isActive: isActive, cornerRadius: cornerRadius))
    }

    /// Raises a small clickable picture under the pointer.
    func borealHoverLift() -> some View {
        modifier(BorealHoverLift())
    }
}

private struct BorealCoverTilt: ViewModifier {
    private static let maximumAngle = 7.0

    let isActive: Bool
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var size = CGSize(width: 1, height: 1)
    // Kept after the pointer leaves, so the cover settles along the same axis.
    @State private var pointer = UnitPoint.center

    func body(content: Content) -> some View {
        let motion = BorealMotionEnvironment(reduceMotion: reduceMotion)
        let isTilted = isActive && !reduceMotion
        let x = pointer.x - 0.5
        let y = pointer.y - 0.5
        let distance = min(0.5, hypot(x, y))
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [.white.opacity(0.2), .white.opacity(0)],
                            center: pointer,
                            startRadius: 0,
                            endRadius: max(1, size.width)
                        )
                    )
                    .opacity(isTilted ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .rotation3DEffect(
                .degrees(isTilted ? distance * 2 * Self.maximumAngle : 0),
                axis: distance > 0 ? (x: -y, y: x, z: 0) : (x: 0, y: 1, z: 0)
            )
            .animation(motion.pointer, value: pointer)
            .animation(motion.lift, value: isActive)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover { phase in
                guard !reduceMotion, case .active(let location) = phase, size.width > 0, size.height > 0 else { return }
                pointer = UnitPoint(
                    x: min(1, max(0, location.x / size.width)),
                    y: min(1, max(0, location.y / size.height))
                )
            }
    }
}

private struct BorealHoverLift: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let motion = BorealMotionEnvironment(reduceMotion: reduceMotion)
        content
            .scaleEffect(motion.interactionScale(isHovered: isHovered))
            .shadow(color: .black.opacity(isHovered ? 0.24 : 0), radius: 8, y: 4)
            .animation(motion.lift, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// A ring that leaves its source and fades, repeated while the view exists.
struct BorealPulseRing: View {
    let color: Color
    var growth: CGFloat = 2.6

    var body: some View {
        Circle()
            .stroke(color, lineWidth: 1.5)
            .phaseAnimator([false, true]) { ring, hasGrown in
                ring
                    .scaleEffect(hasGrown ? growth : 1)
                    .opacity(hasGrown ? 0 : 0.7)
            } animation: { hasGrown in
                hasGrown ? .easeOut(duration: 1.5) : .linear(duration: 0.01)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A single ring that answers a click, such as adding a favourite.
struct BorealBurstRing: View {
    private enum Phase: CaseIterable { case idle, start, end }

    let color: Color
    let trigger: Bool

    var body: some View {
        Circle()
            .stroke(color, lineWidth: 2)
            .phaseAnimator(Phase.allCases, trigger: trigger) { ring, phase in
                ring
                    .scaleEffect(phase == .end ? 1.35 : 0.5)
                    // The trigger also fires when the favourite is removed.
                    .opacity(phase == .start && trigger ? 0.9 : 0)
            } animation: { phase in
                phase == .end ? .easeOut(duration: 0.45) : .linear(duration: 0.01)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Light that runs along the filled part of a progress bar during a transfer.
struct BorealProgressSheen: View {
    private static let width: CGFloat = 72

    var body: some View {
        GeometryReader { proxy in
            LinearGradient(
                colors: [.white.opacity(0), .white.opacity(0.45), .white.opacity(0)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: Self.width)
            .phaseAnimator([false, true]) { sheen, hasPassed in
                sheen.offset(x: hasPassed ? proxy.size.width : -Self.width)
            } animation: { hasPassed in
                hasPassed ? .easeInOut(duration: 1.5).delay(0.5) : .linear(duration: 0.01)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A percentage whose digits roll to the next value.
struct BorealPercentText: View {
    let fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let percent = Int((fraction * 100).rounded())
        Text("\(percent)%")
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText(value: Double(percent)))
            .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).stateChange, value: percent)
    }
}

extension EnvironmentValues {
    /// Set by bars that repeat the main action of a page in a smaller size.
    var usesCompactPrimaryAction: Bool {
        get { self[CompactPrimaryActionKey.self] }
        set { self[CompactPrimaryActionKey.self] = newValue }
    }
}

nonisolated private struct CompactPrimaryActionKey: EnvironmentKey {
    static let defaultValue = false
}
