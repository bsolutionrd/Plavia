import Foundation

/// Clon de Android `AddonClient` + `SourceFormats.identify` (manifest / search / stream).
enum AddonClient {
    static let userAgent = "Plavia-iOS/\(AppVersionInfo.marketing)"
    static let tierLossless = "LOSSLESS"

    static func normalizeBase(_ raw: String) -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        let beforeQuery = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathPart = String(beforeQuery[0])
        if pathPart.lowercased().hasSuffix("/manifest.json") {
            url = String(pathPart.dropLast("/manifest.json".count))
            if beforeQuery.count > 1 { url += "?" + beforeQuery[1] }
        }
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    static func manifestURL(_ base: String) -> String {
        let b = normalizeBase(base)
        return b.hasSuffix("/manifest.json") ? b : b + "/manifest.json"
    }

    static func identify(_ rawUrl: String) async throws -> (manifest: AddonManifest, baseUrl: String) {
        let url = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard URL(string: url) != nil else {
            throw AddonClientError.message("That is not a web address BitChord can open")
        }
        if url.lowercased().hasPrefix("http://") {
            throw AddonClientError.message("BitChord requires an HTTPS addon address; plain HTTP is blocked by this build's network policy")
        }
        let base = normalizeBase(url)
        let isDocument = url.split(separator: "?").first?.lowercased().hasSuffix(".json") == true
        let attempts = isDocument ? [url, manifestURL(base)] : [manifestURL(url), url]

        var lastError: Error?
        var firstUnsupported: String?
        for attempt in attempts {
            do {
                let body = try await getString(attempt)
                let found = try detect(body: body, url: attempt)
                return found
            } catch let AddonClientError.message(msg) {
                firstUnsupported = firstUnsupported ?? msg
                lastError = AddonClientError.message(msg)
            } catch {
                lastError = error
            }
        }

        // Sin manifest: probar /search como Android.
        if (try? await probeSearch(base: base)) != nil {
            let synth = AddonManifest(
                id: base,
                name: URL(string: base)?.host ?? base,
                resources: ["search", "stream"]
            )
            return (synth, base)
        }
        if let firstUnsupported { throw AddonClientError.message(firstUnsupported) }
        throw lastError ?? AddonClientError.message("Nothing answered at that address")
    }

    private static func detect(body: String, url: String) throws -> (AddonManifest, String) {
        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AddonClientError.message("That address did not return JSON")
        }
        if root.keys.contains(where: { $0.hasPrefix("category:") }) {
            throw AddonClientError.message("That JSON lists module categories, which iOS does not load as JS modules")
        }
        let looksLikeManifest = root["resources"] is [Any]
            || (root["id"] != nil && (root["name"] != nil || root["version"] != nil))
        guard looksLikeManifest else {
            if let listKey = root.first(where: { $0.value is [Any] })?.key {
                throw AddonClientError.message("That JSON lists \"\(listKey)\", which is not a format BitChord reads")
            }
            let keys = root.keys.prefix(4).joined(separator: ", ")
            throw AddonClientError.message("Unrecognised JSON — it holds \(keys.isEmpty ? "nothing" : keys)")
        }
        let manifest: AddonManifest
        do {
            manifest = try JSONDecoder().decode(AddonManifest.self, from: data)
        } catch {
            throw AddonClientError.message("That looks like an addon manifest, but it could not be read")
        }
        if manifest.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AddonClientError.message("That URL answered, but not with an addon manifest")
        }
        if !manifest.resources.isEmpty && !manifest.isPlayable {
            let declared = manifest.resources.joined(separator: ", ")
            throw AddonClientError.message("This addon declares \(declared) — BitChord needs search")
        }
        return (manifest, normalizeBase(url))
    }

    static func manifest(baseUrl: String) async throws -> AddonManifest {
        let body = try await getString(manifestURL(baseUrl))
        let (manifest, _) = try detect(body: body, url: manifestURL(baseUrl))
        if manifest.id.isEmpty {
            throw AddonClientError.message("That URL answered, but not with an addon manifest")
        }
        if !manifest.isPlayable {
            let declared = manifest.resources.joined(separator: ", ")
            throw AddonClientError.message("This addon declares \(declared) — BitChord needs search")
        }
        return manifest
    }

    static func probeSearch(base: String) async throws -> Int {
        let url = try endpoint(base: base, segments: ["search"], params: ["q": "a"])
        let data = try await getData(url)
        let decoded = try JSONDecoder().decode(AddonSearchResponse.self, from: data)
        return decoded.tracks.count
    }

    static func search(
        baseUrl: String,
        query: String,
        tier: String,
        title: String = "",
        artist: String = "",
        pickedQuality: String? = nil
    ) async throws -> [AddonTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var params = await settingsParams(baseUrl: baseUrl, tier: tier, pickedQuality: pickedQuality)
        params["q"] = trimmed
        if !title.trimmingCharacters(in: .whitespaces).isEmpty { params["title"] = title.trimmingCharacters(in: .whitespaces) }
        if !artist.trimmingCharacters(in: .whitespaces).isEmpty { params["artist"] = artist.trimmingCharacters(in: .whitespaces) }
        let url = try endpoint(base: baseUrl, segments: ["search"], params: params)
        let data = try await getData(url)
        return try JSONDecoder().decode(AddonSearchResponse.self, from: data).tracks
    }

    static func stream(
        baseUrl: String,
        trackId: String,
        tier: String,
        pickedQuality: String? = nil
    ) async throws -> AddonStream {
        let params = await settingsParams(baseUrl: baseUrl, tier: tier, pickedQuality: pickedQuality)
        let url = try endpoint(base: baseUrl, segments: ["stream", trackId], params: params)
        let data = try await getData(url)
        return try JSONDecoder().decode(AddonStream.self, from: data)
    }

    private static func settingsParams(baseUrl: String, tier: String, pickedQuality: String?) async -> [String: String] {
        var params: [String: String] = [:]
        let manifest = try? await manifest(baseUrl: baseUrl)
        if let options = manifest?.qualityOptions, !options.isEmpty {
            let chosen = pickedQuality.flatMap { pick in options.first { $0.value == pick }?.value }
                ?? options.first?.value
            params["quality"] = chosen ?? tier
        } else if !tier.isEmpty {
            params["quality"] = tier
        }
        return params
    }

    private static func endpoint(base: String, segments: [String], params: [String: String]) throws -> String {
        guard var comps = URLComponents(string: normalizeBase(base)) else {
            throw AddonClientError.message("That is not a usable address")
        }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        for seg in segments {
            let encoded = seg.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seg
            path += "/" + encoded
        }
        comps.path = path
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url?.absoluteString else {
            throw AddonClientError.message("That is not a usable address")
        }
        return url
    }

    private static func getString(_ url: String) async throws -> String {
        let data = try await getData(url)
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw AddonClientError.message("Empty response")
        }
        return text
    }

    private static func getData(_ urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw AddonClientError.message("That is not a usable address")
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            if status == 404 { throw AddonClientError.message("No manifest at that URL") }
            throw AddonClientError.message("HTTP \(status)")
        }
        return data
    }
}
