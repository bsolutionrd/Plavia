import SwiftUI

/// Qué hay detrás de la portada del reproductor. Mismos casos que Android
/// `PlayerTheme`: malla, manchas clásicas, o el desenfoque a pantalla completa.
enum PlayerTheme: String, CaseIterable, Identifiable {
    case `default` = "DEFAULT"
    case legacy = "LEGACY"
    case simple = "SIMPLE"

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .default: return "player_theme_default"
        case .legacy: return "player_theme_legacy"
        case .simple: return "player_theme_simple"
        }
    }
}

/// Fondos Default y Legacy. Simple sigue siendo `fullArtworkBlurBackdrop`
/// dentro de `PlayerView`, sin cambiar ese desenfoque.
struct PlayerThemeBackdrop: View {
    enum Style { case mesh, legacy }
    var style: Style
    let song: Song?
    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x12 / 255.0)
                if style == .mesh {
                    mesh(size: geo.size)
                } else {
                    legacy(size: geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .allowsHitTesting(false)
    }

    /// Colores de la portada colgando del borde inferior (malla aproximada).
    private func mesh(size: CGSize) -> some View {
        let accent = theme.currentAccentColor
        return ZStack {
            if let song {
                PlayerArtworkView(song: song)
                    .frame(width: size.width * 1.35, height: size.height * 0.72)
                    .blur(radius: 48)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black.opacity(0.35), location: 0.28),
                                .init(color: .black, location: 0.62),
                                .init(color: .black, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: size.width, height: size.height, alignment: .bottom)
            }
            Circle()
                .fill(accent.opacity(0.55))
                .frame(width: size.width * 0.72, height: size.width * 0.72)
                .blur(radius: 70)
                .offset(x: -size.width * 0.22, y: size.height * 0.28)
            Circle()
                .fill(Color(red: 0.95, green: 0.45, blue: 0.20).opacity(0.40))
                .frame(width: size.width * 0.55, height: size.width * 0.55)
                .blur(radius: 64)
                .offset(x: size.width * 0.28, y: size.height * 0.18)
            Circle()
                .fill(Color(red: 0.25, green: 0.35, blue: 0.85).opacity(0.28))
                .frame(width: size.width * 0.48, height: size.width * 0.48)
                .blur(radius: 56)
                .offset(y: size.height * 0.36)
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.55), location: 0),
                    .init(color: Color.black.opacity(0.15), location: 0.42),
                    .init(color: Color.black.opacity(0.28), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Cuatro manchas, el fondo de v1.5. Deriva lenta y no recibe toques.
    private func legacy(size: CGSize) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: false)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                blob(Color(red: 0.85, green: 0.28, blue: 0.18), size: size, phase: t, index: 0)
                blob(Color(red: 0.20, green: 0.35, blue: 0.82), size: size, phase: t + 1.7, index: 1)
                blob(theme.currentAccentColor, size: size, phase: t + 3.1, index: 2)
                blob(Color(red: 0.55, green: 0.22, blue: 0.72), size: size, phase: t + 4.4, index: 3)
            }
        }
    }

    private func blob(_ color: Color, size: CGSize, phase: TimeInterval, index: Int) -> some View {
        let angle = phase * 0.35 + Double(index)
        let dx = CGFloat(cos(angle)) * size.width * 0.16
        let dy = CGFloat(sin(angle * 0.8)) * size.height * 0.12
        let anchors: [CGPoint] = [
            CGPoint(x: 0.22, y: 0.30),
            CGPoint(x: 0.78, y: 0.24),
            CGPoint(x: 0.30, y: 0.72),
            CGPoint(x: 0.74, y: 0.68)
        ]
        let anchor = anchors[index % anchors.count]
        return Circle()
            .fill(color.opacity(0.55))
            .frame(width: size.width * 0.62, height: size.width * 0.62)
            .blur(radius: 64)
            .position(x: size.width * anchor.x + dx, y: size.height * anchor.y + dy)
    }
}
