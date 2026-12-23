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

    var body: some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .controlBackgroundColor))
            Rectangle().fill(.quaternary)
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
        self.title = Text(title)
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

    var body: some View {
        HStack(spacing: 24) {
            ForEach(tabs, id: \.self) { tab in
                BorealTabButton(title: title(tab), isSelected: selection == tab) { selection = tab }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Underlined text tabs. They wrap into a grid when the line no longer fits,
/// so every section stays visible in a narrow window.
struct BorealTabStrip<Tab: Hashable>: View {
    let tabs: [Tab]
    @Binding var selection: Tab
    let title: (Tab) -> LocalizedStringResource

    var body: some View {
        ViewThatFits(in: .horizontal) {
            BorealTabRow(tabs: tabs, selection: $selection, title: title)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 132), spacing: 12, alignment: .leading)],
                alignment: .leading,
                spacing: 0
            ) {
                ForEach(tabs, id: \.self) { tab in
                    BorealTabButton(title: title(tab), isSelected: selection == tab) { selection = tab }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BorealTabButton: View {
    let title: LocalizedStringResource
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(minWidth: 28, minHeight: 44)
                .overlay(alignment: .bottom) {
                    if isSelected { Rectangle().fill(.primary).frame(height: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
struct BorealStatusDot: View {
    let tone: BorealStatusTone

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}
