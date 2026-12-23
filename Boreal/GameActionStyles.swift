import SwiftUI

enum GamePrimaryActionState: Equatable {
    case ready
    case preparing
    case starting
    case running
    case installing
    case failed
}

struct GamePrimaryActionButton: View {
    let title: String
    let symbol: String
    let state: GamePrimaryActionState
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: BorealMotionEnvironment {
        BorealMotionEnvironment(reduceMotion: reduceMotion)
    }

    private var isWorking: Bool {
        switch state {
        case .preparing, .starting, .installing: true
        case .ready, .running, .failed: false
        }
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: isWorking && !reduceMotion)
                .frame(minWidth: 112)
        }
        .buttonStyle(BorealPrimaryActionButtonStyle())
        .animation(motion.control, value: state)
    }
}

/// The single most important action on a screen. It is black on light and
/// white on dark backgrounds, so it stays legible over any artwork.
struct BorealPrimaryActionButtonStyle: ButtonStyle {
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesCompactPrimaryAction) private var usesCompactPrimaryAction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let motion = BorealMotionEnvironment(reduceMotion: reduceMotion)
        let compact = compact || usesCompactPrimaryAction
        let fill: Color = colorScheme == .dark ? .white : .black
        let text: Color = colorScheme == .dark ? .black : .white
        configuration.label
            .font(compact ? .callout.weight(.semibold) : .body.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(isEnabled ? text : Color.primary.opacity(0.75))
            .padding(.horizontal, compact ? 14 : 22)
            .frame(minHeight: compact ? 34 : 44)
            .background(
                isEnabled ? fill.opacity(configuration.isPressed ? 0.75 : (isHovered ? 0.88 : 1)) : Color.primary.opacity(0.16),
                in: Capsule()
            )
            .contentShape(Capsule())
            .scaleEffect(motion.interactionScale(isHovered: isHovered, isPressed: configuration.isPressed, isEnabled: isEnabled))
            .onHover { isHovered = $0 }
            .animation(motion.lift, value: isHovered)
            .animation(motion.instant, value: configuration.isPressed)
    }
}

/// Round icon button used beside the primary action and over artwork.
struct BorealCircleActionLabel: View {
    let symbol: String
    var size: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let motion = BorealMotionEnvironment(reduceMotion: reduceMotion)
        Image(systemName: symbol)
            .font(.system(size: size * 0.36, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .background(Color.primary.opacity(isHovered ? 0.14 : 0), in: Circle())
            .background(.ultraThinMaterial, in: Circle())
            .contentShape(Circle())
            .scaleEffect(reduceMotion || !isHovered ? 1 : 1.06)
            .onHover { isHovered = $0 }
            .animation(motion.lift, value: isHovered)
    }
}

struct BorealRailActionButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 8)
            .background(
                Color.primary.opacity(isHovered && isEnabled ? 0.07 : 0),
                in: RoundedRectangle(cornerRadius: BorealRadius.control)
            )
            .padding(.horizontal, -8)
            .onHover { isHovered = $0 }
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
            .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).hover, value: isHovered)
            .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).instant, value: configuration.isPressed)
    }
}

struct BorealDownloadProgressStyle: ProgressViewStyle {
    /// Paused and waiting transfers keep a still bar.
    var isActive = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { proxy in
            let fraction = min(max(configuration.fractionCompleted ?? 0, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(0, proxy.size.width * fraction))
                    .overlay {
                        if isActive, !reduceMotion, fraction > 0, fraction < 1 { BorealProgressSheen() }
                    }
                    .clipShape(Capsule())
            }
        }
        .frame(height: 6)
        .animation(
            BorealMotionEnvironment(reduceMotion: reduceMotion).progress,
            value: configuration.fractionCompleted
        )
    }
}
