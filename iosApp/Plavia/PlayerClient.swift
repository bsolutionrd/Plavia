import Foundation
import AVFoundation

/// Identidad del cliente InnerTube que mintió una URL de googlevideo.
/// Clon de Android `PlayerClient.kt` (feature/fusion-bitchord-1.11.1):
/// googlevideo compara `c=`/`cver=` de la URL con los headers del fetch;
/// un mismatch acaba en 403 o en un trickle.
struct PlayerClient: Equatable {
    let clientName: String
    let clientVersion: String
    let userAgent: String
    /// Solo clientes web/TV. Las apps nativas no envían Origin.
    let origin: String?
    /// Valor de `X-YouTube-Client-Name` cuando aplica.
    let clientId: String?

    var referer: String? { origin.map { "\($0)/" } }

    /// Headers del *media* request (mismo mapa que Android `mediaHeaders()`).
    var mediaHeaders: [String: String] {
        var h: [String: String] = ["User-Agent": userAgent]
        if let origin { h["Origin"] = origin }
        if let referer { h["Referer"] = referer }
        return h
    }

    /// Contexto `client` + extras para el POST /player.
    var playerExtra: [String: Any] {
        var extra: [String: Any] = [:]
        switch clientName {
        case "ANDROID", "ANDROID_MUSIC", "ANDROID_VR":
            extra["androidSdkVersion"] = clientName == "ANDROID_VR" ? 32 : 35
        case "IOS":
            extra["deviceMake"] = "Apple"
            extra["deviceModel"] = "iPhone16,2"
            extra["osName"] = "iPhone"
            extra["osVersion"] = "18.3.2.22D82"
        case "IOS_PRODUCER":
            extra["deviceMake"] = "Apple"
            extra["deviceModel"] = "iPhone16,2"
            extra["osName"] = "iPhone"
            extra["osVersion"] = "18.6.2.22G100"
        default:
            break
        }
        return extra
    }

    // MARK: - Catálogo (mismas versiones que Android PlayerClient.kt)

    static let ios = PlayerClient(
        clientName: "IOS",
        clientVersion: "21.26.4",
        userAgent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
        origin: nil,
        clientId: "5"
    )

    static let android = PlayerClient(
        clientName: "ANDROID",
        clientVersion: "21.26.364",
        userAgent: "com.google.android.youtube/21.26.364 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002; Cronet/132.0.6834.79) gzip",
        origin: nil,
        clientId: "3"
    )

    static let androidMusic = PlayerClient(
        clientName: "ANDROID_MUSIC",
        clientVersion: "8.39.42",
        userAgent: "com.google.android.apps.youtube.music/8.39.42 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002) gzip",
        origin: nil,
        clientId: "21"
    )

    static let androidVR = PlayerClient(
        clientName: "ANDROID_VR",
        clientVersion: "1.65.10",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        origin: nil,
        clientId: "28"
    )

    static let webRemix = PlayerClient(
        clientName: "WEB_REMIX",
        clientVersion: "1.20260707.12.00",
        userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
        origin: "https://music.youtube.com",
        clientId: "67"
    )

    static let tvHTML5 = PlayerClient(
        clientName: "TVHTML5",
        clientVersion: "7.20260707.07.00",
        userAgent: "Mozilla/5.0(SMART-TV; Linux; Tizen 4.0.0.2) AppleWebkit/605.1.15 (KHTML, like Gecko) SamsungBrowser/9.2 TV Safari/605.1.15",
        origin: "https://www.youtube.com",
        clientId: "7"
    )

    /// InnerTubeX `IOS_PRODUCER`: progresivo itag 18 (mp4+AAC) sin PoToken.
    /// Último fallback cuando el resto solo entrega SABR (sin url/cipher).
    static let iosProducer = PlayerClient(
        clientName: "IOS_PRODUCER",
        clientVersion: "0.10",
        userAgent: "com.google.ios.youtubeproducer/0.10 (iPhone16,2; U; CPU iOS 18_6_2 like Mac OS X;)",
        origin: nil,
        clientId: "92"
    )

    /// Orden anónimo (InnerTubeX): VR/Android/iOS/TV primero; IOS_PRODUCER
    /// al final como progresivo AVPlayer-safe cuando solo hay SABR.
    static let anonymousPlaybackOrder: [PlayerClient] = [
        .androidVR, .android, .ios, .tvHTML5, .iosProducer
    ]

    /// Cliente con cuenta (cookies) — Android `SIGNED_IN_CLIENT = WEB_REMIX`.
    static let signedIn = webRemix

    var assetOptions: [String: Any] {
        ["AVURLAssetHTTPHeaderFieldsKey": mediaHeaders]
    }

    /// Lee `c=` / `cver=` de una URL de googlevideo (Android `forStreamUrl`).
    static func forStreamURL(_ url: URL) -> PlayerClient {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems else { return .ios }
        let name = (items.first { $0.name == "c" }?.value ?? "").uppercased()
        let version = items.first { $0.name == "cver" }?.value
        if name == "IOS_PRODUCER" { return .iosProducer }
        if name.hasPrefix("IOS") { return .ios }
        if name == "ANDROID_VR" { return .androidVR }
        if name == "ANDROID_MUSIC" { return .androidMusic }
        if name.hasPrefix("ANDROID") { return .android }
        if name.hasPrefix("TVHTML5") { return .tvHTML5 }
        if name == "WEB_REMIX" { return .webRemix }
        if !name.isEmpty { return .ios }
        _ = version
        return .ios
    }
}

/// Stream resuelto listo para AVPlayer, con la identidad de media que googlevideo exige.
struct ResolvedPlaybackStream {
    let url: URL
    let client: PlayerClient
    let json: [String: Any]
    let mimeHint: String?

    var assetOptions: [String: Any] { client.assetOptions }
}
