import Foundation

/// Clon reducido de Android `TrackMatcher`: queries + best match.
enum TrackMatcher {
    struct Target {
        var title: String
        var artist: String = ""
        var durationSec: Int? = nil
        var album: String? = nil
    }

    static func targetOf(_ song: Song) -> Target {
        Target(
            title: song.title,
            artist: song.artist,
            durationSec: song.duration.map { Int($0.rounded()) },
            album: song.album
        )
    }

    static func queries(_ target: Target) -> [String] {
        let title = searchableTitle(target.title, artist: target.artist)
        guard !title.isEmpty else { return [] }
        let artist = primaryArtist(target.artist)
        if artist.isEmpty { return [title] }
        return ["\(title) \(artist)", title]
    }

    static func best(candidates: [AddonTrack], target: Target) -> AddonTrack? {
        ranked(candidates, target: target).first
    }

    static func ranked(_ candidates: [AddonTrack], target: Target) -> [AddonTrack] {
        let wantTitle = normalize(searchableTitle(target.title, artist: target.artist))
        let wantVersions = versionMarkers(target.title)
        return candidates
            .compactMap { track -> (AddonTrack, Int)? in
                let gotTitle = normalize(searchableTitle(track.title, artist: track.artist))
                guard !wantTitle.isEmpty, gotTitle == wantTitle else { return nil }
                let gotVersions = versionMarkers(track.title)
                guard wantVersions == gotVersions else { return nil }
                if !target.artist.isEmpty && !track.artist.isEmpty {
                    guard sharesArtist(target.artist, track.artist) else { return nil }
                }
                if let wantDur = target.durationSec, let gotDur = track.durationSec {
                    let slack = max(12, Int(Double(wantDur) * 0.18))
                    if abs(wantDur - gotDur) > slack { return nil }
                }
                var score = 100
                if let wantDur = target.durationSec, let gotDur = track.durationSec {
                    score -= abs(wantDur - gotDur)
                }
                if sharesArtist(target.artist, track.artist) { score += 20 }
                let aq = (track.audioQuality + " " + track.format).lowercased()
                if aq.contains("flac") || aq.contains("lossless") { score += 30 }
                if aq.contains("hires") || aq.contains("hi-res") || aq.contains("24") { score += 10 }
                return (track, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    static func searchableTitle(_ title: String, artist: String = "") -> String {
        var t = title
        // Quitar (From "…"), [Official…], feat., etc. — conservar remix/live/acoustic.
        let dropPatterns = [
            #"\([^)]*from\s+[\"“][^\"”]+[\"”][^)]*\)"#,
            #"\[[^\]]*official[^\]]*\]"#,
            #"\([^)]*official[^)]*\)"#,
            #"\([^)]*lyric[^)]*\)"#,
            #"\([^)]*video[^)]*\)"#,
        ]
        for p in dropPatterns {
            if let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive) {
                t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
            }
        }
        if !artist.isEmpty {
            let a = normalize(artist)
            if t.lowercased().hasPrefix(a + " - ") {
                t = String(t.dropFirst(a.count + 3))
            }
        }
        return normalize(t)
    }

    static func primaryArtist(_ artist: String) -> String {
        let parts = normalize(artist).components(separatedBy: CharacterSet(charactersIn: ",&/"))
        return parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func sharesArtist(_ wanted: String, _ got: String) -> Bool {
        let want = artistNames(wanted)
        let have = artistNames(got)
        guard !want.isEmpty, !have.isEmpty else { return false }
        return want.contains { w in have.contains { h in sameArtist(w, h) } }
    }

    private static func artistNames(_ raw: String) -> [String] {
        normalize(raw)
            .components(separatedBy: CharacterSet(charactersIn: ",&/"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func sameArtist(_ a: String, _ b: String) -> Bool {
        a == b || a.contains(b) || b.contains(a)
    }

    private static func versionMarkers(_ title: String) -> Set<String> {
        let words = ["remix", "live", "acoustic", "instrumental", "karaoke", "sped up", "slowed"]
        let n = title.lowercased()
        return Set(words.filter { n.contains($0) })
    }

    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let cleaned = folded.replacingOccurrences(of: #"[\p{P}\p{S}]+"#, with: " ", options: .regularExpression)
        return cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}
