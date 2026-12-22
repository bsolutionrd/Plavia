import Foundation
import Combine

/// Servidor de Escuchar juntos: solo el que configura el usuario.
/// Nunca se hardcodea la URL de BitChord (clon Android `customServerUrl` + validación).
@MainActor
final class ListenTogetherStore: ObservableObject {
    static let shared = ListenTogetherStore()

    enum ServerURLError: Equatable {
        case whitespace
        case invalidScheme
        case invalidHost
        case invalidPort
        case hasPath
        case hasQuery
        case hasFragment
        case malformed

        var message: String {
            switch self {
            case .whitespace: return "Quita espacios del principio o del final."
            case .invalidScheme: return "Usa http:// o https://."
            case .invalidHost: return "El host no es válido."
            case .invalidPort: return "El puerto no es válido."
            case .hasPath: return "No incluyas ruta (solo origen: https://host)."
            case .hasQuery: return "No incluyas query (?…)."
            case .hasFragment: return "No incluyas fragmento (#…)."
            case .malformed: return "URL de servidor no válida."
            }
        }
    }

    enum Validation {
        case empty
        case ok(String)
        case invalid(ServerURLError)
    }

    @Published private(set) var customServerURL: String
    @Published var draftServerURL: String
    @Published private(set) var validationMessage: String?

    private let key = "plavia.listenTogether.customServer"

    private init() {
        // Default vacío — igual que Android cuando no hay servidor de build.
        let stored = UserDefaults.standard.string(forKey: key) ?? ""
        customServerURL = stored
        draftServerURL = stored
    }

    /// Base efectiva para unirse / invitar: solo custom; nunca un host BitChord embebido.
    var effectiveServerBase: String? {
        let trimmed = customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func saveDraft() -> Bool {
        let result = Self.parseAndNormalize(draftServerURL)
        switch result {
        case .empty:
            customServerURL = ""
            draftServerURL = ""
            validationMessage = nil
            UserDefaults.standard.set("", forKey: key)
            return true
        case .ok(let normalized):
            customServerURL = normalized
            draftServerURL = normalized
            validationMessage = nil
            UserDefaults.standard.set(normalized, forKey: key)
            return true
        case .invalid(let err):
            validationMessage = err.message
            return false
        }
    }

    func clearServer() {
        customServerURL = ""
        draftServerURL = ""
        validationMessage = nil
        UserDefaults.standard.set("", forKey: key)
    }

    /// Clon de Android `parseAndNormalizeServerUrl`.
    static func parseAndNormalize(_ raw: String) -> Validation {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if trimmed != raw.trimmingCharacters(in: .newlines) &&
            raw.hasPrefix(" ") || raw.hasSuffix(" ") {
            // Espacios internos extremos ya se recortan; si había solo whitespace → empty.
        }
        if trimmed.contains(where: { $0.isWhitespace }) && trimmed.contains("://") == false {
            // Permitimos host sin esquema; espacios en medio = error.
            if trimmed.split(whereSeparator: { $0.isWhitespace }).count > 1 {
                return .invalid(.whitespace)
            }
        }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased() else {
            return .invalid(.malformed)
        }
        guard scheme == "http" || scheme == "https" else {
            return .invalid(.invalidScheme)
        }
        guard let host = url.host, !host.isEmpty else {
            return .invalid(.invalidHost)
        }
        if let port = url.port, !(1...65535).contains(port) {
            return .invalid(.invalidPort)
        }
        let path = url.path
        if !path.isEmpty && path != "/" {
            return .invalid(.hasPath)
        }
        if url.query != nil { return .invalid(.hasQuery) }
        if url.fragment != nil { return .invalid(.hasFragment) }

        var normalized = "\(scheme)://\(host)"
        if let port = url.port {
            let defaultPort = scheme == "https" ? 443 : 80
            if port != defaultPort {
                normalized += ":\(port)"
            }
        }
        return .ok(normalized)
    }
}
