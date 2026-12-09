import SwiftUI

// MARK: - Barra de navegación flotante Liquid Glass (Android v1.14 GlassNavBar)

struct FloatingNavBar: View {
    @Binding var selectedTab: Int
    @Binding var showPlayer: Bool
    @EnvironmentObject var player: PlayerManager
    @ObservedObject var theme = ThemeManager.shared

    private let tabs: [(title: String, icon: String)] = [
        ("Inicio", "house.fill"),
        ("Explorar", "square.grid.2x2.fill"),
        ("Radio", "dot.radiowaves.left.and.right"),
        ("Biblioteca", "music.note.list"),
        ("Buscar", "magnifyingglass")
    ]

    init(selectedTab: Binding<Int>, showPlayer: Binding<Bool>) {
        self._selectedTab = selectedTab
        self._showPlayer = showPlayer
    }

    var body: some View {
        VStack(spacing: 8) {
            // Mini reproductor integrado en el dock
            if let song = player.currentSong {
                miniPlayerDock(song: song)
            }

            // Barra de pestañas con píldora de selección flotante
            HStack(spacing: 0) {
                ForEach(0..<tabs.count, id: \.self) { index in
                    tabButton(index: index)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial.opacity(0.85))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.35), radius: 16, x: 0, y: 6)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(Color.clear)
    }

    // MARK: - Mini reproductor
    private func miniPlayerDock(song: Song) -> some View {
        Button {
            showPlayer = true
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: song.thumbnailURL) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().scaledToFill()
                    default:
                        Color.gray.opacity(0.3)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)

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

                Spacer()

                // Botón Play / Pause con animación
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(theme.currentAccentColor)
                        .frame(width: 38, height: 38)
                        .background(theme.currentAccentColor.opacity(0.12))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                // Botón Siguiente
                Button {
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
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial.opacity(0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.3), radius: 12, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Botón de pestaña
    private func tabButton(index: Int) -> some View {
        let isSelected = selectedTab == index
        let item = tabs[index]

        return Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                selectedTab = index
            }
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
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
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}
