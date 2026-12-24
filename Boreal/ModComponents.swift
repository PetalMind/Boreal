import SwiftUI

/// A titled block of the Mods tab on its own surface.
struct ModCard<Content: View>: View {
    let title: LocalizedStringResource
    let content: Content

    init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BorealSpacing.item) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
    }
}

/// A problem or state the player should know about before changing mods.
struct ModNotice<Actions: View>: View {
    let title: LocalizedStringResource
    let message: Text?
    let symbol: String
    let tone: BorealStatusTone
    let actions: Actions

    init(
        _ title: LocalizedStringResource,
        message: Text? = nil,
        symbol: String,
        tone: BorealStatusTone = .attention,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.message = message
        self.symbol = symbol
        self.tone = tone
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tone.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.body.weight(.semibold))
                if let message {
                    message
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
        .accessibilityElement(children: .contain)
    }
}

extension ModNotice where Actions == EmptyView {
    init(_ title: LocalizedStringResource, message: Text? = nil, symbol: String, tone: BorealStatusTone = .attention) {
        self.init(title, message: message, symbol: symbol, tone: tone) { EmptyView() }
    }
}

/// A label and its value on one line.
struct ModFact: View {
    let title: LocalizedStringResource
    let value: Text

    init(_ title: LocalizedStringResource, value: String) {
        self.title = title
        self.value = Text(verbatim: value)
    }

    init(_ title: LocalizedStringResource, value: LocalizedStringResource) {
        self.title = title
        self.value = Text(value)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            value.multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A filter of the mod list. Selection is neutral, like every other control.
struct ModFilterButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 11)
            .frame(minHeight: 28)
            .background(Color.primary.opacity(selected ? 0.16 : 0.05), in: Capsule())
            .overlay {
                if contrast == .increased { Capsule().strokeBorder(Color.primary.opacity(selected ? 1 : 0.4)) }
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}
