import SwiftUI

// MARK: - Letras sincronizadas
//
// Como en Android (YouTubeLyrics.kt + el reproductor): la línea que se
// canta se resalta y la vista baja sola hasta ella. Tocar una línea salta
// a ese momento de la canción. Sin tiempo, se muestra la letra entera.
// Si no hay letra en ningún lado, se dice claro.

struct LyricsView: View {
    @EnvironmentObject var player: PlayerManager
    let song: Song
    @State private var lines: [LyricLine]?
    @State private var isLoading = true
    @State private var currentIndex = -1

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Buscando la letra...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let lines, !lines.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                                Button {
                                    if line.isTimed {
                                        player.seek(to: Double(line.startMs) / 1000.0)
                                    }
                                } label: {
                                    Text(line.text)
                                        .font(index == currentIndex ? .title3 : .body)
                                        .fontWeight(index == currentIndex ? .bold : .regular)
                                        .foregroundColor(index == currentIndex ? .orange : .primary)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .id(line.id)
                            }
                        }
                        .padding()
                    }
                    .onChange(of: player.progress) { _ in
                        updateCurrentLine(proxy: proxy, lines: lines)
                    }
                    .onAppear {
                        updateCurrentLine(proxy: proxy, lines: lines)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "music.quarternote.3")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("Letra no disponible")
                        .font(.headline)
                    Text("YouTube Music no tiene la letra de esta canción.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            }
        }
        .task(id: song.videoId) { await load() }
    }

    private func load() async {
        isLoading = true
        currentIndex = -1
        lines = await InnerTube.shared.lyrics(for: song)
        isLoading = false
    }

    private func updateCurrentLine(proxy: ScrollViewProxy, lines: [LyricLine]) {
        guard lines.contains(where: { $0.isTimed }) else { return }
        let nowMs = Int(player.progress * 1000)
        var index = -1
        for (i, line) in lines.enumerated() {
            if line.startMs <= nowMs { index = i } else { break }
        }
        guard index != currentIndex, index >= 0 else { return }
        currentIndex = index
        withAnimation(.easeInOut(duration: 0.4)) {
            proxy.scrollTo(lines[index].id, anchor: .center)
        }
    }
}
