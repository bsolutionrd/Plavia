import Foundation

// MARK: - Biblioteca local (favoritos, listas, descargas, historial)
//
// Se guarda en Documents/plavia-library.json. Las descargas van a
// Documents/Downloads/<videoId>.m4a y se reproducen sin internet.
// El historial guarda las últimas 200 canciones reproducidas.

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published var favorites: [Song] = []
    @Published var playlists: [Playlist] = []
    @Published var downloads: [Song] = []
    @Published var history: [HistoryEntry] = []
    @Published var savedAlbums: [BrowseItem] = []
    @Published var savedArtists: [BrowseItem] = []
    /// La pestaña de Biblioteca que Inicio pide abrir. 4 es Descargas.
    @Published var libraryTabRequest: Int?
    @Published var downloadsOnly: Bool = UserDefaults.standard.bool(forKey: "downloadsOnly") {
        didSet {
            UserDefaults.standard.set(downloadsOnly, forKey: "downloadsOnly")
        }
    }

    struct Saved: Codable {
        var favorites: [Song]
        var playlists: [Playlist]
        var downloads: [Song]
        var history: [HistoryEntry]
        var savedAlbums: [BrowseItem]
        var savedArtists: [BrowseItem]

        // Los JSON viejos solo traen favoritos/listas/descargas.
        init(favorites: [Song] = [], playlists: [Playlist] = [], downloads: [Song] = [], history: [HistoryEntry] = [], savedAlbums: [BrowseItem] = [], savedArtists: [BrowseItem] = []) {
            self.favorites = favorites
            self.playlists = playlists
            self.downloads = downloads
            self.history = history
            self.savedAlbums = savedAlbums
            self.savedArtists = savedArtists
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            favorites = try c.decodeIfPresent([Song].self, forKey: .favorites) ?? []
            playlists = try c.decodeIfPresent([Playlist].self, forKey: .playlists) ?? []
            downloads = try c.decodeIfPresent([Song].self, forKey: .downloads) ?? []
            history = try c.decodeIfPresent([HistoryEntry].self, forKey: .history) ?? []
            savedAlbums = try c.decodeIfPresent([BrowseItem].self, forKey: .savedAlbums) ?? []
            savedArtists = try c.decodeIfPresent([BrowseItem].self, forKey: .savedArtists) ?? []
        }
    }

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var fileURL: URL { documents.appendingPathComponent("plavia-library.json") }
    private var downloadsDir: URL { documents.appendingPathComponent("Downloads") }

    private init() { load() }

    // MARK: - Favoritos

    func isFavorite(_ song: Song) -> Bool {
        favorites.contains { $0.videoId == song.videoId }
    }

    func toggleFavorite(_ song: Song) {
        if let i = favorites.firstIndex(where: { $0.videoId == song.videoId }) {
            favorites.remove(at: i)
            save()
            Task { try? await InnerTube.shared.setLiked(videoId: song.videoId, liked: false) }
        } else {
            var clean = song
            clean.streamURL = nil
            favorites.insert(clean, at: 0)
            save()
            Task { try? await InnerTube.shared.setLiked(videoId: song.videoId, liked: true) }
        }
    }

    /// Favoritos locales + canciones de la cuenta, sin repetir.
    func mergedFavorites(with remote: [Song]) -> [Song] {
        var seen = Set<String>()
        var merged: [Song] = []
        for song in favorites + remote {
            if seen.insert(song.videoId).inserted {
                merged.append(song)
            }
        }
        return merged
    }

    // MARK: - Listas

    func createPlaylist(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        playlists.append(Playlist(name: clean))
        save()
    }

    func deletePlaylist(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
        save()
    }

    func renamePlaylist(_ playlist: Playlist, to newName: String) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            playlists[i].name = clean
            save()
        }
    }

    func removeSong(_ song: Song, from playlist: Playlist) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[i].songs.removeAll { $0.videoId == song.videoId }
        save()
    }

    func add(_ song: Song, to playlist: Playlist) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        if !playlists[i].songs.contains(song) {
            playlists[i].songs.append(song)
            save()
        }
    }

    func songs(of playlist: Playlist) -> [Song] {
        playlists.first { $0.id == playlist.id }?.songs ?? []
    }

    // MARK: - Álbumes y artistas guardados

    func isSavedAlbum(_ item: BrowseItem) -> Bool { savedAlbums.contains { $0.browseId == item.browseId } }
    func isSavedArtist(_ item: BrowseItem) -> Bool { savedArtists.contains { $0.browseId == item.browseId } }

    func toggleSavedAlbum(_ item: BrowseItem) {
        if let i = savedAlbums.firstIndex(where: { $0.browseId == item.browseId }) { savedAlbums.remove(at: i) }
        else { savedAlbums.append(item) }
        save()
    }

    func toggleSavedArtist(_ item: BrowseItem) {
        if let i = savedArtists.firstIndex(where: { $0.browseId == item.browseId }) { savedArtists.remove(at: i) }
        else { savedArtists.append(item) }
        save()
    }

    // MARK: - Historial

    func recordPlayed(_ song: Song) {
        history.removeAll { $0.videoId == song.videoId }
        history.insert(HistoryEntry(videoId: song.videoId, song: song, playedAt: Date()), at: 0)
        if history.count > 200 { history = Array(history.prefix(200)) }
        save()
    }

    func clearHistory() {
        history = []
        save()
    }

    // MARK: - Descargas

    func isDownloaded(_ song: Song) -> Bool {
        downloads.contains { $0.videoId == song.videoId }
    }

    @Published var downloadNotice: String?
    @Published var openLibraryScreen: String?
    private var activeDownload: Task<Void, Never>?

    func beginDownload(_ song: Song) {
        if isDownloaded(song) {
            downloadNotice = "Ya está en Descargas."
            openLibraryScreen = "downloads"
            return
        }
        downloadNotice = "Descargando…"
        activeDownload?.cancel()
        activeDownload = Task { @MainActor in
            await download(song)
        }
    }

    func download(_ song: Song) async {
        guard !isDownloaded(song) else { return }
        do {
            downloadNotice = "Descargando…"
            let url = try await InnerTube.shared.downloadStreamURL(for: song.videoId)
            if Task.isCancelled { return }
            let tmpURL = try await fetchDownloadFile(from: url)
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: tmpURL)
                return
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: tmpURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 2_000 else { throw InnerTubeError.noStreamURL }
            try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
            let dest = downloadsDir.appendingPathComponent(song.videoId + ".m4a")
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tmpURL, to: dest)
            var downloaded = song
            downloaded.isDownloaded = true
            downloaded.localPath = dest.path
            if !downloads.contains(where: { $0.videoId == song.videoId }) {
                downloads.append(downloaded)
            }
            save()
            downloadNotice = "Guardada en Descargas."
            openLibraryScreen = "downloads"
            clearDownloadNoticeLater()
        } catch is CancellationError {
            return
        } catch {
            downloadNotice = "No se pudo descargar esta canción."
            clearDownloadNoticeLater()
        }
    }

    private func clearDownloadNoticeLater() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if downloadNotice != "Descargando…", !(downloadNotice?.hasPrefix("Descargando ") ?? false) {
                downloadNotice = nil
            }
        }
    }

    private func fetchDownloadFile(from url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.timeoutInterval = 180
        request.setValue("com.google.android.youtube/21.26.364 (Linux; U; Android 15) gzip", forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")

        let downloader = FileDownload()
        downloader.onFraction = { fraction in
            Task { @MainActor in
                self.downloadNotice = "Descargando \(Int(fraction * 100))%"
            }
        }
        do {
            let (tmpURL, status) = try await downloader.start(request)
            guard (200...299).contains(status) || status == 206 else {
                throw InnerTubeError.noStreamURL
            }
            return tmpURL
        } catch {
            let (tmpURL, response) = try await URLSession.shared.download(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(status) || status == 206 else {
                throw InnerTubeError.noStreamURL
            }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tmpURL, to: dest)
            return dest
        }
    }

    func downloadAll(_ songs: [Song]) async {
        for song in songs where !isDownloaded(song) {
            await download(song)
        }
    }

    func removeDownload(_ song: Song) {
        if let path = downloads.first(where: { $0.videoId == song.videoId })?.localPath {
            try? FileManager.default.removeItem(atPath: path)
        }
        downloads.removeAll { $0.videoId == song.videoId }
        save()
    }

    func removeAllDownloads() {
        for song in downloads {
            if let path = song.localPath { try? FileManager.default.removeItem(atPath: path) }
        }
        downloads = []
        save()
    }

    /// Bytes que ocupan las descargas en disco.
    func downloadsSizeBytes() -> Int64 {
        var total: Int64 = 0
        for song in downloads {
            guard let path = song.localPath else { continue }
            total += (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        }
        return total
    }

    func formattedSize(_ bytes: Int64) -> String {
        if bytes >= 1_073_741_824 { return String(format: "%.2f GB", Double(bytes) / 1_073_741_824) }
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        if bytes >= 1_024 { return String(format: "%.0f KB", Double(bytes) / 1_024) }
        return "\(bytes) B"
    }

    /// Borra los archivos temporales de la app (caché de imágenes y datos).
    func clearCache() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        if let items = try? FileManager.default.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) {
            for item in items { try? FileManager.default.removeItem(at: item) }
        }
        let tmp = FileManager.default.temporaryDirectory
        if let items = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for item in items { try? FileManager.default.removeItem(at: item) }
        }
    }

    // MARK: - Tus datos

    /// Exporta favoritos, listas, descargas e historial como JSON.
    func exportDataURL() -> URL? {
        let payload: [String: Any] = [
            "app": "Plavia iOS",
            "version": "1.14",
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "favorites": favorites.map { ["videoId": $0.videoId, "title": $0.title, "artist": $0.artist] },
            "playlists": playlists.map { ["name": $0.name, "songs": $0.songs.map { $0.videoId }] },
            "downloads": downloads.map { $0.videoId },
            "history": history.map { ["videoId": $0.videoId, "playedAt": ISO8601DateFormatter().string(from: $0.playedAt)] }
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        let url = documents.appendingPathComponent("plavia-datos.json")
        do {
            try data.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    func clearAllData() {
        favorites = []
        playlists = []
        history = []
        savedAlbums = []
        savedArtists = []
        removeAllDownloads()
        save()
    }

    // MARK: - Persistencia

    private func save() {
        do {
            let data = try JSONEncoder().encode(Saved(favorites: favorites, playlists: playlists, downloads: downloads, history: history, savedAlbums: savedAlbums, savedArtists: savedArtists))
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            print("No se pudo guardar la biblioteca: \(error)")
        }
    }

    private func load() {
        do {
            let data = try Data(contentsOf: fileURL)
            let saved = try JSONDecoder().decode(Saved.self, from: data)
            favorites = saved.favorites
            playlists = saved.playlists
            downloads = saved.downloads
            history = saved.history
            savedAlbums = saved.savedAlbums
            savedArtists = saved.savedArtists
        } catch {
            favorites = []
            playlists = []
            downloads = []
            history = []
            savedAlbums = []
            savedArtists = []
        }
        let seededNames = Set(playlists.map(\.name))
        let seeded = history.isEmpty
            && playlists.allSatisfy { $0.songs.isEmpty }
            && seededNames == ["Mis Favoritas", "Para Conducir"]
            && (favorites.isEmpty || (favorites.count == 1 && favorites[0].videoId == "kJQP7kiw5Fk"))
        if seeded {
            playlists = []
            favorites = []
            save()
        }
    }
}

/// Baja el archivo y avisa el porcentaje. El temporal de URLSession
/// desaparece al salir del callback, así que se copia ahí mismo.
private final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onFraction: ((Double) -> Void)?
    private var continuation: CheckedContinuation<(URL, Int), Error>?
    private var session: URLSession?
    private var finished = false

    func start(_ request: URLRequest) async throws -> (URL, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: config, delegate: self, delegateQueue: OperationQueue())
        self.session = session
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        DispatchQueue.main.async { self.onFraction?(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: location, to: dest)
            finish(returning: (dest, (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200), session: session)
        } catch {
            finish(throwing: error, session: session)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(throwing: error, session: session)
        }
    }

    private func finish(returning value: (URL, Int)? = nil, throwing error: Error? = nil, session: URLSession) {
        guard !finished else { return }
        finished = true
        if let error {
            continuation?.resume(throwing: error)
        } else if let value {
            continuation?.resume(returning: value)
        }
        continuation = nil
        session.finishTasksAndInvalidate()
    }
}
