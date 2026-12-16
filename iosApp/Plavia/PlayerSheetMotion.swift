import SwiftUI
import Combine

// MARK: - Fórmulas Android (literales)
//
// PlayerDock.openFraction():
//   openFraction = (1 - sheetOffset / sheetTravel).coerceIn(0, 1)
//   → progress `p` aquí.
//
// PlayerSheetMotion.slide / held:
//   held = píxeles bajo “fully open”; spring stiffness=195, DampingRatioNoBouncy=1
//   panelTopY(screen) = held = (1 - p) * sheetTravel
//   sheetTravel = altura del sheet (= ventana)
//
// NowPlayingScreen:
//   dockFade = ((p - 0.15) / 0.85).coerceIn(0, 1)   // DOCK_FADE_LEAD = 0.15
//   dockFadeFloor = 1/255
//   sleeveCorner = lerp(miniArtCorner /*8.dp*/, openCorner, p)
//   artwork rect = lerp(miniArtOnScreen, openArtRect, p)  // towardsDock
//   mini cover alpha = 0 mientras openFraction() > 0
//
// MainActivity:
//   scrim alpha = 0.32 * openFraction
//   fling = 400.dp/s; sin flick → mitad del viaje

/// Clon de Android `PlayerSheetMotion` + `PlayerDock.openFraction`.
@MainActor
final class PlayerSheetController: ObservableObject {
    /// Android `openFraction`: 0 = mini/cerrado, 1 = fully open.
    @Published var progress: CGFloat = 0
    @Published var isPresented: Bool = false
    @Published private(set) var isDragging = false

    /// Último frame global del dock mini (PreferenceKey).
    @Published var miniDockFrame: CGRect = .null
    @Published var miniArtFrame: CGRect = .null

    static let slideStiffness: Double = 195
    static var slideDamping: Double { 2 * sqrt(slideStiffness) }
    static let flingVelocity: CGFloat = 400
    static let dockFadeLead: CGFloat = 0.15
    static let dockFadeFloor: CGFloat = 1.0 / 255.0
    static let scrimAlpha: CGFloat = 0.32
    /// Android MiniPlayer ART_CORNER = 8.dp; dock iOS glass = 18.
    static let miniDockCorner: CGFloat = 18
    static let miniArtCorner: CGFloat = 8
    /// Android full-bleed open corner → 0.
    static let openCorner: CGFloat = 0
    /// Android PLAYER_GUTTER = 30.dp
    static let playerGutter: CGFloat = 30
    /// Android ART_BOX_TOP_PAD = 8.dp + grabber/header strip.
    static let artBoxTopPad: CGFloat = 8
    /// Android HEADER_HEIGHT = 60.dp (grabber + “Playing from…”).
    static let headerChromeHeight: CGFloat = 60
    /// Android HERO_FADE_FRACTION = 0.42 (borde inferior de la portada a sangre).
    static let heroFadeFraction: CGFloat = 0.42

    private var pullStartProgress: CGFloat = 0
    private var pullStartDate = Date()

    /// Android: `((dockT() - DOCK_FADE_LEAD) / (1 - DOCK_FADE_LEAD)).coerceIn(0f, 1f)`
    var dockFade: CGFloat {
        let t = progress
        let f = ((t - Self.dockFadeLead) / (1 - Self.dockFadeLead)).clamped(to: 0...1)
        return max(f, t > 0 ? Self.dockFadeFloor : 0)
    }

    // MARK: Geometría del panel (PASO 2 — mismas fórmulas)

    /// PreferenceKey entrega frames en `.global`; el overlay los necesita en local.
    func localMiniDock(globalOrigin: CGPoint, screen: CGSize) -> CGRect {
        if miniDockFrame.isNull {
            let top = screen.height * 0.82
            return CGRect(x: 16, y: top, width: max(screen.width - 32, 1), height: 60)
        }
        return miniDockFrame.offsetBy(dx: -globalOrigin.x, dy: -globalOrigin.y)
    }

    func localMiniArt(globalOrigin: CGPoint, screen: CGSize, dock: CGRect) -> CGRect {
        if !miniArtFrame.isNull {
            return miniArtFrame.offsetBy(dx: -globalOrigin.x, dy: -globalOrigin.y)
        }
        return CGRect(x: dock.minX + 12, y: dock.minY + 8, width: 44, height: 44)
    }

    /// Destino cerrado = frame del mini, no el fondo de pantalla.
    /// Misma interpolación abrir/cerrar: `lerp(miniEdge, openEdge, p)`.
    func panelTop(miniDock: CGRect) -> CGFloat {
        lerp(miniDock.minY, 0, progress)
    }

    func panelBottom(miniDock: CGRect, screenHeight: CGFloat) -> CGFloat {
        lerp(miniDock.maxY, screenHeight, progress)
    }

    func panelLeading(miniDock: CGRect) -> CGFloat {
        lerp(miniDock.minX, 0, progress)
    }

    func panelTrailing(miniDock: CGRect, screenWidth: CGFloat) -> CGFloat {
        lerp(screenWidth - miniDock.maxX, 0, progress)
    }

    func panelCornerRadius() -> CGFloat {
        lerp(Self.miniDockCorner, Self.openCorner, progress)
    }

    /// Frame de la portada (local al overlay), lerp al arte del mini.
    func artworkFrame(screen: CGSize, safeTop: CGFloat, miniArt: CGRect) -> CGRect {
        let openW = screen.width
        let openH = min(
            openW + safeTop * 0.35,
            max(openW * 0.92, safeTop + Self.headerChromeHeight + Self.artBoxTopPad + openW * 0.72)
        )
        let open = CGRect(x: 0, y: 0, width: openW, height: openH)
        return lerpRect(miniArt, open, progress)
    }

    func open() {
        isPresented = true
        isDragging = false
        withAnimation(Self.slideAnimation(velocity: 0)) {
            progress = 1
        }
    }

    func hold(at value: CGFloat) {
        isPresented = true
        isDragging = true
        progress = value.clamped(to: 0...1)
    }

    func close() {
        isDragging = false
        withAnimation(Self.slideAnimation(velocity: 0)) {
            progress = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard let self, self.progress < 0.02, !self.isDragging else { return }
            self.isPresented = false
        }
    }

    func beginPull() {
        isPresented = true
        isDragging = true
        pullStartProgress = progress
        pullStartDate = Date()
    }

    /// `travel` = sheetTravel Android (= altura ventana). Delta → progress.
    func drag(deltaY: CGFloat, travel: CGFloat) {
        guard travel > 0 else { return }
        if !isPresented { beginPull() }
        if !isDragging {
            isDragging = true
            pullStartProgress = progress
            pullStartDate = Date()
        }
        // held += deltaY (positivo = baja); p = 1 - held/travel → Δp = -Δheld/travel
        progress = (progress - deltaY / travel).clamped(to: 0...1)
    }

    func release(velocityY: CGFloat, travel: CGFloat) {
        guard isPresented else { return }
        isDragging = false
        let seconds = CGFloat(Date().timeIntervalSince(pullStartDate))
        let average: CGFloat = seconds > 0
            ? -(progress - pullStartProgress) * travel / seconds
            : 0
        let speed = abs(average) > abs(velocityY) ? average : velocityY
        let flick = abs(speed) >= Self.flingVelocity
        let shouldOpen = flick ? (speed < 0) : (progress >= 0.5)
        let progressVelocity = travel > 0 ? -speed / travel : 0
        withAnimation(Self.slideAnimation(velocity: Double(progressVelocity))) {
            progress = shouldOpen ? 1 : 0
        }
        if !shouldOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                guard let self, self.progress < 0.02, !self.isDragging else { return }
                self.isPresented = false
            }
        }
    }

    static func slideAnimation(velocity: Double) -> Animation {
        .interpolatingSpring(
            stiffness: slideStiffness,
            damping: slideDamping,
            initialVelocity: velocity
        )
    }

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    static func lerpRect(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: lerp(a.origin.x, b.origin.x, t),
            y: lerp(a.origin.y, b.origin.y, t),
            width: lerp(a.size.width, b.size.width, t),
            height: lerp(a.size.height, b.size.height, t)
        )
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        Self.lerp(a, b, t)
    }

    private func lerpRect(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        Self.lerpRect(a, b, t)
    }
}

// MARK: - Preference: frames del mini

struct MiniPlayerFrames: Equatable {
    var dock: CGRect
    var art: CGRect
}

struct MiniPlayerFramesKey: PreferenceKey {
    static var defaultValue = MiniPlayerFrames(dock: .null, art: .null)
    static func reduce(value: inout MiniPlayerFrames, nextValue: () -> MiniPlayerFrames) {
        let next = nextValue()
        if !next.dock.isNull { value.dock = next.dock }
        if !next.art.isNull { value.art = next.art }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
