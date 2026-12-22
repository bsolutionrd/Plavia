import UIKit

/// Qué significó el toque. El ritmo vive aquí, igual que `Haptic` en Android.
enum PlaviaHaptic {
    case tick
    case tap
    case select
    case toggleOn
    case toggleOff
    case skipNext
    case skipPrevious
    case resume
    case pause
    case expand
}

/// Patrones cortos con `UIImpactFeedbackGenerator`. Respeta `haptics_enabled`
/// (por defecto activado).
enum PlaviaHaptics {
    private struct Beat {
        var style: UIImpactFeedbackGenerator.FeedbackStyle
        var intensity: CGFloat
        var gapMs: UInt64
    }

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: "haptics_enabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "haptics_enabled")
    }

    private static let generators: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = {
        let styles: [UIImpactFeedbackGenerator.FeedbackStyle] = [.light, .medium, .soft, .rigid]
        return Dictionary(uniqueKeysWithValues: styles.map { style in
            (style, UIImpactFeedbackGenerator(style: style))
        })
    }()

    static func play(_ haptic: PlaviaHaptic) {
        guard isEnabled else { return }
        let beats = rhythm(haptic)
        Task { @MainActor in
            for beat in beats {
                if beat.gapMs > 0 {
                    try? await Task.sleep(nanoseconds: beat.gapMs * 1_000_000)
                }
                let generator = generators[beat.style]
                generator?.prepare()
                generator?.impactOccurred(intensity: beat.intensity)
            }
        }
    }

    /// Mismos huecos que `rhythmOf` en Haptics.android.kt, con los tres
    /// impactos cortos de UIKit en lugar de primitivas del vibrador.
    private static func rhythm(_ haptic: PlaviaHaptic) -> [Beat] {
        switch haptic {
        case .tick:
            return [Beat(style: .light, intensity: 0.35, gapMs: 0)]
        case .tap:
            return [Beat(style: .medium, intensity: 0.5, gapMs: 0)]
        case .select:
            return [
                Beat(style: .light, intensity: 0.4, gapMs: 0),
                Beat(style: .rigid, intensity: 0.75, gapMs: 18)
            ]
        case .toggleOn:
            return [
                Beat(style: .light, intensity: 0.4, gapMs: 0),
                Beat(style: .rigid, intensity: 0.9, gapMs: 14)
            ]
        case .toggleOff:
            return [
                Beat(style: .rigid, intensity: 0.75, gapMs: 0),
                Beat(style: .light, intensity: 0.3, gapMs: 14)
            ]
        case .skipNext:
            return [
                Beat(style: .light, intensity: 0.4, gapMs: 0),
                Beat(style: .light, intensity: 0.55, gapMs: 16),
                Beat(style: .medium, intensity: 0.7, gapMs: 16)
            ]
        case .skipPrevious:
            return [
                Beat(style: .medium, intensity: 0.7, gapMs: 0),
                Beat(style: .light, intensity: 0.55, gapMs: 16),
                Beat(style: .light, intensity: 0.4, gapMs: 16)
            ]
        case .resume:
            return [
                Beat(style: .soft, intensity: 0.5, gapMs: 0),
                Beat(style: .rigid, intensity: 0.85, gapMs: 22)
            ]
        case .pause:
            return [
                Beat(style: .rigid, intensity: 0.85, gapMs: 0),
                Beat(style: .soft, intensity: 0.4, gapMs: 22)
            ]
        case .expand:
            return [
                Beat(style: .light, intensity: 0.3, gapMs: 0),
                Beat(style: .light, intensity: 0.45, gapMs: 12),
                Beat(style: .medium, intensity: 0.6, gapMs: 12)
            ]
        }
    }
}
