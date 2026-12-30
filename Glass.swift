import SwiftUI

extension Color {
    init(_ rgb: Int) {
        self.init(
            .sRGB, red: Double(rgb >> 16 & 255) / 255,
            green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255, opacity: 1)
    }
    static let pearl = Color(0xe3faff)
    static let spray = Color(0x7ff7e8)
    static let amber = Color(0xffce80)
    static let faint = Color.white.opacity(0.69)
}

extension Page {
    var tint: Color {
        switch self {
        case .monitor: Color(0x54eaff)
        case .review: .amber
        case .activity: Color(0x79baff)
        case .agents: .spray
        case .chat: Color(0x7adfff)
        }
    }
}

struct Sea: View {
    let page: Page
    @Environment(\.accessibilityReduceTransparency) private var solid
    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let home = page == .monitor
            ZStack {
                LinearGradient(
                    colors: [Color(0x02283d), Color(0x041736), Color(0x020c24)], startPoint: .topLeading,
                    endPoint: .bottomTrailing)
                RadialGradient(
                    colors: [Color(0x018ab1).opacity(home ? 0.86 : 0.4), .clear],
                    center: UnitPoint(x: -0.05, y: 0.63), startRadius: 0, endRadius: w * 0.6)
                RadialGradient(
                    colors: [Color(0x143fc1).opacity(home ? 0.88 : 0.47), .clear],
                    center: UnitPoint(x: 0.86, y: 0.21), startRadius: 0, endRadius: w * 0.66)
                RadialGradient(
                    colors: [Color(0x0081b7).opacity(home ? 0.94 : 0.48), .clear],
                    center: UnitPoint(x: 0.49, y: -0.08), startRadius: 0, endRadius: w * 0.56)
                RadialGradient(
                    colors: [page.tint.opacity(home ? 0.5 : 0.16), .clear],
                    center: UnitPoint(x: 0.58, y: 0.29), startRadius: 0, endRadius: h * 0.55)
                RadialGradient(
                    colors: [Color(0x0085e3).opacity(home ? 0.39 : 0.1), .clear],
                    center: UnitPoint(x: 0.61, y: 1.19), startRadius: 0, endRadius: w * 0.43)
                if !home || solid { Color(0x021124).opacity(solid ? 0.54 : 0.26) }
            }
        }.accessibilityHidden(true)
    }
}

struct GlassSurface: ViewModifier {
    let radius: CGFloat
    var strength: Double
    @Environment(\.accessibilityReduceTransparency) private var solid
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(solid ? Color(0x183a58) : Color.white.opacity(strength))
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.24), .white.opacity(0.055), .white.opacity(0.10)],
                            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75))
        }
    }
}
extension View {
    func sheen(_ radius: CGFloat = 18, opacity: Double = 0.07) -> some View {
        modifier(GlassSurface(radius: radius, strength: opacity))
    }
}

struct Press: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduce && configuration.isPressed ? 0.96 : 1)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.78 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

struct RoundButton: View {
    let glyph: String, title: String
    var size: CGFloat = 34
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: glyph).font(.system(size: size * 0.41, weight: .semibold))
                .frame(width: size, height: size)
                .background(.white.opacity(hovering ? 0.2 : 0.09), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
        }.buttonStyle(Press()).help(title).accessibilityLabel(title)
            .onHover { hovering = $0 }
    }
}

struct Primary: View {
    let text: String
    var glyph: String = "chevron.right"
    var large = false
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: large ? 12 : 7) {
                Text(text).font(.system(size: large ? 16 : 13, weight: .semibold))
                if !glyph.isEmpty { Image(systemName: glyph).font(.system(size: large ? 13 : 11, weight: .bold)) }
            }
            .foregroundStyle(.white).shadow(color: Color(0x031644).opacity(0.45), radius: 2, y: 1)
            .padding(.horizontal, large ? 29 : 17).frame(height: large ? 51 : 36)
            .background {
                Capsule().fill(
                    LinearGradient(
                        colors: [Color(0x20bfff), Color(0x0874ee), Color(0x0752cb)], startPoint: .top,
                        endPoint: .bottom)
                )
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.95), .white.opacity(0.27), Color(0x73efff).opacity(0.86)],
                            startPoint: .top, endPoint: .bottom), lineWidth: 1.1)
                )
                .overlay(
                    Capsule().fill(
                        RadialGradient(
                            colors: [Color.cyan.opacity(0.52), .clear], center: .bottom, startRadius: 0,
                            endRadius: large ? 36 : 24)
                    ).scaleEffect(x: 1.6, y: 1).clipShape(Capsule())
                )
                .shadow(color: .black.opacity(0.2), radius: 5, y: 4)
                .shadow(color: Color(0x2fbaff).opacity(hovering ? 0.68 : 0.30), radius: large ? 22 : 11, y: 2)
            }.brightness(hovering ? 0.05 : 0)
        }.buttonStyle(Press()).onHover { hovering = $0 }
    }
}

struct Lens: View {
    let size: CGFloat
    var active = false
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var float = false
    static let art = NSImage(contentsOf: Bundle.main.url(forResource: "Lens", withExtension: "png")!)!
    var body: some View {
        ZStack {
            if active {
                Ellipse().fill(Color(0x43fff6).opacity(0.4)).blur(radius: size * 0.14)
                    .frame(width: size * 1.15, height: size * 0.7).offset(y: -size * 0.05)
                Ellipse().fill(Color(0x09173d).opacity(0.85)).blur(radius: size * 0.032)
                    .frame(width: size * 0.83, height: size * 0.058).offset(y: size * 0.48)
                Ellipse().fill(Color(0x47f6ff).opacity(0.64)).blur(radius: size * 0.019)
                    .frame(width: size * 0.48, height: size * 0.029).offset(x: size * 0.04, y: size * 0.477)
            }
            Image(nsImage: Self.art).resizable().interpolation(.high).frame(width: size, height: size)
                .shadow(color: Color(0x000d40).opacity(0.40), radius: size * 0.055, y: size * 0.06)
                .offset(y: active && !reduce && float ? -5 : 0)
                .animation(
                    reduce || !active ? nil : .easeInOut(duration: 3.2).repeatForever(autoreverses: true),
                    value: float)
        }.frame(width: size, height: size).accessibilityHidden(true)
            .onAppear { float = active && !reduce }
    }
}

struct Bead: View {
    let page: Page
    let selected: Bool
    var size: CGFloat = 34
    var body: some View {
        ZStack {
            if page == .monitor {
                Lens(size: size + 2)
            } else {
                let gradient = LinearGradient(
                    colors: [page.tint, .white.opacity(0.16), page.tint.opacity(0.42)], startPoint: .topLeading,
                    endPoint: .bottomTrailing)
                Circle().fill(gradient)
                    .overlay(Circle().strokeBorder(.white.opacity(0.43), lineWidth: 0.75))
                    .shadow(color: Color.black.opacity(0.22), radius: 3, y: 3)
                Image(systemName: page.icon).font(.system(size: size * 0.49, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(colors: [.white, .white, page.tint], startPoint: .top, endPoint: .bottom)
                    )
                    .shadow(color: Color.black.opacity(0.34), radius: 0.9, y: 1.4)
            }
        }.frame(width: size, height: size)
            .saturation(selected ? 1.1 : 0.64)
            .shadow(color: page.tint.opacity(selected ? 0.38 : 0), radius: 7)
            .accessibilityHidden(true)
    }
}
