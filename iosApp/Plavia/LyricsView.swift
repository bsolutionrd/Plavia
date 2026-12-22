import SwiftUI

// Letras sincronizadas. Si la línea trae palabras, el blanco avanza
// palabra a palabra. Si no, se ilumina la línea entera. Tocar salta.

struct LyricsView: View {
    @EnvironmentObject var player: PlayerManager
    let song: Song
    @State private var lines: [LyricLine]?
    @State private var isLoading = true
    @State private var currentIndex = -1
    @State private var anchorProgress: Double = 0
    @State private var anchorDate = Date()
    @State private var shownProgress: Double = 0

    var body: some View {
        Group {
            if isLoading {
                ProgressView(L10n.text("lyrics_searching"))
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let lines, !lines.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                Button {
                                    if line.isTimed {
                                        player.seek(to: Double(line.startMs) / 1000.0)
                                    }
                                } label: {
                                    lyricLine(line, index: index, positionMs: Int(shownProgress * 1000))
                                }
                                .buttonStyle(.plain)
                                .id(index)
                            }
                        }
                        .padding(.vertical, 12)
                    }
                    .onChange(of: player.progress) { value in
                        anchorProgress = value
                        anchorDate = Date()
                        shownProgress = value
                        updateCurrentLine(proxy: proxy, lines: lines)
                    }
                    .onAppear {
                        anchorProgress = player.progress
                        anchorDate = Date()
                        shownProgress = player.progress
                        updateCurrentLine(proxy: proxy, lines: lines)
                    }
                    .onReceive(Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()) { date in
                        guard player.isPlaying else {
                            shownProgress = player.progress
                            return
                        }
                        shownProgress = anchorProgress + date.timeIntervalSince(anchorDate)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "music.quarternote.3")
                        .font(.largeTitle)
                        .foregroundColor(.white.opacity(0.7))
                    Text(L10n.text("lyrics_unavailable"))
                        .font(.headline)
                        .foregroundColor(.white)
                    Text(L10n.text("lyrics_unavailable_detail"))
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            }
        }
        .task(id: song.videoId) { await load() }
    }

    @ViewBuilder
    private func lyricLine(_ line: LyricLine, index: Int, positionMs: Int) -> some View {
        let current = index == currentIndex
        if line.text.isEmpty {
            Text("♪")
                .font(.title3)
                .foregroundColor(.white.opacity(0.35))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if line.isWordSynced, current {
            VStack(alignment: .leading, spacing: 4) {
                LyricFlow(spacing: 6, lineSpacing: 2) {
                    ForEach(Array(line.words.enumerated()), id: \.offset) { _, word in
                        WordWipe(word: word, positionMs: positionMs)
                    }
                }
                backgroundVocalsLabel(line)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if line.isWordSynced, index < currentIndex {
            VStack(alignment: .leading, spacing: 4) {
                Text(line.text)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white.opacity(0.82))
                backgroundVocalsLabel(line)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(line.text)
                    .font(current ? .title3.weight(.bold) : .body)
                    .foregroundColor(current ? .white : .white.opacity(index < currentIndex ? 0.62 : 0.38))
                    .multilineTextAlignment(.leading)
                backgroundVocalsLabel(line)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func backgroundVocalsLabel(_ line: LyricLine) -> some View {
        if !line.backgroundVocals.isEmpty {
            Text(line.backgroundVocals.joined(separator: " · "))
                .font(.caption)
                .foregroundColor(.white.opacity(0.32))
                .multilineTextAlignment(.leading)
        }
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
        for (i, line) in lines.enumerated() where line.isTimed {
            if line.startMs <= nowMs { index = i } else { break }
        }
        guard index != currentIndex, index >= 0 else { return }
        currentIndex = index
        withAnimation(.easeInOut(duration: 0.4)) {
            proxy.scrollTo(index, anchor: .center)
        }
    }
}

private struct WordWipe: View {
    let word: LyricWord
    let positionMs: Int

    var body: some View {
        let fraction = min(max(word.sungFraction(positionMs), 0), 1)
        ZStack(alignment: .leading) {
            Text(word.text)
                .font(.title3.weight(.bold))
                .foregroundColor(.white.opacity(0.32))
            Text(word.text)
                .font(.title3.weight(.bold))
                .foregroundColor(.white)
                .mask(alignment: .leading) {
                    GeometryReader { geo in
                        Rectangle().frame(width: geo.size.width * fraction)
                    }
                }
        }
        .fixedSize()
    }
}

/// Líneas de palabras que pasan a la siguiente fila al llegar al borde.
struct LyricFlow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let rows = rows(width: width, subviews: subviews)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: max(height, 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = rows(width: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (row.height - item.size.height) / 2),
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Item {
        var index: Int
        var size: CGSize
    }
    private struct Row {
        var items: [Item]
        var height: CGFloat
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var result: [Row] = []
        var current: [Item] = []
        var used: CGFloat = 0
        var height: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if used > 0, used + size.width > width {
                result.append(Row(items: current, height: height))
                current = []
                used = 0
                height = 0
            }
            current.append(Item(index: index, size: size))
            used += size.width + spacing
            height = max(height, size.height)
        }
        if !current.isEmpty { result.append(Row(items: current, height: height)) }
        return result
    }
}
