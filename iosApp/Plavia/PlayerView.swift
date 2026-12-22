import SwiftUI
import AVKit
import MediaPlayer

// MARK: - Inventario Android → Swift (1 dp = 1 pt)
// PLAYER_GUTTER 30 · HEADER_HEIGHT 60 · ART_BOX_TOP_PAD 8 · ART_TITLE_GAP 20
// THUMB_SIZE 54 · HERO_FADE_FRACTION 0.42
// title/artist 20.sp · artist chromeWhite(0.55) · CircleGlyph 34, disc α 0.18
// scrub idleHeight 7 / active 12 · activeColor white 0.92 · inactive 0.26
// play 74 / touch 92 · skip 53 · volume speakers 20 · VOLUME_ROW 32
// BOTTOM_ACTION_SIZE 44 · PILL_SEGMENT 64 · CIRCLE_DISC_ALPHA 0.18
// OutputCaption 11.sp chromeWhite(0.55)
// backdrop: FullArtworkBlur (portada aspectFill blur, SIN negro) · crossfade 360ms

struct PlayerArtworkView: View {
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
                image
                    .resizable()
                    .scaledToFill()
            case .failure:
                Color(white: 0.55).onAppear {
                    if index + 1 < urls.count { index += 1 }
                }
            default:
                Color(white: 0.45)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
        .id(song.videoId)
        .animation(.easeInOut(duration: 0.36), value: song.videoId) // Android backdrop crossfade 360ms
    }
}

// MARK: - ThinSlider (Android idle 7 / active 12, sin thumb knob)

struct PlaviaThinSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var onEditingChanged: (Bool) -> Void
    var idleHeight: CGFloat = 7
    var activeHeight: CGFloat = 12

    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let h = dragging ? activeHeight : idleHeight
            let frac = CGFloat((value - range.lowerBound) / max(range.upperBound - range.lowerBound, 0.0001))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.26))
                Capsule()
                    .fill(Color.white.opacity(0.92))
                    .frame(width: max(h, geo.size.width * frac))
            }
            .frame(height: h)
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if !dragging {
                            dragging = true
                            onEditingChanged(true)
                        }
                        let t = min(max(g.location.x / geo.size.width, 0), 1)
                        value = range.lowerBound + (range.upperBound - range.lowerBound) * Double(t)
                    }
                    .onEnded { _ in
                        dragging = false
                        onEditingChanged(false)
                    }
            )
            .animation(
                .interpolatingSpring(stiffness: 300, damping: 0.7 * 2 * sqrt(300)),
                value: dragging
            )
        }
        .frame(height: 28)
    }
}

// MARK: - Reproductor (layout Android 1:1; geometría del panel = ContentView)

struct PlayerView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var theme = ThemeManager.shared
    @ObservedObject var sheet: PlayerSheetController
    var artNamespace: Namespace.ID
    var safeTop: CGFloat
    var safeBottom: CGFloat
    var artPlaceholderHeight: CGFloat
    var showFlyingArt: Bool

    @State private var tab = 0
    @State private var scrub: Double = 0
    @State private var isScrubbing = false
    @State private var showVideo = false
    @State private var showAudioOutput = false
    @State private var showShareSheet = false
    @State private var shareItems: [Any] = []
    @State private var showSleepTimer = false
    @State private var showMore = false
    @State private var panelDragY: CGFloat = 0
    @State private var qualityDetail: PlayingQuality?
    @State private var forceUpgradingBadge = false
    /// Simple conserva el desenfoque actual. Default y Legacy son los otros temas.
    @AppStorage("player_theme") private var playerThemeRaw = PlayerTheme.simple.rawValue
    @AppStorage("hidePlayerHandle") private var hidePlayerHandle = false
    @AppStorage("coverArt43") private var coverArt43 = false
    @AppStorage("keepScreenOn") private var keepScreenOn = false
    @AppStorage("showListenTogetherButton") private var showListenTogetherButton = true
    @AppStorage("preferMusicOnly") private var preferMusicOnly = true
    @AppStorage("showVideoButton") private var showVideoButton = true

    @State private var showListenTogether = false

    private var playerTheme: PlayerTheme {
        PlayerTheme(rawValue: playerThemeRaw) ?? .simple
    }

    private var videoButtonVisible: Bool {
        showVideoButton && !preferMusicOnly
    }

    private let gutter: CGFloat = 30
    private let headerH: CGFloat = 60
    private let artBoxTopPad: CGFloat = 8
    private let artTitleGap: CGFloat = 20

    @State private var systemVolume: Double = Double(AVAudioSession.sharedInstance().outputVolume)

    var body: some View {
        let _ = artNamespace
        let travel = max(sheet.miniDockFrame.isNull ? UIScreen.main.bounds.height * 0.82 : sheet.miniDockFrame.minY, 1)
        let fade = sheet.dockFade

        GeometryReader { geo in
            // Deck fijo ≈ créditos+scrub+transport+vol+bottom (~320). La portada no empuja la fila inferior.
            let deckFloor: CGFloat = 320
            let maxBanner = max(160, geo.size.height - safeTop - headerH - deckFloor - max(safeBottom, 8))
            let squareBanner = min(max(artPlaceholderHeight, 180), maxBanner)
            // Portada 4:3 a pantalla completa: altura = ancho × 3/4 (como Android coverArt43).
            let fourThree = min(geo.size.width * 0.75, maxBanner)
            let bannerH = coverArt43 ? max(fourThree, 160) : squareBanner

            ZStack(alignment: .top) {
                // Fondo del tema. Simple = FullArtworkBlur, sin tocar ese desenfoque.
                playerBackdrop
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)

                // Portada a sangre (solo cuando no vuela el host).
                if !showFlyingArt, let song = player.currentSong {
                    fullBleedHero(song: song, height: bannerH)
                        .allowsHitTesting(false)
                } else {
                    Color.clear.frame(height: bannerH)
                }

                VStack(spacing: 0) {
                    Color.clear.frame(height: safeTop)
                    headerChrome
                        .frame(height: headerH)
                        .opacity(Double(fade))

                    Color.clear
                        .frame(height: max(bannerH - safeTop - headerH, 44))

                    if let song = player.currentSong {
                        Group {
                            if tab == 1 {
                                LyricsView(song: song)
                                    .padding(.horizontal, gutter)
                            } else if tab == 2 {
                                queueTab(song: song)
                            } else {
                                playerDeck(song)
                            }
                        }
                        .opacity(Double(fade))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        Spacer()
                        Text("Nada sonando").foregroundColor(.white.opacity(0.7))
                        Spacer()
                    }
                }
                .padding(.bottom, max(safeBottom, 8))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Android FallbackBackdrop 0x121212
        .background(Color(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x12 / 255.0))
        .gesture(panelDragGesture(travel: travel))
        .onAppear {
            if UserDefaults.standard.bool(forKey: "debugOpenLyrics") {
                UserDefaults.standard.set(false, forKey: "debugOpenLyrics")
                tab = 1
            }
            UIApplication.shared.isIdleTimerDisabled = keepScreenOn
        }
        .onChange(of: keepScreenOn) { on in
            UIApplication.shared.isIdleTimerDisabled = on
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AVSystemController_SystemVolumeDidChangeNotification"))) { note in
            if let v = note.userInfo?["Volume"] as? Float {
                systemVolume = Double(v)
            }
        }
        .onAppear {
            systemVolume = Double(AVAudioSession.sharedInstance().outputVolume)
        }
        .confirmationDialog("Más opciones", isPresented: $showMore, titleVisibility: .visible) {
            Button("Letra") { tab = 1 }
            Button("Cola") { tab = 2 }
            if videoButtonVisible {
                Button("Video") { showVideo = true }
            }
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
        .sheet(isPresented: $showListenTogether) {
            NavigationStack { ListenTogetherLimitView() }
        }
        .sheet(isPresented: $showAudioOutput) { AudioOutputSheet() }
        .sheet(isPresented: $showSleepTimer) { sleepTimerSheet }
        .sheet(isPresented: $showShareSheet) { ShareSheet(items: shareItems) }
        .background(HiddenSystemVolumeBridge(volume: $systemVolume).frame(width: 1, height: 1).opacity(0.01))
        .onReceive(Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()) { _ in
            guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let detailFlag = docs.appendingPathComponent("debugShowQualityDetail.txt")
            if FileManager.default.fileExists(atPath: detailFlag.path) {
                try? FileManager.default.removeItem(at: detailFlag)
                if let q = player.playingQuality { qualityDetail = q }
            }
            let upFlag = docs.appendingPathComponent("debugForceUpgrading.txt")
            if FileManager.default.fileExists(atPath: upFlag.path) {
                try? FileManager.default.removeItem(at: upFlag)
                forceUpgradingBadge = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    forceUpgradingBadge = false
                }
            }
        }
    }

    @ViewBuilder
    private var playerBackdrop: some View {
        switch playerTheme {
        case .simple:
            fullArtworkBlurBackdrop
        case .default:
            PlayerThemeBackdrop(style: .mesh, song: player.currentSong)
        case .legacy:
            PlayerThemeBackdrop(style: .legacy, song: player.currentSong)
        }
    }

    // MARK: Backdrop Android FullArtworkBlurBackdrop (opaco, llena el panel)

    private var fullArtworkBlurBackdrop: some View {
        GeometryReader { bg in
            ZStack {
                // FallbackBackdrop = 0xFF121212 (ArtworkMeshBackdrop.kt:571)
                Color(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x12 / 255.0)
                if let song = player.currentSong {
                    PlayerArtworkView(song: song)
                        .frame(width: bg.size.width, height: bg.size.height)
                        .clipped()
                        .blur(radius: 56)
                        .scaleEffect(1.25)
                        .frame(width: bg.size.width, height: bg.size.height)
                        .clipped()
                    // FullArtworkScrim vertical (0.34 → 0.48 → 0.64)
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.34), location: 0),
                            .init(color: Color.black.opacity(0.48), location: 0.55),
                            .init(color: Color.black.opacity(0.64), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .drawingGroup()
            .frame(width: bg.size.width, height: bg.size.height)
        }
    }

    /// Portada a sangre + fundido inferior (HERO_FADE_FRACTION 0.42).
    private func fullBleedHero(song: Song, height: CGFloat) -> some View {
        GeometryReader { geo in
            PlayerArtworkView(song: song)
                .frame(width: geo.size.width, height: height)
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 1 - PlayerSheetController.heroFadeFraction),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    private var headerChrome: some View {
        VStack(spacing: 8) {
            if !hidePlayerHandle {
                Capsule()
                    .fill(Color.white.opacity(0.70))
                    .frame(width: 36, height: 5)
            }
            Text("Playing from YouTube Music")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            Button { sheet.close() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
        }
        .overlay(alignment: .trailing) {
            if showListenTogetherButton {
                Button { showListenTogether = true } label: {
                    Image(systemName: "person.2")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 8)
            }
        }
    }

    // MARK: Deck (créditos → scrub → transport → volume → bottom fijo)

    private func playerDeck(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Título + artista + GlassDiscPair (34pt, α 0.18)
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                    Text(song.artist)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.55))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                glassDisc(systemName: library.isFavorite(song) ? "star.fill" : "star") {
                    PlaviaHaptics.play(library.isFavorite(song) ? .toggleOff : .toggleOn)
                    library.toggleFavorite(song)
                }
                glassDisc(systemName: "ellipsis") {
                    showMore = true
                }
            }
            .padding(.horizontal, gutter)
            .padding(.top, artTitleGap / 2)

            Button { tab = 1 } label: {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                    Text("Lyrics")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, gutter)
            .padding(.top, 8)

            Spacer(minLength: 8)

            // Android PlayerScrubber: Column { ThinSlider; Box(offset -SCRUBBER_LABEL_LIFT) { Row times; centerLabel } }
            VStack(spacing: 0) {
                PlaviaThinSlider(
                    value: $scrub,
                    range: 0...max(player.duration, 1)
                ) { editing in
                    isScrubbing = editing
                    if !editing { player.seek(to: scrub) }
                }
                .onChange(of: player.progress) { v in
                    if !isScrubbing { scrub = v }
                }
                .onAppear { scrub = player.progress }

                ZStack {
                    HStack {
                        Text(formatTime(isScrubbing ? scrub : player.progress))
                        Spacer()
                        Text("-" + formatTime(max(player.duration - (isScrubbing ? scrub : player.progress), 0)))
                    }
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.55))

                    // Android centerLabel / QualityLine: centrada entre tiempos, padding H 64.
                    qualityBadgeRow
                }
                // Android SCRUBBER_LABEL_LIFT = 9.dp
                .offset(y: -9)
            }
            .padding(.horizontal, gutter)

            HStack(spacing: 0) {
                Button {
                    PlaviaHaptics.play(player.shuffle ? .toggleOff : .toggleOn)
                    player.shuffle.toggle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(player.shuffle ? theme.currentAccentColor : Color.white.opacity(0.8))
                        .frame(width: 44, height: 53)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.shuffle ? "Aleatorio activado" : "Aleatorio")

                Spacer(minLength: 0)
                Button {
                    PlaviaHaptics.play(.skipPrevious)
                    player.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 53, height: 53)
                }
                .buttonStyle(.plain)
                PlayPauseMorphButton(isPlaying: player.isPlaying) {
                    PlaviaHaptics.play(player.isPlaying ? .pause : .resume)
                    player.togglePlayPause()
                }
                Button {
                    PlaviaHaptics.play(.skipNext)
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 53, height: 53)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                Button {
                    switch player.repeatMode {
                    case .off: PlaviaHaptics.play(.toggleOn)
                    case .all: PlaviaHaptics.play(.select)
                    case .one: PlaviaHaptics.play(.toggleOff)
                    }
                    player.cycleRepeatMode()
                } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(player.repeatMode == .off ? Color.white.opacity(0.8) : theme.currentAccentColor)
                        .frame(width: 44, height: 53)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.repeatMode.rawValue)
            }
            .padding(.horizontal, gutter)
            // Android Spacer(8.dp + controlSpread/2) tras el scrubber (spread 0 en layout base).
            .padding(.top, 8)

            // Volumen: ThinSlider idle 6 (Android VOLUME) + speakers 20.
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 14))
                    .foregroundColor(Color.white.opacity(0.5))
                    .frame(width: 20, height: 20)
                PlaviaThinSlider(
                    value: $systemVolume,
                    range: 0...1,
                    onEditingChanged: { _ in },
                    idleHeight: 6,
                    activeHeight: 12
                )
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 14))
                    .foregroundColor(Color.white.opacity(0.5))
                    .frame(width: 20, height: 20)
            }
            .frame(height: 32)
            .padding(.horizontal, gutter)
            .padding(.top, 8)

            Spacer(minLength: 8)

            // Fila inferior SIEMPRE visible: bubble · cápsula · queue.
            HStack {
                Button { tab = 1 } label: {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.75))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                Button { showAudioOutput = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "airplayaudio")
                            .font(.system(size: 16, weight: .semibold))
                        Text("Salida de audio")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .frame(height: 44)
                    .background(Color.white.opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                Button { tab = 2 } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.75))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, gutter)

            Text(UIDevice.current.name)
                .font(.system(size: 11))
                .foregroundColor(Color.white.opacity(0.55))
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
                .padding(.bottom, 4)
        }
    }

    private func glassDisc(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .background(Color.white.opacity(0.18), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private func panelDragGesture(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                if panelDragY == 0 { sheet.beginPull() }
                let delta = value.translation.height - panelDragY
                panelDragY = value.translation.height
                sheet.drag(deltaY: delta, travel: travel)
            }
            .onEnded { value in
                panelDragY = 0
                sheet.release(
                    velocityY: (value.predictedEndTranslation.height - value.translation.height) * 2.5,
                    travel: travel
                )
            }
    }

    private func queueTab(song: Song) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("A continuación").font(.headline).foregroundColor(.white)
                Spacer()
                Text("\(player.queue.count) canciones")
                    .font(.subheadline).foregroundColor(.white.opacity(0.6))
            }
            .padding(.horizontal, gutter)

            List {
                ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.5))
                            .frame(width: 20)
                        AsyncImage(url: item.thumbnailURL) { phase in
                            if let img = phase.image { img.resizable().scaledToFill() }
                            else { Color.gray.opacity(0.3) }
                        }
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.white).lineLimit(1)
                            Text(item.artist)
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.6)).lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { player.play(item, in: player.queue) }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var sleepTimerSheet: some View {
        NavigationStack {
            List {
                ForEach(SleepTimerOption.allCases, id: \.self) { option in
                    Button {
                        player.setSleepTimer(option)
                        showSleepTimer = false
                    } label: {
                        HStack {
                            Text(option.rawValue).foregroundColor(.primary)
                            Spacer()
                            if player.sleepTimer == option {
                                Image(systemName: "checkmark").foregroundColor(theme.currentAccentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Temporizador de apagado")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { showSleepTimer = false }
                }
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Android `LosslessOrStats` / `QualityLine` como `centerLabel` del scrubber (crossfade 300ms).
    @ViewBuilder
    private var qualityBadgeRow: some View {
        let words = QualityWords.spanish
        let upgrading = forceUpgradingBadge
            || player.isUpgradingQuality
            || (player.isLoading && player.playingQuality == nil)
        let quality = upgrading ? nil : player.playingQuality
        let bitLabel = quality?.bitDepth.flatMap { $0 > 0 && quality?.tier != .lossy ? "\($0) bit" : nil }
        let channelLabel = quality?.channels.flatMap { $0 > 0 && quality?.tier == .lossy ? words.channels($0) : nil }
        let line: String? = {
            guard let quality else { return nil }
            let raw = quality.line(words: words, bitLabel: bitLabel, channelLabel: channelLabel)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : raw
        }()
        // labelMedium (12) + BADGE_SIZE_BUMP 0.5 → 12.5; chromeWhite(0.45); padding H 64; ellipsis.
        let badgeFont = Font.system(size: 12.5, weight: .medium)
        let badgeColor = Color.white.opacity(0.45)
        ZStack {
            if upgrading {
                Text("Mejorando la calidad")
                    .font(badgeFont)
                    .foregroundColor(badgeColor)
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 64)
                    .transition(.opacity)
            } else if let line, !line.isEmpty, let quality {
                Button { qualityDetail = quality } label: {
                    Text(line)
                        .font(badgeFont)
                        .foregroundColor(badgeColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 64)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeInOut(duration: 0.3), value: upgrading)
        .animation(.easeInOut(duration: 0.3), value: line)
        .sheet(isPresented: Binding(
            get: { qualityDetail != nil },
            set: { if !$0 { qualityDetail = nil } }
        )) {
            if let qualityDetail {
                QualityDetailSheet(quality: qualityDetail, words: words)
                    .presentationDetents([.medium])
            }
        }
        .allowsHitTesting(upgrading || (line?.isEmpty == false))
    }
}

private struct QualityDetailSheet: View {
    let quality: PlayingQuality
    let words: QualityWords
    @Environment(\.dismiss) private var dismiss

    private var rows: [(String, String)] {
        var out: [(String, String)] = []
        if let s = quality.sourceName {
            let name = (s.caseInsensitiveCompare("YouTube") == .orderedSame
                        || s.caseInsensitiveCompare("YouTube Music") == .orderedSame)
                ? "YouTube Music" : s
            out.append(("Fuente", name))
        }
        if let c = quality.codec { out.append(("Códec", c)) }
        if let r = quality.rateLabel() { out.append(("Frecuencia de muestreo", r)) }
        if let b = quality.bitDepth, b > 0 { out.append(("Profundidad de bits", "\(b) bit")) }
        if let kbps = quality.bitrateKbps, kbps > 0 { out.append(("Bitrate", "\(kbps) kbps")) }
        if let ch = quality.channels, ch > 0 { out.append(("Canales", words.channels(ch))) }
        return out
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(rows, id: \.0) { label, value in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(value)
                            .font(.body)
                    }
                    .listRowBackground(Color(red: 0x1A / 255, green: 0x1A / 255, blue: 0x1E / 255).opacity(0.95))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(red: 0x1A / 255, green: 0x1A / 255, blue: 0x1E / 255).opacity(0.95))
            .navigationTitle("Calidad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Puente de volumen del sistema → ThinSlider (sin thumb UIKit)

private struct HiddenSystemVolumeBridge: UIViewRepresentable {
    @Binding var volume: Double

    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        v.showsRouteButton = false
        v.alpha = 0.01
        context.coordinator.bind(volumeView: v, volume: $volume)
        return v
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        context.coordinator.apply(volume: volume, to: uiView)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private weak var slider: UISlider?
        private var binding: Binding<Double>?
        private var applying = false

        func bind(volumeView: MPVolumeView, volume: Binding<Double>) {
            binding = volume
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.slider = volumeView.subviews.compactMap { $0 as? UISlider }.first
                if let s = self.slider {
                    volume.wrappedValue = Double(s.value)
                    s.addTarget(self, action: #selector(changed(_:)), for: .valueChanged)
                }
            }
        }

        func apply(volume: Double, to view: MPVolumeView) {
            let s = slider ?? view.subviews.compactMap { $0 as? UISlider }.first
            slider = s
            guard let s, !s.isTracking, !applying else { return }
            let v = Float(volume)
            if abs(s.value - v) > 0.01 {
                applying = true
                s.value = v
                applying = false
            }
        }

        @objc func changed(_ slider: UISlider) {
            binding?.wrappedValue = Double(slider.value)
        }
    }
}
