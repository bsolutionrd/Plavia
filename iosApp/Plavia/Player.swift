import Foundation
import AVFoundation
import MediaPlayer

// MARK: - Reproductor (AVPlayer + cola + Now Playing + controles remotos)
//
// Radio: al terminar la cola, pide más canciones con /next (mix RDAMVM).
// Temporizador: apaga la reproducción a los 15/30/45/60 minutos o al
// terminar la canción. Cada canción que empieza a sonar queda en el
// historial de la biblioteca.

@MainActor
final class PlayerManager: ObservableObject {
    static let shared = PlayerManager()

    enum RepeatMode: String, CaseIterable {
        case off = "No repetir"
        case all = "Repetir todo"
        case one = "Repetir una"
    }

    @Published var queue: [Song] = []
    @Published var currentIndex: Int?
    @Published var isPlaying = false {
        didSet {
            LiveStats.shared.onPlaybackChanged(isPlaying: isPlaying)
        }
    }
    @Published var progress: Double = 0
    @Published var duration: Double = 0
    @Published var isLoading = false
    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published var radioMode = false
    @Published var sleepTimer: SleepTimerOption = .off
    @Published var sleepTimerRemaining: TimeInterval?
    /// Etiqueta de calidad (Android LosslessOrStats / PlayingQuality).
    @Published var playingQuality: PlayingQuality?
    @Published var isUpgradingQuality = false

    private var claimedFormat: StreamClaimedFormat?
    private var qualitySourceName: String?
    private var itemStatusObserver: NSKeyValueObservation?
    private var timeControlObserver: NSKeyValueObservation?

    /// De dónde salió el stream del intento en curso: decide el reintento
    /// cuando AVPlayer lo rechaza (addon → YouTube; YouTube → re-resolver).
    private enum StreamOrigin { case download, addon, youtube }
    /// normal: addon con presupuesto y luego YouTube. youtubeFallback: el
    /// stream del addon falló, directo a YouTube. youtubeRetry: YouTube
    /// falló una vez, se re-resuelve (URL fresca) una sola vez más.
    private enum LoadAttempt { case normal, youtubeFallback, youtubeRetry }

    private var loadTask: Task<Void, Never>?
    /// Cada carga nueva invalida la anterior: un tap rápido en una playlist
    /// ya no puede ser pisado por la resolución lenta de la canción previa.
    private var loadGeneration = 0
    /// Intención del usuario, separada de `isPlaying` (que refleja
    /// `timeControlStatus`): pausar mientras carga no se pierde al llegar
    /// el stream, y el icono no miente con un item muerto.
    private var wantsPlayback = false
    private var resumeAfterInterruption = false
    /// Saltos seguidos por fallo: al llegar al límite se para en vez de
    /// recorrer la cola entera en silencio.
    private var consecutiveFailures = 0
    private var failureHandledGeneration = -1
    private static let maxConsecutiveFailures = 5
    /// Presupuesto total para los addons antes de arrancar con YouTube.
    private static let addonBudgetSeconds: Double = 5

    var currentSong: Song? {
        guard let i = currentIndex, queue.indices.contains(i) else { return nil }
        return queue[i]
    }

    var volume: Float { player.volume }

    /// Enlace para compartir la canción que suena.
    var shareURL: URL? {
        guard let song = currentSong else { return nil }
        return URL(string: "https://music.youtube.com/watch?v=\(song.videoId)")
    }

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var sleepWorkItem: DispatchWorkItem?
    private var extendingQueue = false

    private init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.progress = time.seconds
                if let d = self.player.currentItem?.duration.seconds, d.isFinite { self.duration = d }
                if let end = self.sleepEnd {
                    self.sleepTimerRemaining = max(0, end.timeIntervalSinceNow)
                }
            }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleEnded() }
        }
        // Un stream rechazado (403, expirado, formato que AVPlayer no
        // reproduce) ya no deja la app muerta en silencio: se reintenta
        // con la otra fuente o se salta, con límite de saltos seguidos.
        NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self, let item, self.player.currentItem === item else { return }
                self.handleItemFailure(generation: self.loadGeneration)
            }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self, let item, self.player.currentItem === item, self.wantsPlayback else { return }
                // Atasco de red: un empujón; si el item está roto llegará
                // el .failed y ahí sí se cambia de fuente.
                self.activateAudioSession()
                self.player.play()
            }
        }
        // isPlaying refleja lo que AVPlayer hace de verdad, no el optimismo
        // de llamar play() sobre un item que quizá nunca arranque.
        timeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus == .playing
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isPlaying != playing { self.isPlaying = playing }
                if playing {
                    self.consecutiveFailures = 0
                    self.isLoading = false
                }
            }
        }
        // Tras una llamada/Siri/otra app la sesión puede quedar inactiva;
        // antes solo se activaba al arrancar y había que reabrir la app.
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0) }
            Task { @MainActor [weak self] in
                guard let self, let type else { return }
                switch type {
                case .began:
                    self.resumeAfterInterruption = self.wantsPlayback
                case .ended:
                    if self.resumeAfterInterruption, options?.contains(.shouldResume) == true {
                        self.activateAudioSession()
                        self.player.play()
                    }
                    self.resumeAfterInterruption = false
                @unknown default:
                    break
                }
            }
        }
        setupRemoteCommands()
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard reason == .newDeviceAvailable else { return }
                guard UserDefaults.standard.bool(forKey: "autoPlayOnBluetooth") else { return }
                guard self.currentSong != nil else { return }
                let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
                let bluetooth = outputs.contains {
                    $0.portType == .bluetoothA2DP
                        || $0.portType == .bluetoothHFP
                        || $0.portType == .bluetoothLE
                }
                guard bluetooth else { return }
                self.wantsPlayback = true
                self.activateAudioSession()
                self.player.play()
            }
        }
    }

    /// Reactiva la sesión de audio (categoría + activa) antes de sonar.
    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    private var sleepEnd: Date?

    // MARK: - Cola

    func play(_ song: Song, in queue: [Song]? = nil) {
        consecutiveFailures = 0
        radioMode = false
        if let queue { self.queue = queue }
        else if !self.queue.contains(song) { self.queue.append(song) }
        guard let idx = self.queue.firstIndex(of: song) else { return }
        currentIndex = idx
        loadCurrent()
    }

    private func applyPlaybackDetails(_ json: [String: Any], videoId: String) {
        guard var updated = currentSong, updated.videoId == videoId else { return }
        let details = json["videoDetails"] as? [String: Any]
        if let title = details?["title"] as? String, !title.isEmpty { updated.title = title }
        if let author = details?["author"] as? String, !author.isEmpty { updated.artist = author }
        let seconds = TimeInterval(Int((details?["lengthSeconds"] as? String) ?? "") ?? 0)
        if seconds > 0 { updated.duration = seconds }
        if updated.thumbnailURL == nil {
            updated.thumbnailURL = URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg")
        }
        if let index = currentIndex, queue.indices.contains(index) {
            queue[index] = updated
        }
        if seconds > 0 { duration = seconds }
    }

    func playQueue(_ songs: [Song], startAt index: Int = 0) {
        consecutiveFailures = 0
        radioMode = false
        queue = songs
        currentIndex = songs.indices.contains(index) ? index : nil
        loadCurrent()
    }

    /// Un mix de Radio suena solo: la cola de su lista RDTMAK (nextPlaylist,
    /// como Android) y, si no hay sesión, una estación real de YouTube Music.
    func playNamedMix(_ name: String) async -> Bool {
        if Self.mixKey(name) == "liked" {
            return await playAccountLikes()
        }
        for attempt in 0..<3 {
            if Task.isCancelled { return false }
            if await playNamedMixOnce(name) { return true }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000)
            }
        }
        return false
    }

    private func playAccountLikes() async -> Bool {
        for attempt in 0..<3 {
            if Task.isCancelled { return false }
            if let page = try? await InnerTube.shared.browseDetail(browseId: "FEmusic_liked_videos"), !page.songs.isEmpty {
                playQueue(page.songs)
                return true
            }
            if attempt < 2 { try? await Task.sleep(nanoseconds: 700_000_000) }
        }
        return false
    }

    private func playNamedMixOnce(_ name: String) async -> Bool {
        let key = Self.mixKey(name)
        let accountMixes = await InnerTube.shared.mixedForYou()
        if let match = accountMixes.first(where: { Self.mixKey($0.title) == key }) {
            if await playPlaylist(match) { return true }
        }
        let queryList = Self.mixQueries(key)
        for query in queryList {
            guard let results = try? await InnerTube.shared.searchTyped(query: query) else { continue }
            let songs = results.compactMap { result -> Song? in
                if case .song(let song) = result { return song }
                return nil
            }
            let picked = songs.first { song in
                guard let duration = song.duration else { return false }
                return duration > 45 && duration < 600
            } ?? songs.first { song in
                !song.title.lowercased().contains("mix")
            }
            if let picked {
                startRadio(from: picked)
                return true
            }
        }
        return false
    }

    func clearPlayback() {
        loadTask?.cancel()
        loadGeneration += 1
        wantsPlayback = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        currentIndex = nil
        isPlaying = false
        isLoading = false
        progress = 0
        duration = 0
        radioMode = false
    }

    private func playPlaylist(_ item: BrowseItem) async -> Bool {
        let playlistId = item.browseId.hasPrefix("VL") ? String(item.browseId.dropFirst(2)) : item.browseId
        if let songs = try? await InnerTube.shared.nextPlaylistQueue(playlistId: playlistId), !songs.isEmpty {
            radioMode = true
            queue = songs
            currentIndex = 0
            loadCurrent()
            return true
        }
        if let page = try? await InnerTube.shared.browseDetail(browseId: item.browseId), !page.songs.isEmpty {
            radioMode = true
            playQueue(page.songs)
            return true
        }
        return false
    }

    private static func mixKey(_ name: String) -> String {
        let folded = name.folding(options: .diacriticInsensitive, locale: .current).lowercased()
        if folded.contains("super") { return "super" }
        if folded.contains("descubr") || folded.contains("discover") { return "discover" }
        if folded.contains("novedad") || folded.contains("new release") { return "new" }
        if folded.contains("tema") || folded.contains("replay") { return "replay" }
        if folded.contains("archivo") || folded.contains("archive") { return "archive" }
        if folded.contains("gusta") || folded.contains("liked") { return "liked" }
        return folded
    }

    private static func mixQueries(_ key: String) -> [String] {
        switch key {
        case "super": return ["my supermix", "reggaeton hits"]
        case "discover": return ["discover mix", "pop hits"]
        case "new": return ["new music", "new songs"]
        case "replay": return ["throwback hits", "hits 2010"]
        case "archive": return ["classic hits", "old songs"]
        case "liked": return ["songs you like", "top songs"]
        default: return [key]
        }
    }

    /// Empieza una radio desde una canción: la canción + su mix RDAMVM.
    /// Al acabarse la cola, la radio pide más con /next.
    func startRadio(from song: Song) {
        isLoading = true
        Task {
            do {
                let (radioQueue, _, _) = try await InnerTube.shared.nextQueue(videoId: song.videoId)
                var full = [song]
                full.append(contentsOf: radioQueue.filter { $0.videoId != song.videoId })
                queue = full
                currentIndex = 0
                radioMode = true
                loadCurrent()
            } catch {
                isLoading = false
                print("No se pudo iniciar la radio: \(error)")
                play(song)
            }
        }
    }

    private func loadCurrent(attempt: LoadAttempt = .normal) {
        guard let song = currentSong else { return }
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        wantsPlayback = true
        isLoading = true
        isUpgradingQuality = true
        playingQuality = nil
        claimedFormat = nil
        qualitySourceName = nil
        itemStatusObserver = nil
        progress = 0
        duration = song.duration ?? 0
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let url: URL
                var claimed: StreamClaimedFormat?
                var sourceName: String?
                var mediaClient: PlayerClient?
                var origin: StreamOrigin = .youtube
                if song.isDownloaded, let path = song.localPath, attempt == .normal {
                    origin = .download
                    if path.contains("://") {
                        url = URL(string: path) ?? URL(fileURLWithPath: path)
                    } else {
                        url = URL(fileURLWithPath: path)
                    }
                    let lower = path.lowercased()
                    if lower.contains("archive.org") || lower.hasSuffix(".flac") {
                        // Misma info que suele mandar el /stream del complemento IA (flac1644/24).
                        let rate: Int? = {
                            if lower.contains("flac2448") || lower.contains("96k") { return 96_000 }
                            if lower.contains("flac24") { return 48_000 }
                            if lower.contains("flac1644") || lower.contains("flac16") { return 44_100 }
                            return nil
                        }()
                        let depth: Int? = {
                            if lower.contains("flac24") { return 24 }
                            if lower.contains("flac16") || lower.contains("flac1644") { return 16 }
                            return nil
                        }()
                        claimed = StreamClaimedFormat(
                            codec: "FLAC",
                            mimeType: "audio/flac",
                            sampleRateHz: rate,
                            bitDepth: depth
                        )
                        sourceName = lower.contains("archive.org") ? "Internet Archive" : "Descarga"
                    } else if lower.hasSuffix(".opus") || lower.contains("/opus") {
                        claimed = StreamClaimedFormat(
                            codec: "Opus",
                            mimeType: "audio/opus",
                            sampleRateHz: 48_000,
                            kbps: 96,
                            channels: 2
                        )
                        sourceName = "Descarga"
                    } else {
                        sourceName = "Descarga"
                    }
                } else if attempt == .normal,
                          let resolved = await self.resolveAddonWithBudget(for: song) {
                    // Addon / fuente directa (Android SourceResolver), antes de
                    // YouTube, pero con presupuesto: si los addons tardan más
                    // (Render frío), se arranca con YouTube sin esperarlos.
                    origin = .addon
                    url = resolved.url
                    claimed = resolved.claimed
                    sourceName = resolved.sourceLabel
                    print("[PLAVIA-SOURCE] playing from \(resolved.sourceLabel): \(url.absoluteString.prefix(80))")
                } else {
                    origin = .youtube
                    let quality = AudioQuality(rawValue: UserDefaults.standard.string(forKey: "audioQuality") ?? "Alta") ?? .high
                    // Motor 1.11.1: cadena de clientes + headers de media.
                    let resolved = try await InnerTube.shared.resolvePlaybackStream(
                        videoId: song.videoId,
                        quality: quality
                    )
                    self.applyPlaybackDetails(resolved.json, videoId: song.videoId)
                    url = resolved.url
                    mediaClient = resolved.client
                    let mime = (resolved.mimeHint ?? "audio/mp4").lowercased()
                    claimed = StreamClaimedFormat(
                        codec: mime.contains("flac") ? "FLAC" : "AAC",
                        mimeType: resolved.mimeHint ?? "audio/mp4"
                    )
                    sourceName = "YouTube Music · \(resolved.client.clientName)"
                }
                // Tap rápido en otra canción mientras resolvía: esta carga
                // ya no es la vigente y no debe pisar la nueva.
                guard !Task.isCancelled, generation == self.loadGeneration,
                      self.currentSong?.videoId == song.videoId else { return }
                self.claimedFormat = claimed
                self.qualitySourceName = sourceName
                // Línea provisional desde el claim (Android muestra claim mientras mide).
                if let claimed {
                    self.playingQuality = PlayingQualityBuilder.build(
                        claimed: claimed,
                        measuredMime: claimed.mimeType,
                        measuredRateHz: claimed.sampleRateHz,
                        measuredBitDepth: claimed.bitDepth,
                        measuredBitrateKbps: claimed.kbps,
                        measuredChannels: claimed.channels ?? 2,
                        sourceName: sourceName
                    )
                    if self.playingQuality != nil {
                        self.isUpgradingQuality = false
                    }
                }
                // googlevideo exige User-Agent/Origin del cliente que mintió la URL
                // (Android PlayerClient.mediaHeaders). Sin headers → 403 / silencio.
                let item: AVPlayerItem
                if let mediaClient {
                    let asset = AVURLAsset(url: url, options: mediaClient.assetOptions)
                    item = AVPlayerItem(asset: asset)
                    print("[PLAVIA-STREAM] AVPlayerItem headers client=\(mediaClient.clientName)")
                } else if url.host?.contains("googlevideo") == true {
                    let inferred = PlayerClient.forStreamURL(url)
                    let asset = AVURLAsset(url: url, options: inferred.assetOptions)
                    item = AVPlayerItem(asset: asset)
                    print("[PLAVIA-STREAM] AVPlayerItem inferred client=\(inferred.clientName)")
                } else {
                    item = AVPlayerItem(url: url)
                }
                self.observeItem(item, generation: generation, attempt: attempt, origin: origin)
                self.player.replaceCurrentItem(with: item)
                // isLoading se apaga al llegar a readyToPlay (observeItem):
                // el mini-reproductor muestra carga mientras bufferiza.
                if self.wantsPlayback {
                    self.activateAudioSession()
                    self.player.play()
                }
                LibraryStore.shared.recordPlayed(song)
                self.updateNowPlaying()
            } catch {
                guard !Task.isCancelled, generation == self.loadGeneration else { return }
                print("[PLAVIA-STREAM] No se pudo cargar \(song.videoId): \(error)")
                self.handleLoadFailure(generation: generation, attempt: attempt)
            }
        }
    }

    /// Addons en carrera contra un presupuesto total: gana el addon si
    /// responde a tiempo; si no, nil y YouTube arranca ya. Una fila
    /// clavada a un addon (src:...) no tiene YouTube detrás, así que
    /// se le da más aire.
    private func resolveAddonWithBudget(for song: Song) async -> SourceResolver.ResolvedStream? {
        let pinned = SourceRegistry.parseTrackKey(song.videoId) != nil
        let budget = pinned ? Self.addonBudgetSeconds * 3 : Self.addonBudgetSeconds
        return await withTaskGroup(of: SourceResolver.ResolvedStream?.self) { group in
            group.addTask { await SourceResolver.resolveStreamURL(for: song) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(budget * 1_000_000_000))
                return nil
            }
            // El primero que termina manda; el otro se cancela. Ojo: el
            // addon puede terminar primero con nil (sin match) y eso
            // también es respuesta válida para seguir con YouTube.
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// La resolución (no el stream) falló: addon sin YouTube detrás o
    /// YouTube sin stream. Se salta con límite, nunca en bucle infinito.
    private func handleLoadFailure(generation: Int, attempt: LoadAttempt) {
        guard generation == loadGeneration else { return }
        isLoading = false
        isUpgradingQuality = false
        if attempt == .normal, currentSong?.isDownloaded == true {
            // Descarga local ilegible: probar la misma canción en YouTube.
            loadCurrent(attempt: .youtubeFallback)
            return
        }
        advanceAfterFailure()
    }

    /// AVPlayer rechazó el stream ya cargado: addon → YouTube una vez;
    /// YouTube → re-resolver una vez; después, siguiente con límite.
    private func handleItemFailure(generation: Int, attempt: LoadAttempt = .normal, origin: StreamOrigin = .youtube) {
        guard generation == loadGeneration, failureHandledGeneration != generation else { return }
        failureHandledGeneration = generation
        print("[PLAVIA-SOURCE] stream rechazado (\(origin), intento \(attempt)), recuperando")
        switch (origin, attempt) {
        case (.addon, _), (.download, _):
            loadCurrent(attempt: .youtubeFallback)
        case (.youtube, .youtubeFallback), (.youtube, .normal):
            loadCurrent(attempt: .youtubeRetry)
        case (.youtube, .youtubeRetry):
            isLoading = false
            isUpgradingQuality = false
            advanceAfterFailure()
        }
    }

    private func advanceAfterFailure() {
        consecutiveFailures += 1
        guard consecutiveFailures < Self.maxConsecutiveFailures else {
            wantsPlayback = false
            isPlaying = false
            isLoading = false
            print("[PLAVIA-SOURCE] demasiados fallos seguidos, se para")
            updateNowPlaying()
            return
        }
        // Como next() pero sin resetear el contador de fallos ni pedir
        // relacionadas al final de la cola: ahí simplemente se para.
        if shuffle, queue.count > 1 {
            var nextIndex = Int.random(in: 0..<queue.count)
            if let current = currentIndex {
                while nextIndex == current {
                    nextIndex = Int.random(in: 0..<queue.count)
                }
            }
            currentIndex = nextIndex
            loadCurrent()
        } else if let i = currentIndex, i + 1 < queue.count {
            currentIndex = i + 1
            loadCurrent()
        } else if repeatMode == .all, !queue.isEmpty {
            currentIndex = 0
            loadCurrent()
        } else {
            wantsPlayback = false
            isPlaying = false
            isLoading = false
            updateNowPlaying()
        }
    }

    private func observeItem(_ item: AVPlayerItem, generation: Int, attempt: LoadAttempt, origin: StreamOrigin) {
        itemStatusObserver = item.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
            switch item.status {
            case .readyToPlay:
                Task { @MainActor [weak self] in
                    guard let self, self.player.currentItem === item else { return }
                    self.isLoading = false
                    await self.refreshPlayingQuality(from: item)
                }
            case .failed:
                Task { @MainActor [weak self] in
                    guard let self, self.player.currentItem === item else { return }
                    let err = item.error as NSError?
                    let log = item.errorLog()?.events.last
                    print("[PLAVIA-STREAM] AVPlayerItem.failed code=\(err?.code ?? -1) domain=\(err?.domain ?? "?") desc=\(err?.localizedDescription ?? "?") status=\(log?.errorStatusCode ?? 0) comment=\(log?.errorComment ?? "") uri=\(log?.uri ?? "")")
                    self.handleItemFailure(generation: generation, attempt: attempt, origin: origin)
                }
            default:
                break
            }
        }
        if item.status == .readyToPlay {
            Task { @MainActor [weak self] in
                await self?.refreshPlayingQuality(from: item)
            }
        }
        // Fallback: accessLog / formatDescriptions a veces llegan un poco después de ready.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self, self.player.currentItem === item else { return }
            await self.refreshPlayingQuality(from: item)
            if self.playingQuality == nil {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard self.player.currentItem === item else { return }
                await self.refreshPlayingQuality(from: item)
                if self.playingQuality == nil {
                    self.isUpgradingQuality = false
                }
            }
        }
    }

    private func refreshPlayingQuality(from item: AVPlayerItem) async {
        let measured = await PlayingQuality.measureAsync(from: item)
        let q = PlayingQualityBuilder.build(
            claimed: claimedFormat,
            measuredMime: measured.mime ?? claimedFormat?.mimeType,
            measuredRateHz: measured.rateHz,
            measuredBitDepth: measured.bitDepth,
            measuredBitrateKbps: measured.bitrateKbps,
            measuredChannels: measured.channels,
            sourceName: qualitySourceName
        )
        if let q {
            playingQuality = q
            isUpgradingQuality = false
        } else if let claimed = claimedFormat {
            // Claim solo (p.ej. Opus de YouTube) si la medida aún no llegó.
            playingQuality = PlayingQualityBuilder.build(
                claimed: claimed,
                measuredMime: claimed.mimeType,
                measuredRateHz: claimed.sampleRateHz,
                measuredBitDepth: claimed.bitDepth,
                measuredBitrateKbps: claimed.kbps,
                measuredChannels: claimed.channels ?? 2,
                sourceName: qualitySourceName
            )
            if playingQuality != nil { isUpgradingQuality = false }
        }
    }

    // MARK: - Controles

    func togglePlayPause() {
        if wantsPlayback {
            // Pausar también cancela la intención: si aún está cargando,
            // al llegar el stream no arranca solo.
            wantsPlayback = false
            player.pause()
            isPlaying = false
        } else {
            resumePlayback()
        }
        updateNowPlaying()
    }

    /// Siempre intenta arrancar (útil si `wantsPlayback` quedó true pero AVPlayer no suena).
    func resumePlayback() {
        wantsPlayback = true
        consecutiveFailures = 0
        activateAudioSession()
        if player.currentItem == nil || player.currentItem?.status == .failed {
            loadCurrent()
        } else {
            player.play()
        }
        updateNowPlaying()
    }

    func next() {
        guard !queue.isEmpty else { return }
        if repeatMode == .one {
            wantsPlayback = true
            activateAudioSession()
            player.seek(to: .zero)
            player.play()
            return
        }
        if shuffle {
            if queue.count <= 1 {
                extendRelated()
                return
            }
            var nextIndex = Int.random(in: 0..<queue.count)
            if let current = currentIndex, queue.count > 1 {
                while nextIndex == current {
                    nextIndex = Int.random(in: 0..<queue.count)
                }
            }
            currentIndex = nextIndex
        } else if let i = currentIndex {
            if i + 1 < queue.count {
                currentIndex = i + 1
            } else if repeatMode == .all {
                currentIndex = 0
            } else {
                // Una sola canción o fin de cola: pide relacionadas (como AutoPlay).
                extendRelated()
                return
            }
        } else {
            extendRelated()
            return
        }
        loadCurrent()
    }

    /// Al acabar la cola, pide el mix RDAMVM de la canción que suena.
    private func extendRelated() {
        guard !extendingQueue, let seed = currentSong else {
            if !extendingQueue { isPlaying = false }
            return
        }
        extendingQueue = true
        isLoading = true
        radioMode = true
        Task {
            defer { extendingQueue = false }
            do {
                let (more, _, _) = try await InnerTube.shared.nextQueue(videoId: seed.videoId)
                let known = Set(queue.map(\.videoId))
                let fresh = more.filter { !known.contains($0.videoId) }
                if fresh.isEmpty {
                    isLoading = false
                    isPlaying = false
                    return
                }
                queue.append(contentsOf: fresh)
                currentIndex = queue.count - fresh.count
                loadCurrent()
            } catch {
                isLoading = false
                isPlaying = false
            }
        }
    }

    func previous() {
        if progress > 5 {
            player.seek(to: .zero)
            progress = 0
            return
        }
        guard let i = currentIndex, i > 0 else {
            player.seek(to: .zero)
            progress = 0
            return
        }
        currentIndex = i - 1
        loadCurrent()
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        progress = seconds
        updateNowPlaying()
    }

    func setVolume(_ v: Double) {
        player.volume = Float(v)
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: - Temporizador de apagado

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepWorkItem?.cancel()
        sleepWorkItem = nil
        sleepEnd = nil
        sleepTimerRemaining = nil
        sleepTimer = option
        switch option {
        case .off, .endOfSong:
            break
        default:
            guard let minutes = option.minutes else { break }
            sleepEnd = Date().addingTimeInterval(minutes * 60)
            sleepTimerRemaining = minutes * 60
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.wantsPlayback = false
                    self?.player.pause()
                    self?.isPlaying = false
                    self?.sleepTimer = .off
                    self?.sleepEnd = nil
                    self?.sleepTimerRemaining = nil
                    self?.updateNowPlaying()
                }
            }
            sleepWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + minutes * 60, execute: work)
        }
    }

    private func handleEnded() {
        if sleepTimer == .endOfSong {
            wantsPlayback = false
            player.pause()
            isPlaying = false
            sleepTimer = .off
            updateNowPlaying()
            return
        }
        if repeatMode == .one {
            wantsPlayback = true
            activateAudioSession()
            player.seek(to: .zero)
            player.play()
        } else {
            next()
        }
    }

    // MARK: - Now Playing + controles remotos

    private func updateNowPlaying() {
        guard let song = currentSong else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if let thumb = song.thumbnailURL {
            Task {
                if let (data, _) = try? await URLSession.shared.data(from: thumb),
                   let image = UIImage(data: data) {
                    let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    info[MPMediaItemPropertyArtwork] = artwork
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
                }
            }
        }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.wantsPlayback { self.togglePlayPause() }
            }
            return .success
        }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.wantsPlayback { self.togglePlayPause() }
            }
            return .success
        }
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
    }
}
