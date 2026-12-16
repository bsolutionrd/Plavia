import SwiftUI

// MARK: - Página de Detalle (Álbum / Artista / Lista) — Paridad Android v1.14

struct DetailView: View {
    let item: BrowseItem
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var theme = ThemeManager.shared

    @State private var page: DetailPage?
    @State private var isLoading = true
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if isLoading {
                    ProgressView("Cargando...")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else if let error {
                    VStack(spacing: 12) {
                        Text(error)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("Reintentar") {
                            isLoading = true
                            self.error = nil
                            Task { await load() }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 40)
                } else if let page {
                    if page.songs.isEmpty && page.shelves.isEmpty {
                        VStack(spacing: 12) {
                            Text("Esta sección no trajo contenido.")
                                .foregroundColor(.secondary)
                            Button("Reintentar") {
                                isLoading = true
                                Task { await load() }
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.top, 40)
                    } else {
                        header(page)
                        if !page.songs.isEmpty {
                            songList(page)
                        }
                        ForEach(page.shelves) { shelf in
                            DetailShelfView(shelf: shelf)
                        }
                    }
                }
            }
            .padding(.vertical, 16)
            .padding(.bottom, 108)
        }
        .plaviaBackground()
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            var loaded = try await InnerTube.shared.browseDetail(browseId: item.browseId, params: item.params)
            if loaded.title == "Detalle" || loaded.title.isEmpty { loaded.title = item.title }
            if loaded.subtitle.isEmpty { loaded.subtitle = item.subtitle }
            page = loaded
            error = nil
        } catch {
            self.error = describeRequestFailure(error)
        }
        isLoading = false
    }

    // MARK: - Cabecera
    private func header(_ page: DetailPage) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom, spacing: 18) {
                AsyncImage(url: page.thumbnailURL ?? item.thumbnailURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Color.gray.opacity(0.3)
                    }
                }
                .frame(width: 140, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: Color.black.opacity(0.4), radius: 12, x: 0, y: 6)

                VStack(alignment: .leading, spacing: 6) {
                    Text(typeLabel(page.type))
                        .font(.caption)
                        .fontWeight(.bold)
                        .foregroundColor(theme.currentAccentColor)
                        .textCase(.uppercase)

                    Text(page.title)
                        .font(.title2)
                        .fontWeight(.bold)
                        .lineLimit(3)

                    if !page.subtitle.isEmpty {
                        Text(page.subtitle)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(3)
                    }
                }
            }
            .padding(.horizontal, 20)

            // Botones de acción principales: Reproducir y Mezclar
            HStack(spacing: 12) {
                Button {
                    player.playQueue(page.songs)
                } label: {
                    Label("Reproducir", systemImage: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.currentAccentColor)
                .disabled(page.songs.isEmpty)

                Button {
                    player.playQueue(page.songs.shuffled())
                } label: {
                    Label("Mezclar", systemImage: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .disabled(page.songs.isEmpty)
            }
            .padding(.horizontal, 20)

            // Botones secundarios: Guardar / Seguir / Descargar todo
            HStack(spacing: 12) {
                if page.type == .album {
                    Button {
                        library.toggleSavedAlbum(item)
                    } label: {
                        Label(library.isSavedAlbum(item) ? "Guardado" : "Guardar álbum",
                              systemImage: library.isSavedAlbum(item) ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                } else if page.type == .artist {
                    Button {
                        library.toggleSavedArtist(item)
                    } label: {
                        Label(library.isSavedArtist(item) ? "Siguiendo" : "Seguir artista",
                              systemImage: library.isSavedArtist(item) ? "person.badge.shield.checkmark.fill" : "person.badge.plus")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                }

                if !page.songs.isEmpty {
                    Button {
                        Task { await library.downloadAll(page.songs) }
                    } label: {
                        Label("Descargar todo", systemImage: "arrow.down.circle")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func typeLabel(_ type: BrowseItem.BrowseType) -> String {
        switch type {
        case .album: return "Álbum"
        case .artist: return "Artista"
        case .playlist: return "Lista"
        case .other: return "Detalle"
        }
    }

    // MARK: - Lista completa de canciones
    private func songList(_ page: DetailPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Canciones")
                    .font(.headline)
                Spacer()
                Text("\(page.songs.count) pistas")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 20)

            VStack(spacing: 4) {
                ForEach(Array(page.songs.enumerated()), id: \.element.id) { index, song in
                    SongRow(song: song, queue: page.songs, trackNumber: index + 1)
                        .padding(.horizontal, 20)
                }
            }
        }
    }
}

// MARK: - Estante de detalle (otros álbumes, sencillos, etc.)

struct DetailShelfView: View {
    let shelf: DetailShelf
    @ObservedObject var theme = ThemeManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(shelf.title)
                    .font(.headline)
                Spacer()
                NavigationLink("Ver todo") {
                    ShelfAllView(title: shelf.title, items: shelf.items)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(theme.currentAccentColor)
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(shelf.items) { item in
                        HomeItemCard(item: item)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}
