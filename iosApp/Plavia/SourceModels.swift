import Foundation

/// Clon de Android `SourceKind` / `SourceConfig` / formas del protocolo addon.

enum SourceKind: String, Codable, CaseIterable {
    case addon = "ADDON"
    case customModule = "CUSTOM_MODULE"
    case module = "MODULE"
    case youtube = "YOUTUBE"

    var label: String {
        switch self {
        case .addon: return "Addon"
        case .customModule: return "Custom module"
        case .module: return "Module source"
        case .youtube: return "YouTube Music"
        }
    }

    var qualityLabels: [String] {
        switch self {
        case .addon, .customModule, .module: return ["FLAC", "Lossless", "Hi-Res"]
        case .youtube: return ["Lossy", "Full catalogue", "Radio"]
        }
    }

    var needsServer: Bool {
        switch self {
        case .addon, .customModule, .module: return true
        case .youtube: return false
        }
    }

    var canServeLossless: Bool {
        switch self {
        case .addon, .customModule, .module: return true
        case .youtube: return false
        }
    }

    /// Android `SourceKind.rank` — addons = 0 (orden de lista), YouTube = 3.
    var rank: Int {
        switch self {
        case .addon, .customModule: return 0
        case .module: return 1
        case .youtube: return 3
        }
    }

    var isUserAdded: Bool { rank == 0 }
}

struct AddonQualityOption: Codable, Equatable, Hashable {
    var value: String
    var label: String
}

struct SourceConfig: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var kind: SourceKind
    var label: String
    var baseUrl: String
    var enabled: Bool
    var allowDownloads: Bool
    var checkValidLossless: Bool
    var qualityOptions: [AddonQualityOption]
    var pickedQuality: String?
    var bitchordAuth: Bool?

    init(
        id: String = UUID().uuidString,
        kind: SourceKind,
        label: String = "",
        baseUrl: String = "",
        enabled: Bool? = nil,
        allowDownloads: Bool = true,
        checkValidLossless: Bool = false,
        qualityOptions: [AddonQualityOption] = [],
        pickedQuality: String? = nil,
        bitchordAuth: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.baseUrl = baseUrl
        self.enabled = enabled ?? true
        self.allowDownloads = allowDownloads
        self.checkValidLossless = checkValidLossless
        self.qualityOptions = qualityOptions
        self.pickedQuality = pickedQuality
        self.bitchordAuth = bitchordAuth
    }

    var displayName: String {
        if !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return label }
        if let host = URL(string: baseUrl)?.host, !host.isEmpty { return host }
        return kind.label
    }

    var isComplete: Bool { !kind.needsServer || !baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var hostLine: String {
        let host = URL(string: baseUrl)?.host ?? ""
        if label.isEmpty { return host }
        if host.isEmpty { return label }
        if label.localizedCaseInsensitiveContains(host) { return label }
        return "\(label) · \(host)"
    }
}

struct AddonManifest: Codable, Equatable {
    var id: String = ""
    var name: String = ""
    var version: String = ""
    var resources: [String] = []
    var allowDownloads: Bool?
    var checkValidLossless: Bool?
    var bitchordAuth: Bool?
    var settings: [AddonSetting] = []

    var displayName: String { name.isEmpty ? id : name }
    var downloadsAllowed: Bool { allowDownloads ?? true }
    var requiresLosslessOutput: Bool { checkValidLossless ?? false }
    var requiresBitChordAuth: Bool { bitchordAuth ?? false }

    var isPlayable: Bool {
        resources.isEmpty || resources.contains { $0.caseInsensitiveCompare("search") == .orderedSame }
    }

    var qualityOptions: [AddonQualityOption] {
        guard let setting = settings.first(where: { $0.key == "quality" }) else { return [] }
        let opts = setting.options.compactMap { opt -> AddonQualityOption? in
            guard let value = opt.stringValue, !value.isEmpty else { return nil }
            return AddonQualityOption(value: value, label: opt.labelText ?? value)
        }
        let unique = opts.reduce(into: [AddonQualityOption]()) { acc, opt in
            if !acc.contains(where: { $0.value == opt.value }) { acc.append(opt) }
        }
        return unique.count > 1 ? unique : []
    }

    enum CodingKeys: String, CodingKey {
        case id, name, version, resources, allowDownloads, checkValidLossless, bitchordAuth, settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        resources = try c.decodeIfPresent([String].self, forKey: .resources) ?? []
        settings = try c.decodeIfPresent([AddonSetting].self, forKey: .settings) ?? []
        allowDownloads = Self.decodeFlag(c, key: .allowDownloads)
        checkValidLossless = Self.decodeFlag(c, key: .checkValidLossless)
        bitchordAuth = Self.decodeFlag(c, key: .bitchordAuth)
    }

    init(id: String = "", name: String = "", version: String = "", resources: [String] = []) {
        self.id = id
        self.name = name
        self.version = version
        self.resources = resources
    }

    private static func decodeFlag(_ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Bool? {
        if let b = try? c.decodeIfPresent(Bool.self, forKey: key) { return b }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i != 0 }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return ["1", "true", "yes"].contains(s.lowercased())
        }
        return nil
    }
}

struct AddonSetting: Codable, Equatable {
    var key: String = ""
    var `default`: String?
    var options: [AddonSettingOption] = []
    var defaultValue: String? { `default` }
}

struct AddonSettingOption: Codable, Equatable {
    var value: FlexibleJSONValue?
    var label: FlexibleJSONValue?
    var stringValue: String? { value?.string }
    var labelText: String? { label?.string }
}

enum FlexibleJSONValue: Codable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)

    var string: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let i = try? c.decode(Int.self) { self = .int(i); return }
        if let d = try? c.decode(Double.self) { self = .double(d); return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .bool(let b): try c.encode(b)
        }
    }
}

struct AddonTrack: Codable, Equatable {
    var id: String = ""
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var duration: Double?
    var artworkURL: String?
    var format: String = ""
    var audioQuality: String = ""
    var streamURL: String?

    var durationSec: Int? { duration.map { Int($0.rounded()) } }
    var artwork: String? { artworkURL }
}

struct AddonSearchResponse: Codable {
    var tracks: [AddonTrack] = []
}

struct AddonStream: Codable {
    var url: String = ""
    var format: String?
    var quality: String?
    var codec: String?
    var mimeType: String?
    var sampleRate: Double?
    var bitDepth: Double?
    var bitrate: Double?
    var error: String?
    var encrypted: FlexibleJSONValue?

    enum CodingKeys: String, CodingKey {
        case url, format, quality, codec, mimeType, sampleRate, bitDepth, bitrate, error, encrypted
        case streamQuality, audioQuality, fileCodec
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        format = try c.decodeIfPresent(String.self, forKey: .format)
        quality = try c.decodeIfPresent(String.self, forKey: .quality)
            ?? c.decodeIfPresent(String.self, forKey: .streamQuality)
            ?? c.decodeIfPresent(String.self, forKey: .audioQuality)
        codec = try c.decodeIfPresent(String.self, forKey: .codec)
            ?? c.decodeIfPresent(String.self, forKey: .fileCodec)
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        sampleRate = Self.decodeNumber(c, .sampleRate)
        bitDepth = Self.decodeNumber(c, .bitDepth)
        bitrate = Self.decodeNumber(c, .bitrate)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        encrypted = try c.decodeIfPresent(FlexibleJSONValue.self, forKey: .encrypted)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encodeIfPresent(format, forKey: .format)
        try c.encodeIfPresent(quality, forKey: .quality)
        try c.encodeIfPresent(codec, forKey: .codec)
        try c.encodeIfPresent(mimeType, forKey: .mimeType)
        try c.encodeIfPresent(sampleRate, forKey: .sampleRate)
        try c.encodeIfPresent(bitDepth, forKey: .bitDepth)
        try c.encodeIfPresent(bitrate, forKey: .bitrate)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(encrypted, forKey: .encrypted)
    }

    private static func decodeNumber(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return d }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(i) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key), let d = Double(s) { return d }
        return nil
    }

    var isEncrypted: Bool {
        guard let encrypted else { return false }
        switch encrypted {
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .string(let s): return ["1", "true", "yes"].contains(s.lowercased())
        case .double(let d): return d != 0
        }
    }
}

enum StreamRequest {
    case lossless
    case best
    case capped(Int)

    /// Android AddonClient tiers.
    var tier: String {
        switch self {
        case .lossless: return "LOSSLESS"
        case .best: return "HIGH"
        case .capped(let kbps) where kbps <= 128: return "LOW"
        case .capped: return "HIGH"
        }
    }
}

struct SourceStream {
    var url: String
    var format: String?
    var durationSec: Int?
    var sourceConfigId: String?
}

enum AddonClientError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}
