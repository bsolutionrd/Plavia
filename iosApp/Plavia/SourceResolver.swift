import Foundation

/// Clon de Android `SourceResolver` + camino de `AddonSource` para una canción de YouTube.
enum SourceResolver {
    struct ResolvedStream {
        var url: URL
        var sourceLabel: String
        var claimed: StreamClaimedFormat?
        var sourceConfigId: String?
    }

    /// Resuelve URL de audio: addons activos en orden, luego nil → YouTube.
    static func resolveStreamURL(for song: Song) async -> ResolvedStream? {
        let direct = UserDefaults.standard.object(forKey: "directSourceStream") as? Bool ?? true
        guard direct else { return nil }

        // Fila ya clavada a un addon (src:config|track).
        if let parsed = await MainActor.run(body: { SourceRegistry.parseTrackKey(song.videoId) }) {
            if let resolved = await streamPinned(configId: parsed.configId, trackId: parsed.trackId) {
                return resolved
            }
            return nil
        }

        let target = TrackMatcher.targetOf(song)
        let sources = await MainActor.run { SourceRegistry.shared.activeForPlayback().filter { $0.kind == .addon } }
        await MainActor.run { SourceTrace.roster(title: target.title, asked: sources) }
        let request = StreamRequest.lossless
        var askedNames: [String] = []

        for config in sources {
            askedNames.append(config.displayName)
            if let resolved = await resolveViaAddon(config: config, target: target, request: request) {
                SourceTrace.won(title: target.title, winner: config.displayName, asked: askedNames)
                return resolved
            }
        }
        SourceTrace.won(title: target.title, winner: nil, asked: askedNames)
        return nil
    }

    private static func streamPinned(configId: String, trackId: String) async -> ResolvedStream? {
        guard let config = await MainActor.run(body: { SourceRegistry.shared.config(configId) }),
              config.enabled, config.kind == .addon, !config.baseUrl.isEmpty else { return nil }
        let started = Date()
        do {
            let answer = try await AddonClient.stream(
                baseUrl: config.baseUrl,
                trackId: trackId,
                tier: StreamRequest.lossless.tier,
                pickedQuality: config.pickedQuality
            )
            if answer.isEncrypted { return nil }
            guard let raw = Optional(answer.url), !raw.isEmpty, let url = URL(string: raw) else { return nil }
            return ResolvedStream(
                url: url,
                sourceLabel: config.displayName,
                claimed: answer.claimedFormat,
                sourceConfigId: config.id
            )
        } catch {
            SourceTrace.failed(source: config, error: error, started: started)
            return nil
        }
    }

    private static func resolveViaAddon(
        config: SourceConfig,
        target: TrackMatcher.Target,
        request: StreamRequest
    ) async -> ResolvedStream? {
        let queries = TrackMatcher.queries(target)
        guard !queries.isEmpty else { return nil }
        var all: [AddonTrack] = []
        for q in queries.prefix(2) {
            let started = Date()
            do {
                let tracks = try await AddonClient.search(
                    baseUrl: config.baseUrl,
                    query: q,
                    tier: request.tier,
                    title: target.title,
                    artist: target.artist,
                    pickedQuality: config.pickedQuality
                )
                SourceTrace.searched(source: config, query: q, target: target, candidates: tracks, started: started)
                all.append(contentsOf: tracks)
                if TrackMatcher.best(candidates: tracks, target: target) != nil { break }
            } catch {
                SourceTrace.failed(source: config, error: error, started: started)
                continue
            }
        }
        guard let best = TrackMatcher.best(candidates: all, target: target) else { return nil }
        let started = Date()
        do {
            let answer = try await AddonClient.stream(
                baseUrl: config.baseUrl,
                trackId: best.id,
                tier: request.tier,
                pickedQuality: config.pickedQuality
            )
            if answer.isEncrypted { return nil }
            if let raw = Optional(answer.url), !raw.isEmpty, let url = URL(string: raw) {
                return ResolvedStream(
                    url: url,
                    sourceLabel: config.displayName,
                    claimed: answer.claimedFormat,
                    sourceConfigId: config.id
                )
            }
            if let fallback = best.streamURL, let url = URL(string: fallback) {
                return ResolvedStream(
                    url: url,
                    sourceLabel: config.displayName,
                    claimed: StreamClaimedFormat(codec: best.format.isEmpty ? nil : best.format),
                    sourceConfigId: config.id
                )
            }
        } catch {
            SourceTrace.failed(source: config, error: error, started: started)
            if let fallback = best.streamURL, let url = URL(string: fallback) {
                return ResolvedStream(
                    url: url,
                    sourceLabel: config.displayName,
                    claimed: StreamClaimedFormat(codec: best.format.isEmpty ? nil : best.format),
                    sourceConfigId: config.id
                )
            }
        }
        return nil
    }
}
