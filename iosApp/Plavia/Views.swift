import SwiftUI
import AVKit
import UIKit
import MediaPlayer

enum PlaviaDebug {
    static var failNextHome = false
    static var failNextSearch = false
    static var failNextMoods = false
}

// MARK: - Vista Principal con Barra Flotante Liquid Glass

struct ContentView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var theme = ThemeManager.shared
    @StateObject private var playerSheet = PlayerSheetController()
    @Namespace private var playerArtNS
    @State private var selectedTab = 0
    @State private var showAudioOutputSheet = false
    @State private var activeDetail: BrowseItem? = nil
    @State private var showAccountLogin = false
    @State private var showSpotifyLogin = false
    @State private var showAccountSwitcher = false
    @State private var showManageAccounts = false
    @State private var showSettings = false
    @State private var showSources = false
    @State private var pendingUpdate: AppUpdateChecker.UpdateInfo?

    /// Puente para pantallas que aún esperan `Binding<Bool>` (Radio, deep links).
    private var showPlayer: Binding<Bool> {
        Binding(
            get: { playerSheet.isPresented || playerSheet.progress > 0.01 },
            set: { $0 ? playerSheet.open() : playerSheet.close() }
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch selectedTab {
                case 0: HomeView(showAccount: $showAccountSwitcher)
                case 1: ExploreView(showAccount: $showAccountSwitcher)
                case 2: RadioView(showAccount: $showAccountSwitcher, showPlayer: showPlayer, showLogin: $showAccountLogin)
                case 3: LibraryView(showAccount: $showAccountSwitcher)
                case 4: SearchView(showAccount: $showAccountSwitcher)
                default: HomeView(showAccount: $showAccountSwitcher)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .bottom)

            FloatingNavBar(
                selectedTab: $selectedTab,
                sheet: playerSheet,
                artNamespace: playerArtNS
            )
            // Android GlassNavBar: siempre en sitio (opacidad 1); solo el arte mini se oculta.
            .allowsHitTesting(playerSheet.progress < 0.45)
            .zIndex(1)

            // Overlay: scrim + panel lerp al frame del mini (abrir y cerrar = mismo camino).
            GeometryReader { geo in
                let screen = geo.size
                let safe = geo.safeAreaInsets
                let origin = geo.frame(in: .global).origin
                let p = playerSheet.progress
                let miniDock = playerSheet.localMiniDock(globalOrigin: origin, screen: screen)
                let miniArt = playerSheet.localMiniArt(globalOrigin: origin, screen: screen, dock: miniDock)
                let top = playerSheet.panelTop(miniDock: miniDock)
                let bottom = playerSheet.panelBottom(miniDock: miniDock, screenHeight: screen.height)
                let lead = playerSheet.panelLeading(miniDock: miniDock)
                let trail = playerSheet.panelTrailing(miniDock: miniDock, screenWidth: screen.width)
                let panelW = max(screen.width - lead - trail, 1)
                let panelH = max(bottom - top, 1)
                let corner = playerSheet.panelCornerRadius()
                let artFrame = playerSheet.artworkFrame(screen: screen, safeTop: safe.top, miniArt: miniArt)

                ZStack {
                    if p > 0.001 {
                        Color.black
                            .opacity(PlayerSheetController.scrimAlpha * Double(p))
                            .ignoresSafeArea()
                            .allowsHitTesting(p > 0.2)
                            .onTapGesture { playerSheet.close() }
                    }

                    if playerSheet.isPresented || p > 0.001 {
                        PlayerView(
                            sheet: playerSheet,
                            artNamespace: playerArtNS,
                            safeTop: max(0, safe.top - top) * p,
                            safeBottom: safe.bottom * p,
                            artPlaceholderHeight: artFrame.height,
                            showFlyingArt: p > 0.001 && p < 0.985
                        )
                        .environmentObject(player)
                        .environmentObject(library)
                        .frame(width: panelW, height: panelH)
                        // Android FallbackBackdrop 0x121212 (ArtworkMeshBackdrop.kt:571)
                        .background(Color(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x12 / 255.0))
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                        // Android NowPlayingScreen: alpha = dockFade while docking (floor 1/255).
                        .compositingGroup()
                        .opacity(Double(playerSheet.dockFade))
                        .position(x: lead + panelW / 2, y: top + panelH / 2)
                        .allowsHitTesting(p > 0.15)

                        if let song = player.currentSong, p > 0.001, p < 0.985 {
                            let artCorner = PlayerSheetController.lerp(
                                PlayerSheetController.miniArtCorner,
                                PlayerSheetController.openCorner,
                                p
                            )
                            PlayerArtworkView(song: song)
                                .frame(width: artFrame.width, height: artFrame.height)
                                .clipped()
                                .mask(
                                    LinearGradient(
                                        stops: [
                                            .init(color: .black, location: 0),
                                            .init(color: .black, location: 1 - PlayerSheetController.heroFadeFraction * CGFloat(p)),
                                            .init(color: .clear, location: 1)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .clipShape(RoundedRectangle(cornerRadius: artCorner, style: .continuous))
                                .position(x: artFrame.midX, y: artFrame.midY)
                                .allowsHitTesting(false)
                        }
                    }
                }
                .frame(width: screen.width, height: screen.height)
            }
            .ignoresSafeArea()
            .zIndex(10)
            .allowsHitTesting(playerSheet.progress > 0.05)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.currentBackgroundColor.ignoresSafeArea())
        .onPreferenceChange(MiniPlayerFramesKey.self) { frames in
            if !frames.dock.isNull { playerSheet.miniDockFrame = frames.dock }
            if !frames.art.isNull { playerSheet.miniArtFrame = frames.art }
        }
        .onChange(of: player.currentIndex) { _ in
            ResonanceScrobbler.shared.note(
                song: player.currentSong,
                position: player.progress,
                duration: player.duration,
                playing: player.isPlaying
            )
        }
        .onChange(of: player.progress) { value in
            ResonanceScrobbler.shared.note(
                song: player.currentSong,
                position: value,
                duration: player.duration,
                playing: player.isPlaying
            )
        }
        .onChange(of: player.isPlaying) { playing in
            ResonanceScrobbler.shared.note(
                song: player.currentSong,
                position: player.progress,
                duration: player.duration,
                playing: playing
            )
        }
        .task {
            if UserDefaults.standard.bool(forKey: "debugOpenAccountSwitcher") {
                UserDefaults.standard.set(false, forKey: "debugOpenAccountSwitcher")
                showAccountSwitcher = true
            }
            if AccountStore.shared.signedIn {
                await AccountStore.shared.refreshIdentity()
            }
            if SpotifyAccount.shared.connected {
                await SpotifyAccount.shared.refreshProfile()
            }
            if let update = await AppUpdateChecker.checkIfNeeded() {
                pendingUpdate = update
            }
        }
        // Capturas / QA (sin tocar capas del player).
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
            let fm = FileManager.default
            guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let playFile = docs.appendingPathComponent("debugPlayVideoId.txt")
            let progFile = docs.appendingPathComponent("debugPlayerProgress.txt")
            if let vid = try? String(contentsOf: playFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
                try? fm.removeItem(at: playFile)
                if vid.hasPrefix("http://") || vid.hasPrefix("https://") {
                    let isFlac = vid.lowercased().contains(".flac") || vid.lowercased().contains("archive.org")
                    let song = Song(
                        videoId: "direct-\(abs(vid.hashValue))",
                        title: isFlac ? "Sugar Magnolia" : "Opus sample",
                        artist: isFlac ? "Grateful Dead" : "Plavia",
                        duration: isFlac ? 420 : 120,
                        thumbnailURL: URL(string: "https://archive.org/services/img/gd1974-06-28.139780.sbd.patched.miller.flac1644"),
                        isDownloaded: true,
                        localPath: vid
                    )
                    player.play(song, in: [song])
                } else {
                    let song = Song(
                        id: vid,
                        title: vid == "gKtEoGH2Jvk" ? "Umju" : "YouTube Music",
                        artist: vid == "gKtEoGH2Jvk" ? "Lomiiel" : "Plavia",
                        thumbnail: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg"
                    )
                    player.play(song, in: [song])
                }
            }
            if let raw = try? String(contentsOf: progFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let v = Double(raw) {
                try? fm.removeItem(at: progFile)
                let p = CGFloat(v)
                if p <= 0 {
                    playerSheet.close()
                } else {
                    playerSheet.hold(at: p)
                }
            }
        }
        .alert(
            "Actualización de software",
            isPresented: Binding(
                get: { pendingUpdate != nil },
                set: { if !$0 { pendingUpdate = nil } }
            )
        ) {
            Button("Descargar ahora") {
                if let update = pendingUpdate {
                    UIApplication.shared.open(update.htmlURL)
                    AppUpdateChecker.clearDebugForce()
                }
                pendingUpdate = nil
            }
            Button("Recordar más tarde", role: .cancel) {
                if let update = pendingUpdate {
                    AppUpdateChecker.remindLater(update)
                }
                pendingUpdate = nil
            }
        } message: {
            if let update = pendingUpdate {
                Text("Plavia iOS \(update.version) está disponible para descargar.")
            }
        }
        .sheet(isPresented: $showAudioOutputSheet) {
            AudioOutputSheet()
                .environmentObject(player)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAccountLogin) {
            YouTubeLoginView()
        }
        .sheet(isPresented: $showSpotifyLogin) {
            SpotifyLoginView()
        }
        .sheet(isPresented: $showAccountSwitcher) {
            AccountSwitcherSheet(showLogin: $showAccountLogin, showSpotify: $showSpotifyLogin, showSettings: $showSettings)
        }
        .sheet(isPresented: $showManageAccounts) {
            ManageAccountsView(showLogin: $showAccountLogin)
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView() }
        }
        .sheet(isPresented: $showSources) {
            NavigationStack { SourcesScreen() }
        }
        .sheet(item: $activeDetail) { item in
            NavigationStack {
                DetailView(item: item)
                    .environmentObject(player)
                    .environmentObject(library)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: .plaviaOpenYouTubeLogin)) { _ in
            showAccountSwitcher = false
            showAccountLogin = true
        }
        .onReceive(Timer.publish(every: 0.3, on: .main, in: .common).autoconnect()) { _ in
            guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let cmdFile = dir.appendingPathComponent("nav_command.txt")
            guard let text = try? String(contentsOf: cmdFile, encoding: .utf8) else { return }
            let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmed = raw.lowercased()
            guard !trimmed.isEmpty else { return }
            try? FileManager.default.removeItem(at: cmdFile)

            if trimmed == "tab 0" || trimmed == "home" || trimmed == "inicio" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showAccountSwitcher = false
                showSettings = false
                selectedTab = 0
            } else if trimmed == "tab 1" || trimmed == "explore" || trimmed == "explorar" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                selectedTab = 1
            } else if trimmed == "tab 2" || trimmed == "radio" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                selectedTab = 2
            } else if trimmed == "tab 3" || trimmed == "library" || trimmed == "biblioteca" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                library.downloadsOnly = false
                selectedTab = 3
            } else if trimmed == "tab 4" || trimmed == "search" || trimmed == "buscar" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                selectedTab = 4
            } else if trimmed == "settings" || trimmed == "ajustes" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showSettings = true
            } else if trimmed == "connect" || trimmed == "conectar" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                UserDefaults.standard.set(true, forKey: "debugOpenConnect")
                showSettings = true
            } else if trimmed == "listentogether" || trimmed == "escuchar" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                UserDefaults.standard.set(true, forKey: "debugOpenListenTogether")
                showSettings = true
            } else if trimmed == "support" || trimmed == "soporte" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                UserDefaults.standard.set(true, forKey: "debugOpenSupport")
                showSettings = true
            } else if trimmed == "fuentes" || trimmed == "sources" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showSettings = false
                showSources = true
            } else if trimmed == "account" || trimmed == "cuenta" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showAccountSwitcher = true
            } else if trimmed == "login" || trimmed == "youtube-login" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showAccountSwitcher = false
                showAccountLogin = true
            } else if trimmed == "player" || trimmed.hasPrefix("play ") {
                showAudioOutputSheet = false
                activeDetail = nil
                let videoId = trimmed.hasPrefix("play ")
                    ? String(raw.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                    : "ciqR8eQDr2w"
                let song = Song(id: videoId.isEmpty ? "ciqR8eQDr2w" : videoId, title: "El Heladero", artist: "Chimbala")
                player.play(song, in: [song])
                showPlayer.wrappedValue = true
            } else if trimmed == "output" || trimmed == "audio-output" {
                showPlayer.wrappedValue = false
                activeDetail = nil
                showAudioOutputSheet = true
            } else if trimmed == "detail" || trimmed.hasPrefix("detail ") {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                let browseId = trimmed.hasPrefix("detail ")
                    ? String(raw.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                    : "FEmusic_moods_and_genres"
                activeDetail = BrowseItem(
                    browseId: browseId,
                    params: nil,
                    title: browseId == "FEmusic_moods_and_genres" ? "Estados de ánimo" : "Detalle",
                    subtitle: "",
                    thumbnailURL: nil,
                    type: browseId.hasPrefix("UC") ? .artist : (browseId.hasPrefix("VL") || browseId.hasPrefix("PL") ? .playlist : .album)
                )
            } else if trimmed == "close" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showAccountSwitcher = false
                showSettings = false
            } else if trimmed == "resume" || trimmed == "playpause" {
                player.resumePlayback()
            } else if trimmed == "progress" {
                let line = "\(player.progress)\t\(player.isPlaying)\t\(player.duration)\n"
                let out = dir.appendingPathComponent("progress.txt")
                if let data = line.data(using: .utf8) {
                    if FileManager.default.fileExists(atPath: out.path) {
                        if let handle = try? FileHandle(forWritingTo: out) {
                            defer { try? handle.close() }
                            try? handle.seekToEnd()
                            try? handle.write(contentsOf: data)
                        }
                    } else {
                        try? data.write(to: out)
                    }
                }
            } else if trimmed == "appearance" || trimmed == "apariencia" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                UserDefaults.standard.set(true, forKey: "debugOpenAppearance")
                showSettings = true
            } else if trimmed == "customize" || trimmed == "customize-home" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                UserDefaults.standard.set(true, forKey: "debugOpenCustomizeHome")
                showSettings = true
            } else if trimmed == "lyrics" || trimmed == "letra" {
                showAudioOutputSheet = false
                activeDetail = nil
                showSettings = false
                if player.currentSong == nil {
                    let song = Song(id: "ciqR8eQDr2w", title: "El Heladero", artist: "Chimbala")
                    player.play(song, in: [song])
                }
                UserDefaults.standard.set(true, forKey: "debugOpenLyrics")
                showPlayer.wrappedValue = true
            }
        }
        .onChange(of: library.libraryTabRequest) { tab in
            if tab != nil { selectedTab = 3 }
        }
        .onOpenURL { url in
            guard url.scheme == "plavia" else { return }
            let host = (url.host ?? "").lowercased()
            let path = url.path.lowercased()
            if host == "tab" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showAccountSwitcher = false
                showSettings = false
                if path.contains("0") || path.contains("home") || path.contains("inicio") {
                    selectedTab = 0
                } else if path.contains("4") || path.contains("search") || path.contains("buscar") {
                    selectedTab = 4
                } else if path.contains("3") || path.contains("library") || path.contains("biblioteca") {
                    selectedTab = 3
                } else if path.contains("2") || path.contains("radio") {
                    selectedTab = 2
                } else if path.contains("1") || path.contains("explore") || path.contains("explorar") {
                    selectedTab = 1
                } else if path.contains("settings") || path.contains("ajustes") {
                    showSettings = true
                    if path.contains("support") || path.contains("soporte") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            NotificationCenter.default.post(
                                name: Notification.Name("plavia.scrollSettings"),
                                object: "settingsSupport"
                            )
                        }
                    } else if path.contains("footer") || path.contains("pie") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            NotificationCenter.default.post(
                                name: Notification.Name("plavia.scrollSettings"),
                                object: "settingsFooter"
                            )
                        }
                    }
                }
            } else if host == "player" {
                showAudioOutputSheet = false
                activeDetail = nil
                if player.currentSong == nil {
                    let song = Song(id: "gKtEoGH2Jvk", title: "Umju", artist: "Lomiiel")
                    player.play(song, in: [song])
                }
                let path = url.path.lowercased()
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "p" || $0.name == "progress" }?.value
                let held: CGFloat?
                if let q, let v = Double(q) {
                    held = CGFloat(v)
                } else if path.contains("025") || path.contains("0.25") {
                    held = 0.25
                } else if path.contains("075") || path.contains("0.75") {
                    held = 0.75
                } else if path.contains("mid") || path.contains("half") || path.contains("050") || path.contains("0.5") {
                    held = 0.5
                } else {
                    held = nil
                }
                if let held {
                    // Deja un frame para que el PreferenceKey del mini mida el dock.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        playerSheet.hold(at: held)
                    }
                } else {
                    showPlayer.wrappedValue = true
                }
            } else if host == "output" || host == "audio-output" {
                showPlayer.wrappedValue = false
                activeDetail = nil
                showAudioOutputSheet = true
            } else if host == "detail" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                let browseId = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "id" }?.value ?? "FEmusic_moods_and_genres"
                activeDetail = BrowseItem(
                    browseId: browseId,
                    params: nil,
                    title: "Detalle",
                    subtitle: "",
                    thumbnailURL: nil,
                    type: browseId.hasPrefix("UC") ? .artist : .album
                )
            } else if host == "top" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showAccountLogin = false
                selectedTab = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    NotificationCenter.default.post(name: Notification.Name("plavia.scrollHome"), object: nil)
                }
            } else if host == "manage" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showSettings = false
                showAccountSwitcher = false
                showManageAccounts = true
            } else if host == "account" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showSettings = false
                selectedTab = 0
                showAccountSwitcher = true
            } else if host == "sources" || host == "fuentes" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showSettings = false
                showSources = true
            } else if host == "failhome" {
                showPlayer.wrappedValue = false
                showSettings = false
                showAccountSwitcher = false
                selectedTab = 0
                PlaviaDebug.failNextHome = true
            } else if host == "failsearch" {
                showPlayer.wrappedValue = false
                showSettings = false
                selectedTab = 4
                PlaviaDebug.failNextSearch = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    NotificationCenter.default.post(name: Notification.Name("plavia.failSearch"), object: nil)
                }
            } else if host == "failexplore" {
                showPlayer.wrappedValue = false
                showSettings = false
                selectedTab = 1
                PlaviaDebug.failNextMoods = true
            } else if host == "mood" {
                showPlayer.wrappedValue = false
                showSettings = false
                selectedTab = 1
                let title = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "title" }?.value ?? "Calma"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    NotificationCenter.default.post(name: Notification.Name("plavia.openMood"), object: title)
                }
            } else if host == "mix" {
                showAudioOutputSheet = false
                activeDetail = nil
                showSettings = false
                showAccountSwitcher = false
                let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "name" }?.value ?? "Mi supermix"
                let folded = name.folding(options: .diacriticInsensitive, locale: .current).lowercased()
                if (folded.contains("gusta") || folded.contains("liked")), !AccountStore.shared.signedIn {
                    selectedTab = 2
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        NotificationCenter.default.post(name: Notification.Name("plavia.radioLogin"), object: nil)
                    }
                } else {
                    let fresh = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.contains { $0.name == "fresh" } == true
                    Task {
                        if fresh { player.clearPlayback() }
                        let played = await player.playNamedMix(name)
                        if played { showPlayer.wrappedValue = true }
                    }
                }
            } else if host == "play" {
                let videoId = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "v" }?.value
                if let videoId, !videoId.isEmpty {
                    let known = videoId == "ciqR8eQDr2w"
                    let song = Song(
                        id: videoId,
                        title: known ? "El Heladero" : "YouTube Music",
                        artist: known ? "Chimbala" : "Plavia",
                        thumbnail: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
                    )
                    player.play(song, in: [song])
                    showPlayer.wrappedValue = true
                } else if player.currentSong == nil {
                    let song = Song(id: "gKtEoGH2Jvk", title: "Umju", artist: "Lomiiel")
                    player.play(song, in: [song])
                    showPlayer.wrappedValue = true
                } else {
                    player.togglePlayPause()
                }
            } else if host == "close" {
                showPlayer.wrappedValue = false
                showAudioOutputSheet = false
                activeDetail = nil
                showAccountSwitcher = false
                showSettings = false
            }
        }
    }
}

// MARK: - Fila de Canción (SongRow)

struct SongRow: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var theme = ThemeManager.shared
    let song: Song
    let queue: [Song]
    var trackNumber: Int? = nil

    @State private var showShare = false
    @State private var shareItems: [Any] = []
    @State private var isSharingImage = false

    var body: some View {
        Button {
            player.play(song, in: queue)
        } label: {
            HStack(spacing: 12) {
                if let num = trackNumber {
                    Text("\(num)")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(player.currentSong?.videoId == song.videoId ? theme.currentAccentColor : .secondary)
                        .frame(width: 22, alignment: .center)
                }

                AsyncImage(url: song.thumbnailURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Color.gray.opacity(0.25)
                    }
                }
                .frame(width: 50, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(player.currentSong?.videoId == song.videoId ? theme.currentAccentColor : .primary)
                        .lineLimit(1)

                    Text(song.artist)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if let d = song.duration {
                    Text(formatTime(d))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                if player.currentSong?.videoId == song.videoId {
                    Image(systemName: player.isPlaying ? "waveform" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(theme.currentAccentColor)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                library.toggleFavorite(song)
            } label: {
                Label(library.isFavorite(song) ? "Quitar de favoritos" : "Agregar a favoritos",
                      systemImage: library.isFavorite(song) ? "heart.slash" : "heart.fill")
            }

            Button {
                player.startRadio(from: song)
            } label: {
                Label("Iniciar radio", systemImage: "radio.fill")
            }

            Button {
                Task { await library.download(song) }
            } label: {
                Label(library.isDownloaded(song) ? "Descargada" : "Descargar", systemImage: "arrow.down.circle")
            }

            if library.isDownloaded(song) {
                Button(role: .destructive) {
                    library.removeDownload(song)
                } label: {
                    Label("Borrar descarga", systemImage: "trash")
                }
            }

            Button {
                Task {
                    isSharingImage = true
                    if let img = await SongShareCard.generateSongImage(song: song) {
                        shareItems = [img]
                        showShare = true
                    } else if let url = URL(string: "https://music.youtube.com/watch?v=\(song.videoId)") {
                        shareItems = [url]
                        showShare = true
                    }
                    isSharingImage = false
                }
            } label: {
                Label("Compartir como imagen", systemImage: "photo.on.rectangle.angled")
            }

            Button {
                if let url = URL(string: "https://music.youtube.com/watch?v=\(song.videoId)") {
                    shareItems = [url]
                    showShare = true
                }
            } label: {
                Label("Compartir enlace", systemImage: "square.and.arrow.up")
            }
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: shareItems)
        }
    }
}

// MARK: - Pantalla de Inicio (HomeView) — Paridad Total con Android

struct HomeView: View {
    @Binding var showAccount: Bool
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var theme = ThemeManager.shared

    @AppStorage("greetingName") private var greetingName = ""
    @AppStorage("show_speed_dial") private var showSpeedDial = false
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var homeLayout = HomeLayoutStore.shared

    @State private var shelves: [HomeShelf] = []
    @State private var moodSections: [MoodSection] = []
    @State private var dailyMixSongs: [Song] = []
    @State private var localTopShelf: HomeShelf?
    @State private var worldTopShelf: HomeShelf?
    @State private var artistPremieresShelf: HomeShelf?
    @State private var weekSummary: WeekSummary?
    @State private var isLoading = true
    @State private var error: String?
    @State private var showShareWeek = false
    @State private var weekShareItems: [Any] = []

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // Cabecera Oficial: Saludo por hora + Logo real del repo
                    homeHeader

                    if library.downloadsOnly && library.downloads.isEmpty {
                        downloadsEmptyView
                            .frame(minHeight: 420)
                    } else if isLoading {
                        ProgressView("Cargando recomendaciones...")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 50)
                    } else if let error, shelves.isEmpty {
                        VStack(spacing: 12) {
                            Text(error)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            Button("Reintentar") { Task { await load() } }
                                .buttonStyle(.bordered)
                        }
                        .padding()
                    } else {
                        if let error {
                            VStack(spacing: 8) {
                                Text(error)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("Reintentar") { Task { await load() } }
                                    .buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 20)
                        }
                        ForEach(visibleHomeSections) { section in
                            homeSectionView(section)
                        }
                    }
                }
                .padding(.vertical, 16)
                .padding(.bottom, 108)
            }
            .plaviaBackground()
            .navigationBarHidden(true)
            .refreshable { await load() }
            .task { await load() }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("plavia.reloadHome"))) { _ in
                Task { await load() }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("plavia.scrollHome"))) { _ in
                withAnimation { proxy.scrollTo("localTop", anchor: .top) }
            }
            .sheet(isPresented: $showShareWeek) {
                ShareSheet(items: weekShareItems)
            }
            }
        }
    }

    // MARK: - Cabecera con Saludo y Logo Oficial
    private var homeHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(homeGreetingLine)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    if let firstSong = dailyMixSongs.first {
                        Text("Para esta mañana, \(firstSong.title) de \(firstSong.artist)")
                            .font(.system(size: 15))
                            .foregroundColor(.white.opacity(0.72))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                Button { showAccount = true } label: { ProfileAvatar() }
            }

            HStack(alignment: .center) {
                Image("PlaviaLogo")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 36)
                Spacer()
                Text("REPLAY'26 ▶")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(red: 0.20, green: 0.45, blue: 0.95))
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 20)
    }

    private var homeGreetingLine: String {
        let typedName = greetingName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = typedName.isEmpty ? account.resolvedName : typedName
        return HomeGreeting.line(overrideName: name.isEmpty ? nil : name)
    }

    // MARK: - Estado vacío de modo solo descargas
    private var downloadsEmptyView: some View {
        Button {
            library.libraryTabRequest = 4
        } label: {
            VStack(spacing: 16) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 54))
                    .foregroundColor(theme.currentAccentColor.opacity(0.7))
                Text("Tus descargas están en Biblioteca, en Descargas.")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
    }

    private var todayDateLabel: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter.string(from: Date())
    }

    // MARK: - Tarjeta Tu mezcla del día
    private var dailyMixCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tu mezcla del día · \(todayDateLabel)")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(dailyMixSongs.prefix(3))) { song in
                        Button { player.play(song, in: dailyMixSongs) } label: {
                            AsyncImage(url: song.thumbnailURL) { phase in
                                if let img = phase.image {
                                    img.resizable().scaledToFill()
                                } else {
                                    Color.white.opacity(0.08)
                                }
                            }
                            .frame(width: 148, height: 148)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func premiereRow(title: String, item: HomeItem) -> some View {
        let browse: BrowseItem? = {
            if case .browse(let value) = item { return value }
            return nil
        }()
        let song: Song? = {
            if case .song(let value) = item { return value }
            return nil
        }()
        let cover = browse?.thumbnailURL ?? song?.thumbnailURL
        let name = browse?.title ?? song?.title ?? title
        let subtitle = browse?.subtitle ?? song?.artist ?? ""
        let kind = (browse?.type == .album) ? "Álbum" : "Sencillo"
        return VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white)
            VStack(alignment: .leading, spacing: 8) {
                AsyncImage(url: cover) { phase in
                    if let img = phase.image {
                        img.resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.08)
                    }
                }
                .frame(width: 168, height: 168)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text("\(kind) · \(subtitle)")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(1)
            }
            .onTapGesture {
                if let browse {
                    // Navigation happens from the ranked shelf; this row is the cover treatment.
                    _ = browse
                } else if let song {
                    player.play(song, in: [song])
                }
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Tarjeta Tu semana en música
    private func weekMusicCard(summary: WeekSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Tu semana en música")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(.primary)
                    Spacer()
                    Image(systemName: "chart.bar.fill")
                        .foregroundColor(theme.currentAccentColor)
                }

                ForEach(summary.lines, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                }

                Button {
                    if let img = SongShareCard.generateWeekImage(summary: summary) {
                        weekShareItems = [img]
                        showShareWeek = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up")
                        Text("Compartir como imagen")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.currentAccentColor)
                    .padding(.top, 4)
                }
            }
            .padding(18)
            .liquidGlass(cornerRadius: 24, opacity: 0.6)
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Ranking Top 10 (con números 1 al 10 en color de acento)
    private func rankedTopShelf(title: String, items: [HomeItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.primary)
                .padding(.horizontal, 20)

            VStack(spacing: 8) {
                ForEach(Array(items.prefix(10).enumerated()), id: \.offset) { index, item in
                    switch item {
                    case .song(let song):
                        SongRow(song: song, queue: items.compactMap { if case .song(let s) = $0 { return s } else { return nil } }, trackNumber: index + 1)
                            .padding(.horizontal, 20)
                    case .browse(let browse):
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(theme.currentAccentColor)
                                .frame(width: 24, alignment: .center)
                            NavigationLink {
                                DetailView(item: browse)
                            } label: {
                                BrowseRow(item: browse)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }
        }
    }

    // MARK: - Estante de Estados de Ánimo
    private var moodsShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Estados de ánimo y géneros")
                    .font(.system(size: 20, weight: .bold))
                Spacer()
                NavigationLink("Ver todo") {
                    MoodsAllView(sections: moodSections)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(theme.currentAccentColor)
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(moodSections.flatMap { $0.moods }) { mood in
                        NavigationLink {
                            DetailView(item: BrowseItem(browseId: mood.browseId, params: mood.params, title: mood.title, subtitle: "", thumbnailURL: nil, type: .other))
                        } label: {
                            Text(mood.title)
                                .font(.system(size: 14, weight: .medium))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Color.white.opacity(0.08))
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var visibleHomeSections: [HomeSectionPref] {
        let natural = makeNaturalSections()
        let arranged = homeLayout.arrange(natural)
        guard showSpeedDial else { return arranged }
        let key = natural.first { HomeLayoutEngine.isSpeedDialSource($0.title) }?.key
        let placed = key.map { id in homeLayout.sections.contains { $0.key == id } } ?? false
        return HomeLayoutEngine.leading(arranged, key: key, alreadyPlaced: placed)
    }

    private func makeNaturalSections() -> [HomeSectionPref] {
        var rows: [HomeSectionPref] = []
        func add(_ key: String, _ title: String) {
            rows.append(HomeSectionPref(key: key, title: title, visible: true))
        }
        if !dailyMixSongs.isEmpty { add("daily_mix", "Tu mezcla del día") }
        if localTopShelf?.items.first != nil { add("premiere_local", "Estreno local") }
        if let local = localTopShelf, !local.items.isEmpty { add("local_top", local.title) }
        if worldTopShelf?.items.first != nil { add("premiere_world", "Estreno mundial") }
        if let world = worldTopShelf, !world.items.isEmpty { add("world_top", world.title) }
        if let premieres = artistPremieresShelf, !premieres.items.isEmpty {
            add("artist_premieres", premieres.title)
        }
        if !moodSections.isEmpty, !UserDefaults.standard.bool(forKey: "hideHomeChips") {
            add("moods", "Estados de ánimo y géneros")
        }
        for shelf in shelves where !shelf.items.isEmpty {
            add(HomeLayoutEngine.keyForShelf(shelf.title), shelf.title)
        }
        return HomeLayoutEngine.distinct(rows)
    }

    @ViewBuilder
    private func homeSectionView(_ section: HomeSectionPref) -> some View {
        switch section.key {
        case "daily_mix":
            dailyMixCard
        case "premiere_local":
            if let item = localTopShelf?.items.first {
                premiereRow(title: "Estreno local", item: item)
            }
        case "local_top":
            if let local = localTopShelf, !local.items.isEmpty {
                rankedTopShelf(title: local.title, items: local.items)
                    .id("localTop")
            }
        case "premiere_world":
            if let item = worldTopShelf?.items.first {
                premiereRow(title: "Estreno mundial", item: item)
            }
        case "world_top":
            if let world = worldTopShelf, !world.items.isEmpty {
                rankedTopShelf(title: world.title, items: world.items)
            }
        case "artist_premieres":
            if let premieres = artistPremieresShelf, !premieres.items.isEmpty {
                homeShelfView(shelf: premieres)
            }
        case "moods":
            moodsShelf
        default:
            if let shelf = shelves.first(where: { HomeLayoutEngine.keyForShelf($0.title) == section.key }) {
                if showSpeedDial && HomeLayoutEngine.isSpeedDialSource(shelf.title) {
                    SpeedDialShelf(shelf: shelf, title: L10n.text("speed_dial"))
                } else {
                    homeShelfView(shelf: shelf)
                }
            }
        }
    }

    // MARK: - Estante Genérico de Inicio
    private func homeShelfView(shelf: HomeShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(shelf.title)
                    .font(.system(size: 20, weight: .bold))
                Spacer()
                NavigationLink("Ver todo") {
                    ShelfAllView(title: shelf.title, items: shelf.items)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(theme.currentAccentColor)
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(shelf.items) { item in
                        HomeItemCard(item: item)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func load() async {
        if shelves.isEmpty, let cached = HomeCache.load(), !cached.isEmpty {
            applyHome(cached)
            homeLayout.remember(makeNaturalSections())
            isLoading = false
        } else if shelves.isEmpty {
            isLoading = true
        }
        if PlaviaDebug.failNextHome {
            PlaviaDebug.failNextHome = false
            error = "Tiempo agotado."
            isLoading = false
            return
        }
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                let loadedShelves = try await InnerTube.shared.home()
                applyHome(loadedShelves)
                HomeCache.save(loadedShelves)
                error = nil
                isLoading = false
                moodSections = (try? await InnerTube.shared.moods()) ?? moodSections
                homeLayout.remember(makeNaturalSections())
                return
            } catch {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000)
                }
            }
        }
        self.error = describeRequestFailure(lastError ?? URLError(.badServerResponse))
        isLoading = false
    }

    private func applyHome(_ loadedShelves: [HomeShelf]) {
        shelves = loadedShelves
        let charts = HomeChartsManager.detectCharts(from: loadedShelves)
        localTopShelf = charts.local
        worldTopShelf = charts.world
        let allSongs = loadedShelves.flatMap { $0.songs }
        dailyMixSongs = DailyMixManager.assemble(
            history: library.history.map { $0.song },
            favorites: library.favorites,
            recommendations: allSongs
        )
        let userArtists = library.savedArtists.map { $0.title } + library.favorites.map { $0.artist }
        let premiereItems = HomeChartsManager.filterPremieres(items: loadedShelves.flatMap { $0.items }, userArtists: userArtists)
        artistPremieresShelf = premiereItems.isEmpty ? nil : HomeShelf(title: "Estrenos de tus artistas", items: premiereItems)
        weekSummary = WeekSummary.compute(from: library.history)
    }
}

struct MoodsAllView: View {
    let sections: [MoodSection]
    @ObservedObject var theme = ThemeManager.shared

    var body: some View {
        List {
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.moods) { mood in
                        NavigationLink {
                            DetailView(item: BrowseItem(browseId: mood.browseId, params: mood.params, title: mood.title, subtitle: "", thumbnailURL: nil, type: .other))
                        } label: {
                            Text(mood.title)
                        }
                    }
                }
            }
        }
        .navigationTitle("Estados de ánimo")
        .navigationBarTitleDisplayMode(.inline)
        .tint(theme.currentAccentColor)
    }
}

// MARK: - Pantalla de Búsqueda (SearchView)

struct SearchView: View {
    @Binding var showAccount: Bool
    @ObservedObject var theme = ThemeManager.shared
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var filter: SearchKind = .all
    @State private var isSearching = false
    @State private var error: String?
    @State private var history: [RecentSearch] = []

    private var filtered: [SearchResult] {
        filter == .all ? results : results.filter { $0.kind == filter }
    }

    private var songs: [Song] {
        filtered.compactMap { if case .song(let s) = $0 { return s } else { return nil } }
    }

    private var browses: [BrowseItem] {
        filtered.compactMap { if case .browse(let b) = $0 { return b } else { return nil } }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                // Barra de búsqueda Liquid Glass
                HStack {
                    Spacer()
                    Button { showAccount = true } label: { ProfileAvatar(size: 34) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                        .font(.system(size: 16))

                    TextField("Artistas, canciones, letras y más", text: $query)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await runSearch() } }

                    if !query.isEmpty {
                        Button {
                            query = ""
                            results = []
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                )
                .padding(.horizontal, 20)
                .padding(.top, 10)

                // Chips de filtro (Píldoras Liquid Glass)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(["YouTube", "Biblioteca", "Addons"], id: \.self) { kind in
                            let isSel = (kind == "YouTube" && filter == .all) || (kind == "Biblioteca" && filter == .songs) || (kind == "Addons" && filter == .playlists)
                            Button {
                                if kind == "Biblioteca" { filter = .songs }
                                else if kind == "Addons" { filter = .playlists; results = [] }
                                else { filter = .all }
                            } label: {
                                Text(kind)
                                    .font(.system(size: 13, weight: isSel ? .semibold : .medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(isSel ? theme.currentAccentColor.opacity(0.2) : Color.white.opacity(0.06))
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule().strokeBorder(isSel ? theme.currentAccentColor.opacity(0.5) : Color.white.opacity(0.1), lineWidth: 0.5)
                                    )
                                    .foregroundColor(isSel ? theme.currentAccentColor : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }

                if isSearching {
                    ProgressView()
                        .padding(.top, 40)
                    Spacer()
                } else if let error {
                    VStack(spacing: 12) {
                        Text(error)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("Reintentar") { Task { await runSearch() } }
                            .buttonStyle(.bordered)
                    }
                    .padding(.top, 40)
                    Spacer()
                } else if filter == .playlists {
                    Text("Los complementos se configuran en Ajustes → Calidad de audio → Fuentes.")
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, 40)
                    Spacer()
                } else if results.isEmpty && !query.isEmpty {
                    Text("Sin resultados").foregroundColor(.secondary).padding(.top, 40)
                    Spacer()
                } else if results.isEmpty {
                    searchHistoryView
                    Spacer()
                } else {
                    List {
                        if !songs.isEmpty {
                            Section {
                                ForEach(songs) { song in
                                    SongRow(song: song, queue: songs)
                                }
                            } header: {
                                searchSectionHeader("Canciones", kind: .songs)
                            }
                        }
                        if !browses.isEmpty {
                            Section {
                                ForEach(browses) { item in
                                    NavigationLink {
                                        DetailView(item: item)
                                    } label: {
                                        BrowseRow(item: item)
                                    }
                                }
                            } header: {
                                searchSectionHeader("Álbumes, artistas y listas", kind: .albums)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .padding(.bottom, 108)
                }
            }
            .plaviaBackground()
            .navigationBarHidden(true)
            .onAppear { history = loadHistory() }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("plavia.failSearch"))) { _ in
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    query = "música"
                }
                Task { await runSearch() }
            }
            .task { await resolveHistoryArt() }
        }
    }

    private func searchSectionHeader(_ title: String, kind: SearchKind) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button("Ver todo") { filter = kind }
                .font(.system(size: 14, weight: .semibold))
        }
    }

    private var searchHistoryView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !history.isEmpty {
                HStack {
                    Text("Búsquedas recientes")
                        .font(.headline)
                    Spacer()
                    Button("Borrar") { history = []; saveHistory() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.red)
                }
                .padding(.horizontal, 20)

                ForEach(history) { term in
                    HStack(spacing: 12) {
                        Button {
                            query = term.query
                            Task { await runSearch() }
                        } label: {
                            HStack(spacing: 12) {
                                AsyncImage(url: term.thumbnail.flatMap(URL.init(string:))) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFill()
                                    } else {
                                        Color.white.opacity(0.12)
                                            .overlay(Image(systemName: "music.note").foregroundColor(.white))
                                    }
                                }
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(term.title.isEmpty ? term.query : term.title)
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text(term.subtitle.isEmpty ? "YouTube Music" : term.subtitle)
                                        .font(.caption)
                                        .foregroundColor(.white)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Button {
                            history.removeAll { $0.query == term.query }
                            saveHistory()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white.opacity(0.7))
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 4)
                }
            } else {
                Text("Busca canciones, álbumes, artistas o listas.")
                    .foregroundColor(.secondary)
                    .padding(.top, 40)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        error = nil
        if PlaviaDebug.failNextSearch {
            PlaviaDebug.failNextSearch = false
            error = "Tiempo agotado."
            isSearching = false
            return
        }
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                results = try await InnerTube.shared.searchTyped(query: q)
                history.removeAll { $0.query.lowercased() == q.lowercased() }
                history.insert(recentItem(for: q, in: results), at: 0)
                history = Array(history.prefix(10))
                saveHistory()
                error = nil
                isSearching = false
                return
            } catch {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000)
                }
            }
        }
        self.error = describeRequestFailure(lastError ?? URLError(.badServerResponse))
        isSearching = false
    }

    private func loadHistory() -> [RecentSearch] {
        if let data = UserDefaults.standard.data(forKey: "searchHistoryV2"),
           let list = try? JSONDecoder().decode([RecentSearch].self, from: data),
           !list.isEmpty {
            return list
        }
        let legacy: [String]
        if let data = UserDefaults.standard.data(forKey: "searchHistory"),
           let list = try? JSONDecoder().decode([String].self, from: data),
           !list.isEmpty {
            legacy = list
        } else {
            return []
        }
        return legacy.map { RecentSearch(query: $0, title: $0, subtitle: "", thumbnail: nil) }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: "searchHistoryV2")
        }
    }

    private func recentItem(for query: String, in results: [SearchResult]) -> RecentSearch {
        let preferred = results.first { result in
            if case .browse(let item) = result, item.type == .artist { return true }
            return false
        } ?? results.first
        guard let preferred else {
            return RecentSearch(query: query, title: query, subtitle: "", thumbnail: nil)
        }
        switch preferred {
        case .song(let song):
            return RecentSearch(query: query, title: song.title, subtitle: "Canción", thumbnail: song.thumbnailURL?.absoluteString)
        case .browse(let item):
            let kind: String
            switch item.type {
            case .artist: kind = "Artista"
            case .album: kind = "Álbum"
            case .playlist: kind = "Lista"
            case .other: kind = "YouTube Music"
            }
            return RecentSearch(query: query, title: item.title, subtitle: kind, thumbnail: item.thumbnailURL?.absoluteString)
        }
    }

    private func resolveHistoryArt() async {
        for index in history.indices where history[index].thumbnail == nil {
            let query = history[index].query
            guard let results = try? await InnerTube.shared.searchTyped(query: query), !results.isEmpty else { continue }
            history[index] = recentItem(for: query, in: results)
        }
        saveHistory()
    }
}

struct RecentSearch: Codable, Hashable, Identifiable {
    var id: String { query }
    var query: String
    var title: String
    var subtitle: String
    var thumbnail: String?
}

// MARK: - Fila de Destino (BrowseRow)

struct BrowseRow: View {
    let item: BrowseItem

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: item.thumbnailURL) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFill()
                default: Color.gray.opacity(0.3)
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(1).font(.system(size: 15, weight: .semibold))
                Text(browseSubtitle).lineLimit(1).font(.system(size: 13)).foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 3)
    }

    private var browseSubtitle: String {
        let kind: String
        switch item.type {
        case .album: kind = "Álbum"
        case .artist: kind = "Artista"
        case .playlist: kind = "Lista"
        case .other: kind = ""
        }
        if item.subtitle.isEmpty { return kind }
        if kind.isEmpty { return item.subtitle }
        return kind + " • " + item.subtitle
    }
}

// MARK: - Pantalla de Biblioteca (LibraryView) — Paridad Android

struct LibraryView: View {
    @Binding var showAccount: Bool
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var theme = ThemeManager.shared

    @State private var libraryTab = 0 // 0: Listas, 1: Artistas, 2: Álbumes, 3: Favoritos, 4: Descargas, 5: Historial
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var showRenamePlaylist: Playlist?
    @State private var renamePlaylistName = ""
    @State private var showClearHistory = false
    @State private var showClearDownloads = false
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var spotify = SpotifyAccount.shared
    @State private var likedSongs: [Song] = []
    @State private var accountPlaylists: [BrowseItem] = []
    @State private var openedPlaylist: Playlist?
    @State private var showPlaylist = false
    @State private var showLiked = false
    @State private var showDownloads = false
    @State private var showLocal = false
    @State private var openedAccount: BrowseItem?
    @State private var showYtPlaylist = false
    @State private var showSpotify = false

    private let libraryTabs = ["Listas", "Artistas", "Álbumes", "Favoritos", "Descargas", "Historial"]

    private var libraryIdentity: String {
        if account.signedIn {
            if !account.resolvedName.isEmpty { return account.resolvedName }
            return "Sesión iniciada"
        }
        return "Invitado"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    Text("Biblioteca")
                        .font(.system(size: 34, weight: .bold))
                    Spacer()
                    HStack(spacing: 8) {
                        Button { libraryTab = 5 } label: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        Button { showAccount = true } label: { ProfileAvatar(size: 28) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Capsule())
                }
                .padding(.horizontal, 20)

                VStack(alignment: .leading, spacing: 8) {
                    Text("TU EXPERIENCIA MUSICAL")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                    Text("\(library.history.count)")
                        .font(.system(size: 42, weight: .bold))
                    Text(libraryIdentity)
                        .font(.system(size: 16, weight: .semibold))
                    Text(library.history.isEmpty ? "Aún no hay reproducciones" : "Reproducciones en esta biblioteca")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("MIEMBRO DESDE")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white.opacity(0.6))
                            Text(library.history.map(\.playedAt).min().map { String(Calendar.current.component(.year, from: $0)) } ?? "—")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        Spacer()
                        Image("PlaviaDisk")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 46, height: 46)
                            .clipShape(Circle())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 20)

                Button { showDownloads = true } label: {
                    Label("Descargas", systemImage: "arrow.down.circle.fill")
                        .foregroundColor(theme.currentAccentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)
                Button { showLocal = true } label: {
                    Label("Música local", systemImage: "folder.fill")
                        .foregroundColor(theme.currentAccentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)
                Button { showSpotify = true } label: {
                    Label(spotify.connected ? "Spotify" : "Agregar cuenta de Spotify", systemImage: "music.note")
                        .foregroundColor(theme.currentAccentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Listas de reproducción")
                        .font(.system(size: 20, weight: .bold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            Button { showLiked = true } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(LinearGradient(colors: [Color.purple, Color.pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(width: 156, height: 156)
                                        .overlay(Image(systemName: "hand.thumbsup.fill").font(.system(size: 36)).foregroundColor(.white))
                                    Text("Canciones que me gustan")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(.white)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(width: 156, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                            ForEach(accountPlaylists) { item in
                                Button {
                                    openedAccount = item
                                    showYtPlaylist = true
                                } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        AsyncImage(url: item.thumbnailURL) { phase in
                                            if let img = phase.image { img.resizable().scaledToFill() }
                                            else { Color.white.opacity(0.12) }
                                        }
                                        .frame(width: 156, height: 156)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        Text(item.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(2)
                                            .frame(width: 156, alignment: .leading)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            ForEach(library.playlists) { playlist in
                                Button {
                                    openedPlaylist = playlist
                                    showPlaylist = true
                                } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        playlistCollage(covers(for: playlist))
                                        Text(playlist.name)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(.white)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(width: 156, alignment: .leading)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)

                // Selector de categoría en píldoras Liquid Glass
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(0..<libraryTabs.count, id: \.self) { index in
                            let isSel = libraryTab == index
                            Button {
                                libraryTab = index
                            } label: {
                                Text(libraryTabs[index])
                                    .font(.system(size: 13, weight: isSel ? .semibold : .medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(isSel ? theme.currentAccentColor.opacity(0.2) : Color.white.opacity(0.06))
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule().strokeBorder(isSel ? theme.currentAccentColor.opacity(0.5) : Color.white.opacity(0.1), lineWidth: 0.5)
                                    )
                                    .foregroundColor(isSel ? theme.currentAccentColor : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.top, 6)

                // Modo solo descargas activo y vacío
                if library.downloadsOnly && library.downloads.isEmpty {
                    VStack(spacing: 16) {
                        Spacer()
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 54))
                            .foregroundColor(theme.currentAccentColor.opacity(0.7))

                        Text("Tus descargas están en Biblioteca, en Descargas.")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Spacer()
                    }
                } else {
                    tabContent
                }
            }
            .padding(.bottom, 108)
            .plaviaBackground()
            .navigationBarHidden(true)
            .navigationDestination(isPresented: $showPlaylist) {
                if let openedPlaylist {
                    PlaylistDetailView(playlist: openedPlaylist)
                }
            }
            .navigationDestination(isPresented: $showLiked) {
                LikedSongsView()
            }
            .navigationDestination(isPresented: $showDownloads) {
                DownloadsLibraryView()
            }
            .navigationDestination(isPresented: $showLocal) {
                LocalMusicView()
            }
            .navigationDestination(isPresented: $showYtPlaylist) {
                if let openedAccount {
                    DetailView(item: openedAccount)
                }
            }
            .navigationDestination(isPresented: $showSpotify) {
                SpotifyLibraryView()
            }
            .onChange(of: library.openLibraryScreen) { screen in
                if screen == "downloads" { showDownloads = true }
                if screen == "local" { showLocal = true }
                if screen != nil { library.openLibraryScreen = nil }
            }
        .onChange(of: library.libraryTabRequest) { tab in
            if let tab {
                libraryTab = tab
                if tab == 4 { showDownloads = true }
                library.libraryTabRequest = nil
            }
        }
            .onAppear {
                if library.openLibraryScreen == "downloads" { showDownloads = true }
                if library.openLibraryScreen == "local" { showLocal = true }
                library.openLibraryScreen = nil
                if let tab = library.libraryTabRequest {
                    libraryTab = tab
                    if tab == 4 { showDownloads = true }
                    library.libraryTabRequest = nil
                }
            }
            .task(id: account.signedIn) { await loadAccountLibrary() }
            .alert("Nueva lista", isPresented: $showNewPlaylist) {
                TextField("Nombre de la lista", text: $newPlaylistName)
                Button("Crear") {
                    library.createPlaylist(named: newPlaylistName)
                    newPlaylistName = ""
                }
                Button("Cancelar", role: .cancel) { newPlaylistName = "" }
            }
            .alert("Renombrar lista", isPresented: Binding(
                get: { showRenamePlaylist != nil },
                set: { if !$0 { showRenamePlaylist = nil } }
            )) {
                TextField("Nombre", text: $renamePlaylistName)
                Button("Guardar") {
                    if let pl = showRenamePlaylist {
                        library.renamePlaylist(pl, to: renamePlaylistName)
                    }
                    showRenamePlaylist = nil
                }
                Button("Cancelar", role: .cancel) { showRenamePlaylist = nil }
            }
            .alert("¿Borrar el historial?", isPresented: $showClearHistory) {
                Button("Borrar", role: .destructive) { library.clearHistory() }
                Button("Cancelar", role: .cancel) {}
            }
            .alert("¿Borrar todas las descargas?", isPresented: $showClearDownloads) {
                Button("Borrar todas", role: .destructive) { library.removeAllDownloads() }
                Button("Cancelar", role: .cancel) {}
            }
        }
    }

    private func covers(for playlist: Playlist) -> [Song] {
        let own = playlist.songs.filter { $0.thumbnailURL != nil }
        if !own.isEmpty { return own }
        let libraryCovers = (library.favorites + library.history.map(\.song)).filter { $0.thumbnailURL != nil }
        return libraryCovers
    }

    private func playlistCollage(_ songs: [Song]) -> some View {
        let covers = Array(songs.prefix(4))
        return ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.08))
            if covers.isEmpty {
                Image(systemName: "music.note.list")
                    .foregroundColor(.white)
            } else if covers.count == 1 {
                AsyncImage(url: covers[0].thumbnailURL) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() }
                    else { Color.white.opacity(0.12) }
                }
            } else {
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        collageTile(covers[0])
                        collageTile(covers.count > 1 ? covers[1] : covers[0])
                    }
                    HStack(spacing: 2) {
                        collageTile(covers.count > 2 ? covers[2] : covers[0])
                        collageTile(covers.count > 3 ? covers[3] : covers[1])
                    }
                }
            }
        }
        .frame(width: 156, height: 156)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func collageTile(_ song: Song) -> some View {
        AsyncImage(url: song.thumbnailURL) { phase in
            if let img = phase.image { img.resizable().scaledToFill() }
            else { Color.white.opacity(0.12) }
        }
        .frame(width: 77, height: 77)
        .clipped()
    }

    private func loadAccountLibrary() async {
        guard account.signedIn else {
            likedSongs = []
            accountPlaylists = []
            return
        }
        let remote = (try? await InnerTube.shared.accountSongs()) ?? []
        likedSongs = library.mergedFavorites(with: remote)
        accountPlaylists = (try? await InnerTube.shared.accountPlaylists()) ?? []
    }

    @ViewBuilder
    private var tabContent: some View {
        switch libraryTab {
        case 0: // Listas
            List {
                Button {
                    showNewPlaylist = true
                } label: {
                    Label("Crear nueva lista", systemImage: "plus.circle.fill")
                        .foregroundColor(theme.currentAccentColor)
                }

                if !accountPlaylists.isEmpty {
                    Section("Listas de tu cuenta") {
                        ForEach(accountPlaylists) { item in
                            NavigationLink {
                                DetailView(item: item)
                            } label: {
                                BrowseRow(item: item)
                            }
                        }
                    }
                }

                ForEach(library.playlists) { playlist in
                    Button {
                        openedPlaylist = playlist
                        showPlaylist = true
                    } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name).font(.headline).foregroundColor(.primary)
                                    Text("\(playlist.songs.count) canciones").font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            showRenamePlaylist = playlist
                            renamePlaylistName = playlist.name
                        } label: {
                            Label("Renombrar", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            library.deletePlaylist(playlist)
                        } label: {
                            Label("Eliminar", systemImage: "trash")
                        }
                    }
                }
                .onDelete { offsets in
                    for i in offsets { library.deletePlaylist(library.playlists[i]) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)

        case 1: // Artistas
            List {
                if library.savedArtists.isEmpty {
                    Text("Sigue artistas desde sus páginas para tenerlos aquí.")
                        .foregroundColor(.secondary)
                        .padding(.top, 20)
                } else {
                    ForEach(library.savedArtists) { item in
                        NavigationLink {
                            DetailView(item: item)
                        } label: {
                            BrowseRow(item: item)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)

        case 2: // Álbumes
            List {
                if library.savedAlbums.isEmpty {
                    Text("Guarda álbumes desde su página de detalle.")
                        .foregroundColor(.secondary)
                        .padding(.top, 20)
                } else {
                    ForEach(library.savedAlbums) { item in
                        NavigationLink {
                            DetailView(item: item)
                        } label: {
                            BrowseRow(item: item)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)

        case 3: // Favoritos
            let favoriteSongs = library.mergedFavorites(with: likedSongs)
            List {
                if favoriteSongs.isEmpty {
                    Text("Toca la estrella o el corazón de cualquier canción para añadirla a favoritos.")
                        .foregroundColor(.secondary)
                        .padding(.top, 20)
                } else {
                    HStack {
                        PlayQueueButton(songs: favoriteSongs, shuffle: false, title: "Reproducir todo", systemImage: "play.fill")
                            .buttonStyle(.borderedProminent)
                            .tint(theme.currentAccentColor)

                        PlayQueueButton(songs: favoriteSongs, shuffle: true, title: "Aleatorio", systemImage: "shuffle")
                            .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)

                    ForEach(favoriteSongs) { song in
                        SongRow(song: song, queue: favoriteSongs)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)

        case 4: // Descargas
            List {
                if library.downloads.isEmpty {
                    Text("Tus descargas están en Biblioteca, en Descargas.")
                        .foregroundColor(.secondary)
                        .padding(.top, 20)
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(library.downloads.count) canciones descargadas")
                                .font(.headline)
                            Text("Espacio usado: \(library.formattedSize(library.downloadsSizeBytes()))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            showClearDownloads = true
                        } label: {
                            Text("Borrar todo")
                                .font(.caption)
                        }
                    }
                    .padding(.vertical, 4)

                    ForEach(library.downloads) { song in
                        SongRow(song: song, queue: library.downloads)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)

        default: // Historial
            List {
                if library.history.isEmpty {
                    Text("Las canciones que escuches aparecerán aquí.")
                        .foregroundColor(.secondary)
                        .padding(.top, 20)
                } else {
                    HStack {
                        Text("\(library.history.count) escuchadas")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Borrar historial", role: .destructive) {
                            showClearHistory = true
                        }
                        .font(.subheadline)
                        .foregroundColor(theme.currentAccentColor)
                    }
                    .padding(.vertical, 4)

                    ForEach(library.history) { entry in
                        HistoryPlayRow(entry: entry)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

struct DownloadsLibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager

    var body: some View {
        List {
            if library.downloads.isEmpty {
                Text("Todavía no hay descargas. En el reproductor, abre los tres puntos y toca Descargar.")
                    .foregroundColor(.secondary)
            } else {
                ForEach(library.downloads) { song in
                    SongRow(song: song, queue: library.downloads)
                }
                .onDelete { offsets in
                    for index in offsets {
                        library.removeDownload(library.downloads[index])
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .plaviaBackground()
        .navigationTitle("Descargas")
    }
}

struct LocalMusicView: View {
    @EnvironmentObject private var player: PlayerManager
    @State private var songs: [Song] = []
    @State private var status = "Buscando música en este iPhone…"

    var body: some View {
        List {
            if songs.isEmpty {
                Text(status)
                    .foregroundColor(.secondary)
            } else {
                ForEach(songs) { song in
                    SongRow(song: song, queue: songs)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .plaviaBackground()
        .navigationTitle("Música local")
        .task { await load() }
    }

    private func load() async {
        let allowed = await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard allowed == .authorized else {
            status = "Permite el acceso a la música del iPhone para verla aquí."
            return
        }
        let items = MPMediaQuery.songs().items ?? []
        songs = items.compactMap { item in
            guard let url = item.assetURL else { return nil }
            let title = item.title ?? "Sin título"
            let artist = item.artist ?? ""
            return Song(
                videoId: "local-\(item.persistentID)",
                title: title,
                artist: artist,
                duration: item.playbackDuration,
                isDownloaded: true,
                localPath: url.absoluteString
            )
        }
        if songs.isEmpty {
            status = "No hay canciones en la biblioteca de este iPhone."
        }
    }
}

struct LikedSongsView: View {
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var loader = LikedSongsLoader()

    private var songs: [Song] {
        library.mergedFavorites(with: loader.remoteSongs)
    }

    var body: some View {
        List {
            if !songs.isEmpty {
                PlayQueueButton(songs: songs, shuffle: false, title: "Reproducir", systemImage: "play.fill")
            }
            ForEach(songs) { song in
                SongRow(song: song, queue: songs)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .plaviaBackground()
        .navigationTitle("Canciones que me gustan")
        .overlay {
            if songs.isEmpty {
                VStack(spacing: 12) {
                    Text(loader.message)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    if loader.finished {
                        Button("Reintentar") { loader.load(force: true) }
                            .buttonStyle(.bordered)
                    }
                }
                .padding()
            }
        }
        .task { loader.load(force: false) }
        .onAppear { loader.load(force: false) }
    }
}

@MainActor
final class LikedSongsLoader: ObservableObject {
    @Published private(set) var remoteSongs: [Song] = []
    @Published private(set) var finished = false
    @Published private(set) var message = "Cargando…"
    private var task: Task<Void, Never>?

    func load(force: Bool) {
        if !force, task != nil { return }
        task?.cancel()
        finished = false
        message = "Cargando…"
        task = Task {
            let local = LibraryStore.shared.favorites
            if let remote = try? await InnerTube.shared.accountSongs(), !remote.isEmpty {
                remoteSongs = remote
                finished = true
                message = ""
                return
            }
            if Task.isCancelled { return }
            remoteSongs = []
            finished = true
            if !local.isEmpty {
                message = ""
            } else if AccountStore.shared.signedIn {
                message = "Marca canciones con la estrella para verlas aquí."
            } else {
                message = "Inicia sesión o marca canciones con la estrella para verlas aquí."
            }
        }
    }
}

private struct PlayQueueButton: View {
    @EnvironmentObject private var player: PlayerManager
    let songs: [Song]
    let shuffle: Bool
    let title: String
    let systemImage: String

    var body: some View {
        Button {
            let queue = shuffle ? songs.shuffled() : songs
            player.playQueue(queue)
        } label: {
            Label(title, systemImage: systemImage)
        }
    }
}

private struct HistoryPlayRow: View {
    @EnvironmentObject private var player: PlayerManager
    let entry: HistoryEntry

    var body: some View {
        Button {
            player.play(entry.song)
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: entry.song.thumbnailURL) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() }
                    else { Color.gray.opacity(0.3) }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.song.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(entry.song.artist).font(.system(size: 12)).foregroundColor(.secondary).lineLimit(1)
                }
                Spacer()
                Text(entry.playedAt, style: .time)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

struct PlaylistDetailView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerManager
    @ObservedObject var theme = ThemeManager.shared
    let playlist: Playlist

    var body: some View {
        let songs = library.songs(of: playlist)
        List {
            if !songs.isEmpty {
                HStack {
                    Button {
                        player.playQueue(songs)
                    } label: {
                        Label("Reproducir", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.currentAccentColor)

                    Button {
                        player.playQueue(songs.shuffled())
                    } label: {
                        Label("Aleatorio", systemImage: "shuffle")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 4)
            }

            ForEach(songs) { song in
                SongRow(song: song, queue: songs)
            }
            .onDelete { offsets in
                for i in offsets {
                    library.removeSong(songs[i], from: playlist)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .plaviaBackground()
        .navigationTitle(playlist.name)
        .overlay {
            if songs.isEmpty {
                Text("Lista vacía. Agrega canciones desde su menú.")
                    .foregroundColor(.secondary)
                    .padding()
            }
        }
    }
}

// MARK: - Pantalla de Ajustes (SettingsView) — Las 11 Categorías de Android v1.14

struct SettingsView: View {
    @ObservedObject private var account = AccountStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("greetingName") private var greetingName = ""
    @AppStorage("showHomeGreeting") private var showHomeGreeting = true
    @AppStorage("dolbyAtmos") private var dolbyAtmos = false
    @AppStorage("directSourceStream") private var directSourceStream = true
    @State private var settingsQuery = ""
    @State private var showSupport = false
    @State private var showAppearance = false
    @State private var showCustomizeHome = false
    @State private var showConnect = false
    @State private var showListenTogether = false
    @State private var supportMailPending = false
    @State private var supportMailLeft = false
    @State private var showSupportMailOpened = false

    /// Misma URL y apertura que Android `Intent.ACTION_VIEW` en SettingsSheet.
    private static let githubSponsorsURL = URL(string: "https://github.com/sponsors/bsolutionrd")!

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                Section {
                    TextField("Search settings", text: $settingsQuery)
                }
                Section {
                    NavigationLink {
                        AccountSettingsView()
                    } label: {
                        HStack(spacing: 12) {
                            ProfileAvatar(size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Cuenta e integraciones")
                                Text(account.signedIn ? (account.channelName.isEmpty ? account.accountName : account.channelName) : "Sin sesión")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    NavigationLink {
                        ListenTogetherLimitView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Escuchar juntos")
                            Text("Comparte un código para escuchar la misma música al mismo tiempo")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    NavigationLink {
                        ConnectSettingsView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Conectar al PC")
                            Text(LanConnect.shared.enabled
                                  ? LanConnect.shared.statusLine
                                  : "Teléfono ↔ PC en la misma red (LAN)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    }
                    NavigationLink {
                        ResonanceSettingsView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.text("resonance"))
                            Text(L10n.text("resonance_login_description"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                Section("CALIDAD DE AUDIO") {
                    NavigationLink("Fuentes") { SourcesScreen() }
                    Toggle("Transmisión directa desde la fuente", isOn: $directSourceStream)
                    HStack {
                        Text("Con Wi-Fi")
                        Spacer()
                        Text("Sin pérdida").foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Con datos móviles")
                        Spacer()
                        Text("EN USO")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Capsule())
                        Text("Sin pérdida").foregroundColor(.secondary)
                    }
                    Toggle("Dolby Atmos", isOn: $dolbyAtmos)
                    Text("AVPlayer reproduce un solo mp4. El interruptor se guarda, pero iOS no cambia el stream a Dolby Atmos.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Section("Saludo en el Home") {
                    Toggle("Saludo en el Home", isOn: $showHomeGreeting)
                    TextField("Nombre para el saludo", text: $greetingName)
                }

                Section {
                    SettingsCategoryRow(icon: "arrow.down.circle.fill", title: "Descargas") {
                        DownloadsSettingsView()
                    }
                    SettingsCategoryRow(icon: "play.circle.fill", title: "Reproducción") {
                        PlaybackSettingsView()
                    }
                    SettingsCategoryRow(icon: "video.fill", title: "Content Preferences") {
                        ContentSettingsView()
                    }
                    SettingsCategoryRow(icon: "paintpalette.fill", title: "Apariencia") {
                        AppearanceSettingsView()
                    }
                    SettingsCategoryRow(icon: "gauge.with.dots.needle.67percent", title: "Rendimiento") {
                        PerformanceSettingsView()
                    }
                    SettingsCategoryRow(icon: "music.note.list", title: "Música local") {
                        LocalMusicSettingsView()
                    }
                    SettingsCategoryRow(icon: "internaldrive.fill", title: "Almacenamiento") {
                        StorageSettingsView()
                    }
                    SettingsCategoryRow(icon: "lock.fill", title: "Privacidad") {
                        PrivacySettingsView()
                    }
                    SettingsCategoryRow(icon: "person.crop.circle.fill", title: "Copia de seguridad y restauración") {
                        YourDataSettingsView()
                    }
                    SettingsCategoryRow(icon: "ellipsis.circle.fill", title: "Varios") {
                        MiscellaneousSettingsView()
                    }
                    SettingsCategoryRow(icon: "globe", title: "Idioma") {
                        LanguageSettingsView()
                    }
                }

                // Android SettingsSheet: grupo APOYA debajo de la lista de categorías.
                Section("APOYA A PLAVIA") {
                    Button {
                        UIApplication.shared.open(Self.githubSponsorsURL)
                    } label: {
                        Label("Si Plavia te gusta, apóyala en GitHub Sponsors", systemImage: "heart.fill")
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button {
                        showSupport = true
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Soporte")
                                Text("Escríbenos si tienes un problema o una idea")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        } icon: {
                            Image(systemName: "heart.fill")
                        }
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id("settingsSupport")
                }

                // Colofón oficial de versión y enlaces
                Section {
                    VStack(alignment: .center, spacing: 8) {
                        Image("PlaviaLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 28)

                        Text("Plavia \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.24")")
                            .font(.system(size: 14, weight: .bold))

                        HStack(spacing: 8) {
                            Link("GitHub", destination: URL(string: "https://github.com/bsolutionrd/Plavia")!)
                            Text("·")
                            Link("Developer", destination: URL(string: "https://github.com/bsolutionrd")!)
                            Text("·")
                            Link("Discord", destination: URL(string: "https://discord.gg/pDdKfrdHY6")!)
                            Text("·")
                            Link("Website", destination: URL(string: "https://plavia.perezsystems.com")!)
                        }
                        .font(.system(size: 12, weight: .semibold))

                        Text("~YouTube Music & Listen Together Backend")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Text("4d549077 · 2026-11-26 21:35 · prod/release")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .id("settingsFooter")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .plaviaBackground()
            .navigationTitle("Ajustes")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .accessibilityLabel("Atrás")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("plavia.scrollSettings"))) { note in
                let target = (note.object as? String) ?? "settingsFooter"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    withAnimation { proxy.scrollTo(target, anchor: .center) }
                }
            }
            .onAppear {
                if UserDefaults.standard.bool(forKey: "debugOpenSupport") {
                    UserDefaults.standard.set(false, forKey: "debugOpenSupport")
                    showSupport = true
                }
                if UserDefaults.standard.bool(forKey: "debugOpenAppearance") {
                    UserDefaults.standard.set(false, forKey: "debugOpenAppearance")
                    showAppearance = true
                }
                if UserDefaults.standard.bool(forKey: "debugOpenCustomizeHome") {
                    UserDefaults.standard.set(false, forKey: "debugOpenCustomizeHome")
                    showCustomizeHome = true
                }
                if UserDefaults.standard.bool(forKey: "debugOpenConnect") {
                    UserDefaults.standard.set(false, forKey: "debugOpenConnect")
                    showConnect = true
                }
                if UserDefaults.standard.bool(forKey: "debugOpenListenTogether") {
                    UserDefaults.standard.set(false, forKey: "debugOpenListenTogether")
                    showListenTogether = true
                }
            }
            .onReceive(Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()) { _ in
                if UserDefaults.standard.bool(forKey: "debugOpenSupport") {
                    UserDefaults.standard.set(false, forKey: "debugOpenSupport")
                    showSupport = true
                }
                if UserDefaults.standard.bool(forKey: "debugOpenAppearance") {
                    UserDefaults.standard.set(false, forKey: "debugOpenAppearance")
                    showAppearance = true
                }
                if UserDefaults.standard.bool(forKey: "debugOpenCustomizeHome") {
                    UserDefaults.standard.set(false, forKey: "debugOpenCustomizeHome")
                    showCustomizeHome = true
                }
                if UserDefaults.standard.bool(forKey: "debugOpenConnect") {
                    UserDefaults.standard.set(false, forKey: "debugOpenConnect")
                    showConnect = true
                }
                if UserDefaults.standard.bool(forKey: "debugOpenListenTogether") {
                    UserDefaults.standard.set(false, forKey: "debugOpenListenTogether")
                    showListenTogether = true
                }
            }
            }
        }
        .sheet(isPresented: $showSupport) {
            SupportSheet(
                onMailOpening: {
                    supportMailPending = true
                    supportMailLeft = false
                },
                onMailCancelled: {
                    supportMailPending = false
                    supportMailLeft = false
                }
            )
        }
        .onChange(of: scenePhase) { phase in
            // Android ON_PAUSE / ON_RESUME alrededor del correo.
            if phase == .inactive || phase == .background {
                if supportMailPending { supportMailLeft = true }
            } else if phase == .active {
                if supportMailPending && supportMailLeft {
                    showSupportMailOpened = true
                    supportMailPending = false
                    supportMailLeft = false
                }
            }
        }
        .alert(
            "",
            isPresented: $showSupportMailOpened
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Abrimos tu correo con el mensaje. Si no lo enviaste, puedes volver a Soporte.")
        }
        .sheet(isPresented: $showAppearance) {
            NavigationStack { AppearanceSettingsView() }
        }
        .sheet(isPresented: $showCustomizeHome) {
            CustomizeHomeSheet()
        }
        .sheet(isPresented: $showConnect) {
            NavigationStack { ConnectSettingsView() }
        }
        .sheet(isPresented: $showListenTogether) {
            NavigationStack { ListenTogetherLimitView() }
        }
    }
}

struct ListenTogetherLimitView: View {
    @ObservedObject private var store = ListenTogetherStore.shared
    @State private var savedFlash = false

    var body: some View {
        Form {
            Section {
                Text("Comparte un código para escuchar la misma música al mismo tiempo. En iOS la sincronía de sala aún no replica el reproductor; el servidor lo eliges tú.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Section {
                TextField("https://tu-servidor.ejemplo", text: $store.draftServerURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                if let msg = store.validationMessage {
                    Text(msg).font(.caption).foregroundColor(.red)
                }
                if let active = store.effectiveServerBase {
                    Text("Activo: \(active)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("Sin servidor (vacío). No se usa ningún host de terceros.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } header: {
                Text("Servidor personalizado")
            } footer: {
                Text("Solo el origen (https://host). Sin ruta, query ni fragmento. Nunca se hardcodea un servidor de BitChord.")
            }
            Section {
                Button("Guardar servidor") {
                    savedFlash = store.saveDraft()
                }
                if !(store.customServerURL.isEmpty) {
                    Button("Quitar servidor", role: .destructive) {
                        store.clearServer()
                    }
                }
            }
            if savedFlash {
                Section {
                    Text("Servidor guardado.").font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Escuchar juntos")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ConnectSettingsView: View {
    @ObservedObject private var connect = LanConnect.shared
    @State private var editingName = false
    @State private var nameDraft = ""

    var body: some View {
        Form {
            Section {
                Toggle("Visible en la red", isOn: Binding(
                    get: { connect.enabled },
                    set: { connect.setEnabled($0) }
                ))
                Text(connect.statusLine)
                    .font(.caption)
                    .foregroundColor(.secondary)
            } header: {
                Text("Connect teléfono ↔ PC")
            } footer: {
                Text("WebSocket LAN puerto \(ConnectProtocol.defaultPort)\(ConnectProtocol.path). mDNS \(ConnectProtocol.serviceType) (Plavia). Sin servidores externos.")
            }
            Section("Este teléfono") {
                if editingName {
                    TextField("Nombre", text: $nameDraft)
                    Button("Listo") {
                        connect.setDeviceName(nameDraft)
                        editingName = false
                    }
                } else {
                    Button {
                        nameDraft = connect.deviceName
                        editingName = true
                    } label: {
                        HStack {
                            Text("Nombre")
                            Spacer()
                            Text(connect.deviceName).foregroundColor(.secondary)
                        }
                    }
                }
            }
            if !connect.peers.isEmpty {
                Section("Conectados ahora") {
                    ForEach(connect.peers) { peer in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.name)
                            Text("\(peer.platform) · \(peer.form)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            if !connect.paired.isEmpty {
                Section("Emparejados") {
                    ForEach(connect.paired) { device in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(device.name)
                                Text(device.platform).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Olvidar", role: .destructive) {
                                connect.forgetPaired(device.id)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Conectar al PC")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "Emparejar PC",
            isPresented: Binding(
                get: { connect.pairing != nil },
                set: { if !$0 { connect.declinePairing() } }
            )
        ) {
            Button("Aceptar") { connect.acceptPairing() }
            Button("Rechazar", role: .cancel) { connect.declinePairing() }
        } message: {
            if let p = connect.pairing {
                Text("\(p.name) quiere emparejarse. Código \(p.code) — debe coincidir en ambos lados.")
            }
        }
    }
}

struct SettingsCategoryRow<Destination: View>: View {
    let icon: String
    let title: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            Label(title, systemImage: icon)
        }
    }
}

// MARK: 1. Descargas
struct DownloadsSettingsView: View {
    @AppStorage("downloadQuality") private var downloadQuality: DownloadQuality = .high
    @AppStorage("wifiOnlyDownloads") private var wifiOnlyDownloads = false

    var body: some View {
        Form {
            Section("Calidad de descarga") {
                Picker("Calidad", selection: $downloadQuality) {
                    ForEach(DownloadQuality.allCases, id: \.self) { q in
                        Text(q.rawValue).tag(q)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section {
                Toggle("Descargar solo con Wi-Fi", isOn: $wifiOnlyDownloads)
                Text("Evita el consumo de datos móviles durante las descargas.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Descargas")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 2. Reproducción
struct PlaybackSettingsView: View {
    @AppStorage("audioQuality") private var qualityWifi: AudioQuality = .high
    @AppStorage("audioQualityCellular") private var qualityCellular: AudioQuality = .medium
    @AppStorage("countListening") private var countListening = true
    @AppStorage("preferMusicOnly") private var preferMusicOnly = true
    @AppStorage("autoPlayOnBluetooth") private var autoPlayOnBluetooth = false
    @AppStorage("keepScreenOn") private var keepScreenOn = false
    @AppStorage("showListenTogetherButton") private var showListenTogetherButton = true
    @State private var showAudioOutput = false

    var body: some View {
        Form {
            Section {
                Button("Salida de audio") { showAudioOutput = true }
            }
            Section("Calidad de audio") {
                Picker("Con Wi-Fi", selection: $qualityWifi) {
                    ForEach(AudioQuality.allCases, id: \.self) { q in Text(q.rawValue).tag(q) }
                }
                Picker("Con datos móviles", selection: $qualityCellular) {
                    ForEach(AudioQuality.allCases, id: \.self) { q in Text(q.rawValue).tag(q) }
                }
                Text("La calidad Alta reproduce streams Opus a 160–256 kbps. Media usa AAC a 128 kbps.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section {
                Toggle("Preferir solo música (no el videoclip)", isOn: $preferMusicOnly)
                Toggle("Reanudar al conectar Bluetooth", isOn: $autoPlayOnBluetooth)
                Toggle("Mantener pantalla encendida en el reproductor", isOn: $keepScreenOn)
                Toggle("Mostrar Escuchar juntos en el reproductor", isOn: $showListenTogetherButton)
            }
            Section {
                Toggle("Contar mis escuchas en vivo", isOn: $countListening)
                Text("Envía un latido anónimo cada 30 s para el contador global en vivo de Plavia.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Reproducción")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAudioOutput) {
            AudioOutputSheet()
                .presentationDetents([.medium, .large])
        }
    }
}

// MARK: 3. Contenido
struct ContentSettingsView: View {
    @AppStorage("showVideoButton") private var showVideoButton = true
    @AppStorage("showLyrics") private var showLyrics = true
    @AppStorage("disableArtistVideo") private var disableArtistVideo = false
    @AppStorage("hideHomeChips") private var hideHomeChips = false

    var body: some View {
        Form {
            Section {
                Toggle("Mostrar botón de video en el reproductor", isOn: $showVideoButton)
                Toggle("Mostrar pestaña de letras en el reproductor", isOn: $showLyrics)
                Toggle("Desactivar video de artista en bucle", isOn: $disableArtistVideo)
                Toggle("Ocultar chips de categorías en Inicio", isOn: $hideHomeChips)
                Text("Los videos se obtienen de YouTube Music y las letras sincronizadas de ANDROID_MUSIC y LRCLIB.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Contenido")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 4. Apariencia (Temas, Color de Acento e Icono de App)
struct AppearanceSettingsView: View {
    @ObservedObject var theme = ThemeManager.shared
    @AppStorage("greetingName") private var greetingName = ""
    @AppStorage("selectedAppIcon") private var selectedAppIcon = "Predeterminado"
    @AppStorage("show_speed_dial") private var showSpeedDial = false
    @AppStorage("liquid_glass") private var liquidGlass = true
    @AppStorage("liquid_glass_frost") private var liquidGlassFrost = false
    @AppStorage("player_theme") private var playerTheme = PlayerTheme.simple.rawValue
    @AppStorage("haptics_enabled") private var hapticsEnabled = true
    @AppStorage("hidePlayerHandle") private var hidePlayerHandle = false
    @AppStorage("coverArt43") private var coverArt43 = false
    @State private var showCustomizeHome = false

    var body: some View {
        Form {
            Section("Tema de la app") {
                Picker("Tema", selection: $theme.theme) {
                    ForEach(AppTheme.allCases) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                Text("«Predeterminado» es negro puro (#000000) y «Darkify Color» aplica fondo #151515 con el disco a color.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Color de acento") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 14) {
                    ForEach(AccentPreset.allCases) { preset in
                        ZStack {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 38, height: 38)
                            if theme.accent == preset {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(.white)
                            }
                        }
                        .onTapGesture {
                            theme.accent = preset
                        }
                    }
                }
                .padding(.vertical, 8)
                Text("Preset activo: \(theme.accent.rawValue)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Icono de la aplicación") {
                HStack(spacing: 16) {
                    // Predeterminado
                    VStack(spacing: 6) {
                        Image("PlaviaDisk")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 56, height: 56)
                            .background(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(selectedAppIcon == "Predeterminado" ? theme.currentAccentColor : Color.clear, lineWidth: 2)
                            )
                        Text("Predeterminado")
                            .font(.caption2)
                            .fontWeight(selectedAppIcon == "Predeterminado" ? .bold : .regular)
                    }
                    .onTapGesture {
                        selectedAppIcon = "Predeterminado"
                        UIApplication.shared.setAlternateIconName(nil)
                    }

                    // Darkify Color
                    VStack(spacing: 6) {
                        Image("PlaviaDisk")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 56, height: 56)
                            .background(Color(red: 0x15/255.0, green: 0x15/255.0, blue: 0x15/255.0))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(selectedAppIcon == "Darkify Color" ? theme.currentAccentColor : Color.clear, lineWidth: 2)
                            )
                        Text("Darkify Color")
                            .font(.caption2)
                            .fontWeight(selectedAppIcon == "Darkify Color" ? .bold : .regular)
                    }
                    .onTapGesture {
                        selectedAppIcon = "Darkify Color"
                        UIApplication.shared.setAlternateIconName("DarkifyColor")
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Saludo en Inicio") {
                TextField("Tu nombre (para el saludo)", text: $greetingName)
                Text("Deja vacío para usar el saludo sin nombre.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(L10n.text("customize_home")) {
                Button {
                    showCustomizeHome = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("customize_home"))
                            .foregroundColor(.primary)
                        Text(L10n.text("customize_home_subtitle"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Toggle(L10n.text("speed_dial"), isOn: $showSpeedDial)
                Text(L10n.text("speed_dial_subtitle"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(L10n.text("player_theme")) {
                Picker(L10n.text("player_theme"), selection: $playerTheme) {
                    ForEach(PlayerTheme.allCases) { theme in
                        Text(L10n.text(theme.titleKey)).tag(theme.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                Text(playerThemeSubtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Toggle(L10n.text("liquid_glass"), isOn: $liquidGlass)
                Text(L10n.text("liquid_glass_subtitle"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                if liquidGlass {
                    Toggle("Mejor rendimiento del cristal (frost)", isOn: $liquidGlassFrost)
                    Text("Usa un frosted material más barato en vez del efecto lente.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section("Reproductor") {
                Toggle("Ocultar asa del reproductor", isOn: $hidePlayerHandle)
                Toggle("Portada 4:3 a pantalla completa", isOn: $coverArt43)
            }

            Section {
                Toggle(L10n.text("haptic_feedback"), isOn: $hapticsEnabled)
                Text(L10n.text("haptic_feedback_subtitle"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Apariencia")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showCustomizeHome) {
            CustomizeHomeSheet()
        }
        .onAppear {
            if UserDefaults.standard.bool(forKey: "debugOpenCustomizeHome") {
                UserDefaults.standard.set(false, forKey: "debugOpenCustomizeHome")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    showCustomizeHome = true
                }
            }
        }
        .onReceive(Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()) { _ in
            if UserDefaults.standard.bool(forKey: "debugOpenCustomizeHome") {
                UserDefaults.standard.set(false, forKey: "debugOpenCustomizeHome")
                showCustomizeHome = true
            }
        }
    }

    private var playerThemeSubtitle: String {
        switch PlayerTheme(rawValue: playerTheme) ?? .simple {
        case .default: return L10n.text("player_theme_default_subtitle")
        case .legacy: return L10n.text("player_theme_legacy_subtitle")
        case .simple: return L10n.text("player_theme_simple_subtitle")
        }
    }
}

// MARK: 5. Rendimiento
struct PerformanceSettingsView: View {
    @AppStorage("coverQuality") private var coverQuality = "Alta"

    var body: some View {
        Form {
            Section("Calidad de carátulas") {
                Picker("Carátulas", selection: $coverQuality) {
                    Text("Alta").tag("Alta")
                    Text("Media").tag("Media")
                }
                .pickerStyle(.segmented)
                Text("Media reduce el tamaño de las carátulas descargadas y optimiza el consumo de datos.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Rendimiento")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 6. Música local
struct LocalMusicSettingsView: View {
    var body: some View {
        Form {
            Section {
                Text("En iOS, por limitaciones del sandbox de Apple, no es posible escanear carpetas del sistema. Tus canciones locales viven en Biblioteca: Favoritos, Listas, Descargas e Historial.")
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Música local")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 7. Almacenamiento
struct StorageSettingsView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var showClearDownloads = false
    @State private var cacheCleared = false

    var body: some View {
        Form {
            Section("Espacio usado") {
                HStack {
                    Text("Descargas de audio")
                    Spacer()
                    Text(library.formattedSize(library.downloadsSizeBytes()))
                        .foregroundColor(.secondary)
                }
            }
            Section {
                Button("Borrar todas las descargas", role: .destructive) { showClearDownloads = true }
                Button("Borrar caché de imágenes y streams") {
                    library.clearCache()
                    cacheCleared = true
                }
                if cacheCleared {
                    Text("Caché borrado exitosamente.").font(.caption).foregroundColor(.green)
                }
            }
        }
        .navigationTitle("Almacenamiento")
        .navigationBarTitleDisplayMode(.inline)
        .alert("¿Borrar todas las descargas?", isPresented: $showClearDownloads) {
            Button("Borrar", role: .destructive) { library.removeAllDownloads() }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

// MARK: 8. Privacidad
struct PrivacySettingsView: View {
    @AppStorage("countListening") private var countListening = true
    @State private var historyCleared = false

    var body: some View {
        Form {
            Section("Estadísticas en vivo") {
                Toggle("Contar mis escuchas en vivo", isOn: $countListening)
                Text("Envía latidos anónimos de reproducción al servidor https://perezsystems.com/plavia-stats/. Ningún dato personal es almacenado.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section("Historiales") {
                Button("Borrar historial de búsqueda") {
                    UserDefaults.standard.removeObject(forKey: "searchHistory")
                    historyCleared = true
                }
                Button("Borrar historial de reproducción") {
                    LibraryStore.shared.clearHistory()
                    historyCleared = true
                }
                if historyCleared {
                    Text("Historial borrado.").font(.caption).foregroundColor(.green)
                }
            }
        }
        .navigationTitle("Privacidad")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 9. Tus datos
struct YourDataSettingsView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var showShare = false
    @State private var exportURL: URL?
    @State private var showClearAll = false

    var body: some View {
        Form {
            Section {
                Button("Exportar mis datos (JSON)") {
                    exportURL = library.exportDataURL()
                    showShare = exportURL != nil
                }
                Text("Exporta favoritos, listas creadas, descargas e historial en un archivo JSON.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section {
                Button("Borrar todos mis datos", role: .destructive) { showClearAll = true }
                Text("Elimina permanentemente listas, favoritos, historial y canciones descargadas.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Tus datos")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showShare) {
            if let exportURL { ShareSheet(items: [exportURL]) }
        }
        .alert("¿Borrar todos tus datos?", isPresented: $showClearAll) {
            Button("Borrar todo", role: .destructive) { library.clearAllData() }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

// MARK: 10. Miscelánea
struct MiscellaneousSettingsView: View {
    @ObservedObject var theme = ThemeManager.shared

    var body: some View {
        Form {
            Section("Acerca de Plavia") {
                HStack { Text("Versión"); Spacer(); Text("1.14 (46)").foregroundColor(.secondary) }
                Link("Plavia en GitHub", destination: URL(string: "https://github.com/bsolutionrd/Plavia")!)
                Link("Sitio web oficial", destination: URL(string: "https://plavia.perezsystems.com")!)
                Link("Servidor de estadísticas", destination: URL(string: "https://perezsystems.com/plavia-stats/")!)
                Text("Plavia es un cliente nativo no oficial de YouTube Music, fork de BitChord (GPL-3.0).")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Miscelánea")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 11. Idioma
struct LanguageSettingsView: View {
    @AppStorage("contentLanguage") private var contentLanguage = "es"
    @AppStorage("app_language") private var appLanguage = "es"

    var body: some View {
        Form {
            Section("Idioma de la app y del catálogo") {
                Picker("Idioma", selection: $contentLanguage) {
                    Text("Español").tag("es")
                    Text("English").tag("en")
                    Text("فارسی").tag("fa")
                    Text("Svenska").tag("sv")
                }
                Text("Español, inglés, persa y sueco. El catálogo de YouTube Music usa el mismo código.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Idioma")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if UserDefaults.standard.string(forKey: "app_language") == nil {
                appLanguage = contentLanguage
            } else {
                contentLanguage = appLanguage
            }
        }
        .onChange(of: contentLanguage) { value in
            appLanguage = value
        }
    }
}

// MARK: - Tarjeta de Álbum o Canción en cuadrícula
struct SongCard: View {
    @EnvironmentObject var player: PlayerManager
    let song: Song
    let queue: [Song]

    var body: some View {
        Button { player.play(song, in: queue) } label: {
            VStack(alignment: .leading, spacing: 6) {
                AsyncImage(url: song.thumbnailURL) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    default: Color.gray.opacity(0.3)
                    }
                }
                .frame(width: 140, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                Text(song.title).lineLimit(1).font(.system(size: 14, weight: .semibold))
                Text(song.artist).lineLimit(1).font(.system(size: 12)).foregroundColor(.secondary)
            }
            .frame(width: 140, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Tarjeta de destino de navegación
struct BrowseCard: View {
    let item: BrowseItem

    var body: some View {
        NavigationLink {
            DetailView(item: item)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                AsyncImage(url: item.thumbnailURL) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    default: Color.gray.opacity(0.3)
                    }
                }
                .frame(width: 140, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                Text(item.title).lineLimit(1).font(.system(size: 14, weight: .semibold))
                Text(item.subtitle.isEmpty ? (item.type == .artist ? "Artista" : "Álbum") : item.subtitle)
                    .lineLimit(1)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            .frame(width: 140, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}

struct HomeItemCard: View {
    @EnvironmentObject var player: PlayerManager
    let item: HomeItem

    var body: some View {
        switch item {
        case .song(let song):
            SongCard(song: song, queue: [song])
        case .browse(let browse):
            BrowseCard(item: browse)
        }
    }
}

// MARK: - "Ver todo" de un estante
struct ShelfAllView: View {
    let title: String
    let items: [HomeItem]
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(items) { item in
                    HomeItemCard(item: item)
                }
            }
            .padding()
            .padding(.bottom, 16)
        }
        .plaviaBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Compartir (UIActivityViewController)
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
