import SwiftUI
import AVKit
import MediaPlayer

// MARK: - Reproductor a Pantalla Completa (Liquid Glass + Paridad Android v1.14)

struct PlayerView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    @AppStorage("showVideoButton") private var showVideoButton = true
    @AppStorage("showLyrics") private var showLyrics = true

    @State private var tab = 0 // 0: Reproductor, 1: Letra, 2: Cola
    @State private var scrub: Double = 0
    @State private var isScrubbing = false
    @State private var showVideo = false
    @State private var showAudioOutput = false
    @State private var showShareSheet = false
    @State private var shareItems: [Any] = []
    @State private var showSleepTimer = false
    @State private var isSharingImage = false
    @State private var showMore = false

    var body: some View {
        ZStack {
            theme.currentBackgroundColor.ignoresSafeArea()
            GeometryReader { geo in
                let artHeight = min(geo.size.width * 1.05, geo.size.height * 0.58)
                ZStack(alignment: .top) {
                    if let song = player.currentSong {
                        HeroCover(song: song)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .blur(radius: 48)
                            .clipped()
                        HeroCover(song: song)
                            .frame(width: geo.size.width, height: artHeight)
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .black, location: 0),
                                        .init(color: .black, location: 0.72),
                                        .init(color: .clear, location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .clipped()
                    }
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.28), location: 0),
                            .init(color: .clear, location: 0.18),
                            .init(color: .black.opacity(0.15), location: 0.42),
                            .init(color: .black.opacity(0.92), location: 0.62),
                            .init(color: .black, location: 0.78)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            }
            .ignoresSafeArea()
            VStack(spacing: 16) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 8)

                if let song = player.currentSong {
                    if tab == 1 {
                        LyricsView(song: song)
                    } else if tab == 2 {
                        queueTab(song: song)
                    } else {
                        playerControls(song)
                    }
                } else {
                    Spacer()
                    Text("Nada sonando").foregroundColor(.secondary)
                    Spacer()
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .preferredColorScheme(.dark)
        .gesture(
            DragGesture(minimumDistance: 20).onEnded { value in
                if value.translation.height > 80 { dismiss() }
            }
        )
        .confirmationDialog("Más opciones", isPresented: $showMore, titleVisibility: .visible) {
            Button("Letra") { tab = 1 }
            Button("Cola") { tab = 2 }
            Button("Video") { showVideo = true }
            Button("Radio") { if let song = player.currentSong { player.startRadio(from: song) } }
            if let song = player.currentSong {
                Button(library.isDownloaded(song) ? "Descargada" : "Descargar") {
                    library.beginDownload(song)
                }
            }
            Button("Salida de audio") { showAudioOutput = true }
            Button("Temporizador") { showSleepTimer = true }
            Button("Cerrar", role: .cancel) {}
        }
        .sheet(isPresented: $showVideo) {
            if let song = player.currentSong { VideoPlayerView(song: song) }
        }
        .sheet(isPresented: $showAudioOutput) {
            AudioOutputSheet()
        }
        .sheet(isPresented: $showSleepTimer) {
            sleepTimerSheet
        }
        .sheet(isPresented: $showShareSheet) {
            ShareSheet(items: shareItems)
        }
        .overlay(alignment: .bottom) {
            if let notice = library.downloadNotice {
                Text(notice)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 28)
                    .onTapGesture { library.downloadNotice = nil }
            }
        }
    }

    /// Portada a sangre, recortada al centro. `hq720` no trae las bandas negras de `hqdefault`.
    private struct HeroCover: View {
        let song: Song
        @State private var index = 0

        private var urls: [URL] {
            var list: [URL] = []
            if let url = URL(string: "https://i.ytimg.com/vi/\(song.videoId)/hq720.jpg") { list.append(url) }
            if let url = song.thumbnailURL { list.append(url) }
            if let url = URL(string: "https://i.ytimg.com/vi/\(song.videoId)/hqdefault.jpg") { list.append(url) }
            var seen = Set<String>()
            return list.filter { seen.insert($0.absoluteString).inserted }
        }

        var body: some View {
            let url = urls.indices.contains(index) ? urls[index] : nil
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                case .failure:
                    Color.clear.onAppear {
                        if index + 1 < urls.count { index += 1 }
                    }
                default:
                    Color.clear
                }
            }
        }
    }

    private func playerControls(_ song: Song) -> some View {
        GeometryReader { geo in
        VStack(alignment: .leading, spacing: 14) {
            Text("Playing from YouTube Music")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
                .frame(width: geo.size.width)

            Spacer(minLength: 12)

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(width: max(geo.size.width - 140, 120), alignment: .leading)
                    Text(song.artist)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                        .frame(width: max(geo.size.width - 140, 120), alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { library.toggleFavorite(song) } label: {
                    Image(systemName: library.isFavorite(song) ? "star.fill" : "star")
                        .font(.system(size: 22))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)
                Button { showMore = true } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }

            Button { tab = 1 } label: {
                HStack {
                    Image(systemName: "music.note")
                    Text("Lyrics")
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
            }
            .buttonStyle(.plain)

            VStack(spacing: 6) {
                Slider(value: $scrub, in: 0...max(player.duration, 1)) { editing in
                    isScrubbing = editing
                    if !editing { player.seek(to: scrub) }
                }
                .tint(.white)
                .onChange(of: player.progress) { newValue in
                    if !isScrubbing { scrub = newValue }
                }
                .onAppear { scrub = player.progress }
                HStack {
                    Text(formatTime(isScrubbing ? scrub : player.progress))
                    Spacer()
                    Text("-" + formatTime(max(player.duration - (isScrubbing ? scrub : player.progress), 0)))
                }
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.8))
            }

            HStack {
                Spacer()
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill").font(.system(size: 32)).foregroundColor(.white)
                }
                Spacer()
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 52, weight: .bold))
                        .foregroundColor(.white)
                }
                Spacer()
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 32)).foregroundColor(.white)
                }
                Spacer()
            }
            .buttonStyle(.plain)

            HStack(spacing: 10) {
                Image(systemName: "speaker.fill").foregroundColor(.white.opacity(0.8))
                SystemVolumeSlider()
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                Image(systemName: "speaker.wave.3.fill").foregroundColor(.white.opacity(0.8))
            }

            HStack {
                Button { showAudioOutput = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.wave.2.fill")
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Salida de audio").font(.system(size: 13, weight: .semibold))
                            Text(UIDevice.current.name).font(.system(size: 11)).foregroundColor(.white.opacity(0.65))
                        }
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.12))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                Button { tab = 2 } label: {
                    Image(systemName: "list.bullet").font(.system(size: 22)).foregroundColor(.white)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: geo.size.width, height: geo.size.height, alignment: .bottomLeading)
        }
    }

    // MARK: - Fondo ambiental reactivo
    private func ambientBackground(song: Song) -> some View {
        ZStack {
            theme.currentBackgroundColor.ignoresSafeArea()

            AsyncImage(url: song.thumbnailURL) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 28)
                        .opacity(0.9)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .ignoresSafeArea()

            // Filtro degradado para contraste de controles
            LinearGradient(
                colors: [
                    Color.black.opacity(0.2),
                    Color.black.opacity(0.65),
                    Color.black.opacity(0.9)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - Cabecera con pestañas
    private var headerTabs: some View {
        HStack(spacing: 12) {
            tabPillButton(title: "Reproductor", icon: "play.circle.fill", index: 0)
            if showLyrics {
                tabPillButton(title: "Letra", icon: "quote.bubble.fill", index: 1)
            }
            tabPillButton(title: "Cola", icon: "list.bullet", index: 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    private func tabPillButton(title: String, icon: String, index: Int) -> some View {
        let isSelected = tab == index
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                tab = index
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? theme.currentAccentColor.opacity(0.25) : Color.white.opacity(0.08))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isSelected ? theme.currentAccentColor.opacity(0.6) : Color.white.opacity(0.12), lineWidth: 0.5)
            )
            .foregroundColor(isSelected ? theme.currentAccentColor : .white.opacity(0.8))
            .fixedSize(horizontal: true, vertical: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Pestaña Principal del Reproductor
    private func playerMainTab(song: Song) -> some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)

            AsyncImage(url: song.thumbnailURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    Rectangle().fill(Color.gray.opacity(0.25))
                        .overlay(Image(systemName: "music.note").font(.system(size: 64)).foregroundColor(.gray))
                }
            }
            .frame(width: 220, height: 220)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.5), radius: 20, x: 0, y: 10)
            .layoutPriority(0)

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                    Text(song.artist)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                Button {
                    library.toggleFavorite(song)
                } label: {
                    Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(library.isFavorite(song) ? theme.currentAccentColor : Color.white.opacity(0.75))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 28)
            .frame(minHeight: 52, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(2)

            VStack(spacing: 6) {
                Slider(value: $scrub, in: 0...max(player.duration, 1), onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing { player.seek(to: scrub) }
                })
                .tint(theme.currentAccentColor)
                .frame(minHeight: 28)
                .onChange(of: player.progress) { newValue in
                    if !isScrubbing { scrub = newValue }
                }
                .onAppear { scrub = player.progress }

                HStack {
                    Text(formatTime(scrub))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.75))
                    Spacer()
                    Text(formatTime(player.duration))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.75))
                }
            }
            .padding(.horizontal, 28)
            .frame(minHeight: 52)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(2)

            HStack(spacing: 28) {
                Button {
                    player.shuffle.toggle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 20))
                        .foregroundColor(player.shuffle ? theme.currentAccentColor : .white.opacity(0.6))
                }
                .buttonStyle(.plain)

                Button {
                    player.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 32))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)

                Button {
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(theme.currentAccentColor)
                            .frame(width: 68, height: 68)
                            .shadow(color: theme.currentAccentColor.opacity(0.4), radius: 14, x: 0, y: 6)

                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .buttonStyle(.plain)

                Button {
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 32))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)

                Button {
                    player.cycleRepeatMode()
                } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 20))
                        .foregroundColor(player.repeatMode == .off ? .white.opacity(0.6) : theme.currentAccentColor)
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 4)

            // Barra inferior de acciones secundarias: Salida de audio, Compartir como imagen, Video, Radio, Temporizador
            HStack(spacing: 16) {
                // Botón «Salida de audio»
                Button {
                    showAudioOutput = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 15))
                        Text("Salida")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(.white.opacity(0.85))
                }
                .buttonStyle(.plain)

                // Botón «Compartir como imagen»
                Button {
                    Task {
                        isSharingImage = true
                        if let img = await SongShareCard.generateSongImage(song: song) {
                            shareItems = [img]
                            showShareSheet = true
                        } else if let url = player.shareURL {
                            shareItems = [url]
                            showShareSheet = true
                        }
                        isSharingImage = false
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 15))
                        Text("Compartir")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(isSharingImage ? theme.currentAccentColor : .white.opacity(0.85))
                }
                .buttonStyle(.plain)

                // Video musical
                if showVideoButton {
                    Button {
                        showVideo = true
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "play.rectangle.fill")
                                .font(.system(size: 15))
                            Text("Video")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                }

                // Iniciar radio
                Button {
                    player.startRadio(from: song)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "radio.fill")
                            .font(.system(size: 15))
                        Text("Radio")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(player.radioMode ? theme.currentAccentColor : .white.opacity(0.85))
                }
                .buttonStyle(.plain)

                // Descargar
                Button {
                    Task { await library.download(song) }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: library.isDownloaded(song) ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .font(.system(size: 15))
                        Text(library.isDownloaded(song) ? "Guardada" : "Descargar")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(library.isDownloaded(song) ? theme.currentAccentColor : .white.opacity(0.85))
                }
                .buttonStyle(.plain)

                // Temporizador
                Button {
                    showSleepTimer = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "moon.fill")
                            .font(.system(size: 15))
                        Text(player.sleepTimer == .off ? "Dormir" : "Activo")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(player.sleepTimer == .off ? .white.opacity(0.85) : theme.currentAccentColor)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            )

            Spacer(minLength: 8)
        }
    }

    // MARK: - Pestaña de Cola de reproducción
    private func queueTab(song: Song) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("A continuación")
                    .font(.headline)
                    .foregroundColor(.white)
                Spacer()
                Text("\(player.queue.count) canciones")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding(.horizontal, 20)

            List {
                ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 12) {
                        if item.videoId == song.videoId {
                            Image(systemName: "waveform")
                                .foregroundColor(theme.currentAccentColor)
                                .frame(width: 20)
                        } else {
                            Text("\(index + 1)")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.5))
                                .frame(width: 20)
                        }

                        AsyncImage(url: item.thumbnailURL) { phase in
                            if let img = phase.image {
                                img.resizable().scaledToFill()
                            } else {
                                Color.gray.opacity(0.3)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 14, weight: item.videoId == song.videoId ? .bold : .medium))
                                .foregroundColor(item.videoId == song.videoId ? theme.currentAccentColor : .white)
                                .lineLimit(1)
                            Text(item.artist)
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.6))
                                .lineLimit(1)
                        }

                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        player.play(item, in: player.queue)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - Temporizador
    private var sleepTimerSheet: some View {
        NavigationStack {
            List {
                ForEach(SleepTimerOption.allCases, id: \.self) { option in
                    Button {
                        player.setSleepTimer(option)
                        showSleepTimer = false
                    } label: {
                        HStack {
                            Text(option.rawValue)
                                .foregroundColor(.primary)
                            Spacer()
                            if player.sleepTimer == option {
                                Image(systemName: "checkmark")
                                    .foregroundColor(theme.currentAccentColor)
                            }
                        }
                    }
                }
                if let remaining = player.sleepTimerRemaining {
                    Text("Quedan \(formatTime(remaining)) para que se apague.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Temporizador de apagado")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { showSleepTimer = false }
                        .foregroundColor(theme.currentAccentColor)
                }
            }
        }
    }
}
