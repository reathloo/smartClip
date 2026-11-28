import AppKit
import SwiftUI

enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case light
    case midnight
    case forest

    var id: String { rawValue }
    var label: String {
        switch self {
        case .light: L10n.text("Light")
        case .midnight: L10n.text("Midnight")
        case .forest: L10n.text("Forest")
        }
    }
    var symbol: String {
        switch self {
        case .light: "sun.max.fill"
        case .midnight: "moon.stars.fill"
        case .forest: "leaf.fill"
        }
    }
    var colorScheme: ColorScheme { self == .light ? .light : .dark }
    var accentNSColor: NSColor {
        switch self {
        case .light: NSColor(srgbRed: 0.14, green: 0.48, blue: 0.44, alpha: 1)
        case .midnight: NSColor(srgbRed: 0.63, green: 0.67, blue: 1, alpha: 1)
        case .forest: NSColor(srgbRed: 0.45, green: 0.80, blue: 0.73, alpha: 1)
        }
    }
    var windowNSColor: NSColor {
        switch self {
        case .light: NSColor(srgbRed: 0.95, green: 0.96, blue: 0.96, alpha: 1)
        case .midnight: NSColor(srgbRed: 0.08, green: 0.09, blue: 0.10, alpha: 1)
        case .forest: NSColor(srgbRed: 0.10, green: 0.12, blue: 0.11, alpha: 1)
        }
    }
}

struct ClipPalette: Equatable {
    let accent: Color
    let accentFill: Color
    let canvas: Color
    let surface: Color
    let sidebar: Color
    let brandTop: Color
    let brandBottom: Color

    var line: Color { Color.primary.opacity(0.075) }
    var subtleFill: Color { Color.primary.opacity(0.045) }
    var selection: Color { accent.opacity(0.12) }
}

enum ClipTheme {
    static func palette(for mode: AppearanceMode) -> ClipPalette {
        switch mode {
        case .light:
            ClipPalette(accent: hex(0x237B70), accentFill: hex(0x237B70),
                        canvas: hex(0xF3F5F4), surface: .white, sidebar: hex(0xE9EDEB),
                        brandTop: hex(0x2B8C7D), brandBottom: hex(0x1A6359))
        case .midnight:
            ClipPalette(accent: hex(0xA1AAFF), accentFill: hex(0x5968D9),
                        canvas: hex(0x15161A), surface: hex(0x202228), sidebar: hex(0x111216),
                        brandTop: hex(0x7480EE), brandBottom: hex(0x4D59BA))
        case .forest:
            ClipPalette(accent: hex(0x72CDBB), accentFill: hex(0x397F71),
                        canvas: hex(0x1B1F1E), surface: hex(0x262B29), sidebar: hex(0x171B1A),
                        brandTop: hex(0x2B8C7D), brandBottom: hex(0x1A6359))
        }
    }

    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255)
    }
}

struct SmartClipVisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let opacity: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .active
        view.material = material
        view.blendingMode = blendingMode
        view.alphaValue = opacity
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.state = .active
        view.material = material
        view.blendingMode = blendingMode
        view.alphaValue = opacity
    }
}

struct SmartClipWindowBackground: View {
    let enabled: Bool
    let mode: AppearanceMode
    let palette: ClipPalette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if enabled && !reduceTransparency {
            ZStack {
                SmartClipVisualEffect(
                    material: mode == .light ? .underWindowBackground : .hudWindow,
                    blendingMode: .behindWindow,
                    opacity: mode == .light ? 0.96 : 0.92
                )
                Rectangle().fill(mode == .light
                                 ? palette.canvas.opacity(0.015)
                                 : Color.black.opacity(0.10))
                LinearGradient(
                    colors: [Color.white.opacity(mode == .light ? 0.035 : 0.018), .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        } else {
            palette.canvas
        }
    }
}

/// Full-size content background for views that inherit SmartClip's appearance
/// and translucency through the SwiftUI environment, such as entry previews.
struct SmartClipCanvasBackground: View {
    @Environment(\.clipPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.smartClipTranslucent) private var translucent

    var body: some View {
        if translucent && !reduceTransparency {
            ZStack {
                SmartClipVisualEffect(
                    material: colorScheme == .light ? .underWindowBackground : .hudWindow,
                    blendingMode: .behindWindow,
                    opacity: colorScheme == .light ? 0.96 : 0.92
                )
                Rectangle().fill(colorScheme == .light
                                 ? palette.canvas.opacity(0.015)
                                 : Color.black.opacity(0.10))
                LinearGradient(
                    colors: [Color.white.opacity(colorScheme == .light ? 0.035 : 0.018), .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        } else {
            palette.canvas
        }
    }
}

struct SmartClipGlassSurfaceBackground: View {
    @Environment(\.clipPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.smartClipTranslucent) private var translucent

    var body: some View {
        if translucent && !reduceTransparency {
            ZStack {
                Rectangle().fill(colorScheme == .light
                                 ? Color.white.opacity(0.27)
                                 : Color.black.opacity(0.34))
                Rectangle().fill(palette.surface.opacity(colorScheme == .light ? 0.025 : 0.035))
                LinearGradient(
                    colors: [Color.white.opacity(colorScheme == .light ? 0.055 : 0.022), .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        } else {
            palette.surface
        }
    }
}

struct SmartClipChromeBackground: View {
    @Environment(\.clipPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.smartClipTranslucent) private var translucent

    var body: some View {
        if reduceTransparency {
            palette.surface
        } else if translucent {
            Rectangle().fill(colorScheme == .light
                             ? Color.white.opacity(0.10)
                             : Color.black.opacity(0.14))
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }
}

private struct ClipPaletteKey: EnvironmentKey {
    static let defaultValue = ClipTheme.palette(for: .light)
}

private struct SmartClipTranslucentKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var clipPalette: ClipPalette {
        get { self[ClipPaletteKey.self] }
        set { self[ClipPaletteKey.self] = newValue }
    }

    var smartClipTranslucent: Bool {
        get { self[SmartClipTranslucentKey.self] }
        set { self[SmartClipTranslucentKey.self] = newValue }
    }
}

extension ClipKind {
    func color(in palette: ClipPalette) -> Color {
        switch self {
        case .text: .secondary
        case .code: .indigo
        case .url: palette.accent
        case .email: .orange
        case .image: .purple
        case .files: .blue
        }
    }
}

struct BrandMark: View {
    @Environment(\.clipPalette) private var theme
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: "paperclip")
            .font(.system(size: size * 0.49, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [theme.brandTop, theme.brandBottom],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
            )
            .shadow(color: theme.accent.opacity(0.18), radius: 7, y: 3)
            .accessibilityHidden(true)
    }
}

struct IconControlStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        IconControlStyleBody(configuration: configuration, reduceMotion: reduceMotion)
    }
}

private struct IconControlStyleBody: View {
    @Environment(\.clipPalette) private var theme
    let configuration: ButtonStyleConfiguration
    let reduceMotion: Bool
    @State private var hovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hovered ? Color.primary : Color.secondary)
            .frame(width: 30, height: 30)
            .background(configuration.isPressed ? Color.primary.opacity(0.12)
                        : hovered ? theme.accent.opacity(0.10) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 1),
                       value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { hovered = $0 }
    }
}

struct ResponsiveButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var showsHoverBackground = true
    var cornerRadius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        ResponsiveButtonStyleBody(configuration: configuration,
                                  reduceMotion: reduceMotion,
                                  showsHoverBackground: showsHoverBackground,
                                  cornerRadius: cornerRadius)
    }
}

private struct ResponsiveButtonStyleBody: View {
    @Environment(\.clipPalette) private var theme
    let configuration: ButtonStyleConfiguration
    let reduceMotion: Bool
    let showsHoverBackground: Bool
    let cornerRadius: CGFloat
    @State private var hovered = false

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .background(showsHoverBackground && hovered ? theme.accent.opacity(0.075) : .clear,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 1),
                       value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { hovered = $0 }
    }
}

struct AppearancePicker: View {
    let mode: AppearanceMode
    let onSelect: (AppearanceMode) -> Void

    var body: some View {
        Menu {
            ForEach(AppearanceMode.allCases) { candidate in
                Button { onSelect(candidate) } label: {
                    Label(candidate.label, systemImage: candidate == mode ? "checkmark" : candidate.symbol)
                }
            }
        } label: {
            Image(systemName: mode.symbol).symbolRenderingMode(.hierarchical)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(IconControlStyle())
        .help(L10n.text("Appearance: %@", mode.label))
        .accessibilityLabel(L10n.text("Choose appearance. Current theme: %@", mode.label))
    }
}

struct KeyboardHint: View {
    @Environment(\.clipPalette) private var theme
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(theme.subtleFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(theme.line))
    }
}

struct SourceAppIcon: View {
    let bundleID: String?
    var size: CGFloat = 14

    var body: some View {
        if let bundleID, let icon = SourceAppIconCache.icon(for: bundleID) {
            Image(nsImage: icon)
                .resizable().frame(width: size, height: size).accessibilityHidden(true)
        } else {
            Image(systemName: "app.dashed").font(.system(size: size)).foregroundStyle(.tertiary)
                .frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

@MainActor
private enum SourceAppIconCache {
    private static let images = NSCache<NSString, NSImage>()

    static func icon(for bundleID: String) -> NSImage? {
        let key = bundleID as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        images.setObject(image, forKey: key)
        return image
    }
}
