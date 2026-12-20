import SwiftUI

/// The paper and message text stay on quiet surfaces. Glass is reserved for
/// navigation, tools and the floating composer.
struct WorkspaceBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            if opaque {
                Color(nsColor: .windowBackgroundColor)
            } else {
                Color.sheet.opacity(dark ? 0.70 : 0.84)
                RadialGradient(colors: [.blue.opacity(dark ? 0.17 : 0.10), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 440)
                RadialGradient(colors: [.indigo.opacity(dark ? 0.15 : 0.09), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 430)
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
            content.background(Color.sheet, in: shape).overlay { shape.stroke(Color.hairline).allowsHitTesting(false) }
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.stroke(Color.hairline).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.07), radius: 6, y: 2)
        }
    }
}

/// The track stays fixed. Only the lens follows the pointer, so a drag across
/// several modes doesn't reload the document until the user lets go.
struct GlassSegments: View {
    struct Item {
        var title: String
        var symbol: String?
        var help: String?
        init(_ title: String, symbol: String? = nil, help: String? = nil) {
            self.title = title
            self.symbol = symbol
            self.help = help
        }
    }
    let items: [Item]
    let index: Int
    var width: CGFloat = 46
    let select: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @GestureState private var drag: CGFloat?

    var body: some View {
        let last = CGFloat(items.count - 1)
        let position = min(last, max(0, drag ?? CGFloat(index)))
        let active = Int(position.rounded())
        let tracking = drag != nil && !reduced
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i]
                Button { select(i) } label: {
                    Group {
                        if let symbol = item.symbol {
                            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                        } else {
                            Text(item.title).font(.system(size: 12.5, weight: i == active ? .semibold : .medium))
                        }
                    }
                    .frame(width: width, height: 28)
                    .foregroundStyle(i == active ? Color.inkBlue : .primary)
                }
                .buttonStyle(HoverButton(radius: 14))
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(i == index ? .isSelected : [])
                .help(item.help ?? item.title)
                .overlay(alignment: .leading) {
                    if i > 0 && i != active && i-1 != active {
                        Color.primary.opacity(0.13).frame(width: 1, height: 14).allowsHitTesting(false)
                    }
                }
            }
        }
        .background(alignment: .leading) {
            Capsule().fill(LinearGradient(colors: scheme == .dark
                ? [.white.opacity(0.24), .white.opacity(0.12)]
                : [.white, .white.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                .frame(width: width, height: 28)
                .overlay { Capsule().strokeBorder(.white.opacity(0.35)) }
                .shadow(color: .black.opacity(0.09), radius: 2.5, y: 1)
                .scaleEffect(x: tracking ? 1.12 : 1, y: tracking ? 1.07 : 1)
                .offset(x: position * width)
                .animation(reduced || tracking ? nil : .spring(duration: 0.30, bounce: 0.18), value: position)
                .animation(reduced ? nil : .snappy(duration: 0.19), value: tracking)
                .allowsHitTesting(false)
        }
        .fixedSize()
        .contentShape(Capsule())
        .highPriorityGesture(DragGesture(minimumDistance: 4)
            .updating($drag) { event, state, _ in state = event.location.x / width - 0.5 }
            .onEnded { event in
                let i = Int(min(last, max(0, floor(event.location.x / width))))
                if i != index { select(i) }
            })
        .padding(3)
        .background(.primary.opacity(0.065), in: Capsule())
        .glassPlate()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
            select((index + (key.key == .leftArrow ? -1 : 1) + items.count) % items.count)
            return .handled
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
