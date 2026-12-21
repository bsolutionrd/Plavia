import Foundation
import SwiftUI

// MARK: - Saludo por hora y sugerencia musical (HomeGreeting)

struct HomeGreeting {
    enum Part {
        case morning
        case afternoon
        case night

        var phrase: String {
            switch self {
            case .morning: return "Buenos días"
            case .afternoon: return "Buenas tardes"
            case .night: return "Buenas noches"
            }
        }

        func suggestion(title: String, artist: String) -> String {
            switch self {
            case .morning: return "¿Empezamos el día con \(title) de \(artist)?"
            case .afternoon: return "¿Qué tal escuchar \(title) de \(artist)?"
            case .night: return "¿Relajamos la noche con \(title) de \(artist)?"
            }
        }
    }

    static func currentPart(hour: Int = Calendar.current.component(.hour, from: Date())) -> Part {
        switch hour {
        case 5...11: return .morning
        case 12...18: return .afternoon
        default: return .night
        }
    }

    static func line(hour: Int = Calendar.current.component(.hour, from: Date()), overrideName: String? = nil) -> String {
        let part = currentPart(hour: hour)
        let name = overrideName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty {
            let firstName = name.components(separatedBy: " ").first ?? name
            return "\(part.phrase), \(firstName)"
        }
        return part.phrase
    }
}

enum HomeCache {
    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("plavia-home.json")
    }

    static func save(_ shelves: [HomeShelf]) {
        guard let data = try? JSONEncoder().encode(shelves) else { return }
        try? data.write(to: file, options: .atomic)
    }

    static func load() -> [HomeShelf]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode([HomeShelf].self, from: data)
    }
}

// MARK: - Tu mezcla del día (Daily Mix determinista por fecha)

struct DailyMixManager {
    static func assemble(
        date: Date = Date(),
        history: [Song],
        favorites: [Song],
        recommendations: [Song]
    ) -> [Song] {
        var pool: [Song] = []
        pool.append(contentsOf: history)
        pool.append(contentsOf: favorites)
        pool.append(contentsOf: recommendations)

        // Eliminar duplicados por videoId
        var seen = Set<String>()
        var unique: [Song] = []
        for song in pool where !song.videoId.isEmpty {
            if !seen.contains(song.videoId) {
                seen.insert(song.videoId)
                unique.append(song)
            }
        }

        if unique.isEmpty { return [] }

        // Semilla determinista basada en el día juliano
        let epochDay = Int(date.timeIntervalSince1970 / 86400)
        var rng = SeededRandomNumberGenerator(seed: UInt64(bitPattern: Int64(epochDay)))
        unique.shuffle(using: &rng)

        let count = min(max(20, unique.count), 25)
        return Array(unique.prefix(count))
    }
}

// Generador pseudo-aleatorio lineal determinista para la mezcla del día
struct SeededRandomNumberGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x853c49e6748fea9b : seed
    }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

// MARK: - Resumen semanal de música (Tu semana en música)

struct WeekSummary {
    let minutes: Int
    let topArtists: [String]
    let topSongs: [Song]
    let lines: [String]

    static func compute(from history: [HistoryEntry]) -> WeekSummary? {
        let sevenDaysAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let recentEntries = history.filter { $0.playedAt >= sevenDaysAgo }
        guard !recentEntries.isEmpty else { return nil }

        // Estimar minutos reproducidos
        var totalSeconds: Double = 0
        var artistCounts: [String: Int] = [:]
        var songCounts: [String: (song: Song, count: Int)] = [:]

        for entry in recentEntries {
            totalSeconds += entry.song.duration ?? 210 // 3.5 min por defecto
            let artist = entry.song.artist.trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty {
                artistCounts[artist, default: 0] += 1
            }
            let key = entry.song.videoId
            if let existing = songCounts[key] {
                songCounts[key] = (existing.song, existing.count + 1)
            } else {
                songCounts[key] = (entry.song, 1)
            }
        }

        let minutes = max(1, Int(totalSeconds / 60))
        let topArtists = artistCounts.sorted { $0.value > $1.value }.prefix(3).map { $0.key }
        let topSongs = songCounts.values.sorted { $0.count > $1.count }.prefix(3).map { $0.song }

        var lines: [String] = []
        lines.append("\(minutes) minutos escuchados esta semana")
        if !topArtists.isEmpty {
            lines.append("Tus artistas: " + topArtists.joined(separator: ", "))
        }
        if let topTrack = topSongs.first {
            lines.append("Más escuchada: \(topTrack.title)")
        }

        return WeekSummary(
            minutes: minutes,
            topArtists: topArtists,
            topSongs: topSongs,
            lines: lines
        )
    }
}

// MARK: - Filtros para Estrenos de tus Artistas y Top 10

struct HomeChartsManager {
    static func detectCharts(from shelves: [HomeShelf]) -> (local: HomeShelf?, world: HomeShelf?) {
        var local: HomeShelf?
        var world: HomeShelf?

        for shelf in shelves {
            let title = shelf.title.lowercased()
            let isChart = title.contains("chart") || title.contains("top") || title.contains("mundial") ||
                          title.contains("éxito") || title.contains("exito") || title.contains("ranking") ||
                          title.contains("tendenc")
            let isWorld = title.contains("global") || title.contains("world") || title.contains("mundial")

            if isChart && shelf.items.count >= 10 {
                if isWorld && world == nil {
                    world = HomeShelf(title: shelf.title, items: Array(shelf.items.prefix(10)))
                } else if !isWorld && local == nil {
                    local = HomeShelf(title: shelf.title, items: Array(shelf.items.prefix(10)))
                }
            }
        }

        // Si no se encontraron estantes que digan exactamente "top", tomamos el primer estante con canciones para local y el segundo para mundial
        if local == nil, let first = shelves.first(where: { $0.songs.count >= 10 }) {
            local = HomeShelf(title: "Top 10 en tu región", items: Array(first.items.prefix(10)))
        }
        if world == nil, let second = shelves.dropFirst().first(where: { $0.songs.count >= 10 }) {
            world = HomeShelf(title: "Top 10 Mundial", items: Array(second.items.prefix(10)))
        }

        return (local, world)
    }

    static func filterPremieres(items: [HomeItem], userArtists: [String]) -> [HomeItem] {
        guard !userArtists.isEmpty else { return [] }
        let names = userArtists.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
        return items.filter { item in
            switch item {
            case .song(let s):
                let hay = "\(s.title) \(s.artist)".lowercased()
                return names.anyMatch(in: hay)
            case .browse(let b):
                let hay = "\(b.title) \(b.subtitle)".lowercased()
                return names.anyMatch(in: hay)
            }
        }
    }
}

private extension Array where Element == String {
    func anyMatch(in target: String) -> Bool {
        for name in self where target.contains(name) {
            return true
        }
        return false
    }
}
