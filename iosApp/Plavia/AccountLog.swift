import Foundation

/// Logs de cuenta: consola + archivo (últimas 200 líneas) para el diagnóstico en dispositivo.
enum AccountLog {
    static let prefix = "[PLAVIA-ACCOUNT]"
    private static let maxLines = 200
    private static let lock = NSLock()
    private static var memory: [String] = []

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Plavia", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("account-diagnostics.log")
    }

    static func info(_ message: String) {
        append("\(prefix) \(message)")
    }

    static func error(_ message: String) {
        append("\(prefix) ERROR \(message)")
    }

    /// Nombres de cookies en un header `a=…; b=…` (nunca valores).
    static func cookieNames(from header: String) -> [String] {
        header.split(separator: ";").compactMap { entry in
            let name = entry.split(separator: "=", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? nil : name
        }.sorted()
    }

    static func hasCookie(_ names: [String], named wanted: String) -> Bool {
        names.contains { $0.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    static func recentLines() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if !memory.isEmpty { return memory }
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        memory = Array(lines.suffix(maxLines))
        return memory
    }

    static func exportText() -> String {
        recentLines().joined(separator: "\n")
    }

    private static func append(_ line: String) {
        let stamped = "\(isoNow()) \(line)"
        print(stamped)
        lock.lock()
        memory.append(stamped)
        if memory.count > maxLines {
            memory.removeFirst(memory.count - maxLines)
        }
        let snapshot = memory.joined(separator: "\n") + "\n"
        lock.unlock()
        try? snapshot.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private static func isoNow() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date())
    }
}

enum AppVersionInfo {
    static var marketing: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    static var label: String {
        "Plavia \(marketing) (\(build))"
    }
}
