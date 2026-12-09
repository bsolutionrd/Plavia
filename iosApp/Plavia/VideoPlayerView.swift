import SwiftUI
import AVKit

// MARK: - Video musical (AVPlayerViewController)
//
// Como en Android (MusicVideoPlayer.kt): el video de la canción, en mp4
// (itag 22 o 18), con los controles del sistema. Se abre desde el
// reproductor a pantalla completa con el botón Video.

struct VideoPlayerView: View {
    let song: Song
    @State private var videoURL: URL?
    @State private var isLoading = true
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Cargando el video...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    VStack(spacing: 12) {
                        Image(systemName: "play.slash.fill")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text(error)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let videoURL {
                    VideoPlayer(player: AVPlayer(url: videoURL))
                        .ignoresSafeArea()
                }
            }
            .navigationTitle(song.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            videoURL = try await InnerTube.shared.videoURL(for: song.videoId)
            error = nil
        } catch {
            self.error = "Este video no está disponible."
        }
        isLoading = false
    }
}
