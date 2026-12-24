import SwiftUI

// The artwork supplies the colour. Controls and surfaces stay neutral, and
// status colours appear only next to text that says the same thing.

enum BorealSpacing {
    static let tight: CGFloat = 8
    static let item: CGFloat = 12
    static let group: CGFloat = 20
    static let section: CGFloat = 32

    /// Horizontal page margin for the current detail pane width.
    static func pageInset(for width: CGFloat) -> CGFloat {
        width < 600 ? 16 : (width < 900 ? 24 : 32)
    }
}

enum BorealRadius {
    static let control: CGFloat = 8
    static let artwork: CGFloat = 10
    static let surface: CGFloat = 14
    static let feature: CGFloat = 18
}

enum BorealStatusTone {
    case neutral, positive, attention, critical

    var color: Color {
        switch self {
        case .neutral: .secondary
        case .positive: .green
        case .attention: .orange
        case .critical: .red
        }
    }
}

extension CompatibilityRating {
    var tone: BorealStatusTone {
        switch self {
        case .excellent, .good: .positive
        case .limited: .attention
        case .unsupported: .critical
        case .unknown: .neutral
        }
    }
}

/// Neutral stand-in shown while artwork loads or when a title has none.
struct BorealArtworkPlaceholder: View {
    var symbol = "gamecontroller.fill"
    var title: String?
    var symbolSize: CGFloat = 40
    /// Breathes slowly instead of showing a spinner on every cover.
    var isLoading = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .controlBackgroundColor))
            if isLoading, !reduceMotion {
                Rectangle()
                    .fill(.quaternary)
                    .phaseAnimator([1, 0.45]) { fill, opacity in
                        fill.opacity(opacity)
                    } animation: { _ in
                        BorealMotion.activity
                    }
            } else {
                Rectangle().fill(.quaternary)
            }
            VStack(spacing: 10) {
                if symbolSize > 0 {
                    Image(systemName: symbol)
                        .font(.system(size: symbolSize, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                if let title {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 12)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Darkens the part of the artwork that carries text.
struct BorealArtworkScrim: View {
    var strength: Double = 0.82

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0), location: 0.2),
                .init(color: .black.opacity(strength * 0.55), location: 0.62),
                .init(color: .black.opacity(strength), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Section heading used on every screen instead of a boxed card header.
struct BorealSectionHeader<Accessory: View>: View {
    let title: Text
    var detail: Text?
    let accessory: Accessory

    init(_ title: LocalizedStringResource, detail: Text? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.init(title: Text(title), detail: detail, accessory: accessory)
    }

    /// For titles that come from data, such as the name of a genre.
    init(title: Text, detail: Text? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.detail = detail
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            title
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                detail.font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            accessory
        }
    }
}

extension BorealSectionHeader where Accessory == EmptyView {
    init(_ title: LocalizedStringResource, detail: Text? = nil) {
        self.init(title, detail: detail) { EmptyView() }
    }
}

/// One figure in a stat row: a quiet label above a prominent value.
struct BorealStat: View {
    let title: LocalizedStringResource
    let value: String
    var detail: String?
    var tone: BorealStatusTone = .neutral
    var symbol: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.callout)
                        .foregroundStyle(tone.color)
                        .accessibilityHidden(true)
                }
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).stateChange, value: value)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Lays stats out in equal columns with a rule above and below the row.
struct BorealStatRow<Content: View>: View {
    let columns: Int
    let content: Content

    init(columns: Int, @ViewBuilder content: () -> Content) {
        self.columns = max(1, columns)
        self.content = content()
    }

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .topLeading), count: columns),
            alignment: .leading,
            spacing: 18
        ) {
            content
        }
        .padding(.vertical, 18)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Text tabs on one line. Pair it with a compact fallback in `ViewThatFits`.
struct BorealTabRow<Tab: Hashable>: View {
    let tabs: [Tab]
    @Binding var selection: Tab
    let title: (Tab) -> LocalizedStringResource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    var body: some View {
        HStack(spacing: 24) {
            ForEach(tabs, id: \.self) { tab in
                BorealTabButton(title: title(tab), isSelected: selection == tab, underline: underline) { selection = tab }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).selection, value: selection)
    }
}

/// Underlined text tabs. They wrap into a grid when the line no longer fits,
/// so every section stays visible in a narrow window.
struct BorealTabStrip<Tab: Hashable>: View {
    let tabs: [Tab]
    @Binding var selection: Tab
    let title: (Tab) -> LocalizedStringResource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    var body: some View {
        ViewThatFits(in: .horizontal) {
            BorealTabRow(tabs: tabs, selection: $selection, title: title)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 132), spacing: 12, alignment: .leading)],
                alignment: .leading,
                spacing: 0
            ) {
                ForEach(tabs, id: \.self) { tab in
                    BorealTabButton(title: title(tab), isSelected: selection == tab, underline: underline) { selection = tab }
                }
            }
            .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).selection, value: selection)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BorealTabButton: View {
    let title: LocalizedStringResource
    let isSelected: Bool
    let underline: Namespace.ID
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            // The heavier hidden title reserves the width, so neighbours stay
            // in place when the selection changes.
            Text(title)
                .fontWeight(.semibold)
                .hidden()
                .overlay {
                    Text(title)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected || isHovered ? .primary : .secondary)
                        .fixedSize()
                }
                .font(.body)
                .frame(minWidth: 28, minHeight: 44)
                .overlay(alignment: .bottom) {
                    if isSelected {
                        Capsule()
                            .fill(.primary)
                            .frame(height: 2)
                            .matchedGeometryEffect(id: "underline", in: underline)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(BorealMotionEnvironment(reduceMotion: reduceMotion).hover, value: isHovered)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Removable filter token: the title first, the remove symbol after it.
struct BorealTokenLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon.font(.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 28)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .contentShape(Capsule())
    }
}

/// A dot that repeats the meaning of the status text beside it.
/// It sends out a quiet ring while the game or task is running.
struct BorealStatusDot: View {
    let tone: BorealStatusTone
    var isActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: 7, height: 7)
            .overlay {
                if isActive, !reduceMotion { BorealPulseRing(color: tone.color) }
            }
            .accessibilityHidden(true)
    }
}
