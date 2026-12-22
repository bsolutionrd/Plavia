import Foundation

// Letras por palabra (karaoke), no la separación de voces.
// BetterLyrics devuelve TTML de Apple; LyricsPlus, JSON con sílabas;
// LRCLIB a veces trae LRC mejorado `<mm:ss.xx>palabra`.

enum EnhancedLrc {
    /// Quita sellos `<mm:ss.xx>` de un cuerpo (p. ej. dentro de `[bg:…]`).
    static func stripWordStamps(_ body: String) -> String {
        let ns = body as NSString
        let range = NSRange(location: 0, length: ns.length)
        return wordPattern.stringByReplacingMatches(in: body, range: range, withTemplate: "$4")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Vacío si el texto no tiene sellos de palabra.
    static func parse(_ lrc: String) -> [LyricLine] {
        // Primero cuelga `[bg:]` en el lead (Android BackgroundVocals.lrcRows).
        var bgPending: [String] = []
        var leadRows: [(time: Int, body: String, bgs: [String])] = []
        for line in lrc.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("[bg:"), trimmed.hasSuffix("]") {
                let inner = String(trimmed.dropFirst(4).dropLast())
                let body = stripWordStamps(inner)
                if !body.isEmpty {
                    if leadRows.isEmpty { bgPending.append(body) }
                    else { leadRows[leadRows.count - 1].bgs.append(body) }
                }
                continue
            }
            guard let match = firstMatch(linePattern, in: trimmed) else { continue }
            let time = stamp(match[1], match[2], match[3])
            var bgs = bgPending
            bgPending = []
            leadRows.append((time, match[4], bgs))
        }
        let rows = leadRows.sorted { $0.time < $1.time }
        guard rows.contains(where: { $0.body.contains("<") }) else { return [] }
        let wordRows = rows.map { row -> (time: Int, matches: [NSTextCheckingResult], body: String, bgs: [String]) in
            let ns = row.body as NSString
            let matches = wordPattern.matches(in: row.body, range: NSRange(location: 0, length: ns.length))
            return (row.time, matches, row.body, row.bgs)
        }
        guard wordRows.contains(where: { !$0.matches.isEmpty }) else { return [] }

        return wordRows.enumerated().compactMap { index, row in
            let ns = row.body as NSString
            if row.matches.isEmpty {
                let plain = decode(row.body.trimmingCharacters(in: .whitespaces))
                return plain.isEmpty ? nil : LyricLine(startMs: row.time, text: plain, backgroundVocals: row.bgs)
            }
            let lastStamp = stamp(ns, row.matches[row.matches.count - 1])
            let lineEnd = index + 1 < wordRows.count ? wordRows[index + 1].time : lastStamp + 800
            var runs: [(Int, Int, String)] = []
            for (i, match) in row.matches.enumerated() {
                let start = stamp(ns, match)
                let end = i + 1 < row.matches.count ? stamp(ns, row.matches[i + 1]) : lineEnd
                let raw = ns.substring(with: match.range(at: 4))
                runs.append((start, max(end, start + 1), decode(raw)))
            }
            let words = wordsFromRuns(runs)
            guard !words.isEmpty else { return nil }
            let text = words.map(\.text).joined(separator: " ")
            return LyricLine(
                startMs: min(row.time, words[0].startMs),
                text: text,
                words: words,
                backgroundVocals: row.bgs
            )
        }
    }

    private static let linePattern = try! NSRegularExpression(
        pattern: #"^\[(\d{1,3}):(\d{2})[.:](\d{2,3})\](.*)$"#
    )
    private static let wordPattern = try! NSRegularExpression(
        pattern: #"<(\d{1,3}):(\d{2})[.:](\d{2,3})>([^<]*)"#
    )

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> [String]? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (0..<match.numberOfRanges).map { ns.substring(with: match.range(at: $0)) }
    }

    private static func stamp(_ minutes: String, _ seconds: String, _ fraction: String) -> Int {
        let fractionMs = fraction.count >= 3 ? (Int(fraction) ?? 0) : (Int(fraction) ?? 0) * 10
        return (Int(minutes) ?? 0) * 60_000 + (Int(seconds) ?? 0) * 1_000 + fractionMs
    }

    private static func stamp(_ ns: NSString, _ match: NSTextCheckingResult) -> Int {
        stamp(
            ns.substring(with: match.range(at: 1)),
            ns.substring(with: match.range(at: 2)),
            ns.substring(with: match.range(at: 3))
        )
    }

    static func decode(_ text: String) -> String {
        var value = text
        let named = [
            "&amp;": "&", "&quot;": "\"", "&#39;": "'", "&apos;": "'",
            "&lt;": "<", "&gt;": ">", "&#x27;": "'", "&#x27": "'"
        ]
        for (entity, char) in named where value.contains(entity) {
            value = value.replacingOccurrences(of: entity, with: char)
        }
        return value
    }
}

enum TtmlClock {
    static func ms(_ raw: String?) -> Int? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasSuffix("ms"), let number = Double(value.dropLast(2)) {
            return Int(number.rounded())
        }
        if value.hasSuffix("s") { value.removeLast() }
        let parts = value.split(separator: ":").map(String.init)
        let seconds: Double?
        switch parts.count {
        case 1:
            seconds = Double(parts[0])
        case 2:
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            seconds = m * 60 + s
        case 3:
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            seconds = h * 3600 + m * 60 + s
        default:
            seconds = nil
        }
        guard let seconds else { return nil }
        return Int((seconds * 1000).rounded())
    }
}

/// TTML de Apple: un `<p>` por línea y un `<span>` por sílaba.
/// El espacio, no el borde del span, separa palabras.
enum TtmlLyrics {
    static func parse(_ xml: String) -> [LyricLine] {
        let parser = XMLParser(data: Data(xml.utf8))
        let delegate = Delegate()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return [] }
        return delegate.lines
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        struct Piece {
            var text: String
            var start: Int?
            var end: Int?
        }
        struct Frame {
            var begin: Int?
            var end: Int?
            var text = ""
            var childSpans = 0
            var backing: Bool
        }

        var lines: [LyricLine] = []
        private var roleStack: [String] = []
        private var inParagraph = false
        private var paragraphBegin: Int?
        private var lead: [Piece] = []
        private var backing: [Piece] = []
        private var loose = ""
        private var spans: [Frame] = []

        private var skipping: Bool {
            roleStack.contains { $0 == "x-translation" || $0 == "x-roman" }
        }

        func parser(
            _ parser: XMLParser,
            didStartElement name: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            let role = attributes["role"] ?? attributes["ttm:role"] ?? ""
            roleStack.append(role)
            guard !skipping else { return }
            if name == "p" || name.hasSuffix(":p") {
                inParagraph = true
                paragraphBegin = TtmlClock.ms(attributes["begin"])
                lead = []
                backing = []
                loose = ""
                spans = []
            } else if name == "span" || name.hasSuffix(":span") {
                flushLoose()
                if !spans.isEmpty { spans[spans.count - 1].childSpans += 1 }
                spans.append(Frame(
                    begin: TtmlClock.ms(attributes["begin"]),
                    end: TtmlClock.ms(attributes["end"]),
                    backing: roleStack.contains { $0 == "x-bg" }
                ))
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !skipping else { return }
            if spans.isEmpty {
                if inParagraph { loose += string }
            } else {
                spans[spans.count - 1].text += string
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement name: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            let local = name
            if !skipping, local == "span" || local.hasSuffix(":span"), !spans.isEmpty {
                let frame = spans.removeLast()
                if frame.childSpans == 0 {
                    let piece = Piece(text: frame.text, start: frame.begin, end: frame.end)
                    if frame.backing { backing.append(piece) } else { lead.append(piece) }
                }
            }
            if !skipping, local == "p" || local.hasSuffix(":p") {
                flushLoose()
                if let line = makeLine(lead, begin: paragraphBegin) { lines.append(line) }
                if let echo = makeLine(backing, begin: nil) { lines.append(echo) }
                inParagraph = false
            }
            if !roleStack.isEmpty { roleStack.removeLast() }
        }

        private func flushLoose() {
            guard !loose.isEmpty else { return }
            lead.append(Piece(text: loose, start: nil, end: nil))
            loose = ""
        }

        private func makeLine(_ pieces: [Piece], begin: Int?) -> LyricLine? {
            var runs: [(Int, Int, String)] = []
            for piece in pieces {
                if let start = piece.start {
                    runs.append((start, piece.end ?? start, piece.text))
                } else if piece.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // El espacio entre spans es el corte de palabra.
                    if !runs.isEmpty {
                        var last = runs.removeLast()
                        if !last.2.hasSuffix(" ") { last.2 += " " }
                        runs.append(last)
                    }
                } else if !runs.isEmpty {
                    var last = runs.removeLast()
                    last.2 += piece.text
                    runs.append(last)
                }
            }
            let words = wordsFromRuns(runs)
            if words.isEmpty {
                let text = pieces.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, let begin else { return nil }
                return LyricLine(startMs: begin, text: text)
            }
            let text = words.map(\.text).joined(separator: " ")
            let start = min(begin ?? words[0].startMs, words[0].startMs)
            return LyricLine(startMs: start, text: text, words: words)
        }
    }
}

/// Une sílabas en palabras. Un tramo que termina en espacio cierra la palabra;
/// «hang» + «ing» siguen siendo una.
func wordsFromRuns(_ runs: [(Int, Int, String)]) -> [LyricWord] {
    var words: [LyricWord] = []
    var buffer = ""
    var start = 0
    var end = 0
    var open = false

    func flush() {
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        if open, !text.isEmpty {
            words.append(LyricWord(startMs: start, endMs: max(end, start + 1), text: text))
        }
        open = false
    }

    for run in runs {
        let body = run.2
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            flush()
            continue
        }
        if !open { start = run.0 }
        open = true
        end = max(end, run.1)
        buffer += body
        if body.last?.isWhitespace == true { flush() }
    }
    flush()
    return words
}

enum WordSyncedLyrics {
    static func fetch(for song: Song) async -> [LyricLine]? {
        await withTaskGroup(of: [LyricLine]?.self) { group in
            group.addTask { await better(song, path: "https://lyrics-api.boidu.dev/getLyrics") }
            group.addTask { await better(song, path: "https://lyrics-api.boidu.dev/qq/getLyrics") }
            group.addTask { await lyricsPlus(song) }
            for await lines in group {
                if let lines, lines.contains(where: \.isWordSynced) {
                    group.cancelAll()
                    return lines
                }
            }
            return nil
        }
    }

    private static func better(_ song: Song, path: String) async -> [LyricLine]? {
        var items = [
            URLQueryItem(name: "s", value: song.title),
            URLQueryItem(name: "a", value: song.artist)
        ]
        if let duration = song.duration, duration > 0 {
            items.append(URLQueryItem(name: "d", value: String(Int(duration))))
        }
        if let album = song.album, !album.isEmpty {
            items.append(URLQueryItem(name: "al", value: album))
        }
        guard let data = await get(path, items) else { return nil }
        return parseProviderBody(data)
    }

    private static let mirrors = [
        "https://lyricsplus.prjktla.my.id",
        "https://lyricsplus.atomix.one",
        "https://lyricsplus.binimum.org"
    ]

    private static func lyricsPlus(_ song: Song) async -> [LyricLine]? {
        await withTaskGroup(of: [LyricLine]?.self) { group in
            for host in mirrors {
                group.addTask { await lyricsPlus(song, host: host) }
            }
            for await lines in group {
                if let lines, lines.contains(where: \.isWordSynced) {
                    group.cancelAll()
                    return lines
                }
            }
            return nil
        }
    }

    private static func lyricsPlus(_ song: Song, host: String) async -> [LyricLine]? {
        var items = [
            URLQueryItem(name: "title", value: song.title),
            URLQueryItem(name: "artist", value: song.artist)
        ]
        if let duration = song.duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration))))
        }
        if let album = song.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        guard let data = await get(host + "/v2/lyrics/get", items) else { return nil }
        return parseProviderBody(data)
    }

    static func parseProviderBody(_ data: Data) -> [LyricLine]? {
        guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        if let json = try? JSONSerialization.jsonObject(with: data) {
            if let lines = parseJSON(json), lines.contains(where: { !$0.text.isEmpty }) {
                return lines
            }
        }
        return parsePlain(text)
    }

    private static func parseJSON(_ object: Any) -> [LyricLine]? {
        if let dict = object as? [String: Any] {
            if dict["isError"] as? Bool == true { return nil }
            if let lyrics = dict["lyrics"] as? [[String: Any]], !lyrics.isEmpty {
                let lines = parseLyricsPlusLines(lyrics)
                if !lines.isEmpty { return lines }
            }
            let keys = ["ttml", "ttmlContent", "lrc", "syncedLyrics", "content", "text", "data", "result", "response", "lyrics"]
            for key in keys {
                if let string = dict[key] as? String, let lines = parsePlain(string), !lines.isEmpty {
                    return lines
                }
                if let nested = dict[key] as? [String: Any], let lines = parseJSON(nested), !lines.isEmpty {
                    return lines
                }
            }
        }
        if let string = object as? String { return parsePlain(string) }
        return nil
    }

    private static func parseLyricsPlusLines(_ rows: [[String: Any]]) -> [LyricLine] {
        rows.compactMap { row in
            guard let start = intValue(row["time"]) else { return nil }
            let syllables = (row["syllabus"] as? [[String: Any]]) ?? []
            let runs: [(Int, Int, String)] = syllables.compactMap { syllable in
                guard let time = intValue(syllable["time"]),
                      let text = syllable["text"] as? String else { return nil }
                let duration = intValue(syllable["duration"]) ?? 0
                return (time, time + max(duration, 1), text)
            }
            let words = wordsFromRuns(runs)
            if !words.isEmpty {
                return LyricLine(
                    startMs: min(start, words[0].startMs),
                    text: words.map(\.text).joined(separator: " "),
                    words: words
                )
            }
            if let text = (row["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return LyricLine(startMs: start, text: text)
            }
            return nil
        }
    }

    private static func parsePlain(_ text: String) -> [LyricLine]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("<tt") || trimmed.contains("http://www.w3.org/ns/ttml") {
            let lines = TtmlLyrics.parse(trimmed)
            return lines.isEmpty ? nil : lines
        }
        let enhanced = EnhancedLrc.parse(trimmed)
        if enhanced.contains(where: \.isWordSynced) { return enhanced }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let double = value as? Double { return Int(double) }
        if let string = value as? String {
            if let int = Int(string) { return int }
            if let double = Double(string) { return Int(double) }
        }
        return nil
    }

    private static func get(_ path: String, _ items: [URLQueryItem]) async -> Data? {
        guard var components = URLComponents(string: path) else { return nil }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("Plavia", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return data
    }
}
