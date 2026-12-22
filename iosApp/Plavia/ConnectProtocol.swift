import Foundation

/// Wire de Plavia Connect (clon de Android `ConnectProtocol.kt`).
/// El teléfono escucha WebSocket en [path] puerto [defaultPort]; el PC marca.
/// mDNS: servicio renombrado a Plavia (`_plavia._tcp`); mensajes iguales al protocolo Android.
enum ConnectProtocol {
    static let version = 1
    /// Antes `_bitchord._tcp` en Android; en Plavia el tipo Bonjour es `_plavia._tcp`.
    static let serviceType = "_plavia._tcp."
    static let defaultPort: NWPortLiteral = 47231
    static let path = "/connect"
    static let queueAhead = 150
    static let queueBehind = 20
    static let appName = "Plavia"
}

typealias NWPortLiteral = UInt16

struct ConnectTrack: Codable, Equatable {
    var id: String
    var title: String
    var artist: String = ""
    var artistId: String? = nil
    var album: String? = nil
    var albumId: String? = nil
    var durationMs: Int64? = nil
    var thumbnail: String? = nil
    var explicit: Bool = false
    var video: Bool = false
}

/// Mensajes de texto del handshake (discriminator `t` como Android kotlinx).
enum ConnectTextMessage: Codable {
    case hello(Hello)
    case pair(PairOffer)
    case ready(Ready)
    case error(ConnectErrorMsg)
    case ping(Ping)
    case pong(Pong)

    struct Hello: Codable {
        var t: String = "hello"
        var v: Int = ConnectProtocol.version
        var id: String
        var name: String
        var platform: String
        var form: String
        var app: String = ConnectProtocol.appName
        var nonce: String
        var known: Bool? = nil
    }

    struct PairOffer: Codable {
        var t: String = "pair"
        var pub: String
    }

    struct Ready: Codable {
        var t: String = "ready"
        var name: String? = nil
    }

    struct ConnectErrorMsg: Codable {
        var t: String = "error"
        var code: String
        var message: String? = nil
    }

    struct Ping: Codable {
        var t: String = "ping"
        var at: Int64
    }

    struct Pong: Codable {
        var t: String = "pong"
        var at: Int64
    }

    private enum CodingKeys: String, CodingKey { case t }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let t = try c.decode(String.self, forKey: .t)
        switch t {
        case "hello": self = .hello(try Hello(from: decoder))
        case "pair": self = .pair(try PairOffer(from: decoder))
        case "ready": self = .ready(try Ready(from: decoder))
        case "error": self = .error(try ConnectErrorMsg(from: decoder))
        case "ping": self = .ping(try Ping(from: decoder))
        case "pong": self = .pong(try Pong(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: .t, in: c, debugDescription: "unknown t=\(t)")
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .hello(let m): try m.encode(to: encoder)
        case .pair(let m): try m.encode(to: encoder)
        case .ready(let m): try m.encode(to: encoder)
        case .error(let m): try m.encode(to: encoder)
        case .ping(let m): try m.encode(to: encoder)
        case .pong(let m): try m.encode(to: encoder)
        }
    }

    func jsonData() throws -> Data {
        try JSONEncoder().encode(self)
    }

    static func parse(_ text: String) -> ConnectTextMessage? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ConnectTextMessage.self, from: data)
    }
}
