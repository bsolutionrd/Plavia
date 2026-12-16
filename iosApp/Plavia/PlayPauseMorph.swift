import SwiftUI

// MARK: - PlayerPlayPauseMotion (Android, literales)
// MorphDamping = LowBouncy, MorphStiffness = Low
// DipScale = 0.12, DipStiffness = 2500, DipDamping = 1
// ReturnStiffness = 322, ReturnDamping = 0.68

enum PlayPauseMotionSpec {
    static let dipScale: CGFloat = 0.12
    static let dipStiffness: Double = 2500
    static let dipDamping: Double = 1
    static let returnStiffness: Double = 322
    static let returnDamping: Double = 0.68
    /// Spring.StiffnessLow ≈ 200, DampingRatioLowBouncy ≈ 0.75
    static let morphStiffness: Double = 200
    static let morphDampingRatio: Double = 0.75
}

/// Morph play (△) ↔ pause (❚❚) interpolando puntos del path + pulse 0.12.
struct PlayPauseMorphButton: View {
    let isPlaying: Bool
    let action: () -> Void

    @State private var morph: CGFloat = 0
    @State private var pulse: CGFloat = 1

    var body: some View {
        Button(action: {
            action()
        }) {
            PlayPauseMorphShape(progress: morph)
                .fill(Color.white)
                .frame(width: 74, height: 74)
                .scaleEffect(pulse)
        }
        .buttonStyle(.plain)
        .frame(width: 92, height: 92)
        .onAppear {
            morph = isPlaying ? 1 : 0
            pulse = 1
        }
        .onChange(of: isPlaying) { playing in
            let target: CGFloat = playing ? 1 : 0
            withAnimation(
                .interpolatingSpring(
                    stiffness: PlayPauseMotionSpec.morphStiffness,
                    damping: PlayPauseMotionSpec.morphDampingRatio * 2 * sqrt(PlayPauseMotionSpec.morphStiffness)
                )
            ) {
                morph = target
            }
            // Pulse: baja a 0.12 y vuelve a 1 (Android DipScale / Return).
            withAnimation(
                .interpolatingSpring(
                    stiffness: PlayPauseMotionSpec.dipStiffness,
                    damping: PlayPauseMotionSpec.dipDamping * 2 * sqrt(PlayPauseMotionSpec.dipStiffness)
                )
            ) {
                pulse = PlayPauseMotionSpec.dipScale
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                withAnimation(
                    .interpolatingSpring(
                        stiffness: PlayPauseMotionSpec.returnStiffness,
                        damping: PlayPauseMotionSpec.returnDamping * 2 * sqrt(PlayPauseMotionSpec.returnStiffness)
                    )
                ) {
                    pulse = 1
                }
            }
        }
    }
}

/// Shape con `animatableData` = progress 0…1 (play→pause).
struct PlayPauseMorphShape: Shape {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = max(0, min(1, progress))
        let play = playContour(in: rect)
        let pause = pauseContour(in: rect)
        var path = Path()
        // Dos contornos (mitad izq / der) como Android morphContours.
        for c in 0..<2 {
            let from = play[c]
            let to = pause[c]
            guard from.count == to.count, from.count >= 2 else { continue }
            for i in 0..<from.count {
                let p = CGPoint(
                    x: from[i].x + (to[i].x - from[i].x) * t,
                    y: from[i].y + (to[i].y - from[i].y) * t
                )
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            path.closeSubpath()
        }
        return path
    }

    /// Triángulo play partido en dos mitades (muestra densa para morph).
    private func playContour(in rect: CGRect) -> [[CGPoint]] {
        let inset = rect.insetBy(dx: rect.width * 0.18, dy: rect.height * 0.14)
        let tip = CGPoint(x: inset.maxX, y: inset.midY)
        let top = CGPoint(x: inset.minX, y: inset.minY)
        let bot = CGPoint(x: inset.minX, y: inset.maxY)
        let midCutX = inset.minX + (tip.x - inset.minX) * 0.45
        let samples = 24
        func half(left: Bool) -> [CGPoint] {
            var pts: [CGPoint] = []
            // Cadena exterior: bottom→top (izq) o top→bottom (der).
            if left {
                for i in 0...samples {
                    let u = CGFloat(i) / CGFloat(samples)
                    pts.append(lerp(bot, top, u))
                }
                // Cara del corte
                let cutT = (midCutX - inset.minX) / max(tip.x - inset.minX, 1)
                let yTop = top.y + (tip.y - top.y) * cutT
                let yBot = bot.y + (tip.y - bot.y) * cutT
                pts.append(CGPoint(x: midCutX, y: yTop))
                pts.append(CGPoint(x: midCutX, y: yBot))
            } else {
                for i in 0...samples {
                    let u = CGFloat(i) / CGFloat(samples)
                    pts.append(lerp(top, tip, u))
                }
                for i in 1...samples {
                    let u = CGFloat(i) / CGFloat(samples)
                    pts.append(lerp(tip, bot, u))
                }
                let cutT = (midCutX - inset.minX) / max(tip.x - inset.minX, 1)
                let yTop = top.y + (tip.y - top.y) * cutT
                let yBot = bot.y + (tip.y - bot.y) * cutT
                pts.append(CGPoint(x: midCutX, y: yBot))
                pts.append(CGPoint(x: midCutX, y: yTop))
            }
            return resample(pts, count: 32)
        }
        return [half(left: true), half(left: false)]
    }

    /// Dos barras de pausa (Android FaceTop=7/24, FaceBottom=17/24).
    private func pauseContour(in rect: CGRect) -> [[CGPoint]] {
        let inset = rect.insetBy(dx: rect.width * 0.22, dy: rect.height * 0.18)
        let gap = inset.width * 0.22
        let barW = (inset.width - gap) / 2
        let faceTop = inset.minY + inset.height * (7.0 / 24.0)
        let faceBot = inset.minY + inset.height * (17.0 / 24.0)
        func bar(x: CGFloat) -> [CGPoint] {
            let r = CGRect(x: x, y: inset.minY, width: barW, height: inset.height)
            // Contorno: outer chain + cara interior
            let pts = [
                CGPoint(x: r.minX, y: r.maxY),
                CGPoint(x: r.minX, y: r.minY),
                CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: faceTop),
                CGPoint(x: r.maxX, y: faceBot),
                CGPoint(x: r.maxX, y: r.maxY),
            ]
            return resample(pts, count: 32)
        }
        return [bar(x: inset.minX), bar(x: inset.minX + barW + gap)]
    }

    private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private func resample(_ pts: [CGPoint], count: Int) -> [CGPoint] {
        guard pts.count >= 2, count > 1 else { return pts }
        var lengths: [CGFloat] = [0]
        for i in 1..<pts.count {
            let d = hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
            lengths.append(lengths[i - 1] + d)
        }
        let total = lengths.last ?? 1
        var out: [CGPoint] = []
        var seg = 1
        for j in 0..<count {
            let d = total * CGFloat(j) / CGFloat(count - 1)
            while seg < lengths.count - 1 && lengths[seg] < d { seg += 1 }
            let span = lengths[seg] - lengths[seg - 1]
            let u = span > 0 ? (d - lengths[seg - 1]) / span : 0
            out.append(lerp(pts[seg - 1], pts[seg], u))
        }
        return out
    }
}
