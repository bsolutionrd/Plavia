import SwiftUI

// MARK: - Barra de navegación flotante Liquid Glass (Android v1.14 GlassNavBar)

struct FloatingNavBar: View {
    @Binding var selectedTab: Int
    @ObservedObject var sheet: PlayerSheetController
    var artNamespace: Namespace.ID
    @EnvironmentObject var player: PlayerManager
    @ObservedObject var theme = ThemeManager.shared
    /// Encendido: el cristal actual. Apagado: barra sólida.
    @AppStorage("liquid_glass") private var liquidGlass = true
    @AppStorage("liquid_glass_frost") private var liquidGlassFrost = false

    /// Android `TRACK_SWIPE_THRESHOLD = 72.dp`, `PULL_BIAS = 1.5`.
    private let trackSwipeThreshold: CGFloat = 72
    private let pullBias: CGFloat = 1.5

    private let tabs: [(title: String, icon: String)] = [
        ("Inicio", "house.fill"),
        ("Explorar", "square.grid.2x2.fill"),
        ("Radio", "dot.radiowaves.left.and.right"),
        ("Biblioteca", "music.note.list"),
        ("Buscar", "magnifyingglass")
    ]

    @State private var dragAxis: Axis?
    @State private var horizontalDrag: CGFloat = 0
    @State private var barLift: CGFloat = 0
    @State private var lastDragY: CGFloat = 0

    /// travel = distancia del top del mini → 0 (como held 0…sheetTravel en Android).
    private var travel: CGFloat {
        let miniTop = sheet.miniDockFrame.isNull ? UIScreen.main.bounds.height * 0.82 : sheet.miniDockFrame.minY
        return max(miniTop, 1)
    }

    var body: some View {
        VStack(spacing: 8) {
            if let song = player.currentSong {
                miniPlayerDock(song: song)
            }

            HStack(spacing: 0) {
                ForEach(0..<tabs.count, id: \.self) { index in
                    tabButton(index: index)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .background {
                Group {
                    if liquidGlass {
                        if liquidGlassFrost {
                            Capsule(style: .continuous)
                                .fill(.thinMaterial.opacity(0.92))
                        } else {
                            Capsule(style: .continuous)
                                .fill(.ultraThinMaterial.opacity(0.85))
                        }
                    } else {
                        Capsule(style: .continuous)
                            .fill(Color(white: 0.12).opacity(0.96))
                    }
                }
            }
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.35), radius: 16, x: 0, y: 6)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .offset(y: -barLift)
        .background(Color.clear)
    }

    private func miniPlayerDock(song: Song) -> some View {
        let hideArt = sheet.progress > 0.001
        let _ = artNamespace

        return HStack(spacing: 12) {
            // Android coversMiniArt: openFraction() > 0 → mini cover alpha 0.
            PlayerArtworkView(song: song)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: PlayerSheetController.miniArtCorner, style: .continuous))
                .opacity(hideArt ? 0 : 1)
                .animation(nil, value: hideArt)
                .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)
                .accessibilityHidden(hideArt)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(
                            key: MiniPlayerFramesKey.self,
                            value: MiniPlayerFrames(
                                dock: .null,
                                art: g.frame(in: .global)
                            )
                        )
                    }
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Button {
                PlaviaHaptics.play(player.isPlaying ? .pause : .resume)
                player.togglePlayPause()
            } label: {
                Group {
                    if player.isLoading {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(theme.currentAccentColor)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(theme.currentAccentColor)
                    }
                }
                .frame(width: 38, height: 38)
                .background(theme.currentAccentColor.opacity(0.12))
                .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isLoading ? "Cargando" : (player.isPlaying ? "Pausar" : "Reproducir"))

            Button {
                PlaviaHaptics.play(.skipNext)
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            Group {
                if liquidGlass {
                    if liquidGlassFrost {
                        RoundedRectangle(cornerRadius: PlayerSheetController.miniDockCorner, style: .continuous)
                            .fill(.thinMaterial.opacity(0.92))
                    } else {
                        RoundedRectangle(cornerRadius: PlayerSheetController.miniDockCorner, style: .continuous)
                            .fill(.ultraThinMaterial.opacity(0.85))
                    }
                } else {
                    RoundedRectangle(cornerRadius: PlayerSheetController.miniDockCorner, style: .continuous)
                        .fill(Color(white: 0.12).opacity(0.96))
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: PlayerSheetController.miniDockCorner, style: .continuous)
                .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.3), radius: 12, x: 0, y: 4)
        .contentShape(Rectangle())
        .background(
            GeometryReader { g in
                Color.clear.preference(
                    key: MiniPlayerFramesKey.self,
                    value: MiniPlayerFrames(
                        dock: g.frame(in: .global),
                        art: .null
                    )
                )
            }
        )
        .onTapGesture {
            PlaviaHaptics.play(.expand)
            sheet.open()
        }
        .highPriorityGesture(miniDragGesture())
    }

    private func miniDragGesture() -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if dragAxis == nil {
                    let dist = hypot(dx, dy)
                    guard dist > 8 else { return }
                    if dy < 0 && abs(dx) < -dy * pullBias {
                        dragAxis = .vertical
                        lastDragY = 0
                        sheet.beginPull()
                    } else if abs(dx) >= abs(dy) {
                        dragAxis = .horizontal
                        horizontalDrag = dx
                    }
                }
                switch dragAxis {
                case .vertical:
                    let delta = dy - lastDragY
                    lastDragY = dy
                    sheet.drag(deltaY: delta, travel: travel)
                    let pulled = -dy
                    let ease: CGFloat = 72
                    barLift = pulled <= 0 ? 0 : 0.5 * 2 * ease * (sqrt(1 + pulled / ease) - 1)
                case .horizontal:
                    horizontalDrag = dx
                case .none:
                    break
                }
            }
            .onEnded { value in
                let axis = dragAxis
                dragAxis = nil
                lastDragY = 0
                withAnimation(
                    .interpolatingSpring(
                        stiffness: 400,
                        damping: 0.65 * 2 * sqrt(400)
                    )
                ) {
                    barLift = 0
                }
                switch axis {
                case .vertical:
                    sheet.release(velocityY: value.estimatedVelocityY, travel: travel)
                case .horizontal:
                    if horizontalDrag <= -trackSwipeThreshold {
                        PlaviaHaptics.play(.skipNext)
                        player.next()
                    } else if horizontalDrag >= trackSwipeThreshold {
                        PlaviaHaptics.play(.skipPrevious)
                        player.previous()
                    }
                    horizontalDrag = 0
                case .none:
                    break
                }
            }
    }

    private func tabButton(index: Int) -> some View {
        let isSelected = selectedTab == index
        let item = tabs[index]

        return Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                selectedTab = index
            }
            PlaviaHaptics.play(.select)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(isSelected ? .white : .white.opacity(0.72))
                    .frame(width: 32, height: 32)
                    .background(isSelected ? theme.currentAccentColor : Color.clear)
                    .clipShape(Circle())

                Text(item.title)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }
}

private extension DragGesture.Value {
    var estimatedVelocityY: CGFloat {
        (predictedEndTranslation.height - translation.height) * 2.5
    }
}
