import Foundation

// MARK: - Oyentes en vivo y Heartbeat (plavia-stats-server) — Paridad Android v1.14

final class LiveStats: ObservableObject {
    static let shared = LiveStats()

    private static let heartbeatURL = URL(string: "https://perezsystems.com/plavia-stats/heartbeat.php")!
    private static let liveURL = URL(string: "https://perezsystems.com/plavia-stats/live.php")!

    @Published var liveListenersCount: Int = 0
    @Published var isFetchingLive: Bool = false

    private var heartbeatTask: Task<Void, Never>?
    private var isPlaying: Bool = false

    private var deviceId: String {
        if let id = UserDefaults.standard.string(forKey: "liveDeviceId"), !id.isEmpty {
            return id
        }
        let newId = UUID().uuidString
        UserDefaults.standard.set(newId, forKey: "liveDeviceId")
        return newId
    }

    private init() {
        // Cargar conteo inicial
        Task { await fetchLiveListeners() }
    }

    func onPlaybackChanged(isPlaying: Bool) {
        self.isPlaying = isPlaying
        if isPlaying {
            startHeartbeat()
        } else {
            stopHeartbeat()
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let enabled = UserDefaults.standard.object(forKey: "countListening") as? Bool ?? true
                if self.isPlaying && enabled {
                    await self.sendHeartbeat()
                }
                try? await Task.sleep(nanoseconds: 30_000_000_000) // 30 segundos
            }
        }
    }

    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private func sendHeartbeat() async {
        var request = URLRequest(url: Self.heartbeatURL)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "id": deviceId,
            "platform": "ios",
            "version": "1.14"
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        request.httpBody = data

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let online = json["online"] as? Int {
                    await MainActor.run {
                        self.liveListenersCount = online
                    }
                }
            }
        } catch {
            // Falla silenciosa esperada en caso de corte de red
        }
    }

    @MainActor
    func fetchLiveListeners() async {
        isFetchingLive = true
        defer { isFetchingLive = false }

        do {
            var request = URLRequest(url: Self.liveURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let online = json["online"] as? Int {
                    self.liveListenersCount = online
                }
            }
        } catch {
            // Ignorar fallo de red
        }
    }
}
