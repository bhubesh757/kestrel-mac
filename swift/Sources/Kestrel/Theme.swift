import AppKit
import SwiftUI

/// Kestrel's look: a warm orange-to-pink accent, glass cards and a few small animated pieces
/// shared by the chat window, the floating panel, the listening bar and the menu bar popover.
enum KTheme {
    static let orange = Color(red: 1.0, green: 0.55, blue: 0.18)
    static let pink = Color(red: 0.96, green: 0.27, blue: 0.52)
    static let violet = Color(red: 0.55, green: 0.36, blue: 0.96)

    static let accent = LinearGradient(colors: [orange, pink], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let accentWide = LinearGradient(colors: [orange, pink, violet], startPoint: .leading, endPoint: .trailing)

    static let radiusSmall: CGFloat = 8
    static let radius: CGFloat = 14
    static let radiusLarge: CGFloat = 20

    static let spacing: CGFloat = 12
}

// MARK: - Glass card

struct GlassCard: ViewModifier {
    var radius: CGFloat = KTheme.radius
    var material: Material = .regularMaterial
    var shadow = true

    func body(content: Content) -> some View {
        content
            .background(material, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.04)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(shadow ? 0.12 : 0), radius: shadow ? 10 : 0, y: shadow ? 4 : 0)
    }
}

extension View {
    func glassCard(radius: CGFloat = KTheme.radius, material: Material = .regularMaterial, shadow: Bool = true) -> some View {
        modifier(GlassCard(radius: radius, material: material, shadow: shadow))
    }
}

// MARK: - Avatar

/// The bird in a gradient circle.
struct KestrelAvatar: View {
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            Circle().fill(KTheme.accent)
            Image(systemName: "bird.fill")
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: KTheme.pink.opacity(0.35), radius: size * 0.18, y: size * 0.06)
        .accessibilityHidden(true)
    }
}

// MARK: - Small pieces

/// A rounded "chip" for labels like the model name or mode.
struct Chip: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: 9, weight: .bold)) }
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.12)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.18), lineWidth: 0.5))
    }
}

/// Three bouncing dots, as in a typing indicator.
struct ThinkingDots: View {
    var color: Color = .secondary
    var size: CGFloat = 6

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: size * 0.6) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = sin(t * 5 - Double(i) * 0.7)
                    Circle()
                        .fill(color)
                        .frame(width: size, height: size)
                        .opacity(0.45 + 0.55 * max(0, phase))
                        .offset(y: -CGFloat(max(0, phase)) * size * 0.5)
                }
            }
        }
        .frame(height: size * 2)
        .accessibilityLabel("Working")
    }
}

/// A thin bar with a gradient highlight sweeping across it: indeterminate progress.
struct ShimmerBar: View {
    var height: CGFloat = 3
    var active = true

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                if active {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        let p = CGFloat(t.truncatingRemainder(dividingBy: 1.6) / 1.6)
                        Capsule()
                            .fill(LinearGradient(colors: [KTheme.orange.opacity(0), KTheme.orange, KTheme.pink, KTheme.pink.opacity(0)],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: w * 0.45)
                            .offset(x: -w * 0.45 + p * (w * 1.45))
                    }
                } else {
                    Capsule().fill(Color.orange.opacity(0.6))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Audio-style bars. `level` is 0...1 (louder = taller); bars move gently even when quiet if `active`.
struct WaveformBars: View {
    var level: Float
    var active: Bool
    var bars = 7
    var color: Color = .white
    var maxHeight: CGFloat = 18

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let loud = CGFloat(min(1, max(0, level * 8)))
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<bars, id: \.self) { i in
                    let wave = (sin(t * 7 + Double(i) * 1.1) + 1) / 2
                    let base: CGFloat = active ? 0.18 : 0.1
                    let h = maxHeight * min(1, base + (0.25 + loud) * CGFloat(wave) * (active ? 0.9 : 0))
                    Capsule()
                        .fill(color)
                        .frame(width: 3, height: max(3, h))
                }
            }
            .frame(height: maxHeight)
            .animation(.easeOut(duration: 0.12), value: loud)
        }
        .accessibilityHidden(true)
    }
}

/// A ring that pulses outwards, behind a mic button while listening.
struct PulseRing: View {
    var color: Color = .red
    @State private var animate = false

    var body: some View {
        Circle()
            .stroke(color.opacity(0.7), lineWidth: 2)
            .scaleEffect(animate ? 1.6 : 1)
            .opacity(animate ? 0 : 1)
            .onAppear {
                withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { animate = true }
            }
            .allowsHitTesting(false)
    }
}

/// A plain circular icon button that lights up on hover.
struct CircleIconButtonStyle: ButtonStyle {
    var size: CGFloat = 30
    var tint: Color = .primary
    /// Gradient-filled with a white icon (the send button).
    var filled = false
    /// A solid or tinted circle behind the icon, e.g. red for Stop.
    var fill: Color?

    func makeBody(configuration: Configuration) -> some View {
        HoverCircle(configuration: configuration, size: size, tint: tint, filled: filled, fill: fill)
    }

    private struct HoverCircle: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let tint: Color
        let filled: Bool
        let fill: Color?
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(filled ? Color.white : tint)
                .frame(width: size, height: size)
                .background(Circle().fill(background))
                .brightness(hovering && (filled || fill != nil) ? 0.06 : 0)
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
        }

        private var background: AnyShapeStyle {
            if filled { return AnyShapeStyle(KTheme.accent) }
            if let fill { return AnyShapeStyle(fill) }
            return AnyShapeStyle(Color.primary.opacity(hovering ? 0.1 : 0))
        }
    }
}

/// A capsule button for the floating panel and popover.
struct PillButtonStyle: ButtonStyle {
    var tint: Color = .primary
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(prominent ? Color.white : tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(prominent ? tint : tint.opacity(0.14)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(prominent ? 0.2 : 0.08), lineWidth: 0.5))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// A soft orange/pink glow behind the chat, very faint so text stays readable.
struct AmbientBackground: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [KTheme.orange.opacity(0.10), .clear], center: .topLeading, startRadius: 10, endRadius: 520)
            RadialGradient(colors: [KTheme.pink.opacity(0.08), .clear], center: .bottomTrailing, startRadius: 10, endRadius: 560)
        }
        .ignoresSafeArea()
    }
}
