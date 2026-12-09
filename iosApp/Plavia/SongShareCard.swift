import SwiftUI
import UIKit

// MARK: - Generador de tarjeta para compartir como imagen (Android SongShareCard)

@MainActor
struct SongShareCardView: View {
    let title: String
    let subtitle: String
    let additionalLine: String?
    let coverImage: UIImage?
    let footer: String

    init(
        title: String,
        subtitle: String,
        additionalLine: String? = nil,
        coverImage: UIImage? = nil,
        footer: String = "Escucha en Plavia"
    ) {
        self.title = title
        self.subtitle = subtitle
        self.additionalLine = additionalLine
        self.coverImage = coverImage
        self.footer = footer
    }

    var body: some View {
        ZStack {
            // Fondo oscuro con degradado oficial de Plavia
            Color.black

            LinearGradient(
                colors: [
                    Color.clear,
                    Color(red: 1.0, green: 0x4B / 255.0, blue: 0x2E / 255.0).opacity(0.35),
                    Color(red: 0xFA / 255.0, green: 0x2D / 255.0, blue: 0x48 / 255.0).opacity(0.5)
                ],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(spacing: 24) {
                // Carátula
                Group {
                    if let img = coverImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(Color.gray.opacity(0.3))
                            .overlay(
                                Image(systemName: "music.note")
                                    .font(.system(size: 72))
                                    .foregroundColor(.white.opacity(0.5))
                            )
                    }
                }
                .frame(width: 320, height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: Color.black.opacity(0.5), radius: 24, x: 0, y: 12)
                .padding(.top, 40)

                // Información de la canción
                VStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 26, weight: .bold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    Text(subtitle)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)

                    if let extra = additionalLine, !extra.isEmpty {
                        Text(extra)
                            .font(.system(size: 15, weight: .regular))
                            .italic()
                            .foregroundColor(.white.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 20)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 24)

                Spacer()

                // Pie de página con el logo real de Plavia
                HStack(spacing: 10) {
                    Image("PlaviaDisk")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)

                    Text("Plavia")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)

                    Text("• \(footer)")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white.opacity(0.7))
                }
                .padding(.bottom, 36)
            }
        }
        .frame(width: 400, height: 560)
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
    }
}

@MainActor
struct SongShareCard {
    static func generateSongImage(song: Song, lyric: String? = nil) async -> UIImage? {
        var cover: UIImage? = nil
        if let thumb = song.thumbnailURL {
            if let (data, _) = try? await URLSession.shared.data(from: thumb) {
                cover = UIImage(data: data)
            }
        }

        let view = SongShareCardView(
            title: song.title,
            subtitle: song.artist,
            additionalLine: lyric,
            coverImage: cover,
            footer: "Escucha en Plavia"
        )

        let renderer = ImageRenderer(content: view)
        renderer.scale = 3.0
        return renderer.uiImage
    }

    static func generateWeekImage(summary: WeekSummary) -> UIImage? {
        let view = SongShareCardView(
            title: "Tu semana en música",
            subtitle: "\(summary.minutes) minutos reproducidos",
            additionalLine: summary.lines.dropFirst().joined(separator: "\n"),
            coverImage: nil,
            footer: "Plavia 1.14"
        )

        let renderer = ImageRenderer(content: view)
        renderer.scale = 3.0
        return renderer.uiImage
    }
}
