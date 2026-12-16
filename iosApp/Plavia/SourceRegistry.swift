import Foundation
import Combine

/// Clon de Android `SourceRegistry`: lista en UserDefaults clave `sources`.
@MainActor
final class SourceRegistry: ObservableObject {
    static let shared = SourceRegistry()

    @Published private(set) var configs: [SourceConfig] = []

    private let defaults = UserDefaults.standard
    private let keySources = "sources"
    /// Una sola vez: quita el demo de Navidrome que se inyectó en pruebas / installs antiguas.
    private let keyRemovedNavidromeDemo = "sources_removed_navidrome_demo_v1"
    static let trackPrefix = "src:"
    static let trackSeparator = "|"

    private init() {
        load()
    }

    func load() {
        var stored = decodeStored(defaults.string(forKey: keySources))
        if !defaults.bool(forKey: keyRemovedNavidromeDemo) {
            stored = Self.withoutNavidromeDemo(stored)
            defaults.set(true, forKey: keyRemovedNavidromeDemo)
        }
        let next = Self.sourcesForInit(stored: stored)
        configs = next
        persist(next)
    }

    /// Instalación nueva: solo YouTube. Sin complementos de fábrica.
    /// Una entrada guardada con el tipo retirado no decodifica y se descarta aquí, sin mover el resto.
    static func sourcesForInit(stored: [SourceConfig]) -> [SourceConfig] {
        let builtIns: [SourceKind] = [.youtube]
        var seeded = stored
        for kind in builtIns where !seeded.contains(where: { $0.kind == kind }) {
            seeded.append(SourceConfig(kind: kind))
        }
        return seeded
            .filter { $0.kind != .module }
            .map { config in
                if config.kind == .youtube && !config.enabled {
                    return SourceConfig(
                        id: config.id, kind: config.kind, label: config.label, baseUrl: config.baseUrl,
                        enabled: true, allowDownloads: config.allowDownloads,
                        checkValidLossless: config.checkValidLossless,
                        qualityOptions: config.qualityOptions, pickedQuality: config.pickedQuality,
                        bitchordAuth: config.bitchordAuth
                    )
                }
                return config
            }
    }

    /// Quita solo el complemento de demo.navidrome.org; deja el resto intacto.
    static func withoutNavidromeDemo(_ stored: [SourceConfig]) -> [SourceConfig] {
        stored.filter { config in
            guard config.kind == .addon else { return true }
            let haystack = "\(config.baseUrl) \(config.label)".lowercased()
            return !haystack.contains("demo.navidrome.org")
        }
    }

    func config(_ id: String) -> SourceConfig? { configs.first { $0.id == id } }

    func setEnabled(id: String, enabled: Bool) {
        guard let idx = configs.firstIndex(where: { $0.id == id }) else { return }
        if configs[idx].kind == .youtube { return }
        configs[idx].enabled = enabled
        persist(configs)
    }

    func update(_ config: SourceConfig) {
        if let idx = configs.firstIndex(where: { $0.id == config.id }) {
            configs[idx] = config
        } else {
            // Nuevos addons al principio, como Android.
            configs.insert(config, at: 0)
        }
        persist(configs)
    }

    func remove(id: String) {
        configs.removeAll { $0.id == id && $0.kind.isUserAdded }
        persist(configs)
    }

    func reorderAddons(orderedIds: [String]) {
        let addons = configs.filter(\.kind.isUserAdded)
        guard addons.count >= 2 else { return }
        let byId = Dictionary(uniqueKeysWithValues: addons.map { ($0.id, $0) })
        let moved = orderedIds.compactMap { byId[$0] }
        let missed = addons.filter { a in !moved.contains(where: { $0.id == a.id }) }
        let reordered = moved + missed
        if reordered.map(\.id) == addons.map(\.id) { return }
        configs = reordered + configs.filter { !$0.kind.isUserAdded }
        persist(configs)
    }

    func updatePolicy(
        id: String,
        allowDownloads: Bool,
        checkValidLossless: Bool,
        qualityOptions: [AddonQualityOption],
        bitchordAuth: Bool?
    ) {
        guard let idx = configs.firstIndex(where: { $0.id == id }) else { return }
        var c = configs[idx]
        c.allowDownloads = allowDownloads
        c.checkValidLossless = checkValidLossless
        c.qualityOptions = qualityOptions
        c.bitchordAuth = bitchordAuth
        configs[idx] = c
        persist(configs)
    }

    /// Fuentes activas en orden (addons en orden de lista, luego YouTube).
    func activeConfigs() -> [SourceConfig] {
        enabledConfigs()
            .sorted { a, b in
                if a.kind.rank != b.kind.rank { return a.kind.rank < b.kind.rank }
                return false
            }
    }

    /// Como Android `activeForPlayback` con techo LOSSLESS (Ajustes muestra Sin pérdida).
    func activeForPlayback() -> [SourceConfig] {
        activeConfigs().filter { Self.permitsLossless($0.kind) }
    }

    private func enabledConfigs() -> [SourceConfig] {
        configs.filter { $0.enabled && $0.isComplete }
    }

    /// Android `AudioQuality.LOSSLESS.permits` → todo; HIGH → no lossless kinds; etc.
    static func permitsLossless(_ kind: SourceKind) -> Bool { true }

    static func permitsHigh(_ kind: SourceKind) -> Bool { !kind.canServeLossless }

    func identifyAndBuild(url: String, existing: SourceConfig? = nil) async throws -> SourceConfig {
        let (manifest, base) = try await AddonClient.identify(url)
        var config = existing ?? SourceConfig(kind: .addon)
        config.kind = .addon
        config.baseUrl = base
        config.label = manifest.displayName
        config.allowDownloads = manifest.downloadsAllowed
        config.checkValidLossless = manifest.requiresLosslessOutput
        config.qualityOptions = manifest.qualityOptions
        config.bitchordAuth = manifest.requiresBitChordAuth
        if let pick = existing?.pickedQuality, manifest.qualityOptions.contains(where: { $0.value == pick }) {
            config.pickedQuality = pick
        } else {
            config.pickedQuality = nil
        }
        return config
    }

    func duplicateOf(url: String, exceptId: String? = nil) -> SourceConfig? {
        let wanted = Self.canonicalURL(url)
        guard !wanted.isEmpty else { return nil }
        return configs.first { $0.id != exceptId && Self.canonicalURL($0.baseUrl) == wanted }
    }

    static func canonicalURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed), let host = url.host?.lowercased() else { return trimmed }
        let scheme = (url.scheme ?? "https").lowercased()
        var path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.lowercased().hasSuffix("manifest.json") {
            path = String(path.dropLast("manifest.json".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        let port: String
        if let p = url.port, !((scheme == "https" && p == 443) || (scheme == "http" && p == 80)) {
            port = ":\(p)"
        } else { port = "" }
        let query = url.query.map { "?\($0)" } ?? ""
        let pathPart = path.isEmpty ? "" : "/\(path)"
        return "\(scheme)://\(host)\(port)\(pathPart)\(query)"
    }

    static func trackKey(configId: String, trackId: String) -> String {
        "\(trackPrefix)\(configId)\(trackSeparator)\(trackId)"
    }

    static func parseTrackKey(_ key: String) -> (configId: String, trackId: String)? {
        guard key.hasPrefix(trackPrefix) else { return nil }
        let rest = String(key.dropFirst(trackPrefix.count))
        guard let sep = rest.firstIndex(of: Character(trackSeparator)) else { return nil }
        let configId = String(rest[..<sep])
        let trackId = String(rest[rest.index(after: sep)...])
        guard !configId.isEmpty, !trackId.isEmpty else { return nil }
        return (configId, trackId)
    }

    private func persist(_ list: [SourceConfig]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(list), let text = String(data: data, encoding: .utf8) {
            defaults.set(text, forKey: keySources)
        }
        objectWillChange.send()
    }

    /// Android `RETIRED_KIND = "JIOSAAVN"`: una entrada guardada con ese kind se descarta
    /// sin tumbar el resto de la lista.
    private static let retiredKind = "JIOSAAVN"

    private func decodeStored(_ raw: String?) -> [SourceConfig] {
        guard let raw, let data = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return arr.compactMap { item in
            guard let obj = item as? [String: Any] else { return nil }
            if let kind = obj["kind"] as? String, kind.caseInsensitiveCompare(Self.retiredKind) == .orderedSame {
                return nil
            }
            guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
            return try? JSONDecoder().decode(SourceConfig.self, from: data)
        }
    }
}
