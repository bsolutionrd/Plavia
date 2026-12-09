import SwiftUI
import WebKit

/// La cookie `sp_dc` y el token del reproductor web, igual que en Android.
@MainActor
final class SpotifyAccount: ObservableObject {
    static let shared = SpotifyAccount()

    @Published private(set) var connected = false
    @Published private(set) var displayName = ""
    @Published private(set) var handle = ""
    @Published private(set) var photoURL: URL?
    @Published private(set) var profileFailed = false
    @Published private(set) var lastProfileError: String?

    private init() {
        if let keychain = KeychainStore.get(.spotifySpdc), !keychain.isEmpty {
            UserDefaults.standard.set(keychain, forKey: "spotifySpdc")
        }
        if let bearer = KeychainStore.get(.spotifyBearer), !bearer.isEmpty {
            UserDefaults.standard.set(bearer, forKey: "spotifyBearer")
        }
        connected = !(UserDefaults.standard.string(forKey: "spotifySpdc") ?? "").isEmpty
        displayName = UserDefaults.standard.string(forKey: "spotifyDisplayName") ?? ""
        handle = UserDefaults.standard.string(forKey: "spotifyHandle") ?? ""
        photoURL = UserDefaults.standard.string(forKey: "spotifyPhoto").flatMap(URL.init(string:))
        AccountLog.info("Spotify init connected=\(connected) nameEmpty=\(displayName.isEmpty) photo=\(photoURL != nil)")
    }

    var cookie: String? {
        let value = KeychainStore.get(.spotifySpdc)
            ?? UserDefaults.standard.string(forKey: "spotifySpdc")
            ?? ""
        return value.isEmpty ? nil : value
    }

    func saveCookie(_ value: String) {
        UserDefaults.standard.set(value, forKey: "spotifySpdc")
        _ = KeychainStore.set(value, for: .spotifySpdc)
        connected = true
        AccountLog.info("Spotify saveCookie len=\(value.count)")
    }

    func saveBearer(_ token: String, expiresAtMs: Double, clientId: String?) {
        UserDefaults.standard.set(token, forKey: "spotifyBearer")
        UserDefaults.standard.set(expiresAtMs, forKey: "spotifyBearerExpiry")
        _ = KeychainStore.set(token, for: .spotifyBearer)
        if let clientId, !clientId.isEmpty {
            UserDefaults.standard.set(clientId, forKey: "spotifyClientId")
        }
        AccountLog.info("Spotify saveBearer len=\(token.count) expiryMs=\(Int(expiresAtMs))")
    }

    func bearer() -> String? {
        let token = KeychainStore.get(.spotifyBearer)
            ?? UserDefaults.standard.string(forKey: "spotifyBearer")
            ?? ""
        let expiry = UserDefaults.standard.double(forKey: "spotifyBearerExpiry")
        guard !token.isEmpty, Date().timeIntervalSince1970 * 1000 < expiry - 30_000 else { return nil }
        return token
    }

    func applyProfile(name: String, handle: String, photo: URL?) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        displayName = clean
        self.handle = handle
        if let photo { photoURL = photo }
        UserDefaults.standard.set(clean, forKey: "spotifyDisplayName")
        UserDefaults.standard.set(handle, forKey: "spotifyHandle")
        if let photo {
            UserDefaults.standard.set(photo.absoluteString, forKey: "spotifyPhoto")
        }
        profileFailed = false
        lastProfileError = nil
        connected = true
        AccountLog.info("Spotify applyProfile name=\(clean) photo=\(photo != nil)")
    }

    func refreshProfile() async {
        guard connected || cookie != nil else {
            AccountLog.info("Spotify refreshProfile: skipped")
            return
        }
        connected = true
        lastProfileError = nil
        AccountLog.info("Spotify refreshProfile: start")
        if let live = await WebCookieSync.spotifySpdc() {
            saveCookie(live)
        }
        do {
            let profile = try await SpotifyClient.profile()
            applyProfile(name: profile.name, handle: profile.handle, photo: profile.photo)
            return
        } catch {
            lastProfileError = error.localizedDescription
            if displayName.isEmpty {
                applyProfile(name: "Spotify", handle: "", photo: nil)
            }
            profileFailed = false
            AccountLog.error("Spotify refreshProfile: \(error.localizedDescription)")
        }
    }

    func signOut() {
        for key in [
            "spotifySpdc", "spotifyBearer", "spotifyBearerExpiry", "spotifyClientId",
            "spotifyClientToken", "spotifyClientExpiry", "spotifyDisplayName", "spotifyHandle", "spotifyPhoto"
        ] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        KeychainStore.remove(.spotifySpdc)
        KeychainStore.remove(.spotifyBearer)
        connected = false
        displayName = ""
        handle = ""
        photoURL = nil
        profileFailed = false
        lastProfileError = nil
    }
}

enum SpotifyError: LocalizedError {
    case signedOut
    case rejected(String)

    var errorDescription: String? {
        switch self {
        case .signedOut: return "Entra otra vez a Spotify."
        case .rejected(let message): return message
        }
    }
}

struct SpotifyPlaylistItem: Identifiable {
    let id: String
    let name: String
    let owner: String
    let imageURL: URL?
}

struct SpotifyTrackItem: Identifiable {
    let id: String
    let title: String
    let artist: String
    let imageURL: URL?
}

enum SpotifyClient {
    private static let gql = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query")!
    private static let libraryHash = "973e511ca44261fda7eebac8b653155e7caee3675abb4fb110cc1b8c78b091c3"
    private static let playlistHash = "346811f856fb0b7e4f6c59f8ebea78dd081c6e2fb01b77c954b26259d5fc6763"
    private static let likedHash = "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240"
    /// Mismo hash que web/extension `profileAttributes`.
    private static let profileHash = "08ffb4730af3746e04a8301396f20875dbbce10c75243803091a9274eacc8ac0"
    static let likedId = "liked"
    private static let likedCover = URL(string: "https://misc.scdn.co/liked-songs/liked-songs-640.png")
    /// Mismo UA que Android SpotifyToken.CANVAS_UA / web player.
    private static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

    struct Profile {
        let name: String
        let handle: String
        let photo: URL?
    }

    /// Token como Android (`SpotifyToken.accessToken` via WebView + `/api/token`),
    /// perfil como la extensión (`profileAttributes`) y respaldo `/v1/me`.
    static func profile() async throws -> Profile {
        await ensureBearer()
        if let fromGql = try? await profileFromGraphQL() { return fromGql }
        if let fromApi = try? await profileFromAPI() { return fromApi }
        // Nunca dejar la tarjeta sin nombre.
        return Profile(name: "Spotify", handle: "", photo: nil)
    }

    /// Cosecha el bearer desde open.spotify.com si no hay uno vivo (Android harvestViaWebView).
    private static func ensureBearer() async {
        if currentBearer() != nil { return }
        let cookie = KeychainStore.get(.spotifySpdc)
            ?? UserDefaults.standard.string(forKey: "spotifySpdc")
            ?? ""
        guard !cookie.isEmpty else { return }
        AccountLog.info("servicio=Spotify harvest token start")
        if let harvested = await SpotifyTokenHarvest.shared.harvest(spdc: cookie) {
            await MainActor.run {
                SpotifyAccount.shared.saveBearer(
                    harvested.token,
                    expiresAtMs: harvested.expiresAtMs,
                    clientId: harvested.clientId
                )
            }
            AccountLog.info("servicio=Spotify harvest token ok len=\(harvested.token.count)")
        } else {
            AccountLog.error("servicio=Spotify harvest token failed")
        }
    }

    /// pathfinder `profileAttributes` → data.me.profile.{name,username,avatar.sources}
    private static func profileFromGraphQL() async throws -> Profile {
        let root = try await query(name: "profileAttributes", hash: profileHash, variables: [:])
        let profile = obj(obj(obj(root, "data"), "me"), "profile")
        let name = (str(profile, "name") ?? str(profile, "username") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let username = str(profile, "username") ?? ""
        guard !name.isEmpty || !username.isEmpty else {
            throw SpotifyError.rejected("profileAttributes vacío")
        }
        let resolved = name.isEmpty ? username : name
        let photo = cover(obj(profile, "avatar"))
        AccountLog.info("servicio=Spotify profileAttributes name=\(resolved) photo=\(photo != nil)")
        return Profile(
            name: resolved,
            handle: username.isEmpty ? "" : (username.hasPrefix("@") ? username : "@\(username)"),
            photo: photo
        )
    }

    private static func profileFromAPI() async throws -> Profile {
        guard let bearer = currentBearer() else {
            AccountLog.info("Spotify /v1/me: no bearer")
            throw SpotifyError.signedOut
        }
        let url = "https://api.spotify.com/v1/me"
        let clientTok = await clientToken()
        AccountLog.info("servicio=Spotify url=\(url) ua=\(userAgent.prefix(80)) bearer=yes clientTok=\(clientTok != nil)")
        var request = URLRequest(url: URL(string: url)!)
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let clientTok { request.setValue(clientTok, forHTTPHeaderField: "Client-Token") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body300 = String(data: data.prefix(300), encoding: .utf8)?
            .replacingOccurrences(of: "\n", with: " ") ?? ""
        AccountLog.info("servicio=Spotify url=\(url) http=\(status) bytes=\(data.count) body300=\(body300)")
        guard (200...299).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            AccountLog.error("servicio=Spotify url=\(url) error=HTTP \(status)")
            throw SpotifyError.rejected("Spotify /v1/me HTTP \(status)")
        }
        // Android/web: display_name → id/username; images[0] para foto.
        let trimmed = (json["display_name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let userId = (json["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = !trimmed.isEmpty ? trimmed : (!userId.isEmpty ? userId : "Spotify")
        let handle = (json["id"] as? String).map { "@\($0)" }
            ?? (json["email"] as? String)
            ?? ""
        let images = json["images"] as? [[String: Any]] ?? []
        let photo = (images.first?["url"] as? String).flatMap(URL.init(string:))
            ?? (images.last?["url"] as? String).flatMap(URL.init(string:))
        return Profile(name: name, handle: handle, photo: photo)
    }

    static func playlists() async throws -> [SpotifyPlaylistItem] {
        var collected: [SpotifyPlaylistItem] = [
            SpotifyPlaylistItem(id: likedId, name: "Canciones que te gustan", owner: "Spotify", imageURL: likedCover)
        ]
        var offset = 0
        while offset < 200 {
            let page = try await playlistPage(offset: offset)
            collected.append(contentsOf: page.items)
            offset += page.raw
            if page.raw == 0 || offset >= page.total { break }
        }
        return collected
    }

    static func tracks(playlistId: String) async throws -> [SpotifyTrackItem] {
        if playlistId == likedId { return try await likedTracks() }
        let variables: [String: Any] = [
            "uri": "spotify:playlist:\(playlistId)",
            "offset": 0,
            "limit": 100,
            "enableWatchFeedEntrypoint": false
        ]
        let root = try await query(name: "fetchPlaylist", hash: playlistHash, variables: variables)
        let content = obj(obj(obj(root, "data"), "playlistV2"), "content")
        return (arr(content, "items") ?? []).compactMap(track(from:))
    }

    static func match(_ track: SpotifyTrackItem) async -> Song? {
        let query = [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty, let results = try? await InnerTube.shared.searchTyped(query: query) else { return nil }
        let songs = results.compactMap { result -> Song? in
            if case .song(let song) = result { return song }
            return nil
        }
        let wanted = track.title.folding(options: .diacriticInsensitive, locale: .current).lowercased()
        return songs.first { $0.title.folding(options: .diacriticInsensitive, locale: .current).lowercased().contains(wanted) } ?? songs.first
    }

    private static func playlistPage(offset: Int) async throws -> (items: [SpotifyPlaylistItem], total: Int, raw: Int) {
        let variables: [String: Any] = [
            "filters": ["Playlists"],
            "order": NSNull(),
            "textFilter": "",
            "features": ["LIKED_SONGS", "YOUR_EPISODES_V2", "PRERELEASES", "EVENTS"],
            "limit": 50,
            "offset": offset,
            "flatten": true,
            "expandedFolders": [String](),
            "folderUri": NSNull(),
            "includeFoldersWhenFlattening": false
        ]
        let root = try await query(name: "libraryV3", hash: libraryHash, variables: variables)
        let library = obj(obj(obj(root, "data"), "me"), "libraryV3")
        let rawItems = arr(library, "items") ?? []
        let items = rawItems.compactMap { element -> SpotifyPlaylistItem? in
            guard let wrapper = obj(element, "item") else { return nil }
            let typeName = str(wrapper, "__typename") ?? ""
            guard typeName.localizedCaseInsensitiveContains("Playlist"),
                  let data = obj(wrapper, "data"),
                  str(data, "__typename") == "Playlist",
                  let uri = str(wrapper, "_uri") else { return nil }
            let name = str(data, "name") ?? ""
            guard !name.isEmpty else { return nil }
            let owner = str(obj(obj(data, "ownerV2"), "data"), "name") ?? ""
            return SpotifyPlaylistItem(id: uri.split(separator: ":").last.map(String.init) ?? uri, name: name, owner: owner, imageURL: cover(obj(data, "images")))
        }
        let total = int(library, "totalCount") ?? rawItems.count
        return (items, total, rawItems.count)
    }

    private static func likedTracks() async throws -> [SpotifyTrackItem] {
        let root = try await query(name: "fetchLibraryTracks", hash: likedHash, variables: ["offset": 0, "limit": 100])
        let tracks = obj(obj(obj(obj(root, "data"), "me"), "library"), "tracks")
        return (arr(tracks, "items") ?? []).compactMap { element in
            guard let wrapper = obj(element, "track"), let data = obj(wrapper, "data") else { return nil }
            let title = str(data, "name") ?? ""
            guard !title.isEmpty else { return nil }
            let uri = str(wrapper, "_uri") ?? str(data, "uri") ?? title
            return SpotifyTrackItem(
                id: uri.split(separator: ":").last.map(String.init) ?? uri,
                title: title,
                artist: artists(data),
                imageURL: cover(obj(obj(data, "albumOfTrack"), "coverArt"))
            )
        }
    }

    private static func track(from element: Any) -> SpotifyTrackItem? {
        guard let data = obj(obj(element, "itemV2"), "data") else { return nil }
        let title = str(data, "name") ?? ""
        guard !title.isEmpty else { return nil }
        let uri = str(data, "uri") ?? str(data, "_uri") ?? title
        return SpotifyTrackItem(
            id: uri.split(separator: ":").last.map(String.init) ?? uri,
            title: title,
            artist: artists(data),
            imageURL: cover(obj(obj(data, "albumOfTrack"), "coverArt"))
        )
    }

    private static func artists(_ data: [String: Any]) -> String {
        (arr(obj(data, "artists"), "items") ?? []).compactMap { str(obj($0, "profile"), "name") }.joined(separator: ", ")
    }

    private static func cover(_ images: [String: Any]?) -> URL? {
        let sources = arr(images, "sources") ?? arr(arr(images, "items")?.first, "sources") ?? []
        let best = sources.compactMap { source -> (String, Int)? in
            guard let url = str(source, "url") else { return nil }
            return (url, int(source, "width") ?? 0)
        }.max { $0.1 < $1.1 }
        return best.flatMap { URL(string: $0.0) }
    }

    private static func query(name: String, hash: String, variables: [String: Any]) async throws -> [String: Any] {
        guard let bearer = currentBearer() else { throw SpotifyError.signedOut }
        let clientToken = await clientToken()
        let body: [String: Any] = [
            "variables": variables,
            "operationName": name,
            "extensions": ["persistedQuery": ["version": 1, "sha256Hash": hash]]
        ]
        var request = URLRequest(url: gql)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("WebPlayer", forHTTPHeaderField: "App-Platform")
        request.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
        request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let clientToken { request.setValue(clientToken, forHTTPHeaderField: "Client-Token") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyError.rejected("Spotify respondió HTTP \(status). Entra otra vez.")
        }
        if let message = ((json["errors"] as? [Any])?.first as? [String: Any])?["message"] as? String, !message.isEmpty {
            throw SpotifyError.rejected(message)
        }
        return json
    }

    private static func currentBearer() -> String? {
        let token = KeychainStore.get(.spotifyBearer)
            ?? UserDefaults.standard.string(forKey: "spotifyBearer")
            ?? ""
        let expiry = UserDefaults.standard.double(forKey: "spotifyBearerExpiry")
        guard !token.isEmpty, Date().timeIntervalSince1970 * 1000 < expiry - 30_000 else { return nil }
        return token
    }

    private static func clientToken() async -> String? {
        let now = Date().timeIntervalSince1970 * 1000
        if let cached = UserDefaults.standard.string(forKey: "spotifyClientToken"),
           now < UserDefaults.standard.double(forKey: "spotifyClientExpiry") - 30_000 {
            return cached
        }
        guard let clientId = UserDefaults.standard.string(forKey: "spotifyClientId"), !clientId.isEmpty else { return nil }
        let version = await clientVersion()
        let device = deviceId()
        let payload: [String: Any] = [
            "client_data": [
                "client_version": version,
                "client_id": clientId,
                "js_sdk_data": [
                    "device_brand": "Apple",
                    "device_model": "iPhone",
                    "os": "ios",
                    "os_version": "16.0",
                    "device_id": device,
                    "device_type": "smartphone"
                ]
            ]
        ]
        var request = URLRequest(url: URL(string: "https://clienttoken.spotify.com/v1/clienttoken")!)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (200...299).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              str(json, "response_type") == "RESPONSE_GRANTED_TOKEN_RESPONSE",
              let token = str(obj(json, "granted_token"), "token"), !token.isEmpty else { return nil }
        let seconds = Double(int(obj(json, "granted_token"), "expires_after_seconds") ?? 3600)
        UserDefaults.standard.set(token, forKey: "spotifyClientToken")
        UserDefaults.standard.set(now + seconds * 1000, forKey: "spotifyClientExpiry")
        return token
    }

    private static func clientVersion() async -> String {
        if let cached = UserDefaults.standard.string(forKey: "spotifyClientVersion"), !cached.isEmpty { return cached }
        var request = URLRequest(url: URL(string: "https://open.spotify.com/")!)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let fallback = "1.2.46.25.g7b0b4b0a"
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let html = String(data: data, encoding: .utf8),
              let start = html.range(of: "appServerConfig\" type=\"text/plain\">"),
              let end = html[start.upperBound...].range(of: "</script>"),
              let decoded = Data(base64Encoded: String(html[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)),
              let json = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any],
              let version = json["clientVersion"] as? String, !version.isEmpty else { return fallback }
        UserDefaults.standard.set(version, forKey: "spotifyClientVersion")
        return version
    }

    private static func deviceId() -> String {
        if let stored = UserDefaults.standard.string(forKey: "spotifyDeviceId"), !stored.isEmpty { return stored }
        let created = UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: "spotifyDeviceId")
        return created
    }

    private static func obj(_ json: Any?, _ key: String) -> [String: Any]? {
        (json as? [String: Any])?[key] as? [String: Any]
    }

    private static func arr(_ json: Any?, _ key: String) -> [Any]? {
        (json as? [String: Any])?[key] as? [Any]
    }

    private static func str(_ json: Any?, _ key: String) -> String? {
        (json as? [String: Any])?[key] as? String
    }

    private static func int(_ json: Any?, _ key: String) -> Int? {
        ((json as? [String: Any])?[key] as? NSNumber)?.intValue
    }
}

/// Cosecha el accessToken del reproductor web, igual que Android `SpotifyToken.harvestViaWebView`:
/// carga open.spotify.com con `sp_dc` y lee la respuesta de `/api/token`.
@MainActor
final class SpotifyTokenHarvest: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let shared = SpotifyTokenHarvest()

    struct Harvested {
        let token: String
        let expiresAtMs: Double
        let clientId: String?
    }

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Harvested?, Never>?
    private var finished = false

    private static let hook = """
    (function () {
      if (window.__plaviaTokenHarvest) return;
      window.__plaviaTokenHarvest = true;
      var report = function (body) {
        try { window.webkit.messageHandlers.plaviaTokenHarvest.postMessage(body); } catch (e) {}
      };
      var isToken = function (u) { try { return String(u).indexOf('/api/token') !== -1; } catch (e) { return false; } };
      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function (input, init) {
          var url = (input && input.url) ? input.url : input;
          var result = origFetch.apply(this, arguments);
          if (isToken(url)) {
            try {
              result.then(function (res) {
                res.clone().text().then(report).catch(function () {});
              }).catch(function () {});
            } catch (e) {}
          }
          return result;
        };
      }
      var origOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__plaviaUrl = url;
        return origOpen.apply(this, arguments);
      };
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        try {
          xhr.addEventListener('load', function () {
            if (isToken(xhr.__plaviaUrl)) { try { report(xhr.responseText); } catch (e) {} }
          });
        } catch (e) {}
        return origSend.apply(this, arguments);
      };
    })();
    """

    func harvest(spdc: String) async -> Harvested? {
        if continuation != nil { return nil }
        finished = false
        return await withCheckedContinuation { cont in
            continuation = cont
            let config = WKWebViewConfiguration()
            let controller = WKUserContentController()
            controller.add(self, name: "plaviaTokenHarvest")
            controller.addUserScript(WKUserScript(source: Self.hook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            config.userContentController = controller
            config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
            web.navigationDelegate = self
            web.customUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"
            webView = web
            let cookie = HTTPCookie(properties: [
                .domain: ".spotify.com",
                .path: "/",
                .name: "sp_dc",
                .value: spdc,
                .secure: "TRUE"
            ])
            let store = web.configuration.websiteDataStore.httpCookieStore
            let load = {
                web.load(URLRequest(url: URL(string: "https://open.spotify.com/")!))
            }
            if let cookie {
                store.setCookie(cookie) { _ = load() }
            } else {
                _ = load()
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                self.finish(nil)
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? String,
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["accessToken"] as? String, !token.isEmpty,
              (json["isAnonymous"] as? Bool) != true else { return }
        let expiry = (json["accessTokenExpirationTimestampMs"] as? NSNumber)?.doubleValue
            ?? (Date().timeIntervalSince1970 * 1000 + 3_600_000)
        finish(Harvested(token: token, expiresAtMs: expiry, clientId: json["clientId"] as? String))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(Self.hook, completionHandler: nil)
    }

    private func finish(_ value: Harvested?) {
        guard !finished else { return }
        finished = true
        continuation?.resume(returning: value)
        continuation = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "plaviaTokenHarvest")
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
    }
}

struct SpotifyLibraryView: View {
    @ObservedObject private var account = SpotifyAccount.shared
    @State private var playlists: [SpotifyPlaylistItem] = []
    @State private var message = "Cargando tus listas de Spotify…"
    @State private var finished = false
    @State private var showLogin = false
    @State private var opened: SpotifyPlaylistItem?

    var body: some View {
        List {
            if !account.connected {
                Button("Agregar cuenta de Spotify") { showLogin = true }
            } else if !finished {
                ProgressView(message)
            } else if playlists.isEmpty {
                Text(message)
                Button("Entrar otra vez") { showLogin = true }
                Button("Quitar Spotify", role: .destructive) { account.signOut() }
            } else {
                ForEach(playlists) { playlist in
                    Button {
                        opened = playlist
                    } label: {
                        HStack(spacing: 12) {
                            AsyncImage(url: playlist.imageURL) { phase in
                                if let image = phase.image { image.resizable().scaledToFill() }
                                else { Color.white.opacity(0.12) }
                            }
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name).foregroundColor(.primary)
                                if !playlist.owner.isEmpty {
                                    Text(playlist.owner).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                Button("Quitar cuenta de Spotify", role: .destructive) { account.signOut() }
            }
        }
        .navigationTitle(opened == nil ? "Spotify" : (opened?.name ?? "Spotify"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
            if let opened {
                SpotifyTracksView(playlist: opened)
            }
        }
        .sheet(isPresented: $showLogin, onDismiss: load) {
            SpotifyLoginView()
        }
        .task { load() }
    }

    private func load() {
        guard account.connected else {
            playlists = []
            finished = true
            message = ""
            return
        }
        guard account.bearer() != nil else {
            playlists = []
            finished = true
            message = "Entra otra vez a Spotify para renovar la sesión."
            return
        }
        finished = false
        message = "Cargando tus listas de Spotify…"
        Task {
            do {
                playlists = try await SpotifyClient.playlists()
                message = ""
            } catch {
                playlists = []
                message = error.localizedDescription
            }
            finished = true
        }
    }
}

private struct SpotifyTracksView: View {
    @EnvironmentObject private var player: PlayerManager
    let playlist: SpotifyPlaylistItem
    @State private var tracks: [SpotifyTrackItem] = []
    @State private var message = "Cargando…"
    @State private var busyId: String?

    var body: some View {
        List {
            if tracks.isEmpty {
                Text(message).foregroundColor(.secondary)
            } else {
                if !message.isEmpty {
                    Text(message).font(.footnote).foregroundColor(.secondary)
                }
                ForEach(tracks) { track in
                    Button {
                        Task { await play(track) }
                    } label: {
                        HStack {
                            AsyncImage(url: track.imageURL) { phase in
                                if let image = phase.image { image.resizable().scaledToFill() }
                                else { Color.white.opacity(0.12) }
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            VStack(alignment: .leading) {
                                Text(track.title).foregroundColor(.primary).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if busyId == track.id { ProgressView() }
                        }
                    }
                    .disabled(busyId != nil)
                }
            }
        }
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                tracks = try await SpotifyClient.tracks(playlistId: playlist.id)
                message = tracks.isEmpty ? "Esta lista no tiene canciones." : ""
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func play(_ track: SpotifyTrackItem) async {
        busyId = track.id
        if let song = await SpotifyClient.match(track) {
            player.play(song)
        } else {
            message = "No encontré \(track.title) en YouTube Music."
        }
        busyId = nil
    }
}

struct SpotifyLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var status = "Inicia sesión. Al llegar a Spotify se guarda la cuenta."

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SpotifyWebView(status: $status) {
                    dismiss()
                }
                Text(status)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(12)
            }
            .navigationTitle("Spotify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
    }
}

private struct SpotifyWebView: UIViewRepresentable {
    @Binding var status: String
    let onReady: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(status: $status, onReady: onReady) }

    func makeUIView(context: Context) -> WKWebView {
        let content = WKUserContentController()
        content.add(context.coordinator, name: "spotifyToken")
        content.addUserScript(WKUserScript(source: Self.hook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let config = WKWebViewConfiguration()
        config.userContentController = content
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        web.load(URLRequest(url: URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    private static let hook = """
    (function () {
      if (window.__plaviaSpotify) return;
      window.__plaviaSpotify = true;
      var report = function (body) {
        try { window.webkit.messageHandlers.spotifyToken.postMessage(body); } catch (e) {}
      };
      var isToken = function (u) { try { return String(u).indexOf('/api/token') !== -1; } catch (e) { return false; } };
      var orig = window.fetch;
      if (orig) {
        window.fetch = function (input, init) {
          var url = (input && input.url) ? input.url : input;
          var result = orig.apply(this, arguments);
          if (isToken(url)) {
            try { result.then(function (res) { res.clone().text().then(report).catch(function () {}); }).catch(function () {}); } catch (e) {}
          }
          return result;
        };
      }
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        @Binding var status: String
        let onReady: () -> Void
        weak var web: WKWebView?
        private var finished = false

        init(status: Binding<String>, onReady: @escaping () -> Void) {
            _status = status
            self.onReady = onReady
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            readCookie(webView)
            if webView.url?.host?.contains("open.spotify.com") == true {
                scrapeProfile(webView)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? String,
                  let data = body.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = json["accessToken"] as? String, !token.isEmpty,
                  (json["isAnonymous"] as? Bool) != true else { return }
            let expiry = (json["accessTokenExpirationTimestampMs"] as? NSNumber)?.doubleValue
                ?? (Date().timeIntervalSince1970 * 1000 + 3_600_000)
            let clientId = json["clientId"] as? String
            Task { @MainActor in
                SpotifyAccount.shared.saveBearer(token, expiresAtMs: expiry, clientId: clientId)
                self.completeIfPossible()
            }
        }

        private func readCookie(_ webView: WKWebView) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                guard let cookie = cookies.first(where: { $0.name == "sp_dc" && !$0.value.isEmpty }) else { return }
                Task { @MainActor in
                    SpotifyAccount.shared.saveCookie(cookie.value)
                    self.status = "Cuenta encontrada. Esperando el acceso a tu biblioteca…"
                    self.completeIfPossible()
                }
            }
        }

        private func scrapeProfile(_ webView: WKWebView) {
            let script = #"""
            (function () {
              try {
                var html = document.documentElement.innerHTML;
                var name = null, id = null, photo = null;
                var m = html.match(/"display_name"\s*:\s*"([^"]+)"/);
                if (m) name = m[1];
                var u = html.match(/"uri"\s*:\s*"spotify:user:([^"]+)"/);
                if (u) id = u[1];
                var p = html.match(/"images"\s*:\s*\[\s*\{\s*"url"\s*:\s*"(https:[^"]+)"/);
                if (!p) p = html.match(/(https:\/\/i\.scdn\.co\/image\/[a-f0-9]+)/);
                if (p) photo = p[1].replace(/\\u0026/g, '&');
                if (!name && !id) return null;
                return { name: name || id, id: id, photo: photo };
              } catch (e) { return null; }
            })()
            """#
            webView.evaluateJavaScript(script) { raw, _ in
                guard let dict = raw as? [String: Any],
                      let name = dict["name"] as? String, !name.isEmpty else { return }
                Task { @MainActor in
                    let handle = (dict["id"] as? String).map { "@\($0)" } ?? ""
                    let photo = (dict["photo"] as? String).flatMap(URL.init(string:))
                    SpotifyAccount.shared.applyProfile(name: name, handle: handle, photo: photo)
                    self.completeIfPossible()
                }
            }
        }

        private func completeIfPossible() {
            guard !finished, SpotifyAccount.shared.cookie != nil, SpotifyAccount.shared.bearer() != nil else { return }
            finished = true
            status = "Cuenta de Spotify guardada."
            Task { @MainActor in
                if SpotifyAccount.shared.displayName.isEmpty {
                    await SpotifyAccount.shared.refreshProfile()
                }
                onReady()
            }
        }
    }
}
