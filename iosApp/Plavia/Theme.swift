import SwiftUI

// MARK: - Colores y Acentos Oficiales de Plavia (Android v1.14)

enum AccentPreset: String, CaseIterable, Identifiable, Codable {
    case plavia = "Plavia"
    case red = "Rojo"
    case orange = "Naranja"
    case violet = "Violeta"
    case blue = "Azul"
    case green = "Verde"

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .plavia: return Color(red: 1.0, green: 0x4B / 255.0, blue: 0x2E / 255.0) // #FF4B2E (rojo-a-naranja oficial)
        case .red: return Color(red: 0xFA / 255.0, green: 0x2D / 255.0, blue: 0x48 / 255.0) // #FA2D48
        case .orange: return Color(red: 1.0, green: 0x9F / 255.0, blue: 0x0A / 255.0) // #FF9F0A
        case .violet: return Color(red: 0xBF / 255.0, green: 0x5A / 255.0, blue: 0xF2 / 255.0) // #BF5AF2
        case .blue: return Color(red: 0x0A / 255.0, green: 0x84 / 255.0, blue: 1.0) // #0A84FF
        case .green: return Color(red: 0x30 / 255.0, green: 0xD1 / 255.0, blue: 0x58 / 255.0) // #30D158
        }
    }
}

// MARK: - Temas de Plavia

enum AppTheme: String, CaseIterable, Identifiable, Codable {
    case system = "Sistema"
    case light = "Claro"
    case dark = "Predeterminado" // Negro puro (#000000)
    case darkify = "Darkify Color" // Fondo #151515 con disco a color

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark, .darkify: return .dark
        }
    }

    var backgroundColor: Color {
        switch self {
        case .system:
            return Color(.systemBackground)
        case .light:
            return Color.white
        case .dark:
            return Color.black // #000000 puro
        case .darkify:
            return Color(red: 0x15 / 255.0, green: 0x15 / 255.0, blue: 0x15 / 255.0) // #151515
        }
    }

    var cardBackground: Color {
        switch self {
        case .system:
            return Color(.secondarySystemBackground)
        case .light:
            return Color(red: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0)
        case .dark:
            return Color(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x12 / 255.0)
        case .darkify:
            return Color(red: 0x20 / 255.0, green: 0x20 / 255.0, blue: 0x20 / 255.0)
        }
    }
}

// MARK: - ThemeManager

@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    @Published var theme: AppTheme {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: "appTheme")
        }
    }

    @Published var accent: AccentPreset {
        didSet {
            UserDefaults.standard.set(accent.rawValue, forKey: "appAccent")
        }
    }

    private init() {
        let savedTheme = UserDefaults.standard.string(forKey: "appTheme") ?? AppTheme.dark.rawValue
        self.theme = AppTheme(rawValue: savedTheme) ?? .dark

        let savedAccent = UserDefaults.standard.string(forKey: "appAccent") ?? AccentPreset.plavia.rawValue
        self.accent = AccentPreset(rawValue: savedAccent) ?? .plavia
    }

    var currentAccentColor: Color {
        accent.color
    }

    var currentBackgroundColor: Color {
        theme.backgroundColor
    }

    var currentCardBackground: Color {
        theme.cardBackground
    }
}

// MARK: - Liquid Glass Modifier & Styling

struct LiquidGlassModifier: ViewModifier {
    var cornerRadius: CGFloat
    var opacity: Double
    var borderColor: Color
    var borderWidth: CGFloat
    var shadowRadius: CGFloat

    init(
        cornerRadius: CGFloat = 24,
        opacity: Double = 0.72,
        borderColor: Color = Color.white.opacity(0.18),
        borderWidth: CGFloat = 0.5,
        shadowRadius: CGFloat = 14
    ) {
        self.cornerRadius = cornerRadius
        self.opacity = opacity
        self.borderColor = borderColor
        self.borderWidth = borderWidth
        self.shadowRadius = shadowRadius
    }

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial.opacity(opacity))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .shadow(color: Color.black.opacity(0.35), radius: shadowRadius, x: 0, y: 6)
    }
}

struct LiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            )
    }
}

extension View {
    func liquidGlass(
        cornerRadius: CGFloat = 24,
        opacity: Double = 0.72,
        borderColor: Color = Color.white.opacity(0.18),
        borderWidth: CGFloat = 0.5,
        shadowRadius: CGFloat = 14
    ) -> some View {
        self.modifier(LiquidGlassModifier(
            cornerRadius: cornerRadius,
            opacity: opacity,
            borderColor: borderColor,
            borderWidth: borderWidth,
            shadowRadius: shadowRadius
        ))
    }

    func liquidGlassCard(cornerRadius: CGFloat = 16) -> some View {
        self.modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius))
    }

    func plaviaBackground() -> some View {
        self.background(ThemeManager.shared.currentBackgroundColor.ignoresSafeArea())
    }
}
