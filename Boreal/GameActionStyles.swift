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
    let title: Text
    let symbol: String
    let state: GamePrimaryActionState
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: BorealMotionEnvironment {
        BorealMotionEnvironment(reduceMotion: reduceMotion)
    }

    var body: some View {
        Button(action: action) {
            Label { title } icon: { Image(systemName: symbol) }
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(minWidth: 156, alignment: .center)
        }
        .buttonStyle(BorealPrimaryActionButtonStyle())
        .animation(motion.control, value: state)
    }
}

struct BorealPrimaryActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .frame(minWidth: 132, minHeight: 40)
            .padding(.horizontal, 4)
            .background(
                LinearGradient(
                    colors: configuration.isPressed
                        ? [Color.blue.opacity(0.85), Color.blue.opacity(0.7)]
                        : [Color(red: 0.02, green: 0.58, blue: 1), Color.blue],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .shadow(color: .blue.opacity(0.28), radius: 8, y: 3)
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(
                BorealMotionEnvironment(reduceMotion: reduceMotion).interactionScale(
                    isHovered: isHovered, isPressed: configuration.isPressed, isEnabled: isEnabled)
            )
            .onHover { isHovered = $0 }
            .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).hover, value: isHovered)
            .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).control, value: configuration.isPressed)
    }
}

struct BorealDownloadProgressStyle: ProgressViewStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { proxy in
            let fraction = min(max(configuration.fractionCompleted ?? 0, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.cyan, .blue, .indigo],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(0, proxy.size.width * fraction))
                    .shadow(color: .cyan.opacity(0.35), radius: 6)
            }
        }
        .frame(height: 12)
        .animation(
            BorealMotionEnvironment(reduceMotion: reduceMotion).progress,
            value: configuration.fractionCompleted
        )
    }
}
