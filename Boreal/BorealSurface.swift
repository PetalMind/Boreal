import SwiftUI

struct BorealGlassBackdrop: View {
    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

private struct BorealSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                // The fill alone separates the surface; an outline is only
                // needed when the user asks for more contrast.
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.4))
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func borealSurface(cornerRadius: CGFloat = BorealRadius.surface) -> some View {
        modifier(BorealSurface(cornerRadius: cornerRadius))
    }
}
