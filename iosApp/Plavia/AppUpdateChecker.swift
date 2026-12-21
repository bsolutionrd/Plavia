import Foundation
import UIKit

/// Aviso de actualización iOS: lista releases `ios-v*` en GitHub (no `/latest`,
/// que es Android). Abre Safari; no instala sola.
enum AppUpdateChecker {
    struct UpdateInfo: Identifiable, Equatable {
        var id: String { version }
        var version: String
        var htmlURL: URL
    }

    private static let releasesURL =
        URL(string: "https://api.github.com/repos/bsolutionrd/Plavia/releases?per_page=30")!
    private static let userAgent = "Plavia-iOS"

    private enum Key {
        static let lastCheckDay = "plavia.update.lastCheckDay"
        static let snoozeVersion = "plavia.update.snoozeVersion"
        static let snoozeDay = "plavia.update.snoozeDay"
        /// `defaults write … debugForceUpdateNotice -bool true` fuerza el aviso.
        static let debugForce = "debugForceUpdateNotice"
    }

    /// Comprueba como mucho una vez al día. Fallos de red → nil (silencio).
    static func checkIfNeeded() async -> UpdateInfo? {
        let defaults = UserDefaults.standard
        let today = dayStamp()
        let force = defaults.bool(forKey: Key.debugForce)

        if !force, defaults.string(forKey: Key.lastCheckDay) == today {
            return nil
        }

        guard let remote = await fetchNewestIOSRelease() else {
            if !force { defaults.set(today, forKey: Key.lastCheckDay) }
            return nil
        }

        defaults.set(today, forKey: Key.lastCheckDay)

        // «Recordar más tarde» siempre gana ese día, incluso con debugForce.
        if defaults.string(forKey: Key.snoozeVersion) == remote.version,
           defaults.string(forKey: Key.snoozeDay) == today {
            return nil
        }

        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let newer = isNewer(remote.version, than: installed) || force
        guard newer else { return nil }
        return remote
    }

    static func remindLater(_ info: UpdateInfo) {
        let defaults = UserDefaults.standard
        defaults.set(info.version, forKey: Key.snoozeVersion)
        defaults.set(dayStamp(), forKey: Key.snoozeDay)
        defaults.set(false, forKey: Key.debugForce)
    }

    static func clearDebugForce() {
        UserDefaults.standard.set(false, forKey: Key.debugForce)
    }

    // MARK: - Network

    private static func fetchNewestIOSRelease() async -> UpdateInfo? {
        var request = URLRequest(url: releasesURL)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 12

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return nil
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }

        var best: UpdateInfo?
        for release in list {
            guard let tag = release["tag_name"] as? String, tag.hasPrefix("ios-v") else { continue }
            let version = String(tag.dropFirst("ios-v".count))
            guard !version.isEmpty,
                  let urlString = release["html_url"] as? String,
                  let url = URL(string: urlString) else { continue }
            let candidate = UpdateInfo(version: version, htmlURL: url)
            if best == nil || isNewer(candidate.version, than: best!.version) {
                best = candidate
            }
        }
        return best
    }

    // MARK: - Version compare (igual que Android AppUpdateChecker.isNewer)

    static func isNewer(_ latest: String, than current: String) -> Bool {
        let l = parseVersion(latest)
        let c = parseVersion(current)
        let n = max(l.parts.count, c.parts.count)
        for i in 0..<n {
            let a = i < l.parts.count ? l.parts[i] : 0
            let b = i < c.parts.count ? c.parts[i] : 0
            if a != b { return a > b }
        }
        return c.isPreRelease && !l.isPreRelease
    }

    private struct ParsedVersion {
        var parts: [Int]
        var isPreRelease: Bool
    }

    private static func parseVersion(_ raw: String) -> ParsedVersion {
        let dash = raw.firstIndex(of: "-")
        let base = dash.map { String(raw[..<$0]) } ?? raw
        let parts = base.split(separator: ".").map { Int($0) ?? 0 }
        return ParsedVersion(parts: parts, isPreRelease: dash != nil)
    }

    private static func dayStamp() -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}
