import SwiftUI
import AppKit

struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
    var emphasized: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .active
        view.material = material
        view.blendingMode = blendingMode
        view.isEmphasized = emphasized
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.isEmphasized = emphasized
    }
}

struct LiquidGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat
    var material: NSVisualEffectView.Material
    var tint: Color = .white.opacity(0.18)
    var stroke: Color = .white.opacity(0.55)

    func body(content: Content) -> some View {
        content
            .background(cardBackground)
    }

    /// Flattened ZStack (inspired by macOS11+ branch) — easier for SwiftUI to type-check than nested `.background { }`.
    private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            VisualEffectBlur(material: material, blendingMode: .withinWindow)
                .clipShape(shape)
            shape.fill(
                LinearGradient(
                    colors: [
                        colorScheme == .dark ? tint.opacity(0.42) : tint.opacity(0.9),
                        colorScheme == .dark ? tint.opacity(0.14) : tint.opacity(0.35)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            shape.strokeBorder(stroke, lineWidth: 1)
        }
        .clipShape(shape)
        .shadow(color: Color.black.opacity(0.08), radius: 12, x: 0, y: 8)
    }
}

private struct PointingHandCursorModifier: ViewModifier {
    let active: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                isHovering = hovering
                (hovering && active ? NSCursor.pointingHand : NSCursor.arrow).set()
            }
            .onChange(of: active) { _, newValue in
                guard isHovering else { return }
                (newValue ? NSCursor.pointingHand : NSCursor.arrow).set()
            }
            .onDisappear {
                if isHovering { NSCursor.arrow.set() }
            }
    }
}

extension View {
    func liquidGlassCard(
        cornerRadius: CGFloat = 18,
        material: NSVisualEffectView.Material = .underWindowBackground,
        tint: Color = .white.opacity(0.16),
        stroke: Color = .white.opacity(0.52)
    ) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius, material: material, tint: tint, stroke: stroke))
    }

    func winMenuPanel() -> some View {
        modifier(ThemeMenuPanelModifier())
    }

    func pointingHandCursor(_ active: Bool = true) -> some View {
        modifier(PointingHandCursorModifier(active: active))
    }

    func interactiveHitTarget(_ active: Bool = true) -> some View {
        contentShape(Rectangle())
            .pointingHandCursor(active)
    }

    // MARK: - Edge dividers (from macOS11+ branch: avoid repeating overlay+Rectangle boilerplate)

    func trailingDivider(_ color: Color, width: CGFloat = 1) -> some View {
        overlay(alignment: .trailing) {
            Rectangle().fill(color).frame(width: width)
        }
    }

    func bottomDivider(_ color: Color, height: CGFloat = 1) -> some View {
        overlay(alignment: .bottom) {
            Rectangle().fill(color).frame(height: height)
        }
    }

    func topDivider(_ color: Color, height: CGFloat = 1) -> some View {
        overlay(alignment: .top) {
            Rectangle().fill(color).frame(height: height)
        }
    }
}

private struct ThemeMenuPanelModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        content
            .background(menuBackground)
            .overlay(
                Rectangle()
                    .strokeBorder(AppTheme.menuPanelStroke(colorScheme), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 4)
    }

    private var menuBackground: some View {
        ZStack {
            VisualEffectBlur(material: .menu, blendingMode: .withinWindow)
            AppTheme.menuPanelOverlay(colorScheme)
        }
    }
}
