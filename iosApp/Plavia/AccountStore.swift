import Foundation
import CryptoKit
import UIKit

extension Notification.Name {
    static let plaviaOpenYouTubeLogin = Notification.Name("plavia.openYouTubeLogin")
}

/// Sesión de YouTube Music, guardada como en Android (AuthStore): la cookie
/// del navegador, el visitante y la identidad que devuelve ytcfg.
@MainActor
final class AccountStore: ObservableObject {
    static let shared = AccountStore()

    @Published private(set) var accountName: String
    @Published private(set) var channelName: String
    @Published private(set) var photoURL: URL?
    @Published private(set) var signedIn: Bool
    @Published private(set) var identityFailed = false
    @Published private(set) var lastProfileError: String?

    private let defaults = UserDefaults.standard

    private init() {
        accountName = defaults.string(forKey: Key.name) ?? ""
        channelName = defaults.string(forKey: Key.channel) ?? ""
        photoURL = defaults.string(forKey: Key.photo).flatMap(URL.init(string:))
        // Prefer Keychain (dispositivo), luego UserDefaults.
        if let keychainCookie = KeychainStore.get(.ytCookie), Self.hasApiSid(keychainCookie) {
            defaults.set(keychainCookie, forKey: Key.cookie)
        }
        signedIn = Self.hasApiSid(defaults.string(forKey: Key.cookie) ?? "")
        AccountLog.info("init signedIn=\(signedIn) nameEmpty=\(accountName.isEmpty) photo=\(photoURL != nil)")
        loadAccounts()
        accounts.removeAll { $0.name.isEmpty }
        persistAccounts()
    }

    /// Datos que Innertube lee desde cualquier hilo. No toca la interfaz.
    /// Misma firma que Android `Innertube.sapisidHash`: un solo `SAPISIDHASH`
    /// con `sha1(ts + " " + secret + " " + origin)` — no SAPISID1/3PHASH.
    nonisolated static func authorization(origin: String = "https://music.youtube.com") -> AuthHeader? {
        let defaults = UserDefaults.standard
        let cookie = KeychainStore.get(.ytCookie)
            ?? defaults.string(forKey: Key.cookie)
            ?? ""
        guard hasApiSid(cookie), let sapisid = sapisid(from: cookie) else { return nil }
        let timestamp = Int(Date().timeIntervalSince1970)
        let material = Data("\(timestamp) \(sapisid) \(origin)".utf8)
        let digest = Insecure.SHA1.hash(data: material)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return AuthHeader(
            cookie: cookie,
            authorization: "SAPISIDHASH \(timestamp)_\(hex)",
            authUser: defaults.string(forKey: Key.authUser) ?? "0",
            pageId: defaults.string(forKey: Key.pageId),
            dataSyncId: normalizeDataSyncId(defaults.string(forKey: Key.dataSyncId)),
            visitorData: defaults.string(forKey: Key.visitor)
        )
    }

    nonisolated static func normalizeDataSyncId(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else { return nil }
        guard let separator = value.range(of: "||") else { return value }
        let after = value[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !after.isEmpty { return String(after) }
        let before = value[..<separator.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return before.isEmpty ? nil : String(before)
    }

    func clearDataSyncId() {
        defaults.removeObject(forKey: Key.dataSyncId)
    }

    func save(_ session: CapturedSession) {
        persistCookie(session.cookie)
        defaults.set(session.visitorData, forKey: Key.visitor)
        defaults.set(Self.normalizeDataSyncId(session.dataSyncId), forKey: Key.dataSyncId)
        defaults.set(session.pageId, forKey: Key.pageId)
        defaults.set(session.authUser, forKey: Key.authUser)
        defaults.set(session.clientVersion, forKey: Key.clientVersion)
        if let name = session.accountName, !name.isEmpty {
            defaults.set(name, forKey: Key.name)
            accountName = name
        }
        if let channel = session.channelName, !channel.isEmpty {
            defaults.set(channel, forKey: Key.channel)
            channelName = channel
        }
        signedIn = Self.hasApiSid(session.cookie)
        AccountLog.info("save session signedIn=\(signedIn) name=\(!accountName.isEmpty) cookieLen=\(session.cookie.count)")
        rememberCurrent()
    }

    private func persistCookie(_ cookie: String) {
        defaults.set(cookie, forKey: Key.cookie)
        _ = KeychainStore.set(cookie, for: .ytCookie)
    }

    /// Copia cookies vivas del WKWebView al string/Keychain/URLSession.
    func syncCookiesFromWebKit() async {
        let header = await WebCookieSync.youtubeCookieHeader()
        guard Self.hasApiSid(header) else {
            AccountLog.info("syncCookiesFromWebKit: WK jar without SAPISID; keeping stored cookie")
            return
        }
        persistCookie(header)
        signedIn = true
        AccountLog.info("syncCookiesFromWebKit: persisted cookieLen=\(header.count)")
    }

    func updateName(_ name: String, channel: String?) {
        updateIdentity(name: name, channel: channel, photo: nil)
    }

    var resolvedName: String {
        let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.caseInsensitiveCompare("Cuenta") == .orderedSame { return "" }
        return name
    }

    func updateIdentity(name: String, channel: String?, photo: URL?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare("Cuenta") != .orderedSame else { return }
        defaults.set(trimmed, forKey: Key.name)
        accountName = trimmed
        if let channel, !channel.isEmpty {
            defaults.set(channel, forKey: Key.channel)
            channelName = channel
        }
        if let photo {
            defaults.set(photo.absoluteString, forKey: Key.photo)
            photoURL = photo
        }
        rememberCurrent()
        identityFailed = false
    }

    func refreshIdentity() async {
        guard signedIn || Self.hasApiSid(defaults.string(forKey: Key.cookie) ?? "") else {
            AccountLog.info("refreshIdentity: skipped (not signed in)")
            return
        }
        // Igual que Android: CookieManager.getCookie(music.youtube.com) fresco del WebView.
        await syncCookiesFromWebKit()
        signedIn = true
        lastProfileError = nil
        AccountLog.info("servicio=YouTube refreshIdentity start (Android URLSession clone) nameEmpty=\(resolvedName.isEmpty)")
        do {
            let identity = try await InnerTube.shared.accountIdentity()
            let photo = await Self.cachedPhoto(identity.photo)
            updateIdentity(name: identity.name, channel: identity.channel, photo: photo ?? identity.photo)
            rememberCurrent()
            identityFailed = false
            lastProfileError = nil
            AccountLog.info("refreshIdentity: name=\(identity.name) photo=\((photo ?? identity.photo) != nil)")
        } catch {
            lastProfileError = error.localizedDescription
            identityFailed = resolvedName.isEmpty
            AccountLog.error("refreshIdentity: \(error.localizedDescription)")
            rememberCurrent()
        }
    }

    private func mergeChannels(_ channels: [StoredAccount]) {
        let cookie = defaults.string(forKey: Key.cookie) ?? ""
        var merged = channels
            .filter { !$0.name.isEmpty }
            .map { channel -> StoredAccount in
                var item = channel
                if item.cookie.isEmpty { item.cookie = cookie }
                return item
            }
        for existing in accounts where existing.cookie != cookie && !existing.name.isEmpty {
            if !merged.contains(where: { $0.cookie == existing.cookie && $0.name == existing.name }) {
                merged.append(existing)
            }
        }
        accounts = merged
        if let active = merged.first(where: { $0.name == resolvedName })
            ?? merged.first(where: { $0.cookie == cookie })
            ?? merged.first {
            defaults.set(active.id, forKey: Key.active)
            if let avatar = active.avatar, let url = URL(string: avatar) {
                photoURL = url
                defaults.set(avatar, forKey: Key.photo)
            }
            if resolvedName.isEmpty {
                updateIdentity(name: active.name, channel: active.handle, photo: photoURL)
            }
        }
        persistAccounts()
    }

    nonisolated static func normalizePhotoURL(_ remote: URL?) -> URL? {
        guard let remote else { return nil }
        var address = remote.absoluteString
            .replacingOccurrences(of: "\\u0026", with: "&")
            .replacingOccurrences(of: "\\u003d", with: "=")
            .replacingOccurrences(of: "\\/", with: "/")
        if address.hasPrefix("//") { address = "https:" + address }
        // Pedir un tamaño usable; las URLs s=48 se ven pixeladas / a veces fallan.
        if address.contains("googleusercontent.com") || address.contains("ggpht.com") {
            if let range = address.range(of: "=s", options: .backwards) {
                let prefix = address[..<range.lowerBound]
                address = "\(prefix)=s256-c-k-c0x00ffffff-no-rj"
            }
        }
        return URL(string: address)
    }

    private static func cachedPhoto(_ remote: URL?) async -> URL? {
        guard let url = normalizePhotoURL(remote) else { return nil }
        if let data = await downloadPhotoData(url), UIImage(data: data) != nil {
            let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("plavia-account-photo-\(url.absoluteString.hashValue).jpg")
            try? data.write(to: file, options: .atomic)
            return file
        }
        return url
    }

    nonisolated static func downloadPhotoData(_ url: URL) async -> Data? {
        guard url.scheme?.lowercased() == "https" || url.isFileURL else {
            AccountLog.error("photo blocked non-https: \(url.absoluteString.prefix(80))")
            return nil
        }
        if url.isFileURL {
            return try? Data(contentsOf: url)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(YouTubeLoginWebView.safariUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        if let auth = authorization() {
            request.setValue(auth.cookie, forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            AccountLog.info("photo GET \(url.host ?? "?") → HTTP \(status) bytes=\(data.count)")
            guard status < 400, !data.isEmpty, data.count > 80 else { return nil }
            return data
        } catch {
            AccountLog.error("photo GET failed: \(error.localizedDescription)")
            return nil
        }
    }

    func signOut() {
        let cookie = defaults.string(forKey: Key.cookie)
        for key in [Key.cookie, Key.visitor, Key.dataSyncId, Key.pageId, Key.authUser, Key.clientVersion, Key.name, Key.channel, Key.photo, Key.active] {
            defaults.removeObject(forKey: key)
        }
        KeychainStore.remove(.ytCookie)
        if let cookie { accounts.removeAll { $0.cookie == cookie } }
        accountName = ""
        channelName = ""
        photoURL = nil
        identityFailed = false
        lastProfileError = nil
        signedIn = false
        persistAccounts()
    }

    func remove(_ account: StoredAccount) {
        let wasActive = activeAccountId == account.id || defaults.string(forKey: Key.cookie) == account.cookie
        accounts.removeAll { $0.id == account.id || $0.cookie == account.cookie }
        persistAccounts()
        guard wasActive else { return }
        if let next = accounts.first {
            activate(next)
        } else {
            for key in [Key.cookie, Key.visitor, Key.dataSyncId, Key.pageId, Key.authUser, Key.clientVersion, Key.name, Key.channel, Key.photo, Key.active] {
                defaults.removeObject(forKey: key)
            }
            accountName = ""
            channelName = ""
            photoURL = nil
            signedIn = false
        }
    }

    @Published private(set) var accounts: [StoredAccount] = []

    func rememberCurrent() {
        guard signedIn, let cookie = defaults.string(forKey: Key.cookie) else { return }
        guard !resolvedName.isEmpty else { return }
        let stored = StoredAccount(
            id: defaults.string(forKey: Key.pageId)
                ?? defaults.string(forKey: Key.dataSyncId)
                ?? String(cookie.hashValue),
            name: resolvedName,
            handle: channelName,
            avatar: photoURL?.absoluteString,
            cookie: cookie,
            visitorData: defaults.string(forKey: Key.visitor),
            dataSyncId: defaults.string(forKey: Key.dataSyncId),
            pageId: defaults.string(forKey: Key.pageId),
            authUser: defaults.string(forKey: Key.authUser)
        )
        if let index = accounts.firstIndex(where: { $0.cookie == cookie && ($0.name == stored.name || $0.id == stored.id) }) {
            var merged = stored
            if merged.avatar == nil { merged.avatar = accounts[index].avatar }
            if merged.handle.isEmpty { merged.handle = accounts[index].handle }
            accounts[index] = merged
        } else if let index = accounts.firstIndex(where: { $0.cookie == cookie && $0.name.isEmpty }) {
            accounts[index] = stored
        } else if !accounts.contains(where: { $0.name == stored.name && $0.cookie == cookie }) {
            accounts.removeAll { $0.cookie == cookie && $0.name.isEmpty }
            accounts.insert(stored, at: 0)
        }
        defaults.set(stored.id, forKey: Key.active)
        persistAccounts()
    }

    func activate(_ account: StoredAccount) {
        persistCookie(account.cookie)
        defaults.set(account.visitorData, forKey: Key.visitor)
        defaults.set(account.dataSyncId, forKey: Key.dataSyncId)
        defaults.set(account.pageId, forKey: Key.pageId)
        defaults.set(account.authUser, forKey: Key.authUser)
        defaults.set(account.id, forKey: Key.active)
        let cleaned = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
        accountName = cleaned.caseInsensitiveCompare("Cuenta") == .orderedSame ? "" : cleaned
        defaults.set(accountName, forKey: Key.name)
        channelName = account.handle
        defaults.set(channelName, forKey: Key.channel)
        if let avatar = account.avatar {
            defaults.set(avatar, forKey: Key.photo)
            photoURL = URL(string: avatar)
        } else {
            defaults.removeObject(forKey: Key.photo)
            photoURL = nil
        }
        signedIn = AccountStore.hasApiSid(account.cookie)
    }

    var activeAccountId: String? { defaults.string(forKey: Key.active) }

    private func persistAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            defaults.set(data, forKey: Key.accounts)
        }
    }

    private func loadAccounts() {
        if let data = defaults.data(forKey: Key.accounts),
           let saved = try? JSONDecoder().decode([StoredAccount].self, from: data) {
            accounts = saved
        }
    }

    nonisolated static func hasApiSid(_ cookie: String) -> Bool {
        cookie.split(separator: ";").contains { entry in
            let name = entry.split(separator: "=", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let value = entry.split(separator: "=", maxSplits: 1).dropFirst().first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return apiSidNames.contains(name) && !value.isEmpty
        }
    }

    private nonisolated static func sapisid(from cookie: String) -> String? {
        let jar = cookieJar(cookie)
        return ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID"].compactMap { jar[$0] }.first
    }

    private nonisolated static func cookieJar(_ cookie: String) -> [String: String] {
        var jar: [String: String] = [:]
        for entry in cookie.split(separator: ";") {
            let parts = entry.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty && !value.isEmpty { jar[name] = value }
        }
        return jar
    }

    private nonisolated static let apiSidNames: Set<String> = ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID"]

    private enum Key {
        static let cookie = "ytCookie"
        static let visitor = "ytVisitorData"
        static let dataSyncId = "ytDataSyncId"
        static let pageId = "ytPageId"
        static let authUser = "ytAuthUser"
        static let clientVersion = "ytClientVersion"
        static let name = "ytAccountName"
        static let channel = "ytChannelName"
        static let photo = "ytAccountPhoto"
        static let accounts = "ytAccounts"
        static let active = "ytActiveAccount"
    }
}

struct StoredAccount: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var handle: String
    var avatar: String?
    var cookie: String
    var visitorData: String?
    var dataSyncId: String?
    var pageId: String?
    var authUser: String?
}

struct AuthHeader {
    var cookie: String
    var authorization: String
    var authUser: String
    var pageId: String?
    var dataSyncId: String?
    var visitorData: String?
}

struct CapturedSession {
    var cookie: String
    var visitorData: String?
    var dataSyncId: String?
    var pageId: String?
    var authUser: String?
    var clientVersion: String?
    var accountName: String?
    var channelName: String?
}
