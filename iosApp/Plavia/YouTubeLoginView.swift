import SwiftUI
import WebKit

struct AccountSettingsView: View {
    @ObservedObject private var account = AccountStore.shared
    @State private var showLogin = false

    var body: some View {
        List {
            Section {
                if account.signedIn {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(account.accountName.isEmpty ? "Sesión iniciada" : account.accountName)
                            .font(.headline)
                        if !account.channelName.isEmpty {
                            Text(account.channelName)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        if account.identityFailed || account.accountName.isEmpty {
                            Button("Reintentar") { Task { await account.refreshIdentity() } }
                        }
                    }
                    Button("Cerrar sesión", role: .destructive) { account.signOut() }
                } else {
                    Button("Iniciar sesión en YouTube Music") { showLogin = true }
                    Text("Es la misma página de Google que usa Android. Al confirmar el perfil, Plavia lee tu biblioteca, tu historial y las canciones que te gustan.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Section("Conexiones") {
                Text("Discord, Spotify, Last.fm y ListenBrainz siguen el mismo inicio de sesión web que Android. En iOS el inicio de YouTube Music es el que abre tu biblioteca.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Cuenta")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLogin) {
            YouTubeLoginView()
        }
    }
}

/// Login de Google: AccountChooser → music.youtube.com. Solo cierra cuando
/// la página terminó, hay cookies completas y ytcfg está firmado (LOGGED_IN).
struct YouTubeLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var account = AccountStore.shared
    @State private var status = "Elige o agrega una cuenta de Google…"
    @State private var capturing = false
    @State private var webView = YouTubeLoginWebView.make()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                YouTubeLoginWebView(webView: webView, status: $status, onSessionReady: { config in
                    await capture(config: config)
                })
                Text(status)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
            .navigationTitle("Iniciar sesión")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
    }

    /// `true` si se guardó y se puede cerrar el sheet.
    private func capture(config: [String: String]) async -> Bool {
        guard !capturing else { return false }
        capturing = true
        defer { capturing = false }
        status = "Guardando sesión…"
        AccountLog.info("YouTube login capture: syncing WK cookies then account_menu")
        let cookies = await WebCookieSync.youtubeCookieHeader()
        guard AccountStore.hasApiSid(cookies),
              YouTubeLoginWebView.hasCompleteSessionCookies(cookieHeader: cookies) else {
            AccountLog.error("YouTube login capture: cookies incompletas")
            status = "Sesión incompleta. Termina el inicio de sesión en Google."
            return false
        }
        guard config["loggedIn"] == "true",
              let visitor = config["visitorData"], !visitor.isEmpty,
              let clientVersion = config["clientVersion"], !clientVersion.isEmpty,
              let authUser = config["authUser"], !authUser.isEmpty,
              let dataSyncRaw = config["dataSyncId"], !dataSyncRaw.isEmpty else {
            AccountLog.error("YouTube login capture: ytcfg incompleto \(config.keys.sorted())")
            status = "YouTube aún no expuso la sesión. Espera un momento…"
            return false
        }
        // Igual que Android: onBehalfOfUser = DELEGATED_SESSION_ID ?? DATASYNC_ID.
        let pageId = config["pageId"]
        let dataSyncId = pageId ?? AccountStore.normalizeDataSyncId(dataSyncRaw)
        let session = CapturedSession(
            cookie: cookies,
            visitorData: visitor,
            dataSyncId: dataSyncId,
            pageId: pageId,
            authUser: authUser,
            clientVersion: clientVersion,
            accountName: config["accountName"],
            channelName: config["channelHandle"]
        )
        account.save(session)
        if let name = config["accountName"], !name.isEmpty {
            let photo = config["accountPhoto"].flatMap(URL.init(string:))
            account.updateIdentity(name: name, channel: config["channelHandle"], photo: photo)
        }
        await account.refreshIdentity()
        dismiss()
        return true
    }
}

struct YouTubeLoginWebView: UIViewRepresentable {
    let webView: WKWebView
    @Binding var status: String
    var onSessionReady: ([String: String]) async -> Bool

    static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Siempre el selector de cuentas (aunque ya haya cookies).
    static let loginURL =
        "https://accounts.google.com/AccountChooser?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F"

    static let ytcfgProbe = #"""
    (function () {
      try {
        if (!window.ytcfg || !window.ytcfg.get) return null;
        var get = function (key) {
          var value = window.ytcfg.get(key);
          return (value === undefined || value === null || value === '') ? null : String(value);
        };
        var name = null, handle = null, photo = null;
        try {
          var html = document.documentElement.innerHTML;
          var nameMatch = html.match(/"accountName"\s*:\s*\{\s*"simpleText"\s*:\s*"([^"]+)"/);
          if (!nameMatch) nameMatch = html.match(/"accountName"\s*:\s*\{\s*"runs"\s*:\s*\[\s*\{\s*"text"\s*:\s*"([^"]+)"/);
          if (nameMatch) name = nameMatch[1];
          var handleMatch = html.match(/"channelHandle"\s*:\s*\{\s*"simpleText"\s*:\s*"([^"]+)"/);
          if (!handleMatch) handleMatch = html.match(/"channelHandle"\s*:\s*\{\s*"runs"\s*:\s*\[\s*\{\s*"text"\s*:\s*"([^"]+)"/);
          if (handleMatch) handle = handleMatch[1];
          var photoMatch = html.match(/"accountPhoto"\s*:\s*\{[\s\S]{0,800}?"url"\s*:\s*"(https:[^"]+)"/);
          if (!photoMatch) photoMatch = html.match(/(https:\/\/yt3\.(?:ggpht|googleusercontent)\.com\/[^"\\]+)/);
          if (photoMatch) photo = photoMatch[1].replace(/\\u0026/g, '&');
        } catch (e) {}
        return {
          loggedIn: String(!!window.ytcfg.get('LOGGED_IN')),
          pageId: get('DELEGATED_SESSION_ID'),
          dataSyncId: get('DATASYNC_ID'),
          authUser: get('SESSION_INDEX'),
          visitorData: get('VISITOR_DATA'),
          clientVersion: get('INNERTUBE_CLIENT_VERSION'),
          accountName: name,
          channelHandle: handle,
          accountPhoto: photo
        };
      } catch (e) { return null; }
    })()
    """#

    static func make() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = safariUserAgent
        return web
    }

    /// SAPISID|__Secure-3PAPISID + SID|__Secure-3PSID + LOGIN_INFO.
    static func hasCompleteSessionCookies(in cookies: [HTTPCookie]) -> Bool {
        let jar = cookies.filter {
            $0.domain.contains("youtube.com") || $0.domain.contains("google.com")
        }
        func has(_ names: [String]) -> Bool {
            jar.contains { names.contains($0.name) && !$0.value.isEmpty }
        }
        return has(["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID"])
            && has(["SID", "__Secure-3PSID", "__Secure-1PSID"])
            && has(["LOGIN_INFO"])
    }

    static func hasCompleteSessionCookies(cookieHeader: String) -> Bool {
        let parts = cookieHeader.split(separator: ";").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let names = Set(parts.compactMap { part -> String? in
            let name = part.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
            return name.isEmpty ? nil : name
        })
        let api = names.contains("SAPISID") || names.contains("__Secure-3PAPISID") || names.contains("__Secure-1PAPISID")
        let sid = names.contains("SID") || names.contains("__Secure-3PSID") || names.contains("__Secure-1PSID")
        return api && sid && names.contains("LOGIN_INFO")
    }

    static func parseConfig(_ raw: Any?) -> [String: String]? {
        guard let dict = raw as? [String: Any] else { return nil }
        var result: [String: String] = [:]
        for (key, value) in dict {
            if let text = value as? String, !text.isEmpty, text != "null" {
                result[key] = text
            }
        }
        return result.isEmpty ? nil : result
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(status: $status, onSessionReady: onSessionReady)
    }

    func makeUIView(context: Context) -> WKWebView {
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        if webView.customUserAgent != Self.safariUserAgent {
            webView.customUserAgent = Self.safariUserAgent
        }
        // Siempre cargar AccountChooser al abrir (no reutilizar sesión a medias).
        if !context.coordinator.didLoad {
            context.coordinator.didLoad = true
            AccountLog.info("YouTube login load UA=\(webView.customUserAgent ?? "?") url=\(Self.loginURL)")
            webView.load(URLRequest(url: URL(string: Self.loginURL)!))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var status: String
        let onSessionReady: ([String: String]) async -> Bool
        private var armed = false
        var didLoad = false
        private var checking = false
        private var ytcfgAttempts = 0

        init(status: Binding<String>, onSessionReady: @escaping ([String: String]) async -> Bool) {
            _status = status
            self.onSessionReady = onSessionReady
        }

        private func allows(_ url: URL?) -> Bool {
            let scheme = url?.scheme?.lowercased() ?? ""
            return scheme.isEmpty || scheme == "http" || scheme == "https" || scheme == "about"
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if allows(navigationAction.request.url) {
                decisionHandler(.allow)
            } else {
                AccountLog.info("YouTube login blocked scheme=\(navigationAction.request.url?.scheme ?? "?")")
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if allows(navigationAction.request.url) {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url?.absoluteString ?? ""
            let host = webView.url?.host ?? ""
            if host.contains("accounts.google.com") {
                status = "Elige o agrega una cuenta de Google…"
                return
            }
            // (a) Solo evaluar al terminar en music.youtube.com.
            guard url.hasPrefix("https://music.youtube.com") else { return }
            status = "Comprobando sesión…"
            Task { @MainActor in
                await self.evaluateSession(on: webView)
            }
        }

        @MainActor
        private func evaluateSession(on webView: WKWebView) async {
            guard !armed, !checking else { return }
            checking = true
            defer { checking = false }

            let cookies = await withCheckedContinuation { continuation in
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies {
                    continuation.resume(returning: $0)
                }
            }
            // (b) Cookies completas.
            guard YouTubeLoginWebView.hasCompleteSessionCookies(in: cookies) else {
                let names = cookies
                    .filter { $0.domain.contains("youtube.com") || $0.domain.contains("google.com") }
                    .map(\.name).sorted()
                AccountLog.info("YouTube login: cookies incompletas names=\(names.joined(separator: ","))")
                status = "Inicia sesión… (esperando cookies)"
                return
            }

            // (c) ytcfg completo.
            let raw = try? await webView.evaluateJavaScript(YouTubeLoginWebView.ytcfgProbe)
            guard let config = YouTubeLoginWebView.parseConfig(raw),
                  config["loggedIn"] == "true",
                  let dataSync = config["dataSyncId"], !dataSync.isEmpty,
                  let visitor = config["visitorData"], !visitor.isEmpty,
                  let clientVersion = config["clientVersion"], !clientVersion.isEmpty,
                  let authUser = config["authUser"], !authUser.isEmpty else {
                ytcfgAttempts += 1
                AccountLog.info("YouTube login: ytcfg incompleto attempt=\(ytcfgAttempts)")
                status = "Cargando perfil de YouTube Music…"
                guard ytcfgAttempts < 8 else { return }
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !armed else { return }
                checking = false
                await evaluateSession(on: webView)
                return
            }

            armed = true
            AccountLog.info(
                "YouTube login ready authUser=\(authUser) visitor=\(visitor.prefix(12))… cver=\(clientVersion)"
            )
            status = "Sesión lista. Guardando…"
            let ok = await onSessionReady(config)
            if !ok {
                armed = false
                status = "No se pudo guardar. Completa el inicio de sesión."
            }
        }
    }
}

