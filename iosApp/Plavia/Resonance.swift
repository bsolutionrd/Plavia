import SwiftUI

/// Scrobble a un Resonance que el usuario escribe. No hay servidor por defecto.
/// `POST /api/v1/users/{name}/nowplaying` y `.../listens` con `Authorization: Bearer`.
@MainActor
final class ResonanceScrobbler {
    static let shared = ResonanceScrobbler()

    private var nowPlayingId: String?
    private var scrobbledId: String?
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config)
    }()

    func note(song: Song?, position: Double, duration: Double, playing: Bool) {
        guard playing, let song else { return }
        guard Self.isEnabled, let account = Self.account() else { return }
        if nowPlayingId != song.videoId {
            nowPlayingId = song.videoId
            scrobbledId = nil
            let snapshot = account
            Task { await submitNowPlaying(snapshot, song: song, position: position, duration: duration) }
            // La posición puede seguir siendo la de la canción anterior
            // hasta que el reloj vuelva a cero. No scrobblear en ese frame.
            return
        }
        guard duration > 1, scrobbledId != song.videoId else { return }
        let threshold = duration * Double(Self.thresholdPercent) / 100
        guard position >= threshold else { return }
        scrobbledId = song.videoId
        let snapshot = account
        Task { await submitListen(snapshot, song: song, duration: duration) }
    }

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "resonance_enabled")
    }

    static var thresholdPercent: Int {
        let stored = UserDefaults.standard.object(forKey: "resonance_threshold") as? Int
        return min(max(stored ?? 50, 1), 100)
    }

    struct Account {
        var server: String
        var username: String
        var apiKey: String
        var primaryArtistOnly: Bool
    }

    static func account() -> Account? {
        let server = normalizeServer(UserDefaults.standard.string(forKey: "resonance_server"))
        let username = UserDefaults.standard.string(forKey: "resonance_username")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let apiKey = UserDefaults.standard.string(forKey: "resonance_api_key") ?? ""
        guard !server.isEmpty, !username.isEmpty, !apiKey.isEmpty else { return nil }
        return Account(
            server: server,
            username: username,
            apiKey: apiKey,
            primaryArtistOnly: UserDefaults.standard.bool(forKey: "resonance_primary_artist")
        )
    }

    /// `scheme://host[:port]`, sin ruta. Vacío si no se puede usar.
    static func normalizeServer(_ raw: String?) -> String {
        var candidate = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !candidate.isEmpty else { return "" }
        while candidate.hasSuffix("/") { candidate.removeLast() }
        if !candidate.contains("://") { candidate = "https://" + candidate }
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.path.isEmpty || components.path == "/" else { return "" }
        var base = "\(scheme)://\(host)"
        if let port = components.port { base += ":\(port)" }
        return String(base.prefix(500))
    }

    static func check(server: String, username: String, apiKey: String) async -> Bool {
        let base = normalizeServer(server)
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !name.isEmpty, !apiKey.isEmpty,
              let url = url(base, name, "profile") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

    private func submitNowPlaying(_ account: Account, song: Song, position: Double, duration: Double) async {
        let remaining = Int(((duration - max(position, 0)) ).rounded())
        let expires = duration > 1 ? min(max(remaining, 1), 86_400) : 60
        var body: [String: Any] = [
            "artist": artist(song, primaryOnly: account.primaryArtistOnly),
            "track": song.title,
            "expires_in": expires
        ]
        if let album = song.album, !album.isEmpty { body["album"] = album }
        guard let url = Self.url(account.server, account.username, "nowplaying") else { return }
        _ = await post(url, apiKey: account.apiKey, body: body)
    }

    private func submitListen(_ account: Account, song: Song, duration: Double) async {
        var body: [String: Any] = [
            "artist": artist(song, primaryOnly: account.primaryArtistOnly),
            "track": song.title,
            "listened_at": iso8601(Date())
        ]
        if let album = song.album, !album.isEmpty { body["album"] = album }
        let ms = Int(duration * 1000)
        if ms > 0 { body["duration_ms"] = ms }
        guard let url = Self.url(account.server, account.username, "listens") else { return }
        _ = await post(url, apiKey: account.apiKey, body: body)
    }

    private func artist(_ song: Song, primaryOnly: Bool) -> String {
        guard primaryOnly else { return song.artist }
        let separators = [" feat. ", " ft. ", " & ", ","]
        var name = song.artist
        for separator in separators {
            if let range = name.range(of: separator, options: .caseInsensitive) {
                name = String(name[..<range.lowerBound])
            }
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? song.artist : trimmed
    }

    private func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func url(_ server: String, _ username: String, _ leaf: String) -> URL? {
        let encoded = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        return URL(string: "\(server)/api/v1/users/\(encoded)/\(leaf)")
    }

    private func post(_ url: URL, apiKey: String, body: [String: Any]) async -> Int {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? -1
        } catch {
            return -1
        }
    }
}

struct ResonanceSettingsView: View {
    @AppStorage("resonance_enabled") private var enabled = false
    @AppStorage("resonance_server") private var server = ""
    @AppStorage("resonance_username") private var username = ""
    @AppStorage("resonance_api_key") private var apiKey = ""
    @AppStorage("resonance_threshold") private var threshold = 50
    @AppStorage("resonance_primary_artist") private var primaryArtist = false
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                Text(L10n.text("resonance_login_description"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Section {
                Toggle(L10n.text("resonance_enabled"), isOn: $enabled)
                TextField(L10n.text("resonance_server"), text: $server)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField(L10n.text("resonance_username"), text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(L10n.text("resonance_api_key"), text: $apiKey)
            }
            Section {
                Button(L10n.text("resonance_save")) {
                    Task { await verify() }
                }
                if let status {
                    Text(status)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("resonance_threshold"))
                    Slider(value: Binding(
                        get: { Double(threshold) },
                        set: { threshold = Int($0.rounded()) }
                    ), in: 10...90, step: 5)
                    Text("\(threshold)%")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Toggle(L10n.text("resonance_primary_artist"), isOn: $primaryArtist)
            }
            Section {
                Button(L10n.text("resonance_forget"), role: .destructive) {
                    enabled = false
                    server = ""
                    username = ""
                    apiKey = ""
                    status = nil
                }
            }
        }
        .navigationTitle(L10n.text("resonance"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func verify() async {
        let ok = await ResonanceScrobbler.check(server: server, username: username, apiKey: apiKey)
        if ok {
            server = ResonanceScrobbler.normalizeServer(server)
            enabled = true
            status = L10n.text("resonance_saved")
        } else {
            enabled = false
            status = L10n.text("resonance_invalid")
        }
    }
}
