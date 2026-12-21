import Foundation
import AVFoundation
import CoreMedia

/// Clon de Android `PlayingQuality.kt` + `playingQuality()` sobre claim + medida.
struct PlayingQuality: Equatable {
    var codec: String?
    var sampleRateHz: Int?
    var bitDepth: Int?
    var bitrateKbps: Int?
    var channels: Int?
    var tier: QualityTier
    var sourceName: String?

    enum QualityTier: Equatable {
        case lossless, hiRes, lossy
    }

    /// "44.1 kHz", "96 kHz", "48.0 kHz".
    func rateLabel() -> String? {
        guard let hz = sampleRateHz, hz > 0 else { return nil }
        let khz = Double(hz) / 1000.0
        if khz < 0.05 { return nil }
        let number: String
        if tier == .lossy {
            number = String(format: "%.1f", khz)
        } else {
            let raw = String(format: "%.1f", khz)
            number = raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw
        }
        if number == "0" || number == "0.0" { return nil }
        return "\(number) kHz"
    }

    func line(words: QualityWords, bitLabel: String? = nil, channelLabel: String? = nil) -> String {
        var parts: [String] = []
        if let c = codec?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { parts.append(c) }
        if let r = rateLabel() { parts.append(r) }
        if tier == .lossy {
            if let kbps = bitrateKbps, kbps > 0 { parts.append("\(kbps) kbps") }
            if let ch = channelLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !ch.isEmpty {
                parts.append(ch)
            }
        } else {
            if let b = bitLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty {
                parts.append(b)
            }
            parts.append(tier == .hiRes ? words.hiRes : words.lossless)
        }
        return parts.joined(separator: " · ")
    }
}

struct QualityWords {
    var lossless: String
    var hiRes: String
    var mono: String
    var stereo: String
    var surround51: String
    var multichannel: String

    static let spanish = QualityWords(
        lossless: "Lossless",
        hiRes: "Hi-Res",
        mono: "Mono",
        stereo: "Estéreo",
        surround51: "5.1",
        multichannel: "Multicanal"
    )

    func channels(_ count: Int) -> String {
        switch count {
        case 1: return mono
        case 2: return stereo
        case 6: return surround51
        default: return multichannel
        }
    }
}

/// Claim del `/stream` del complemento (Android `StreamFormat` / `AddonStream`).
struct StreamClaimedFormat: Equatable {
    var codec: String?
    var mimeType: String?
    var sampleRateHz: Int?
    var bitDepth: Int?
    var kbps: Int?
    var kbpsInferred: Bool = false
    var channels: Int?

    var isLossless: Bool {
        if let mime = mimeType?.lowercased(), PlayingQuality.isLosslessMime(mime) { return true }
        if let c = codec?.lowercased() {
            return ["flac", "alac", "wav", "pcm", "aiff"].contains(where: { c.contains($0) })
        }
        return false
    }
}

enum PlayingQualityBuilder {
    static func build(
        claimed: StreamClaimedFormat?,
        measuredMime: String?,
        measuredRateHz: Int?,
        measuredBitDepth: Int?,
        measuredBitrateKbps: Int?,
        measuredChannels: Int?,
        sourceName: String?
    ) -> PlayingQuality? {
        let mime = (claimed?.mimeType ?? measuredMime)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mime, !mime.isEmpty else {
            // Still allow claim-only FLAC without mime when codec says flac.
            if let claim = claimed, claim.isLossless {
                return fromLossless(claim: claim, measuredRateHz: measuredRateHz, measuredBitDepth: measuredBitDepth,
                                    measuredBitrateKbps: measuredBitrateKbps, measuredChannels: measuredChannels,
                                    sourceName: sourceName, mimeFallback: "audio/flac")
            }
            return nil
        }
        let lossless = PlayingQuality.isLosslessMime(mime) || (claimed?.isLossless == true)
        if lossless {
            return fromLossless(
                claim: claimed?.isLossless == true ? claimed : nil,
                measuredRateHz: measuredRateHz,
                measuredBitDepth: measuredBitDepth,
                measuredBitrateKbps: measuredBitrateKbps,
                measuredChannels: measuredChannels,
                sourceName: sourceName,
                mimeFallback: mime
            )
        }
        let codec = PlayingQuality.codecName(claimed?.codec) ?? PlayingQuality.codecLabel(mime: mime)
        let rate = positive(measuredRateHz) ?? positive(claimed?.sampleRateHz)
        let bitrate = positive(measuredBitrateKbps) ?? positive(claimed?.kbps)
        let count = positive(measuredChannels) ?? positive(claimed?.channels)
        if codec == nil && rate == nil && bitrate == nil && count == nil { return nil }
        return PlayingQuality(
            codec: codec,
            sampleRateHz: rate,
            bitDepth: nil,
            bitrateKbps: bitrate,
            channels: count,
            tier: .lossy,
            sourceName: cleanSource(sourceName)
        )
    }

    private static func fromLossless(
        claim: StreamClaimedFormat?,
        measuredRateHz: Int?,
        measuredBitDepth: Int?,
        measuredBitrateKbps: Int?,
        measuredChannels: Int?,
        sourceName: String?,
        mimeFallback: String
    ) -> PlayingQuality {
        let codec = PlayingQuality.codecName(claim?.codec)
            ?? PlayingQuality.codecLabel(mime: claim?.mimeType ?? mimeFallback)
            ?? "FLAC"
        let rate = positive(claim?.sampleRateHz) ?? positive(measuredRateHz)
        let depth = positive(claim?.bitDepth) ?? positive(measuredBitDepth)
        let bitrate: Int? = {
            if let claim, !claim.kbpsInferred { return positive(claim.kbps) }
            return nil
        }()
        let tier: PlayingQuality.QualityTier = {
            if (rate != nil && rate! > 48_000) || (depth != nil && depth! >= 24) { return .hiRes }
            return .lossless
        }()
        return PlayingQuality(
            codec: codec,
            sampleRateHz: rate,
            bitDepth: depth,
            bitrateKbps: bitrate,
            channels: positive(measuredChannels) ?? positive(claim?.channels),
            tier: tier,
            sourceName: cleanSource(sourceName)
        )
    }

    private static func positive(_ v: Int?) -> Int? { v.flatMap { $0 > 0 ? $0 : nil } }
    private static func cleanSource(_ name: String?) -> String? {
        guard let n = name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty,
              n.caseInsensitiveCompare("Unknown") != .orderedSame else { return nil }
        return n
    }
}

extension PlayingQuality {
    static func isLosslessMime(_ mime: String) -> Bool {
        let m = mime.lowercased()
        return m.contains("flac") || m.contains("alac") || m.contains("wav") || m.contains("aiff")
            || m.contains("pcm") || m == "audio/x-flac"
    }

    static func codecLabel(mime: String?) -> String? {
        guard let mime else { return nil }
        return codecName(mime)
    }

    static func codecName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = raw.split(separator: "/").last?.split(separator: ";").first?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if key.isEmpty { return nil }
        switch key {
        case "flac": return "FLAC"
        case "alac": return "ALAC"
        case "opus": return "Opus"
        case "aac", "mp4a", "mp4a-latm": return "AAC"
        case "mp3", "mpeg": return "MP3"
        case "vorbis": return "Vorbis"
        case "wav", "raw", "pcm": return "PCM"
        case "eac3-joc", "ec3-joc": return "E-AC-3 JOC"
        case "eac3", "ec-3", "ec3": return "E-AC-3"
        default:
            if key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) {
                return key.uppercased()
            }
            return nil
        }
    }

    /// Mide codec/rate/bits/canales/bitrate desde el ítem listo de AVPlayer.
    static func measure(from item: AVPlayerItem) -> (
        mime: String?, rateHz: Int?, bitDepth: Int?, bitrateKbps: Int?, channels: Int?
    ) {
        var mime: String?
        var rateHz: Int?
        var bitDepth: Int?
        var channels: Int?
        // Prefer already-loaded player item tracks (readyToPlay); asset.tracks often vacío aún.
        let descs: [CMFormatDescription] = item.tracks.compactMap { pt -> [CMFormatDescription]? in
            guard pt.assetTrack?.mediaType == .audio else { return nil }
            return pt.assetTrack?.formatDescriptions as? [CMFormatDescription]
        }.flatMap { $0 }
        for fd in descs {
            let subtype = CMFormatDescriptionGetMediaSubType(fd)
            mime = mime ?? fourCC(subtype).flatMap { mimeForFourCC($0) }
            if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                if asbd.mSampleRate > 0 { rateHz = Int(asbd.mSampleRate.rounded()) }
                if asbd.mChannelsPerFrame > 0 { channels = Int(asbd.mChannelsPerFrame) }
                if asbd.mBitsPerChannel > 0 { bitDepth = Int(asbd.mBitsPerChannel) }
            }
        }
        if mime == nil || rateHz == nil {
            for track in item.asset.tracks(withMediaType: .audio) {
                for desc in track.formatDescriptions {
                    let fd = desc as! CMFormatDescription
                    let subtype = CMFormatDescriptionGetMediaSubType(fd)
                    mime = mime ?? fourCC(subtype).flatMap { mimeForFourCC($0) }
                    if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                        if asbd.mSampleRate > 0 { rateHz = rateHz ?? Int(asbd.mSampleRate.rounded()) }
                        if asbd.mChannelsPerFrame > 0 { channels = channels ?? Int(asbd.mChannelsPerFrame) }
                        if asbd.mBitsPerChannel > 0 { bitDepth = bitDepth ?? Int(asbd.mBitsPerChannel) }
                    }
                }
            }
        }
        var bitrateKbps: Int?
        if let last = item.accessLog()?.events.last {
            let observed = last.observedBitrate
            // Access log can spike during buffer fill; ignore absurd Opus/AAC spikes.
            if observed > 0 && observed < 512_000 {
                bitrateKbps = Int((observed / 1000.0).rounded())
            }
        }
        if bitrateKbps == nil {
            let est = item.tracks
                .filter { $0.assetTrack?.mediaType == .audio }
                .map(\.assetTrack?.estimatedDataRate)
                .compactMap { $0 }
                .filter { $0 > 0 && $0 < 512_000 }
                .max()
            if let est, est > 0 { bitrateKbps = Int((Double(est) / 1000.0).rounded()) }
        }
        return (mime, rateHz, bitDepth, bitrateKbps, channels)
    }

    /// Carga asíncrona de pistas cuando `measure` síncrono aún no ve formatDescriptions.
    static func measureAsync(from item: AVPlayerItem) async -> (
        mime: String?, rateHz: Int?, bitDepth: Int?, bitrateKbps: Int?, channels: Int?
    ) {
        var result = measure(from: item)
        if result.mime != nil && result.rateHz != nil { return result }
        guard let asset = item.asset as? AVURLAsset else { return result }
        do {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            for track in tracks {
                let descs = try await track.load(.formatDescriptions)
                for fd in descs {
                    let subtype = CMFormatDescriptionGetMediaSubType(fd)
                    result.mime = result.mime ?? fourCC(subtype).flatMap { mimeForFourCC($0) }
                    if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                        if asbd.mSampleRate > 0 {
                            result.rateHz = result.rateHz ?? Int(asbd.mSampleRate.rounded())
                        }
                        if asbd.mChannelsPerFrame > 0 {
                            result.channels = result.channels ?? Int(asbd.mChannelsPerFrame)
                        }
                        if asbd.mBitsPerChannel > 0 {
                            result.bitDepth = result.bitDepth ?? Int(asbd.mBitsPerChannel)
                        }
                    }
                    if result.bitDepth == nil {
                        // FLAC en CoreAudio a menudo reporta 0 bits; mirar extensión kAudioFormatProperty.
                        let bits = flacBitDepth(from: fd)
                        if let bits, bits > 0 { result.bitDepth = bits }
                    }
                }
                if result.bitrateKbps == nil {
                    let rate = try await track.load(.estimatedDataRate)
                    if rate > 0 && rate < 512_000 {
                        result.bitrateKbps = Int((Double(rate) / 1000.0).rounded())
                    }
                }
            }
        } catch {
            // keep sync result
        }
        if result.bitrateKbps == nil {
            if let last = item.accessLog()?.events.last {
                let observed = last.observedBitrate
                if observed > 0 && observed < 512_000 {
                    result.bitrateKbps = Int((observed / 1000.0).rounded())
                }
            }
        }
        return result
    }

    private static func flacBitDepth(from fd: CMFormatDescription) -> Int? {
        // Algunos FLAC exponen bits vía AudioChannelLayout / stream basic; si mBitsPerChannel
        // es 0, no inventamos: el claim del /stream debe cubrirlo (Android igual).
        _ = fd
        return nil
    }

    private static func fourCC(_ type: FourCharCode) -> String? {
        let chars: [CChar] = [
            CChar((type >> 24) & 0xff),
            CChar((type >> 16) & 0xff),
            CChar((type >> 8) & 0xff),
            CChar(type & 0xff),
            0
        ]
        return String(cString: chars).trimmingCharacters(in: .whitespaces)
    }

    private static func mimeForFourCC(_ fcc: String) -> String? {
        switch fcc.lowercased() {
        case "flac": return "audio/flac"
        case "opus": return "audio/opus"
        case "aac ", "aac": return "audio/mp4"
        case "lpcm": return "audio/wav"
        case "alac": return "audio/alac"
        case "mp3 ", "mp3", ".mp3": return "audio/mpeg"
        default: return "audio/\(fcc.trimmingCharacters(in: .whitespaces).lowercased())"
        }
    }
}

extension AddonStream {
    /// Android AddonModels.sampleRateHz / bits / kbps.
    var claimedFormat: StreamClaimedFormat {
        let rate: Int? = {
            if let sampleRate, sampleRate > 0 {
                return sampleRate >= 1000 ? Int(sampleRate.rounded()) : Int((sampleRate * 1000).rounded())
            }
            return nil
        }()
        let bits: Int? = {
            if let bitDepth, bitDepth > 0 { return Int(bitDepth.rounded()) }
            return nil
        }()
        let (kbps, inferred): (Int?, Bool) = {
            if let bitrate, bitrate > 0 {
                // Android: values > 10000 are bps.
                if bitrate > 10_000 { return (Int((bitrate / 1000).rounded()), false) }
                return (Int(bitrate.rounded()), false)
            }
            if let q = quality, let m = q.lowercased().range(of: #"(\d{2,4})\s*kbps"#, options: .regularExpression) {
                let digits = q[m].filter(\.isNumber)
                if let v = Int(digits) { return (v, true) }
            }
            return (nil, false)
        }()
        let codecRaw = codec ?? format
        let mime: String? = {
            if let mimeType, !mimeType.isEmpty { return mimeType }
            if let c = codecRaw?.lowercased() {
                if c.contains("flac") { return "audio/flac" }
                if c.contains("opus") { return "audio/opus" }
                if c.contains("aac") || c.contains("m4a") { return "audio/mp4" }
                if c.contains("mp3") { return "audio/mpeg" }
            }
            return nil
        }()
        return StreamClaimedFormat(
            codec: codecRaw,
            mimeType: mime,
            sampleRateHz: rate,
            bitDepth: bits,
            kbps: kbps,
            kbpsInferred: inferred,
            channels: nil
        )
    }
}
