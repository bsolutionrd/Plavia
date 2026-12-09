import Foundation
import WebKit

/// Cookies del WKHTTPCookieStore, como Android `CookieManager.getCookie(url)`.
enum WebCookieSync {
    /// Header Cookie para `https://music.youtube.com` — solo dominios youtube.com
    /// (igual que CookieManager.getCookie("https://music.youtube.com")).
    @MainActor
    static func youtubeCookieHeader() async -> String {
        let cookies = await allCookies()
        let filtered = cookies.filter { appliesToMusicYouTube($0) }
        let names = filtered.map(\.name).sorted()
        AccountLog.info(
            "servicio=YouTube WK cookies count=\(filtered.count) names=\(names.joined(separator: ",")) " +
            "SAPISID=\(names.contains("SAPISID")) __Secure-3PAPISID=\(names.contains("__Secure-3PAPISID")) __Secure-1PAPISID=\(names.contains("__Secure-1PAPISID"))"
        )
        // Formato CookieManager: "nombre=valor; nombre2=valor2"
        return filtered
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    /// ¿Esta cookie se enviaría a music.youtube.com? Dominio youtube.com / .youtube.com.
    private static func appliesToMusicYouTube(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.lowercased()
        if domain == "youtube.com" || domain == ".youtube.com" { return true }
        if domain.hasSuffix(".youtube.com") { return true }
        if domain.contains("youtube.com") { return true }
        return false
    }

    @MainActor
    static func spotifySpdc() async -> String? {
        let cookies = await allCookies()
        let spotify = cookies.filter { $0.domain.contains("spotify.com") }
        let names = spotify.map(\.name).sorted()
        AccountLog.info("servicio=Spotify WK cookies count=\(spotify.count) names=\(names.joined(separator: ",")) sp_dc=\(names.contains("sp_dc"))")
        let match = cookies.first { $0.name == "sp_dc" && !$0.value.isEmpty }
        if let match {
            HTTPCookieStorage.shared.setCookie(match)
            AccountLog.info("servicio=Spotify WK sp_dc: found (len=\(match.value.count))")
            return match.value
        }
        AccountLog.info("servicio=Spotify WK sp_dc: missing")
        return nil
    }

    @MainActor
    private static func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }
}
