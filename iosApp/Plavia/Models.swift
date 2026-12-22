import Foundation
import SwiftUI

// MARK: - Modelos de Plavia iOS (v1.14, paridad con Android)
//
// Los tipos reflejan lo que Android muestra: canciones, álbumes, artistas y
// listas como destinos navegables (BrowseItem), páginas de detalle
// (DetailPage), letras sincronizadas (LyricLine) y resultados de búsqueda
// con tipo (SearchResult). La biblioteca local guarda además historial y
// álbumes/artistas guardados.

struct Song: Identifiable, Codable, Hashable {
    var id: String { videoId }
    let videoId: String
    var title: String
    var artist: String
    var album: String?
    var duration: TimeInterval?
    var thumbnailURL: URL?
    var streamURL: URL?
    var isDownloaded: Bool = false
    var localPath: String?

    enum CodingKeys: String, CodingKey {
        case videoId, title, artist, album, duration, thumbnailURL, streamURL, isDownloaded, localPath
    }

    init(videoId: String, title: String, artist: String, album: String? = nil, duration: TimeInterval? = nil, thumbnailURL: URL? = nil, streamURL: URL? = nil, isDownloaded: Bool = false, localPath: String? = nil) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.thumbnailURL = thumbnailURL
        self.streamURL = streamURL
        self.isDownloaded = isDownloaded
        self.localPath = localPath
    }

    init(id: String, title: String, artist: String, thumbnail: String = "", duration: TimeInterval? = nil) {
        self.videoId = id
        self.title = title
        self.artist = artist
        self.album = nil
        self.duration = duration
        self.thumbnailURL = URL(string: thumbnail)
        self.streamURL = nil
        self.isDownloaded = false
        self.localPath = nil
    }

    /// La misma canción aunque cambie la carátula o la URL del stream.
    static func == (lhs: Song, rhs: Song) -> Bool {
        lhs.videoId == rhs.videoId
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(videoId)
    }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var songs: [Song] = []
    var createdAt: Date = Date()
}

/// Un destino navegable de YouTube Music: álbum, artista o lista.
/// browseId MPRE*/OLAK5uy_* = álbum, UC* = artista, PL*/VL*/RD* = lista.
struct BrowseItem: Identifiable, Codable, Hashable {
    var id: String { browseId }
    let browseId: String
    var params: String?
    var title: String
    var subtitle: String
    var thumbnailURL: URL?
    var type: BrowseType

    enum BrowseType: String, Codable {
        case album
        case artist
        case playlist
        case other
    }
}

/// Una fila de un estante del Inicio o de una página de detalle:
/// canción (se reproduce) o destino (se abre).
enum HomeItem: Identifiable, Hashable, Codable {
    case song(Song)
    case browse(BrowseItem)

    var id: String {
        switch self {
        case .song(let s): return "song-" + s.videoId
        case .browse(let b): return "browse-" + b.browseId
        }
    }
}

struct HomeShelf: Identifiable, Codable {
    var id = UUID()
    var title: String
    var items: [HomeItem]

    /// Solo las canciones del estante, para reproducir en orden.
    var songs: [Song] {
        items.compactMap { if case .song(let s) = $0 { return s } else { return nil } }
    }
}

/// Página de detalle (álbum, artista o lista) de browse().
struct DetailPage {
    var browseId: String
    var type: BrowseItem.BrowseType
    var title: String
    var subtitle: String
    var thumbnailURL: URL?
    var songs: [Song] = []
    var shelves: [DetailShelf] = []
    var needsSignIn = false
}

struct DetailShelf: Identifiable {
    let id = UUID()
    var title: String
    var items: [HomeItem]
}

/// Una palabra cantada. `startMs`/`endMs` cubren la palabra entera; el barrido
/// avanza letra a letra dentro de ese tramo (silabas pegadas sin espacio).
struct LyricWord: Hashable {
    var startMs: Int
    var endMs: Int
    var text: String

    /// Caracteres ya cantados en `positionMs`, de 0 a `text.count`.
    func charsSung(at positionMs: Int) -> Double {
        let count = text.count
        guard count > 0 else { return 0 }
        if positionMs <= startMs { return 0 }
        if positionMs >= endMs { return Double(count) }
        let span = max(endMs - startMs, 1)
        return Double(positionMs - startMs) / Double(span) * Double(count)
    }

    var sungFraction: (Int) -> CGFloat {
        { position in
            CGFloat(charsSung(at: position) / Double(max(text.count, 1)))
        }
    }
}

/// Una línea de letra. `startMs == 0` en letras sin tiempo.
/// `words` solo lo rellenan BetterLyrics, LyricsPlus y el LRC mejorado.
struct LyricLine: Identifiable, Hashable {
    var id: String { "\(startMs)|\(text)|\(backgroundVocals.joined(separator: "|"))" }
    let startMs: Int
    let text: String
    var words: [LyricWord] = []
    /// Cuerpos de filas `[bg:…]` colgadas de esta línea (Android BackgroundVocals).
    var backgroundVocals: [String] = []

    var isTimed: Bool { startMs > 0 || words.contains { $0.startMs > 0 } }
    var isWordSynced: Bool { !words.isEmpty }
}

enum SearchKind: String, CaseIterable {
    case all = "Todo"
    case songs = "Canciones"
    case albums = "Álbumes"
    case artists = "Artistas"
    case playlists = "Listas"
}

enum SearchResult: Identifiable, Hashable {
    case song(Song)
    case browse(BrowseItem)

    var id: String {
        switch self {
        case .song(let s): return "song-" + s.videoId
        case .browse(let b): return "browse-" + b.browseId
        }
    }

    var kind: SearchKind {
        switch self {
        case .song: return .songs
        case .browse(let b):
            switch b.type {
            case .album: return .albums
            case .artist: return .artists
            case .playlist: return .playlists
            case .other: return .all
            }
        }
    }
}

struct Mood: Identifiable, Hashable {
    var id: String { browseId + (params ?? "") }
    var title: String
    var browseId: String
    var params: String?
    var thumbnailURL: URL?
    var playlistTitle: String?
    var stripe: UInt64?
}

struct MoodSection: Identifiable {
    let id = UUID()
    var title: String
    var moods: [Mood]
}

struct HistoryEntry: Identifiable, Codable, Hashable {
    var id: String { videoId + "-" + String(Int(playedAt.timeIntervalSince1970)) }
    var videoId: String
    var song: Song
    var playedAt: Date
}

enum AudioQuality: String, CaseIterable, Codable {
    case high = "Alta"
    case medium = "Media"

    /// AAC en mp4. AVPlayer no reproduce el opus/webm del itag 251.
    var itagPreference: [Int] {
        switch self {
        case .high: return [141, 140, 139]
        case .medium: return [140, 139, 141]
        }
    }
}

enum DownloadQuality: String, CaseIterable, Codable {
    case high = "Alta"
    case medium = "Media"
}


enum SleepTimerOption: String, CaseIterable {
    case off = "Apagado"
    case min15 = "15 minutos"
    case min30 = "30 minutos"
    case min45 = "45 minutos"
    case min60 = "60 minutos"
    case endOfSong = "Al terminar la canción"

    var minutes: Double? {
        switch self {
        case .min15: return 15
        case .min30: return 30
        case .min45: return 45
        case .min60: return 60
        default: return nil
        }
    }
}

func formatTime(_ t: TimeInterval) -> String {
    guard t.isFinite, t >= 0 else { return "--:--" }
    let total = Int(t)
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%d:%02d", m, s)
}


