import Foundation
import OSLog

/// Clon de Android `SourceTrace.kt`. Solo DEBUG; nunca decide el match.
enum SourceTrace {
    private static let logger = Logger(subsystem: "com.music.plavia", category: "PlaviaSources")

    @MainActor
    static func roster(title: String, asked: [SourceConfig]) {
        #if DEBUG
        let askedIds = Set(asked.map(\.id))
        let all = SourceRegistry.shared.configs.sorted { $0.kind.rank < $1.kind.rank }
        logger.debug("—— \(title, privacy: .public) ——")
        for config in all {
            let whereBase = publicBase(config.baseUrl)
            let why: String?
            if askedIds.contains(config.id) {
                why = nil
            } else if !config.enabled {
                why = "desactivada"
            } else {
                why = "fuera de esta pasada"
            }
            if let why {
                logger.debug("saltada \(config.displayName, privacy: .public) \(whereBase, privacy: .public): \(why, privacy: .public)")
            } else {
                logger.debug("en la pasada \(config.displayName, privacy: .public) \(whereBase, privacy: .public)")
            }
        }
        #endif
    }

    static func searched(
        source: SourceConfig,
        query: String,
        target: TrackMatcher.Target,
        candidates: [AddonTrack],
        started: Date
    ) {
        #if DEBUG
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let whereBase = publicBase(source.baseUrl)
        logger.debug(
            "consultada \(source.displayName, privacy: .public) \(whereBase, privacy: .public) query=\"\(query, privacy: .public)\" \(ms)ms resultados=\(candidates.count)"
        )
        let winners = Set(TrackMatcher.ranked(candidates, target: target).prefix(3).map(\.id))
        let top = candidates.prefix(8)
        var shown = 0
        for song in top {
            guard shown < 3 else { break }
            let why: String
            if winners.contains(song.id) {
                why = "aceptado"
            } else {
                why = "rechazado"
            }
            let dur = song.duration.map { String(format: "%.0fs", $0) } ?? "?"
            logger.debug("  \"\(song.title, privacy: .public)\" / \(song.artist, privacy: .public) \(dur, privacy: .public) → \(why, privacy: .public)")
            shown += 1
        }
        #endif
    }

    static func failed(source: SourceConfig, error: Error, started: Date) {
        #if DEBUG
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let whereBase = publicBase(source.baseUrl)
        let cause = redact(String(describing: error))
        logger.debug("falló \(source.displayName, privacy: .public) \(whereBase, privacy: .public) \(ms)ms: \(cause, privacy: .public)")
        #endif
    }

    static func won(title: String, winner: String?, asked: [String]) {
        #if DEBUG
        let w = winner ?? "ninguna (YouTube si sigue en la cola)"
        logger.debug("ganó \(w, privacy: .public) para \"\(title, privacy: .public)\" entre \(asked.joined(separator: ", "), privacy: .public)")
        #endif
    }

    private static func redact(_ message: String) -> String {
        message.replacingOccurrences(of: #"https?://\S+"#, with: "[url]", options: .regularExpression)
            .prefix(180)
            .description
    }

    /// Scheme, host, port y path. Sin userinfo, query ni fragment.
    static func publicBase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "(sin url)" }
        guard let url = URL(string: trimmed), let host = url.host else { return "(url no http)" }
        let scheme = (url.scheme ?? "https").lowercased()
        let defaultPort = scheme == "https" ? 443 : 80
        let port = (url.port != nil && url.port != defaultPort) ? ":\(url.port!)" : ""
        let path = url.path.split(separator: "/").map { seg -> String in
            seg.count > 24 ? "…" : String(seg)
        }.joined(separator: "/")
        let pathPart = path.isEmpty ? "" : "/\(path)"
        return "\(scheme)://\(host)\(port)\(pathPart)"
    }
}
