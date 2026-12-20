import SwiftUI

/// The paper and message text stay on quiet surfaces. Glass is reserved for
/// navigation, tools and the floating composer.
struct WorkspaceBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            if !opaque {
                LinearGradient(colors: dark ? [Color(white: 0.13), Color(white: 0.1)] :
                                [Color(red: 0.955, green: 0.968, blue: 0.99), .white],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [.blue.opacity(dark ? 0.19 : 0.15), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 430)
                RadialGradient(colors: [.indigo.opacity(dark ? 0.16 : 0.105), .clear],
                               center: UnitPoint(x: 0.19, y: 1.1), startRadius: 0, endRadius: 415)
            }
        }.ignoresSafeArea()
    }
}

private struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @ViewBuilder func body(content: Content) -> some View {
        if opaque {
            content.background(Color.sheet, in: shape).overlay { shape.stroke(Color.hairline) }
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.stroke(Color.hairline) }
                .shadow(color: .black.opacity(0.07), radius: 6, y: 2)
        }
    }
}

extension View {
    func glassPlate(_ shape: some Shape = Capsule(), interactive: Bool = false) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive))
    }

    @ViewBuilder func glassControls() -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 5) { self }
        } else { self }
    }

    func paperPane() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return background(Color.sheet)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.hairline.opacity(0.72)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
            .padding(.vertical, 8).padding(.trailing, 8)
    }
}

struct GlassAction: View {
    let text: String
    let icon: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Label(text, systemImage: icon).font(.system(size: 13, weight: .medium)).lineLimit(1)
        }.controlSize(.large).buttonBorderShape(.capsule)
        if #available(macOS 26, *) {
            if prominent { button.buttonStyle(.glassProminent) }
            else { button.buttonStyle(.glass) }
        } else {
            if prominent { button.buttonStyle(.borderedProminent) }
            else { button.buttonStyle(.bordered) }
        }
    }
}
