import SwiftUI

/// Cuadrícula de 3 filas. Entran 3,35 columnas, hueco 8, esquina 10, tope 132.
struct SpeedDialShelf: View {
    @EnvironmentObject private var player: PlayerManager
    let shelf: HomeShelf
    let title: String

    private let rows = 3
    private let gap: CGFloat = 8
    private let columnsInView: CGFloat = 3.35
    private let tileMax: CGFloat = 132
    private let gutter: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .padding(.horizontal, gutter)

            GeometryReader { geo in
                let tile = tileSize(available: geo.size.width)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                            VStack(spacing: gap) {
                                ForEach(column) { item in
                                    tileView(item, side: tile)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, gutter)
                }
            }
            .frame(height: tileSize(available: UIScreen.main.bounds.width) * CGFloat(rows) + gap * CGFloat(rows - 1))
        }
    }

    private var columns: [[HomeItem]] {
        stride(from: 0, to: shelf.items.count, by: rows).map { start in
            Array(shelf.items[start..<min(start + rows, shelf.items.count)])
        }
    }

    private func tileSize(available: CGFloat) -> CGFloat {
        let room = available - gutter - gap * columnsInView
        return min(max(room / columnsInView, 72), tileMax)
    }

    @ViewBuilder
    private func tileView(_ item: HomeItem, side: CGFloat) -> some View {
        switch item {
        case .song:
            Button { open(item) } label: {
                tileFace(item, side: side)
            }
            .buttonStyle(.plain)
        case .browse(let browse):
            NavigationLink {
                DetailView(item: browse)
            } label: {
                tileFace(item, side: side)
            }
            .buttonStyle(.plain)
        }
    }

    private func tileFace(_ item: HomeItem, side: CGFloat) -> some View {
        let playing = isPlaying(item)
        return ZStack(alignment: .bottomLeading) {
            cover(item)
                .frame(width: side, height: side)
                .clipped()
            LinearGradient(
                colors: [.clear, .black.opacity(0.6)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: side * 0.42)
            .frame(maxHeight: .infinity, alignment: .bottom)
            Text(titleOf(item))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.bottom, 5)
                .padding(.top, 10)
            if playing {
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { index in
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 3, height: CGFloat(8 + index * 4))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func cover(_ item: HomeItem) -> some View {
        let url: URL? = {
            switch item {
            case .song(let song): return song.thumbnailURL
            case .browse(let browse): return browse.thumbnailURL
            }
        }()
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Color.white.opacity(0.08)
            }
        }
    }

    private func titleOf(_ item: HomeItem) -> String {
        switch item {
        case .song(let song): return song.title
        case .browse(let browse): return browse.title
        }
    }

    private func isPlaying(_ item: HomeItem) -> Bool {
        guard player.isPlaying, let current = player.currentSong else { return false }
        if case .song(let song) = item { return song.videoId == current.videoId }
        return false
    }

    private func open(_ item: HomeItem) {
        switch item {
        case .song(let song):
            let queue = shelf.items.compactMap { entry -> Song? in
                if case .song(let value) = entry { return value }
                return nil
            }
            player.play(song, in: queue.isEmpty ? [song] : queue)
        case .browse:
            break
        }
    }
}
