import Foundation
import Network
import UIKit

// MARK: - Cliente InnerTube (YouTube Music) para Plavia iOS
//
// Usa los mismos endpoints que la app de Android. Cliente WEB_REMIX para
// casi todo; cliente ANDROID_MUSIC (clientVersion 7.21.50) solo para la
// página de la pestaña de letras, porque solo al cliente móvil YouTube le
// entrega timedLyricsData (ver YouTubeLyrics.kt en Android). La URL de audio
// se resuelve con /player y se descifra con el base.js (Decipher) cuando
// YouTube cifra la firma o el parámetro `n`. Si el descifrado falla, se
// intenta la URL tal cual viene.

enum InnerTubeError: Error, LocalizedError {
    case badResponse
    /// Respuesta HTTP sin cabecera de cuenta parseable.
    case emptyAccount(http: Int, snippet: String)
    case failed(InnerTubeFailure)
    case noStreamURL
    case decipherFailed

    /// Índice del caso (empieza en 0): badResponse=0, emptyAccount=1, failed=2, …
    var errorDescription: String? {
        switch self {
        case .badResponse:
            return "Respuesta de YouTube vacía o inválida."
        case .emptyAccount(let http, let snippet):
            let short = String(snippet.prefix(120)).replacingOccurrences(of: "\n", with: " ")
            return "HTTP \(http): \(short)"
        case .failed(let failure):
            let http = failure.status.map { "HTTP \($0)" } ?? "sin HTTP"
            let body = String(failure.body.prefix(300))
                .replacingOccurrences(of: "\n", with: " ")
            if body.isEmpty {
                return "\(failure.summary) (\(http))."
            }
            return "\(failure.summary) (\(http)). \(body)"
        case .noStreamURL:
            return "No se encontró URL de audio."
        case .decipherFailed:
            return "No se pudo descifrar la firma de audio."
        }
    }
}

struct InnerTubeFailure: Error {
    var url: String
    var status: Int?
    var message: String
    var body: String
    var kind: String
    var at: Date = Date()

    var summary: String {
        switch kind {
        case "offline": return "Sin conexión."
        case "timeout": return "Tiempo agotado."
        case "dns": return "No se pudo resolver el servidor (DNS)."
        case "tls": return "Falló la conexión segura (TLS)."
        case "parse": return "La respuesta no se pudo leer."
        default:
            if let status {
                switch status {
                case 401: return "La sesión de YouTube fue rechazada (HTTP 401)."
                case 403: return "El servidor rechazó la petición (HTTP 403)."
                case 429: return "Demasiadas peticiones (HTTP 429)."
                case 500...599: return "Error del servidor (HTTP \(status))."
                default: return "Error del servidor (HTTP \(status))."
                }
            }
            return message.isEmpty ? "Error del servidor." : message
        }
    }
}

func describeRequestFailure(_ error: Error) -> String {
    if let tube = error as? InnerTubeError, case .failed(let failure) = tube {
        return failure.summary
    }
    let ns = error as NSError
    if ns.domain == NSURLErrorDomain {
        switch ns.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed:
            return "Sin conexión."
        case NSURLErrorTimedOut:
            return "Tiempo agotado."
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost:
            return "No se pudo resolver el servidor (DNS)."
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate:
            return "Falló la conexión segura (TLS)."
        default:
            break
        }
    }
    return "Error del servidor."
}

/// Últimos fallos de InnerTube, para el botón «Copiar diagnóstico» de Ajustes.
final class NetworkLog {
    static let shared = NetworkLog()
    private let lock = NSLock()
    private var entries: [InnerTubeFailure] = []
    private let monitor = NWPathMonitor()
    private var path: NWPath?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            self.path = path
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "plavia.network"))
    }

    func record(_ failure: InnerTubeFailure) {
        lock.lock()
        entries.append(failure)
        if entries.count > 8 { entries.removeFirst(entries.count - 8) }
        lock.unlock()
    }

    func report() -> String {
        lock.lock()
        let recent = entries
        let current = path
        lock.unlock()
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var system = utsname()
        uname(&system)
        let machine = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let network: String
        if let current {
            if current.usesInterfaceType(.wifi) { network = "Wi-Fi" }
            else if current.usesInterfaceType(.cellular) { network = "datos móviles" }
            else if current.status != .satisfied { network = "sin red" }
            else { network = "otra" }
        } else {
            network = "desconocida"
        }
        var lines = [
            "Plavia \(version) (\(build))",
            "Dispositivo \(machine) · \(UIDevice.current.model)",
            "Sistema \(UIDevice.current.systemName) \(UIDevice.current.systemVersion) (\(os.majorVersion).\(os.minorVersion).\(os.patchVersion))",
            "Red \(network)",
            "VPN \(vpnNote())"
        ]
        if let last = recent.last {
            lines.append("Último error \(last.summary)")
            lines.append("HTTP \(last.status.map(String.init) ?? "—") · \(last.kind)")
            lines.append("Detalle \(last.message)")
            lines.append("URL \(last.url)")
            if !last.body.isEmpty { lines.append("Cuerpo \(last.body)") }
        } else {
            lines.append("Sin errores de red registrados.")
        }
        if recent.count > 1 {
            lines.append("Anteriores:")
            for entry in recent.dropLast().suffix(4) {
                lines.append("- \(entry.summary) \(entry.url)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func vpnNote() -> String {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any] else { return "no" }
        let keys = scoped.keys.filter { key in
            let name = key.lowercased()
            return name.contains("tap") || name.contains("tun") || name.contains("ppp") || name.contains("ipsec")
        }.sorted()
        return keys.isEmpty ? "no" : "posible (\(keys.joined(separator: ", ")))"
    }
}

final class InnerTube {
    static let shared = InnerTube()
    private init() {}

    private let apiKey = "AIzaSyC9XL3ZjWddXya6zsFnQpiiLRFQ5s7Xg"
    private let base = URL(string: "https://music.youtube.com/youtubei/v1")!
    /// Como OkHttp de Android (sin CookieJar): cookies solo las que mandamos a mano.
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config)
    }()
    private var decipher: Decipher?

    /// Idioma del contenido (Ajustes → Idioma). Por defecto español.
    private var contentLanguage: String {
        UserDefaults.standard.string(forKey: "contentLanguage") ?? "es"
    }

    // MARK: - POST generico

    private static let webRemixVersion = "1.20250101.01.00"

    private func post(_ path: String, body: [String: Any], clientName: String = "WEB_REMIX", clientVersion: String = InnerTube.webRemixVersion, clientId: String? = nil, endpoint: URL? = nil, userAgent: String? = nil, clientExtra: [String: Any] = [:], behalf: Bool = true, anonymous: Bool = false, allowAuthFallback: Bool = true, includeKey: Bool = false) async throws -> [String: Any] {
        let root = endpoint ?? base
        var comps = URLComponents(url: root.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        let hl = contentLanguage
        // Igual que Android postMusic: prettyPrint + hl. Sin key de API.
        var items = [
            URLQueryItem(name: "prettyPrint", value: "false"),
            URLQueryItem(name: "hl", value: hl)
        ]
        if includeKey { items.insert(URLQueryItem(name: "key", value: apiKey), at: 0) }
        comps.queryItems = items
        var version = clientVersion
        if clientName == "WEB_REMIX", version == Self.webRemixVersion,
           let live = UserDefaults.standard.string(forKey: "ytClientVersion"), !live.isEmpty {
            version = live
        }
        var request = URLRequest(url: comps.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Android postMusic NO envía User-Agent en WEB_REMIX. Solo otros clientes
        // (p.ej. ANDROID player) lo llevan si se pasa explícito o hace falta.
        if let userAgent {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        } else if clientName != "WEB_REMIX" {
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                forHTTPHeaderField: "User-Agent"
            )
        }
        request.setValue("\(hl),en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        let headerClientId = clientId ?? (clientName == "WEB_REMIX" ? "67" : nil)
        if let headerClientId {
            request.setValue(headerClientId, forHTTPHeaderField: "X-YouTube-Client-Name")
            request.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
        }
        if endpoint == nil {
            request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
            request.setValue("https://music.youtube.com", forHTTPHeaderField: "X-Origin")
        }
        // gl como Android LocaleTags.ytGl (no DO forzado).
        var client: [String: Any] = [
            "clientName": clientName,
            "clientVersion": version,
            "hl": hl,
            "gl": "US"
        ]
        client.merge(clientExtra) { _, new in new }
        // WEB_REMIX no se anuncia como iPhone: ese contexto, junto a una cookie
        // de navegador, es el que YouTube responde con 401.
        if clientName != "WEB_REMIX" && clientExtra["deviceMake"] == nil && clientExtra["androidSdkVersion"] == nil {
            client["deviceMake"] = "Apple"
            client["deviceModel"] = "iPhone"
            client["osName"] = "iOS"
            client["osVersion"] = "17.0"
        }
        if let clientId { client["clientId"] = clientId }
        let auth: AuthHeader? = (anonymous || endpoint != nil) ? nil : AccountStore.authorization()
        if let auth {
            request.setValue(auth.cookie, forHTTPHeaderField: "Cookie")
            request.setValue(auth.authorization, forHTTPHeaderField: "Authorization")
            request.setValue(auth.authUser, forHTTPHeaderField: "X-Goog-AuthUser")
            if let pageId = auth.pageId { request.setValue(pageId, forHTTPHeaderField: "X-Goog-PageId") }
            if let visitor = auth.visitorData {
                request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id")
                client["visitorData"] = visitor
            }
        }
        var payload = body
        var context: [String: Any] = ["client": client]
        if clientName == "WEB_REMIX" {
            var user: [String: Any] = ["lockedSafetyMode": false]
            // Android postMusic siempre manda onBehalfOfUser si hay dataSyncId.
            if behalf, let sync = auth?.dataSyncId, !sync.isEmpty {
                user["onBehalfOfUser"] = sync
            }
            context["user"] = user
            context["request"] = ["useSsl": true]
        }
        payload["context"] = context
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        // account/* en celular real necesita más margen que 6s.
        let quick = path.contains("account/")
        request.timeoutInterval = quick ? 15 : 12
        let urlString = comps.url?.absoluteString ?? path
        if path.contains("account/") {
            logAccountRequest(url: urlString, request: request, cookie: auth?.cookie ?? "", behalf: behalf)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            let failure = InnerTubeFailure(
                url: urlString,
                status: nil,
                message: (error as NSError).localizedDescription,
                body: "",
                kind: Self.failureKind(error)
            )
            NetworkLog.shared.record(failure)
            if path.contains("account/") {
                AccountLog.error("servicio=YouTube url=\(urlString) transport=\(failure.message)")
            }
            throw InnerTubeError.failed(failure)
        }
        let status = (response as? HTTPURLResponse)?.statusCode
        let snippet = String(data: data.prefix(300), encoding: .utf8) ?? ""
        guard let status, (200...299).contains(status) else {
            // 401 con sesión: el onBehalfOfUser no ata a la cookie y YouTube
            // tumba toda la petición, incluido Inicio. Se reintenta sin ese
            // campo y, si la cookie también cae, como invitado.
            if status == 401, endpoint == nil, allowAuthFallback, !anonymous, auth != nil {
                if behalf, let sync = auth?.dataSyncId, !sync.isEmpty {
                    do {
                        let json = try await post(path, body: body, clientName: clientName, clientVersion: clientVersion, clientId: clientId, endpoint: endpoint, userAgent: userAgent, clientExtra: clientExtra, behalf: false, anonymous: false, allowAuthFallback: false, includeKey: includeKey)
                        await MainActor.run { AccountStore.shared.clearDataSyncId() }
                        return json
                    } catch let InnerTubeError.failed(failure) where failure.status == 401 {
                        // La cookie tampoco fue aceptada.
                    }
                }
                await MainActor.run { AccountStore.shared.signOut() }
                return try await post(path, body: body, clientName: clientName, clientVersion: clientVersion, clientId: clientId, endpoint: endpoint, userAgent: userAgent, clientExtra: clientExtra, behalf: false, anonymous: true, allowAuthFallback: false, includeKey: includeKey)
            }
            if path.contains("account/") {
                AccountLog.error("servicio=YouTube url=\(urlString) http=\(status ?? 0) body300=\(snippet.replacingOccurrences(of: "\n", with: " "))")
            }
            let failure = InnerTubeFailure(url: urlString, status: status, message: "HTTP \(status ?? 0)", body: snippet, kind: "http")
            NetworkLog.shared.record(failure)
            throw InnerTubeError.failed(failure)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let failure = InnerTubeFailure(url: urlString, status: status, message: "JSON inválido", body: snippet, kind: "parse")
            NetworkLog.shared.record(failure)
            throw InnerTubeError.failed(failure)
        }
        if path.contains("account/") {
            let keys = json.keys.sorted().joined(separator: ",")
            AccountLog.info(
                "servicio=YouTube url=\(urlString) http=\(status) keys=[\(keys)] " +
                "body300=\(snippet.replacingOccurrences(of: "\n", with: " "))"
            )
        }
        return json
    }

    /// Log de cuenta: nombres de cookies, URL, headers (sin secretos), HTTP y keys.
    private func logAccountRequest(url: String, request: URLRequest, cookie: String, behalf: Bool) {
        let names = AccountLog.cookieNames(from: cookie)
        let headerNames = (request.allHTTPHeaderFields ?? [:]).keys.sorted()
        let safeHeaders = headerNames.map { name -> String in
            switch name.lowercased() {
            case "cookie":
                return "Cookie=(\(names.count) names)"
            case "authorization":
                let prefix = (request.value(forHTTPHeaderField: name) ?? "").prefix(20)
                return "Authorization=\(prefix)…"
            case "x-goog-visitor-id":
                return "X-Goog-Visitor-Id=set"
            default:
                let value = request.value(forHTTPHeaderField: name) ?? ""
                return "\(name)=\(value)"
            }
        }.joined(separator: "; ")
        AccountLog.info(
            "servicio=YouTube cookieNames=\(names.joined(separator: ",")) url=\(url) " +
            "behalf=\(behalf) headers=[\(safeHeaders)]"
        )
    }

    private static func failureKind(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return "transport" }
        switch ns.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed:
            return "offline"
        case NSURLErrorTimedOut:
            return "timeout"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost:
            return "dns"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate:
            return "tls"
        default:
            return "transport"
        }
    }

    /// La misma llamada, pedida como el cliente móvil de Android.
    /// El mismo cliente ANDROID_MUSIC que Android fija en Innertube.kt: «7.21.50».
    private func postMobile(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        try await post(path, body: body, clientName: "ANDROID_MUSIC", clientVersion: "7.21.50", clientId: "21")
    }

    // MARK: - Busqueda con tipos

    /// Búsqueda clasificada: canciones, álbumes, artistas y listas.
    /// La clasificación es local: watchEndpoint = canción; browseId
    /// MPRE*/OLAK5uy_* = álbum, UC* = artista, PL*/VL*/RD* = lista; si el
    /// endpoint trae pageType (ALBUM/ARTIST/PLAYLIST), manda este.
    /// Nombre, handle y foto — clon de Android
    /// `YtMusicRepository.account` → `Innertube.accountMenu()` → `InnertubeParser.parseAccount`.
    /// Un 401 aquí no cierra la sesión (allowAuthFallback=false).
    func accountIdentity() async throws -> (name: String, channel: String?, photo: URL?) {
        // Android: postMusic("account/account_menu") con onBehalfOfUser si hay dataSyncId.
        let json = try await post("account/account_menu", body: [:], behalf: true, allowAuthFallback: false, includeKey: false)
        if let identity = parseAccount(json) { return identity }
        let keys = json.keys.sorted().joined(separator: ",")
        let snippet: String
        if let data = try? JSONSerialization.data(withJSONObject: json),
           let text = String(data: data.prefix(500), encoding: .utf8) {
            snippet = text
        } else {
            snippet = "{}"
        }
        AccountLog.error(
            "servicio=YouTube account_menu vacío keys=[\(keys)] body500=\(snippet.replacingOccurrences(of: "\n", with: " "))"
        )
        throw InnerTubeError.emptyAccount(http: 200, snippet: snippet)
    }

    /// Android `InnertubeParser.parseAccount`: solo `activeAccountHeaderRenderer`.
    private func parseAccount(_ json: [String: Any]) -> (name: String, channel: String?, photo: URL?)? {
        var headers: [[String: Any]] = []
        renderers(named: "activeAccountHeaderRenderer", in: json, into: &headers)
        guard let header = headers.first else { return nil }
        let name = label(header["accountName"])
        guard !name.isEmpty else { return nil }
        let email = label(header["email"])
        let handle = label(header["channelHandle"])
        let channel = [email, handle].first { !$0.isEmpty }
        return (name, channel, photoURL(header["accountPhoto"]))
    }

    /// Canales de la sesión, como el selector de Android (foto + nombre + @).
    func accountChannels() async throws -> [StoredAccount] {
        var items: [[String: Any]] = []
        if let json = try? await post("account/accounts_list", body: [:], behalf: false, allowAuthFallback: false, includeKey: false) {
            renderers(named: "accountItem", in: json, into: &items)
        }
        if items.isEmpty, let json = try? await switcherJSON() {
            renderers(named: "accountItem", in: json, into: &items)
        }
        let cookie = UserDefaults.standard.string(forKey: "ytCookie") ?? ""
        let visitor = UserDefaults.standard.string(forKey: "ytVisitorData")
        let authUser = UserDefaults.standard.string(forKey: "ytAuthUser")
        var channels = items.compactMap { item -> StoredAccount? in
            let name = label(item["accountName"])
            guard !name.isEmpty else { return nil }
            let handle = [label(item["channelHandle"]), label(item["accountByline"]), label(item["email"])]
                .first { !$0.isEmpty } ?? ""
            let pageId = findString("pageId", in: item)
            let dataSync = AccountStore.normalizeDataSyncId(
                findString("datasyncIdToken", in: item) ?? findString("dataSyncId", in: item)
            )
            let avatar = photoURL(item["accountPhoto"])?.absoluteString
            return StoredAccount(
                id: [pageId, dataSync, name].compactMap { $0 }.joined(separator: "|"),
                name: name,
                handle: handle,
                avatar: avatar,
                cookie: cookie,
                visitorData: visitor,
                dataSyncId: dataSync ?? UserDefaults.standard.string(forKey: "ytDataSyncId"),
                pageId: pageId ?? UserDefaults.standard.string(forKey: "ytPageId"),
                authUser: authUser
            )
        }
        // Si la lista vino vacía pero el menú sí dio identidad, al menos esa.
        if channels.isEmpty, let identity = try? await accountIdentity() {
            channels = [StoredAccount(
                id: identity.name,
                name: identity.name,
                handle: identity.channel ?? "",
                avatar: identity.photo?.absoluteString,
                cookie: cookie,
                visitorData: visitor,
                dataSyncId: UserDefaults.standard.string(forKey: "ytDataSyncId"),
                pageId: UserDefaults.standard.string(forKey: "ytPageId"),
                authUser: authUser
            )]
        }
        return channels
    }

    /// Android `Innertube.accountSwitcher` — youtube.com, sin UA extra de Safari.
    private func switcherJSON() async throws -> [String: Any] {
        guard let auth = AccountStore.authorization(origin: "https://www.youtube.com") else {
            throw InnerTubeError.badResponse
        }
        var request = URLRequest(url: URL(string: "https://www.youtube.com/getAccountSwitcherEndpoint")!)
        request.setValue(auth.cookie, forHTTPHeaderField: "Cookie")
        request.setValue(auth.authorization, forHTTPHeaderField: "Authorization")
        request.setValue(auth.authUser, forHTTPHeaderField: "X-Goog-AuthUser")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "X-Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("\(contentLanguage),en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 6
        let (data, response) = try await session.data(for: request)
        guard (200...299).contains((response as? HTTPURLResponse)?.statusCode ?? 0) else {
            throw InnerTubeError.badResponse
        }
        var text = String(data: data, encoding: .utf8) ?? ""
        if let marker = text.range(of: ")]}'") {
            text = String(text[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw InnerTubeError.badResponse
        }
        return json
    }

    private func findString(_ key: String, in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let value = dict[key] as? String, !value.isEmpty { return value }
            for value in dict.values {
                if let found = findString(key, in: value) { return found }
            }
        } else if let list = node as? [Any] {
            for value in list {
                if let found = findString(key, in: value) { return found }
            }
        }
        return nil
    }

    private func renderers(named name: String, in node: Any, into out: inout [[String: Any]]) {
        if let dict = node as? [String: Any] {
            if let renderer = dict[name] as? [String: Any] { out.append(renderer) }
            for value in dict.values { renderers(named: name, in: value, into: &out) }
        } else if let list = node as? [Any] {
            for value in list { renderers(named: name, in: value, into: &out) }
        }
    }

    private func label(_ node: Any?) -> String {
        if let text = node as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let dict = node as? [String: Any] else { return "" }
        let runs = textRuns(dict)
        if !runs.isEmpty { return runs }
        if let content = dict["content"] as? String {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private func photoURL(_ node: Any?) -> URL? {
        if let url = plainThumbnails(node) { return url }
        if let dict = node as? [String: Any] {
            for value in dict.values {
                if let url = photoURL(value) { return url }
            }
        } else if let list = node as? [Any] {
            for value in list {
                if let url = photoURL(value) { return url }
            }
        }
        return nil
    }

    private func plainThumbnails(_ node: Any?) -> URL? {
        guard let dict = node as? [String: Any],
              let thumbs = dict["thumbnails"] as? [[String: Any]],
              var url = (thumbs.last?["url"] as? String) ?? (thumbs.first?["url"] as? String) else { return nil }
        if url.hasPrefix("//") { url = "https:" + url }
        url = url.replacingOccurrences(of: "\\u0026", with: "&")
        return URL(string: url)
    }

    func searchTyped(query: String) async throws -> [SearchResult] {
        let json = try await post("search", body: ["query": query])
        var results: [SearchResult] = []
        var seenSongs = Set<String>()
        var seenBrowse = Set<String>()
        var listItems: [[String: Any]] = []
        collectItems(json, into: &listItems)
        for item in listItems {
            if let song = parseSong(from: item), seenSongs.insert(song.videoId).inserted {
                results.append(.song(song))
            } else if let browse = parseBrowseItem(fromListItem: item), seenBrowse.insert(browse.browseId).inserted {
                results.append(.browse(browse))
            }
        }
        var twoRow: [[String: Any]] = []
        collectTwoRow(json, into: &twoRow)
        for item in twoRow {
            if let song = parseTwoRow(item), seenSongs.insert(song.videoId).inserted {
                results.append(.song(song))
            } else if let browse = parseBrowseItem(fromTwoRow: item), seenBrowse.insert(browse.browseId).inserted {
                results.append(.browse(browse))
            }
        }
        return results
    }

    // MARK: - Inicio (FEmusic_home) y estados de ánimo

    func home() async throws -> [HomeShelf] {
        let json = try await post("browse", body: ["browseId": "FEmusic_home"])
        var shelves: [HomeShelf] = []
        guard let contents = sectionContents(json) else { return shelves }
        for entry in contents {
            if let shelf = entry["musicCarouselShelfRenderer"] as? [String: Any] {
                if let parsed = parseCarouselShelf(shelf) { shelves.append(parsed) }
            } else if let shelf = entry["musicShelfRenderer"] as? [String: Any] {
                if let parsed = parsePlainShelf(shelf) { shelves.append(parsed) }
            }
        }
        return shelves
    }

    /// Estados de ánimo y géneros (FEmusic_moods_and_genres): secciones de
    /// cuadrícula con botones que guardan su browseId y sus params.
    func moods() async throws -> [MoodSection] {
        let json = try await post("browse", body: ["browseId": "FEmusic_moods_and_genres"])
        guard let contents = sectionContents(json) else { return [] }
        var sections: [MoodSection] = []
        for entry in contents {
            guard let grid = entry["gridRenderer"] as? [String: Any] else { continue }
            var title = ""
            if let header = nested(grid, "header", "gridHeaderRenderer") {
                title = textRuns(header["title"] as? [String: Any])
            }
            var moods: [Mood] = []
            for raw in (grid["items"] as? [[String: Any]] ?? []) {
                guard let button = raw["musicNavigationButtonRenderer"] as? [String: Any] else { continue }
                let endpoint = (button["clickCommand"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                    ?? (button["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                guard let endpoint, let browseId = endpoint["browseId"] as? String else { continue }
                let label = textRuns(button["buttonText"] as? [String: Any])
                guard !label.isEmpty else { continue }
                let stripeRaw = (button["solid"] as? [String: Any])?["leftStripeColor"]
                let stripe = (stripeRaw as? String).flatMap(UInt64.init) ?? (stripeRaw as? Int).map { UInt64(bitPattern: Int64($0)) } ?? (stripeRaw as? NSNumber).map { $0.uint64Value }
                moods.append(Mood(
                    title: label,
                    browseId: browseId,
                    params: endpoint["params"] as? String,
                    thumbnailURL: thumbnailURL(from: button),
                    stripe: stripe
                ))
            }
            if !title.isEmpty && !moods.isEmpty { sections.append(MoodSection(title: title, moods: moods)) }
        }
        return sections.filter { !$0.title.lowercased().contains("for you") }
    }

    /// La portada de la primera lista del mood. El botón de Explorar no trae foto;
    /// Android pide los estantes y se queda con la primera carátula real.
    func moodArtwork(browseId: String, params: String?) async -> (url: URL?, title: String?) {
        guard let page = try? await browseDetail(browseId: browseId, params: params) else { return (nil, nil) }
        for shelf in page.shelves {
            for item in shelf.items {
                switch item {
                case .browse(let browse):
                    if let url = browse.thumbnailURL { return (url, browse.title) }
                case .song(let song):
                    if let url = song.thumbnailURL { return (url, song.title) }
                }
            }
        }
        let title = page.title == "Detalle" || page.title.isEmpty ? nil : page.title
        return (page.thumbnailURL, title)
    }

    // MARK: - Página de detalle (álbum / artista / lista)

    /// browse() sobre un browseId: cabecera, canciones y otros estantes.
    /// La cabecera se busca en musicDetailHeaderRenderer,
    /// musicEditablePlaylistDetailHeaderRenderer, musicResponsiveHeaderRenderer
    /// o musicImmersiveHeaderRenderer; las canciones, en musicShelfRenderer;
    /// los demás estantes, en musicCarouselShelfRenderer.
    func browseDetail(browseId: String, params: String? = nil, includeKey: Bool = true, allowAuthFallback: Bool = true) async throws -> DetailPage {
        var body: [String: Any] = ["browseId": browseId]
        if let params { body["params"] = params }
        let json = try await post("browse", body: body, allowAuthFallback: allowAuthFallback, includeKey: includeKey)
        var page = DetailPage(browseId: browseId, type: typeFor(browseId: browseId), title: "", subtitle: "")
        if let header = findRenderer(json, named: "musicDetailHeaderRenderer")
            ?? findRenderer(json, named: "musicEditablePlaylistDetailHeaderRenderer")
            ?? findRenderer(json, named: "musicResponsiveHeaderRenderer")
            ?? findRenderer(json, named: "musicImmersiveHeaderRenderer") {
            page.title = textRuns(header["title"] as? [String: Any])
            var sub = textRuns(header["subtitle"] as? [String: Any])
            let second = textRuns(header["secondSubtitle"] as? [String: Any])
            if !second.isEmpty { sub = sub.isEmpty ? second : sub + " • " + second }
            page.subtitle = sub
            page.thumbnailURL = thumbnailURL(from: header)
        }
        if page.title.isEmpty { page.title = "Detalle" }
        var seenSongs = Set<String>()
        if let contents = browseSections(json) {
            for entry in contents {
                if let shelf = entry["musicShelfRenderer"] as? [String: Any] ?? entry["musicPlaylistShelfRenderer"] as? [String: Any] {
                    appendShelfSongs(shelf, into: &page, seen: &seenSongs)
                } else if let shelf = entry["musicCarouselShelfRenderer"] as? [String: Any],
                          let parsed = parseCarouselShelf(shelf) {
                    page.shelves.append(DetailShelf(title: parsed.title, items: parsed.items))
                }
            }
        }
        if page.songs.isEmpty {
            var shelves: [[String: Any]] = []
            renderers(named: "musicPlaylistShelfRenderer", in: json, into: &shelves)
            renderers(named: "musicShelfRenderer", in: json, into: &shelves)
            for shelf in shelves {
                appendShelfSongs(shelf, into: &page, seen: &seenSongs)
            }
        }
        if page.songs.isEmpty {
            var rows: [[String: Any]] = []
            renderers(named: "musicTwoRowItemRenderer", in: json, into: &rows)
            for row in rows {
                if let song = parseTwoRow(row), seenSongs.insert(song.videoId).inserted {
                    page.songs.append(song)
                }
            }
        }
        page.needsSignIn = page.songs.isEmpty && jsonContains(json, key: "signInEndpoint")
        return page
    }

    private func jsonContains(_ node: Any, key: String) -> Bool {
        if let dict = node as? [String: Any] {
            if dict[key] != nil { return true }
            return dict.values.contains { jsonContains($0, key: key) }
        }
        if let list = node as? [Any] {
            return list.contains { jsonContains($0, key: key) }
        }
        return false
    }

    private func appendShelfSongs(_ shelf: [String: Any], into page: inout DetailPage, seen: inout Set<String>) {
        for raw in (shelf["contents"] as? [[String: Any]] ?? []) {
            if let item = raw["musicResponsiveListItemRenderer"] as? [String: Any],
               let song = parseSong(from: item), seen.insert(song.videoId).inserted {
                page.songs.append(song)
            }
        }
    }

    private func typeFor(browseId: String) -> BrowseItem.BrowseType {
        if browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK5uy_") { return .album }
        if browseId.hasPrefix("UC") { return .artist }
        if browseId.hasPrefix("PL") || browseId.hasPrefix("VL") || browseId.hasPrefix("RD") { return .playlist }
        return .other
    }

    // MARK: - Radio (next) y pestaña de letras

    /// La cola de radio de una canción (mix RDAMVM) y el endpoint de la
    /// pestaña de letras, si la tiene. Es la misma llamada /next que usa
    /// Android (videoId + playlistId RDAMVM<videoId> + isAudioOnly).
    func nextQueue(videoId: String) async throws -> (queue: [Song], lyricsBrowseId: String?, lyricsParams: String?) {
        let json = try await post("next", body: ["videoId": videoId, "playlistId": "RDAMVM" + videoId, "isAudioOnly": true])
        var queue: [Song] = []
        var seen = Set<String>()
        if let renderer = findRenderer(json, named: "musicQueueRenderer") {
            for raw in (renderer["contents"] as? [[String: Any]] ?? []) {
                if let panel = raw["playlistPanelVideoRenderer"] as? [String: Any],
                   let song = parsePanelSong(panel), seen.insert(song.videoId).inserted {
                    queue.append(song)
                }
            }
        }
        var lyricsBrowseId: String?
        var lyricsParams: String?
        var tabs: [[String: Any]] = []
        collectTabs(json, into: &tabs)
        for tab in tabs {
            let title = textRuns(tab["title"] as? [String: Any])
            guard title.lowercased() == "lyrics" || title.lowercased() == "letra" else { continue }
            if let endpoint = tab["endpoint"] as? [String: Any],
               let browse = endpoint["browseEndpoint"] as? [String: Any],
               let bid = browse["browseId"] as? String {
                lyricsBrowseId = bid
                lyricsParams = browse["params"] as? String
                break
            }
        }
        return (queue, lyricsBrowseId, lyricsParams)
    }

    /// Cola de un mix/lista (nextPlaylist de Android): playlistId + videoId
    /// opcional + params, para el botón Mezclar de un artista o una lista.
    func nextPlaylistQueue(playlistId: String, videoId: String? = nil, params: String? = nil) async throws -> [Song] {
        var body: [String: Any] = ["playlistId": playlistId, "isAudioOnly": true]
        if let videoId { body["videoId"] = videoId }
        if let params { body["params"] = params }
        let json = try await post("next", body: body)
        var queue: [Song] = []
        var seen = Set<String>()
        if let renderer = findRenderer(json, named: "musicQueueRenderer") {
            for raw in (renderer["contents"] as? [[String: Any]] ?? []) {
                if let panel = raw["playlistPanelVideoRenderer"] as? [String: Any],
                   let song = parsePanelSong(panel), seen.insert(song.videoId).inserted {
                    queue.append(song)
                }
            }
        }
        return queue
    }

    /// Las tarjetas de «Mixed for you» (FEmusic_mixed_for_you): supermix,
    /// descubrimiento, novedades y el resto. Sin sesión YouTube devuelve vacío,
    /// igual que Android.
    func mixedForYou() async -> [BrowseItem] {
        guard let json = try? await post("browse", body: ["browseId": "FEmusic_mixed_for_you"]) else { return [] }
        var twoRow: [[String: Any]] = []
        collectTwoRow(json, into: &twoRow)
        var items: [BrowseItem] = []
        var seen = Set<String>()
        for item in twoRow {
            if let browse = parseBrowseItem(fromTwoRow: item), seen.insert(browse.browseId).inserted {
                items.append(browse)
            }
        }
        return items
    }

    // MARK: - Letras

    /// Letras de una canción, en el orden de Android (YouTubeLyrics.kt):
    /// 1) /next → pestaña Lyrics → browseMobile (ANDROID_MUSIC) →
    /// timedLyricsData; 2) misma página móvil → musicDescriptionShelfRenderer
    /// (letra sin tiempo); 3) browse web → misma estantería; 4) LRCLIB.
    func lyrics(for song: Song) async -> [LyricLine]? {
        async let wordSynced = WordSyncedLyrics.fetch(for: song)
        async let lines = lineSyncedLyrics(for: song)
        if let word = await wordSynced, word.contains(where: \.isWordSynced) {
            return word
        }
        return await lines
    }

    /// Letras por línea: YouTube Music, transcripción y LRCLIB.
    private func lineSyncedLyrics(for song: Song) async -> [LyricLine]? {
        if let (_, lyricsId, lyricsParams) = try? await nextQueue(videoId: song.videoId),
           let lyricsId {
            if let mobile = try? await postMobile("browse", body: browseBody(browseId: lyricsId, params: lyricsParams)) {
                if let timed = timedLyrics(from: mobile), !timed.isEmpty { return timed }
                if let plain = plainLyrics(from: mobile), !plain.isEmpty { return plain }
            }
            if let web = try? await post("browse", body: browseBody(browseId: lyricsId, params: lyricsParams)) {
                if let plain = plainLyrics(from: web), !plain.isEmpty { return plain }
            }
        }
        if let transcript = try? await transcriptLyrics(videoId: song.videoId), !transcript.isEmpty {
            return transcript
        }
        return await lrclibLyrics(for: song)
    }

    /// Transcripción de YouTube (`get_transcript`), el mismo último recurso
    /// de YouTube que Android usa antes de LRCLIB.
    private func transcriptLyrics(videoId: String) async throws -> [LyricLine]? {
        let idBytes = Array(videoId.utf8)
        var bytes = Data([10, UInt8(idBytes.count)])
        bytes.append(contentsOf: idBytes)
        let json = try await post("get_transcript", body: ["params": bytes.base64EncodedString()])
        var cues: [[String: Any]] = []
        collectNamed(json, name: "transcriptCueRenderer", into: &cues)
        var lines: [LyricLine] = []
        for cue in cues {
            let start = (cue["startOffsetMs"] as? Int)
                ?? Int((cue["startOffsetMs"] as? String) ?? "")
                ?? 0
            let text = textRuns(cue["cue"] as? [String: Any]).trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = text.trimmingCharacters(in: CharacterSet(charactersIn: " ♪\n"))
            if !cleaned.isEmpty { lines.append(LyricLine(startMs: start, text: cleaned)) }
        }
        return lines.sorted { $0.startMs < $1.startMs }
    }

    private func collectNamed(_ node: Any, name: String, into out: inout [[String: Any]]) {
        if let d = node as? [String: Any] {
            if let found = d[name] as? [String: Any] { out.append(found) }
            for value in d.values { collectNamed(value, name: name, into: &out) }
        } else if let a = node as? [Any] {
            for value in a { collectNamed(value, name: name, into: &out) }
        }
    }

    private func browseBody(browseId: String, params: String?) -> [String: Any] {
        var body: [String: Any] = ["browseId": browseId]
        if let params { body["params"] = params }
        return body
    }

    private func timedLyrics(from page: [String: Any]) -> [LyricLine]? {
        guard let data = findArray(page, named: "timedLyricsData") else { return nil }
        var lines: [LyricLine] = []
        for element in data {
            guard let line = element as? [String: Any],
                  let text = (line["lyricLine"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty,
                  let cue = line["cueRange"] as? [String: Any],
                  let start = cue["startTimeMilliseconds"] as? Int ?? Int((cue["startTimeMilliseconds"] as? String) ?? "") else { continue }
            lines.append(LyricLine(startMs: start, text: text))
        }
        return lines.sorted { $0.startMs < $1.startMs }.isEmpty ? nil : lines.sorted { $0.startMs < $1.startMs }
    }

    private func plainLyrics(from page: [String: Any]) -> [LyricLine]? {
        guard let shelf = findRenderer(page, named: "musicDescriptionShelfRenderer"),
              let text = textRuns(shelf["description"] as? [String: Any]).trimmingCharacters(in: .whitespacesAndNewlines) as String?,
              !text.isEmpty else { return nil }
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.map { LyricLine(startMs: 0, text: $0) }
    }

    /// Último recurso: LRCLIB (base abierta de letras sincronizadas).
    private func lrclibLyrics(for song: Song) async -> [LyricLine]? {
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "track_name", value: song.title),
            URLQueryItem(name: "artist_name", value: song.artist)
        ]
        if let d = song.duration { items.append(URLQueryItem(name: "duration", value: String(Int(d)))) }
        comps.queryItems = items
        guard let url = comps.url,
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let synced = json["syncedLyrics"] as? String, !synced.isEmpty {
            let enhanced = EnhancedLrc.parse(synced)
            if enhanced.contains(where: \.isWordSynced) { return enhanced }
            let lines = parseLRC(synced)
            if !lines.isEmpty { return lines }
        }
        if let plain = json["plainLyrics"] as? String, !plain.isEmpty {
            let lines = plain.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !lines.isEmpty { return lines.map { LyricLine(startMs: 0, text: $0) } }
        }
        return nil
    }

    /// Parsea líneas LRC: "[mm:ss.cc] texto".
    private func parseLRC(_ text: String) -> [LyricLine] {
        // Clon Android BackgroundVocals / LrcLib: las filas `[bg:…]` no llevan
        // sello de línea; cuelgan del lead anterior.
        var lines: [LyricLine] = []
        for raw in text.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("[bg:"), trimmed.hasSuffix("]") {
                let inner = String(trimmed.dropFirst(4).dropLast()).trimmingCharacters(in: .whitespaces)
                let body = EnhancedLrc.stripWordStamps(inner).trimmingCharacters(in: .whitespaces)
                guard !body.isEmpty, !lines.isEmpty else { continue }
                lines[lines.count - 1].backgroundVocals.append(body)
                continue
            }
            guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { continue }
            let stamp = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let lyric = String(trimmed[trimmed.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            guard !lyric.isEmpty else { continue }
            let parts = stamp.split(separator: ":")
            guard parts.count == 2, let m = Int(parts[0]) else { continue }
            let secParts = parts[1].split(separator: ".")
            guard let s = Int(secParts[0]) else { continue }
            var ms = (m * 60 + s) * 1000
            if secParts.count > 1 {
                let frac = String(secParts[1])
                let padded = (frac + "000").prefix(3)
                ms += Int(padded) ?? 0
            }
            lines.append(LyricLine(startMs: ms, text: lyric))
        }
        return lines.sorted { $0.startMs < $1.startMs }
    }

    // MARK: - URL de audio y de video
    //
    // Clon del motor Android 1.11.1 (InnerTubeXResolver + PlayerClient):
    // 1) Si hay cookie de cuenta, WEB_REMIX firmado primero (SIGNED_IN_CLIENT).
    // 2) Cadena anónima ANDROID_VR → ANDROID → IOS → TVHTML5 (URLs directas
    //    AVPlayer-safe: mp4/aac/m4a/progresivo; nunca opus/webm).
    // 3) Cada URL de media se sirve con los mediaHeaders del cliente que la
    //    mintió (c=/cver=). Sin eso googlevideo responde 403.
    // 4) Si el enlace se niega (IPv6/happy-eyeballs), se reintenta el mismo
    //    cliente una vez forzando IPv4 en la sesión de sondeo, luego el
    //    siguiente cliente de la cadena.

    func playerJSON(for videoId: String) async throws -> [String: Any] {
        try await resolvePlaybackStream(videoId: videoId, quality: .high).json
    }

    func streamURL(inResponse json: [String: Any], quality: AudioQuality) async throws -> URL {
        try await streamURL(in: json, quality: quality)
    }

    /// Resuelve stream + cliente + JSON de /player (ruta principal del reproductor).
    ///
    /// Clona Android StreamResolver + InnerTubeXResolver:
    /// 1) WEB_REMIX firmado primero si hay cookie real (no de prueba).
    /// 2) Cadena anónima; si el primer ask tarda >1.5s, hedge en paralelo
    ///    con IOS_PRODUCER (progresivo itag 18, equivalente a visionOS/progressive).
    /// 3) Tras un rechazo sin URL, reintenta el mismo cliente una vez forzando IPv4.
    func resolvePlaybackStream(videoId: String, quality: AudioQuality) async throws -> ResolvedPlaybackStream {
        var lastError: Error = InnerTubeError.noStreamURL
        var clients: [PlayerClient] = []
        let signedIn = await MainActor.run { AccountStore.shared.signedIn }
        let cookie = AccountStore.authorization()?.cookie ?? ""
        let hasRealCookie = Self.looksLikeRealYouTubeCookie(cookie)
        // Android signedInFirst: cuenta propia antes del catálogo anónimo.
        if signedIn && hasRealCookie {
            clients.append(.signedIn)
        }
        clients.append(contentsOf: PlayerClient.anonymousPlaybackOrder)

        // Hedge: primer cliente + IOS_PRODUCER en paralelo tras HEDGE_DELAY_MS
        // (Android hedgedAsk). Gana el primero con URL AVPlayer-safe.
        if let first = clients.first {
            let rest = Array(clients.dropFirst())
            if let hit = await hedgedFirstAsk(
                videoId: videoId,
                quality: quality,
                primary: first,
                hedge: .iosProducer
            ) {
                return hit
            }
            // Hedge falló: seguir con el resto (incluye IOS_PRODUCER otra vez
            // por si el hedge se canceló antes de pedir).
            clients = rest
        }

        for client in clients {
            if let hit = await askClient(videoId: videoId, quality: quality, client: client) {
                return hit
            }
            lastError = InnerTubeError.noStreamURL
        }
        throw lastError
    }

    private static let hedgeDelayNs: UInt64 = 1_500_000_000

    private func hedgedFirstAsk(
        videoId: String,
        quality: AudioQuality,
        primary: PlayerClient,
        hedge: PlayerClient
    ) async -> ResolvedPlaybackStream? {
        await withTaskGroup(of: ResolvedPlaybackStream?.self) { group in
            group.addTask { [self] in
                await askClient(videoId: videoId, quality: quality, client: primary)
            }
            group.addTask { [self] in
                try? await Task.sleep(nanoseconds: Self.hedgeDelayNs)
                if Task.isCancelled { return nil }
                // Si el primary ya ganó, este task se cancela.
                Self.streamLog("hedge \(hedge.clientName) after 1.5s videoId=\(videoId)")
                return await askClient(videoId: videoId, quality: quality, client: hedge)
            }
            while let result = await group.next() {
                if let hit = result {
                    group.cancelAll()
                    return hit
                }
            }
            return nil
        }
    }

    /// Devuelve stream o nil; no lanza (los fallos esperados siguen al siguiente cliente).
    private func askClient(
        videoId: String,
        quality: AudioQuality,
        client: PlayerClient
    ) async -> ResolvedPlaybackStream? {
        do {
            let json = try await playerResponse(videoId: videoId, client: client, withAccount: client == .signedIn)
            let status = ((json["playabilityStatus"] as? [String: Any])?["status"] as? String) ?? "?"
            guard status == "OK" || (json["streamingData"] as? [String: Any]) != nil else {
                Self.streamLog("\(client.clientName) playability=\(status) videoId=\(videoId)")
                return nil
            }
            let (url, mime) = try await pickPlayableURL(in: json, quality: quality)
            Self.streamLog("OK \(client.clientName) mime=\(mime ?? "?") videoId=\(videoId) url=\(url.absoluteString.prefix(72))")
            return ResolvedPlaybackStream(url: url, client: client, json: json, mimeHint: mime)
        } catch {
            Self.streamLog("fail \(client.clientName) videoId=\(videoId): \(error.localizedDescription)")
            return nil
        }
    }

    /// Cookie de sesión real (SAPISID/SID no triviales). Las de prueba del sim
    /// no deben activar WEB_REMIX firmado.
    private static func looksLikeRealYouTubeCookie(_ cookie: String) -> Bool {
        let lower = cookie.lowercased()
        guard lower.contains("sapisid=") || lower.contains("__secure-3papisid=") else { return false }
        if lower.contains("testvalue") || lower.contains("sapisid=test") { return false }
        return cookie.count > 40
    }

    private static func streamLog(_ line: String) {
        print("[PLAVIA-STREAM] \(line)")
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("stream.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let row = "\(stamp) \(line)\n"
        if let data = row.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: url.path),
               let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    private func playerResponse(videoId: String, client: PlayerClient, withAccount: Bool) async throws -> [String: Any] {
        let youtube = URL(string: "https://www.youtube.com/youtubei/v1")!
        var extra = client.playerExtra
        extra["hl"] = "en"
        extra["gl"] = "US"
        // WEB_REMIX firmado usa music.youtube.com + cookies (endpoint nil → auth).
        if withAccount && client.clientName == "WEB_REMIX" {
            return try await post(
                "player",
                body: ["videoId": videoId, "contentCheckOk": true, "racyCheckOk": true],
                clientName: client.clientName,
                clientVersion: client.clientVersion,
                clientId: client.clientId,
                endpoint: nil,
                userAgent: client.userAgent,
                clientExtra: extra,
                anonymous: false,
                allowAuthFallback: true
            )
        }
        return try await post(
            "player",
            body: ["videoId": videoId, "contentCheckOk": true, "racyCheckOk": true],
            clientName: client.clientName,
            clientVersion: client.clientVersion,
            clientId: client.clientId,
            endpoint: youtube,
            userAgent: client.userAgent,
            clientExtra: extra,
            anonymous: true,
            allowAuthFallback: false
        )
    }

    /// Compat: un solo cliente ANDROID (progresivo 18) como antes.
    private func playerResponse(videoId: String) async throws -> [String: Any] {
        try await playerResponse(videoId: videoId, client: .android, withAccount: false)
    }

    struct Playback {
        var url: URL
        var title: String?
        var author: String?
        var duration: TimeInterval?
        var client: PlayerClient?
    }

    func playback(for videoId: String, quality: AudioQuality) async throws -> Playback {
        let resolved = try await resolvePlaybackStream(videoId: videoId, quality: quality)
        let details = resolved.json["videoDetails"] as? [String: Any]
        let seconds = TimeInterval(Int((details?["lengthSeconds"] as? String) ?? "") ?? 0)
        return Playback(
            url: resolved.url,
            title: details?["title"] as? String,
            author: details?["author"] as? String,
            duration: seconds > 0 ? seconds : nil,
            client: resolved.client
        )
    }

    func streamURL(for videoId: String, quality: AudioQuality) async throws -> URL {
        try await resolvePlaybackStream(videoId: videoId, quality: quality).url
    }

    /// URL para guardar offline. Primero AAC corto; si falla, la misma
    /// ruta que usa el reproductor (así si suena, también se puede bajar).
    func downloadStreamURL(for videoId: String) async throws -> URL {
        let json = try await playerResponse(videoId: videoId)
        if let url = try await audioDownloadURL(in: json) {
            return url
        }
        return try await streamURL(in: json, quality: .medium)
    }

    /// Audio AAC de 128 kbps. Un archivo de video tarda mucho más en bajar.
    func fastDownloadURL(for videoId: String) async throws -> URL {
        try await downloadStreamURL(for: videoId)
    }

    private func audioDownloadURL(in json: [String: Any]) async throws -> URL? {
        guard let streamingData = json["streamingData"] as? [String: Any] else { return nil }
        let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
        let audio = adaptive.filter { format in
            let mime = ((format["mimeType"] as? String) ?? "").lowercased()
            // Solo mp4/aac/m4a: AVPlayer no reproduce opus/webm, y devolver
            // uno dejaba la canción muerta en silencio (sin AAC se cae al
            // progresivo 18/22 de abajo).
            return mime.hasPrefix("audio/") && (
                mime.contains("mp4") || mime.contains("aac") || mime.contains("m4a")
            )
        }
        for wanted in [140, 139, 141] {
            if let format = audio.first(where: { formatItag($0) == wanted }),
               let url = try await playableURL(from: format) {
                return url
            }
        }
        for format in audio {
            if let url = try await playableURL(from: format) { return url }
        }
        return nil
    }

    private func formatItag(_ format: [String: Any]) -> Int? {
        if let value = format["itag"] as? Int { return value }
        if let value = format["itag"] as? NSNumber { return value.intValue }
        if let value = format["itag"] as? String { return Int(value) }
        return nil
    }

    /// Marca o quita el me gusta en YouTube Music (like/like o like/removelike).
    func setLiked(videoId: String, liked: Bool) async throws {
        let signedIn = await MainActor.run { AccountStore.shared.signedIn }
        guard signedIn else { return }
        let path = liked ? "like/like" : "like/removelike"
        _ = try await post(path, body: ["target": ["videoId": videoId]], allowAuthFallback: false)
    }

    /// Canciones y listas de la cuenta. Sin la API key: con ella YouTube
    /// responde la biblioteca como si nadie hubiera iniciado sesión.
    func accountSongs() async throws -> [Song] {
        for id in ["VLLM", "FEmusic_liked_videos"] {
            guard let page = try? await libraryPage(id) else { continue }
            if !page.songs.isEmpty { return page.songs }
        }
        throw InnerTubeError.badResponse
    }

    func accountPlaylists() async throws -> [BrowseItem] {
        var items: [BrowseItem] = []
        var seen = Set<String>()
        var askedToSignIn = false
        for id in ["FEmusic_liked_playlists", "FEmusic_library"] {
            guard let json = try? await libraryJSON(id) else { continue }
            if jsonContains(json, key: "signInEndpoint") { askedToSignIn = true }
            var rows: [[String: Any]] = []
            renderers(named: "musicTwoRowItemRenderer", in: json, into: &rows)
            renderers(named: "musicResponsiveListItemRenderer", in: json, into: &rows)
            for row in rows {
                let item = parseBrowseItem(fromTwoRow: row) ?? parseBrowseItem(fromListItem: row)
                if let item, seen.insert(item.browseId).inserted,
                   item.browseId != "FEmusic_liked_playlists", item.browseId != "FEmusic_library" {
                    items.append(item)
                }
            }
        }
        if items.isEmpty, askedToSignIn { throw InnerTubeError.badResponse }
        return items
    }

    private func libraryPage(_ browseId: String) async throws -> DetailPage {
        if let page = try? await browseDetail(browseId: browseId, includeKey: false, allowAuthFallback: false),
           !page.needsSignIn, !page.songs.isEmpty || !page.shelves.isEmpty {
            return page
        }
        return try await browseDetail(browseId: browseId, includeKey: true, allowAuthFallback: false)
    }

    private func libraryJSON(_ browseId: String) async throws -> [String: Any] {
        let body = ["browseId": browseId]
        if let first = try? await post("browse", body: body, allowAuthFallback: false, includeKey: false),
           !jsonContains(first, key: "signInEndpoint") {
            return first
        }
        return try await post("browse", body: body, allowAuthFallback: false, includeKey: true)
    }

    private func streamURL(in json: [String: Any], quality: AudioQuality) async throws -> URL {
        try await pickPlayableURL(in: json, quality: quality).0
    }

    /// Elige URL AVPlayer-safe (aac/mp4/m4a o progresivo mp4). Nunca opus/webm.
    private func pickPlayableURL(in json: [String: Any], quality: AudioQuality) async throws -> (URL, String?) {
        guard let streamingData = json["streamingData"] as? [String: Any] else {
            throw InnerTubeError.noStreamURL
        }
        let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
        let audio = adaptive.filter { format in
            let mime = ((format["mimeType"] as? String) ?? "").lowercased()
            return mime.hasPrefix("audio/") && (
                mime.contains("mp4") || mime.contains("aac") || mime.contains("m4a")
            )
        }
        for itag in quality.itagPreference {
            if let f = audio.first(where: { formatItag($0) == itag }),
               let url = try await playableURL(from: f) {
                return (url, f["mimeType"] as? String)
            }
        }
        for f in audio {
            if let url = try await playableURL(from: f) {
                return (url, f["mimeType"] as? String)
            }
        }
        let progressive = streamingData["formats"] as? [[String: Any]] ?? []
        for itag in [18, 22] {
            if let f = progressive.first(where: { formatItag($0) == itag }),
               let url = try await playableURL(from: f) {
                return (url, f["mimeType"] as? String)
            }
        }
        for f in progressive {
            let mime = (f["mimeType"] as? String) ?? ""
            if mime.contains("mp4"), let url = try await playableURL(from: f) {
                return (url, mime)
            }
        }
        // SABR-only / sin URL directa: no hay nada que AVPlayer pueda abrir.
        let audioTotal = audio.count
        let withURL = audio.filter { $0["url"] != nil || $0["signatureCipher"] != nil }.count
        print("[PLAVIA-STREAM] noStreamURL adaptiveAudio=\(audioTotal) withUrlOrCipher=\(withURL) progressive=\(progressive.count)")
        throw InnerTubeError.noStreamURL
    }

    /// URL del video musical (mp4 combinado): itag 22 (720p) y si no 18 (360p).
    func videoURL(for videoId: String) async throws -> URL {
        let json = try await playerResponse(videoId: videoId)
        guard let streamingData = json["streamingData"] as? [String: Any],
              let formats = streamingData["formats"] as? [[String: Any]] else {
            throw InnerTubeError.noStreamURL
        }
        let videos = formats.filter { (($0["mimeType"] as? String) ?? "").hasPrefix("video/mp4") }
        for itag in [22, 18] {
            if let f = videos.first(where: { ($0["itag"] as? Int) == itag }),
               let url = try await playableURL(from: f) {
                return url
            }
        }
        for f in videos {
            if let url = try await playableURL(from: f) { return url }
        }
        throw InnerTubeError.noStreamURL
    }

    private func playableURL(from format: [String: Any]) async throws -> URL? {
        if let urlString = format["url"] as? String {
            return await decipheredURL(urlString)
        }
        if let cipher = format["signatureCipher"] as? String {
            var s: String?
            var sp = "sig"
            var urlString: String?
            for part in cipher.split(separator: "&") {
                let kv = part.split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { continue }
                let key = String(kv[0])
                let value = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                if key == "s" { s = value }
                else if key == "sp" { sp = value }
                else if key == "url" { urlString = value }
            }
            guard let s, var urlString else { return nil }
            do {
                let sig = try await decipherSignature(s)
                urlString += (urlString.contains("?") ? "&" : "?") + "\(sp)=\(sig)"
            } catch {
                return nil
            }
            return await decipheredURL(urlString)
        }
        return nil
    }

    private func decipheredURL(_ urlString: String) async -> URL? {
        guard var comps = URLComponents(string: urlString),
              let items = comps.queryItems,
              let n = items.first(where: { $0.name == "n" })?.value else {
            return URL(string: urlString)
        }
        do {
            let dec = try await decipherN(n)
            comps.queryItems = items.map { $0.name == "n" ? URLQueryItem(name: "n", value: dec) : $0 }
            return comps.url
        } catch {
            return URL(string: urlString)
        }
    }

    private func decipherN(_ n: String) async throws -> String {
        try await getDecipher().transform(n)
    }

    private func decipherSignature(_ s: String) async throws -> String {
        try await getDecipher().transform(s)
    }

    private func getDecipher() async throws -> Decipher {
        if let decipher { return decipher }
        let pageURL = URL(string: "https://music.youtube.com/")!
        let (data, _) = try await session.data(from: pageURL)
        guard let html = String(data: data, encoding: .utf8),
              let jsRange = html.range(of: "\"jsUrl\":\""),
              let endRange = html[jsRange.upperBound...].range(of: "\"") else {
            throw InnerTubeError.decipherFailed
        }
        let jsPath = String(html[jsRange.upperBound..<endRange.lowerBound])
        guard let jsURL = URL(string: "https://music.youtube.com" + jsPath) else {
            throw InnerTubeError.decipherFailed
        }
        let (jsData, _) = try await session.data(from: jsURL)
        guard let js = String(data: jsData, encoding: .utf8) else {
            throw InnerTubeError.decipherFailed
        }
        let d = try Decipher(javaScript: js)
        self.decipher = d
        return d
    }

    // MARK: - Estantes

    private func sectionContents(_ json: [String: Any]) -> [[String: Any]]? {
        guard let contents = json["contents"] as? [String: Any],
              let scr = contents["singleColumnBrowseResultsRenderer"] as? [String: Any],
              let tabs = scr["tabs"] as? [[String: Any]],
              let tab = tabs.first?["tabRenderer"] as? [String: Any],
              let content = tab["content"] as? [String: Any],
              let slr = content["sectionListRenderer"] as? [String: Any] else { return nil }
        return slr["contents"] as? [[String: Any]]
    }

    /// Secciones de una página browse, en columna simple o en dos columnas.
    /// En álbum, las canciones van en secondaryContents, no en la pestaña.
    private func browseSections(_ json: [String: Any]) -> [[String: Any]]? {
        guard let contents = json["contents"] as? [String: Any] else { return nil }
        for rendererKey in ["singleColumnBrowseResultsRenderer", "twoColumnBrowseResultsRenderer"] {
            guard let scr = contents[rendererKey] as? [String: Any] else { continue }
            var list: [[String: Any]] = []
            if let tabs = scr["tabs"] as? [[String: Any]],
               let tab = tabs.first?["tabRenderer"] as? [String: Any],
               let content = tab["content"] as? [String: Any],
               let slr = content["sectionListRenderer"] as? [String: Any],
               let sections = slr["contents"] as? [[String: Any]] {
                list.append(contentsOf: sections)
            }
            if let secondary = scr["secondaryContents"] as? [String: Any],
               let slr = secondary["sectionListRenderer"] as? [String: Any],
               let sections = slr["contents"] as? [[String: Any]] {
                list.append(contentsOf: sections)
            }
            if !list.isEmpty { return list }
        }
        return nil
    }

    private func parseCarouselShelf(_ shelf: [String: Any]) -> HomeShelf? {
        var title = "Para ti"
        if let header = nested(shelf, "header", "musicCarouselShelfBasicHeaderRenderer"),
           let t = header["title"] as? [String: Any] {
            let parsed = textRuns(t)
            if !parsed.isEmpty { title = parsed }
        }
        var items: [HomeItem] = []
        var seen = Set<String>()
        for raw in (shelf["contents"] as? [[String: Any]] ?? []) {
            if let item = raw["musicResponsiveListItemRenderer"] as? [String: Any] {
                if let song = parseSong(from: item), seen.insert("song-" + song.videoId).inserted {
                    items.append(.song(song))
                } else if let browse = parseBrowseItem(fromListItem: item), seen.insert("browse-" + browse.browseId).inserted {
                    items.append(.browse(browse))
                }
            } else if let two = raw["musicTwoRowItemRenderer"] as? [String: Any] {
                if let song = parseTwoRow(two), seen.insert("song-" + song.videoId).inserted {
                    items.append(.song(song))
                } else if let browse = parseBrowseItem(fromTwoRow: two), seen.insert("browse-" + browse.browseId).inserted {
                    items.append(.browse(browse))
                }
            }
        }
        guard !items.isEmpty else { return nil }
        return HomeShelf(title: title, items: items)
    }

    private func parsePlainShelf(_ shelf: [String: Any]) -> HomeShelf? {
        var title = "Para ti"
        if let header = shelf["header"] as? [String: Any],
           let renderer = header["musicShelfHeaderRenderer"] as? [String: Any] {
            let parsed = textRuns(renderer["title"] as? [String: Any])
            if !parsed.isEmpty { title = parsed }
        }
        var items: [HomeItem] = []
        var seen = Set<String>()
        for raw in (shelf["contents"] as? [[String: Any]] ?? []) {
            if let item = raw["musicResponsiveListItemRenderer"] as? [String: Any],
               let song = parseSong(from: item), seen.insert("song-" + song.videoId).inserted {
                items.append(.song(song))
            }
        }
        guard !items.isEmpty else { return nil }
        return HomeShelf(title: title, items: items)
    }

    // MARK: - Parseo de respuestas

    private func nested(_ dict: [String: Any], _ keys: String...) -> [String: Any]? {
        var current: Any? = dict
        for k in keys {
            guard let d = current as? [String: Any] else { return nil }
            current = d[k]
        }
        return current as? [String: Any]
    }

    private func arr(_ v: Any?) -> [[String: Any]] { (v as? [[String: Any]]) ?? [] }

    private func textRuns(_ node: [String: Any]?) -> String {
        guard let node else { return "" }
        if let runs = node["runs"] as? [[String: Any]] {
            return runs.compactMap { $0["text"] as? String }.joined()
        }
        return (node["simpleText"] as? String) ?? ""
    }

    private func parseDuration(_ s: String) -> TimeInterval? {
        let parts = s.split(separator: ":").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        var total = 0
        for p in parts { total = total * 60 + p }
        return TimeInterval(total)
    }

    private func collectItems(_ node: Any, into out: inout [[String: Any]]) {
        if let d = node as? [String: Any] {
            if let item = d["musicResponsiveListItemRenderer"] as? [String: Any] { out.append(item) }
            for v in d.values { collectItems(v, into: &out) }
        } else if let a = node as? [Any] {
            for v in a { collectItems(v, into: &out) }
        }
    }

    private func collectTwoRow(_ node: Any, into out: inout [[String: Any]]) {
        if let d = node as? [String: Any] {
            if let item = d["musicTwoRowItemRenderer"] as? [String: Any] { out.append(item) }
            for v in d.values { collectTwoRow(v, into: &out) }
        } else if let a = node as? [Any] {
            for v in a { collectTwoRow(v, into: &out) }
        }
    }

    private func collectTabs(_ node: Any, into out: inout [[String: Any]]) {
        if let d = node as? [String: Any] {
            if let item = d["tabRenderer"] as? [String: Any] { out.append(item) }
            for v in d.values { collectTabs(v, into: &out) }
        } else if let a = node as? [Any] {
            for v in a { collectTabs(v, into: &out) }
        }
    }

    /// Primer renderer con ese nombre, en profundidad.
    private func findRenderer(_ node: Any, named name: String) -> [String: Any]? {
        if let d = node as? [String: Any] {
            if let found = d[name] as? [String: Any] { return found }
            for v in d.values {
                if let found = findRenderer(v, named: name) { return found }
            }
        } else if let a = node as? [Any] {
            for v in a {
                if let found = findRenderer(v, named: name) { return found }
            }
        }
        return nil
    }

    /// Primer arreglo con ese nombre, en profundidad.
    private func findArray(_ node: Any, named name: String) -> [[String: Any]]? {
        if let d = node as? [String: Any] {
            if let found = d[name] as? [[String: Any]] { return found }
            for v in d.values {
                if let found = findArray(v, named: name) { return found }
            }
        } else if let a = node as? [Any] {
            for v in a {
                if let found = findArray(v, named: name) { return found }
            }
        }
        return nil
    }

    private func parseSong(from item: [String: Any]) -> Song? {
        var videoId: String?
        if let pid = (item["playlistItemData"] as? [String: Any])?["videoId"] as? String { videoId = pid }
        if videoId == nil,
           let we = ((item["navigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any])?["videoId"] as? String {
            videoId = we
        }
        if videoId == nil,
           let overlay = (item["overlay"] as? [String: Any])?["musicItemThumbnailOverlayRenderer"] as? [String: Any],
           let content = overlay["content"] as? [String: Any],
           let play = (content["musicPlayButtonRenderer"] as? [String: Any])?["playNavigationEndpoint"] as? [String: Any],
           let we = play["watchEndpoint"] as? [String: Any],
           let vid = we["videoId"] as? String {
            videoId = vid
        }
        guard let videoId else { return nil }
        let flex = arr(item["flexColumns"])
        func flexText(_ i: Int) -> String {
            guard flex.indices.contains(i),
                  let r = flex[i]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] else { return "" }
            return textRuns(r["text"] as? [String: Any])
        }
        let title = flexText(0)
        guard !title.isEmpty else { return nil }
        let artist = flexText(1)
        var duration: TimeInterval?
        if let fixed = arr(item["fixedColumns"]).first,
           let r = fixed["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any] {
            let t = textRuns(r["text"] as? [String: Any])
            if !t.isEmpty { duration = parseDuration(t) }
        }
        return Song(videoId: videoId, title: title, artist: artist, album: nil, duration: duration, thumbnailURL: thumbnailURL(from: item))
    }

    private func parsePanelSong(_ panel: [String: Any]) -> Song? {
        guard let videoId = panel["videoId"] as? String else { return nil }
        let title = textRuns(panel["title"] as? [String: Any])
        guard !title.isEmpty else { return nil }
        let artist = textRuns(panel["longBylineText"] as? [String: Any])
        var duration: TimeInterval?
        let t = textRuns(panel["lengthText"] as? [String: Any])
        if !t.isEmpty {
            duration = parseDuration(t)
        }
        return Song(videoId: videoId, title: title, artist: artist, album: nil, duration: duration, thumbnailURL: thumbnailURL(from: panel))
    }

    private func parseTwoRow(_ two: [String: Any]) -> Song? {
        guard let nav = two["navigationEndpoint"] as? [String: Any],
              let we = nav["watchEndpoint"] as? [String: Any],
              let videoId = we["videoId"] as? String else { return nil }
        let title = textRuns(two["title"] as? [String: Any])
        guard !title.isEmpty else { return nil }
        let artist = textRuns(two["subtitle"] as? [String: Any])
        return Song(videoId: videoId, title: title, artist: artist, album: nil, duration: nil, thumbnailURL: thumbnailURL(from: two))
    }

    /// Álbum/artista/lista a partir de una tarjeta de dos filas.
    private func parseBrowseItem(fromTwoRow two: [String: Any]) -> BrowseItem? {
        guard let nav = two["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String else { return nil }
        let title = textRuns(two["title"] as? [String: Any])
        guard !title.isEmpty else { return nil }
        let subtitle = textRuns(two["subtitle"] as? [String: Any])
        return BrowseItem(browseId: browseId, params: browse["params"] as? String, title: title, subtitle: subtitle, thumbnailURL: thumbnailURL(from: two), type: classifyBrowse(browse: browse, browseId: browseId))
    }

    /// Álbum/artista/lista a partir de una fila de lista (resultados de búsqueda).
    private func parseBrowseItem(fromListItem item: [String: Any]) -> BrowseItem? {
        guard let nav = item["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String else { return nil }
        let flex = arr(item["flexColumns"])
        func flexText(_ i: Int) -> String {
            guard flex.indices.contains(i),
                  let r = flex[i]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] else { return "" }
            return textRuns(r["text"] as? [String: Any])
        }
        let title = flexText(0)
        guard !title.isEmpty else { return nil }
        return BrowseItem(browseId: browseId, params: browse["params"] as? String, title: title, subtitle: flexText(1), thumbnailURL: thumbnailURL(from: item), type: classifyBrowse(browse: browse, browseId: browseId))
    }

    /// pageType manda (ALBUM/ARTIST/PLAYLIST); si no, el prefijo del browseId.
    private func classifyBrowse(browse: [String: Any], browseId: String) -> BrowseItem.BrowseType {
        let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String ?? ""
        if pageType.contains("ALBUM") { return .album }
        if pageType.contains("ARTIST") { return .artist }
        if pageType.contains("PLAYLIST") { return .playlist }
        return typeFor(browseId: browseId)
    }

    /// Carátula: "thumbnail" o "thumbnailRenderer"; Alta = la más grande,
    /// Media = una intermedia (Ajustes → Rendimiento → Calidad de carátulas).
    private func thumbnailURL(from item: [String: Any]) -> URL? {
        let holder = (item["thumbnail"] as? [String: Any]) ?? (item["thumbnailRenderer"] as? [String: Any])
        guard let th = (holder?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any],
              let thumbs = th["thumbnails"] as? [[String: Any]], !thumbs.isEmpty else { return nil }
        let quality = UserDefaults.standard.string(forKey: "coverQuality") ?? "Alta"
        let picked: [String: Any]
        if quality == "Media" {
            picked = thumbs[thumbs.count / 2]
        } else {
            picked = thumbs.last!
        }
        guard var u = picked["url"] as? String else { return nil }
        if u.hasPrefix("//") { u = "https:" + u }
        u = u.replacingOccurrences(of: "\\u0026", with: "&")
        return URL(string: u)
    }
}

// MARK: - Decipher (transformacion del base.js de YouTube)
//
// La funcion de descifrado del base.js es una secuencia de operaciones
// (reverse / splice / swap / rotate) sobre el string. Se extrae el nombre
// de cada operacion de la funcion que contiene split("") y join(""), y se
// clasifica cada metodo por el cuerpo de su definicion. Best-effort: si no
// se puede extraer, se lanza decipherFailed y el llamador usa la URL tal cual.

final class Decipher {
    enum Op {
        case reverse
        case splice(Int)
        case swap(Int)
        case rotate(Int)
    }

    private let ops: [Op]

    init(javaScript js: String) throws {
        guard let splitRange = js.range(of: ".split(\"\")") else {
            throw InnerTubeError.decipherFailed
        }
        let fnStart = js.range(of: "function(", options: .backwards, range: js.startIndex..<splitRange.lowerBound)?.lowerBound ?? js.startIndex
        guard let joinRange = js[splitRange.upperBound...].range(of: ".join(\"\")") else {
            throw InnerTubeError.decipherFailed
        }
        let body = String(js[fnStart..<joinRange.upperBound])
        let callPattern = try NSRegularExpression(pattern: #"([A-Za-z_$][\w$]*)\.([A-Za-z_$][\w$]*)\(\s*[A-Za-z_$][\w$]*\s*(?:,\s*(\d+))?\s*\)"#)
        let nsBody = body as NSString
        let matches = callPattern.matches(in: body, range: NSRange(location: 0, length: nsBody.length))
        var found: [Op] = []
        for m in matches {
            let method = nsBody.substring(with: m.range(at: 2))
            let num = m.range(at: 3).location != NSNotFound ? Int(nsBody.substring(with: m.range(at: 3))) ?? 0 : 0
            if let op = Decipher.classify(method: method, number: num, in: js) {
                found.append(op)
            }
        }
        guard !found.isEmpty else { throw InnerTubeError.decipherFailed }
        self.ops = found
    }

    func transform(_ s: String) -> String {
        var a = Array(s)
        for op in ops {
            switch op {
            case .reverse:
                a.reverse()
            case .splice(let n):
                if n > 0 && n < a.count { a.removeFirst(n) }
            case .swap(let n):
                if a.count > 1 {
                    let i = n % a.count
                    a.swapAt(0, i)
                }
            case .rotate(let n):
                if a.count > 1 {
                    let k = n % a.count
                    if k > 0 {
                        let head = Array(a.prefix(k))
                        a.removeFirst(k)
                        a.append(contentsOf: head)
                    }
                }
            }
        }
        return String(a)
    }

    private static func classify(method: String, number: Int, in js: String) -> Op? {
        let escaped = NSRegularExpression.escapedPattern(for: method)
        guard let defPattern = try? NSRegularExpression(pattern: escaped + #"\s*[:=]\s*function\s*\([^)]*\)\s*\{([^}]*)\}"#) else { return nil }
        let ns = js as NSString
        guard let m = defPattern.firstMatch(in: js, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        let body = ns.substring(with: m.range(at: 1))
        if body.contains(".reverse()") { return .reverse }
        if body.contains("splice(0,") {
            if body.contains(".push(") || body.contains(".unshift(") { return .rotate(number) }
            return .splice(number)
        }
        if body.contains("[0]") { return .swap(number) }
        return nil
    }
}
