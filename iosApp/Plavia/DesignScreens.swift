import SwiftUI
import UIKit
import MediaPlayer

struct ProfileAvatar: View {
    var size: CGFloat = 36
    var photo: URL? = nil
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var spotify = SpotifyAccount.shared
    @State private var localImage: UIImage?

    private var resolvedPhoto: URL? {
        if let photo { return photo }
        if account.signedIn, let url = account.photoURL { return url }
        if spotify.connected, let url = spotify.photoURL { return url }
        return nil
    }

    private var fallbackName: String {
        if !account.resolvedName.isEmpty { return account.resolvedName }
        if !spotify.displayName.isEmpty { return spotify.displayName }
        return ""
    }

    var body: some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.16))
            if let localImage {
                Image(uiImage: localImage)
                    .resizable()
                    .scaledToFill()
            } else {
                initial
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: resolvedPhoto?.absoluteString) {
            localImage = nil
            guard let url = AccountStore.normalizePhotoURL(resolvedPhoto) ?? resolvedPhoto else { return }
            if url.isFileURL {
                localImage = UIImage(contentsOfFile: url.path)
                return
            }
            if let data = await AccountStore.downloadPhotoData(url),
               let loaded = UIImage(data: data) {
                localImage = loaded
            }
        }
    }

    @ViewBuilder
    private var initial: some View {
        if fallbackName.isEmpty {
            Image(systemName: "person.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundColor(.white)
        } else {
            Text(String(fallbackName.prefix(1)).uppercased())
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundColor(.white)
        }
    }
}

struct ExploreView: View {
    @Binding var showAccount: Bool
    @State private var sections: [MoodSection] = []
    @State private var fallbackMoods = Self.fallback
    @State private var openedMood: Mood?

    private let colors: [Color] = [
        Color(red: 0.95, green: 0.55, blue: 0.35),
        Color(red: 0.35, green: 0.55, blue: 0.95),
        Color(red: 0.45, green: 0.35, blue: 0.75),
        Color(red: 0.85, green: 0.25, blue: 0.35),
        Color(red: 0.95, green: 0.75, blue: 0.2),
        Color(red: 0.2, green: 0.7, blue: 0.55)
    ]

    var body: some View {
        NavigationStack {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Explorar").font(.system(size: 34, weight: .bold))
                    Spacer()
                    Button { showAccount = true } label: { ProfileAvatar() }
                }
                let moods = sections.flatMap(\.moods).isEmpty ? fallbackMoods : sections.flatMap(\.moods)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(Array(moods.enumerated()), id: \.element.id) { index, mood in
                        Button {
                            openedMood = mood
                        } label: {
                            moodCard(mood, index: index)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(20)
            .padding(.bottom, 108)
        }
        .plaviaBackground()
        .navigationDestination(isPresented: Binding(
            get: { openedMood != nil },
            set: { if !$0 { openedMood = nil } }
        )) {
            if let mood = openedMood {
                DetailView(item: BrowseItem(browseId: mood.browseId, params: mood.params, title: mood.title, subtitle: mood.playlistTitle ?? "", thumbnailURL: mood.thumbnailURL, type: .playlist))
            }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("plavia.reloadExplore"))) { _ in
            Task { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("plavia.openMood"))) { note in
            let title = (note.object as? String) ?? ""
            let moods = sections.flatMap(\.moods).isEmpty ? fallbackMoods : sections.flatMap(\.moods)
            openedMood = moods.first { $0.title.caseInsensitiveCompare(title) == .orderedSame } ?? moods.first
        }
        }
    }

    private func reload() async {
        if PlaviaDebug.failNextMoods {
            PlaviaDebug.failNextMoods = false
            sections = []
            await loadArtwork()
            return
        }
        var loaded: [MoodSection] = []
        for attempt in 0..<3 {
            if let page = try? await InnerTube.shared.moods(), !page.isEmpty {
                loaded = page
                break
            }
            if attempt < 2 { try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000) }
        }
        sections = loaded
        await loadArtwork()
    }

    private func moodCard(_ mood: Mood, index: Int) -> some View {
        let stripe = moodStripe(mood, index: index)
        return HStack(spacing: 0) {
            stripe.frame(width: 10)
            ZStack(alignment: .topLeading) {
                if let url = mood.thumbnailURL {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            stripe.opacity(0.55)
                        }
                    }
                } else {
                    stripe.opacity(0.45)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(mood.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    if let playlist = mood.playlistTitle, !playlist.isEmpty, playlist != mood.title {
                        Text(playlist)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    LinearGradient(colors: [Color.black.opacity(0.45), Color.black.opacity(0.05)], startPoint: .top, endPoint: .center)
                )
            }
            .clipped()
        }
        .frame(minHeight: 112)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func moodStripe(_ mood: Mood, index: Int) -> Color {
        guard let stripe = mood.stripe else { return colors[index % colors.count] }
        let value = UInt32(truncatingIfNeeded: stripe)
        return Color(
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255
        )
    }

    private func loadArtwork() async {
        let fromNetwork = !sections.flatMap(\.moods).isEmpty
        let pending = (fromNetwork ? sections.flatMap(\.moods) : fallbackMoods).filter { $0.thumbnailURL == nil }
        for chunk in stride(from: 0, to: pending.count, by: 4) {
            let slice = pending[chunk..<min(chunk + 4, pending.count)]
            await withTaskGroup(of: (String, URL?, String?).self) { group in
                for mood in slice {
                    let browseId = mood.browseId
                    let params = mood.params
                    let id = mood.id
                    let title = mood.title
                    group.addTask {
                        var art: (url: URL?, title: String?) = (nil, nil)
                        if browseId != "FEmusic_moods_and_genres" {
                            art = await InnerTube.shared.moodArtwork(browseId: browseId, params: params)
                        }
                        if art.url == nil {
                            art.url = await Self.coverForMoodTitle(title)
                        }
                        return (id, art.url, art.title)
                    }
                }
                for await item in group {
                    if fromNetwork {
                        for section in sections.indices {
                            for index in sections[section].moods.indices where sections[section].moods[index].id == item.0 {
                                if let url = item.1 { sections[section].moods[index].thumbnailURL = url }
                                if let title = item.2, !title.isEmpty, title != "Detalle" { sections[section].moods[index].playlistTitle = title }
                            }
                        }
                    } else if let index = fallbackMoods.firstIndex(where: { $0.id == item.0 }) {
                        if let url = item.1 { fallbackMoods[index].thumbnailURL = url }
                        if let title = item.2, !title.isEmpty, title != "Detalle" { fallbackMoods[index].playlistTitle = title }
                    }
                }
            }
        }
    }

    private static func coverForMoodTitle(_ title: String) async -> URL? {
        let queries = [title, "\(title) music"]
        for query in queries {
            guard let results = try? await InnerTube.shared.searchTyped(query: query) else { continue }
            for result in results {
                switch result {
                case .song(let song):
                    if let url = song.thumbnailURL { return url }
                    if let url = URL(string: "https://i.ytimg.com/vi/\(song.videoId)/hqdefault.jpg") { return url }
                case .browse(let item):
                    if let url = item.thumbnailURL { return url }
                }
            }
        }
        return nil
    }

    private static let playlistName = [
        "Calma": "Coffee Shop Blend",
        "Concentración": "Lofi Loft",
        "Dormir": "Classical for Sleeping",
        "Ejercicio": "Hip-Hop Modo Bestia",
        "Energía": "Bombear Pop",
        "Fiesta": "Fiesta Latina",
        "Gaming": "GAMING HITS",
        "Navidad": "Navidad",
        "Romance": "Romance"
    ]

    private static let fallback: [Mood] = [
        Mood(title: "Calma", browseId: "FEmusic_moods_and_genres", params: nil, playlistTitle: "Coffee Shop Blend"),
        Mood(title: "Concentración", browseId: "FEmusic_moods_and_genres", params: "focus", playlistTitle: "Lofi Loft"),
        Mood(title: "Dormir", browseId: "FEmusic_moods_and_genres", params: "sleep", playlistTitle: "Classical for Sleeping"),
        Mood(title: "Ejercicio", browseId: "FEmusic_moods_and_genres", params: "workout", playlistTitle: "Hip-Hop Modo Bestia"),
        Mood(title: "Energía", browseId: "FEmusic_moods_and_genres", params: "energy", playlistTitle: "Bombear Pop"),
        Mood(title: "Fiesta", browseId: "FEmusic_moods_and_genres", params: "party", playlistTitle: "Fiesta Latina"),
        Mood(title: "Gaming", browseId: "FEmusic_moods_and_genres", params: "gaming", playlistTitle: "GAMING HITS"),
        Mood(title: "Navidad", browseId: "FEmusic_moods_and_genres", params: "holiday", playlistTitle: "Navidad"),
        Mood(title: "Romance", browseId: "FEmusic_moods_and_genres", params: "romance", playlistTitle: "Romance")
    ]
}

struct RadioView: View {
    @Binding var showAccount: Bool
    @Binding var showPlayer: Bool
    @Binding var showLogin: Bool
    @EnvironmentObject var player: PlayerManager
    @ObservedObject private var account = AccountStore.shared
    @State private var startingMix: String?
    @State private var mixError: String?
    @State private var askLogin = false
    @State private var retryName: String?
    @State private var startTask: Task<Bool, Never>?
    private let mixes = ["Mi supermix", "Mix de descubrimiento", "Mix de novedades", "Mix de temas", "Mix de archivo", "Música que me gusta"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Radio").font(.system(size: 34, weight: .bold))
                    Spacer()
                    Button { showAccount = true } label: { ProfileAvatar() }
                }
                if let mixError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(mixError)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if askLogin {
                            Button("Iniciar sesión") { showLogin = true }
                                .buttonStyle(.bordered)
                        } else if let retryName {
                            Button("Reintentar") { Task { await start(retryName) } }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
                    ForEach(mixes, id: \.self) { name in
                        Button {
                            Task { await start(name) }
                        } label: {
                            VStack(spacing: 8) {
                                ZStack {
                                    Image("PlaviaDisk")
                                        .resizable()
                                        .scaledToFit()
                                        .clipShape(Circle())
                                    if startingMix == name {
                                        ProgressView().tint(.white)
                                    } else {
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundColor(.white)
                                    }
                                }
                                Text(name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text("Tus mixes")
                    .font(.system(size: 22, weight: .bold))
                    .padding(.top, 8)
            }
            .padding(20)
            .padding(.bottom, 108)
        }
        .plaviaBackground()
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("plavia.radioLogin"))) { _ in
            askLogin = true
            retryName = nil
            mixError = "Inicia sesión con tu cuenta de YouTube para escuchar tu música."
        }
    }

    private func start(_ name: String) async {
        if startingMix == name {
            startTask?.cancel()
            startTask = nil
            startingMix = nil
            mixError = "Cancelado."
            retryName = name
            askLogin = false
            return
        }
        startTask?.cancel()
        if name == "Música que me gusta", !account.signedIn {
            startingMix = nil
            askLogin = true
            retryName = nil
            mixError = "Inicia sesión con tu cuenta de YouTube para escuchar tu música."
            return
        }
        askLogin = false
        retryName = nil
        mixError = nil
        startingMix = name
        let task = Task { await player.playNamedMix(name) }
        startTask = task
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 28_000_000_000)
            task.cancel()
        }
        let played = await task.value
        timeout.cancel()
        guard startingMix == name else { return }
        startingMix = nil
        startTask = nil
        if task.isCancelled {
            mixError = "Tiempo agotado al abrir \(name)."
            retryName = name
        } else if played {
            showPlayer = true
        } else {
            mixError = "No se pudo abrir \(name)."
            retryName = name
        }
    }
}

struct AccountSwitcherSheet: View {
    @Binding var showLogin: Bool
    @Binding var showSpotify: Bool
    @Binding var showSettings: Bool
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var spotify = SpotifyAccount.shared
    @State private var showManage = false
    @State private var loadingProfiles = false
    @State private var showAccountDiagnostics = false

    private var youtubeProfiles: [StoredAccount] {
        account.accounts.filter { !$0.name.isEmpty }
    }

    var body: some View {
        NavigationStack {
            List {
                // Igual que Android: lista plana de canales con foto, nombre y @.
                if account.signedIn || !youtubeProfiles.isEmpty {
                    Section {
                        if youtubeProfiles.isEmpty && !account.resolvedName.isEmpty {
                            HStack(spacing: 12) {
                                AccountPhoto(url: account.photoURL, fallbackName: account.resolvedName, size: 38)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.resolvedName)
                                        .foregroundColor(.primary)
                                    Text(account.channelName.isEmpty ? "Personal" : account.channelName)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "checkmark").foregroundColor(.red)
                            }
                        } else if youtubeProfiles.isEmpty {
                            HStack(spacing: 12) {
                                AccountPhoto(url: account.photoURL, fallbackName: account.resolvedName, size: 38)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(loadingProfiles ? "Cargando canales…" : "Sesión iniciada")
                                    if let err = account.lastProfileError, !loadingProfiles {
                                        Text(err)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                    }
                                    Button("Reintentar") {
                                        Task { await reloadProfiles() }
                                    }
                                    .font(.caption)
                                }
                            }
                        } else {
                            ForEach(youtubeProfiles) { item in
                                Button {
                                    account.activate(item)
                                    Task { await account.refreshIdentity() }
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        AccountPhoto(url: item.avatar.flatMap(URL.init(string:)), fallbackName: item.name, size: 38)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name)
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            Text(item.handle.isEmpty ? "Personal" : item.handle)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if account.activeAccountId == item.id || item.name == account.resolvedName {
                                            Image(systemName: "checkmark")
                                                .foregroundColor(.red)
                                        }
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("YouTube Music")
                    }
                }

                Section {
                    if spotify.connected {
                        HStack(spacing: 12) {
                            AccountPhoto(url: spotify.photoURL, fallbackName: spotify.displayName, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(spotify.displayName.isEmpty ? (loadingProfiles ? "Cargando…" : "Spotify") : spotify.displayName)
                                    .foregroundColor(.primary)
                                Text(spotify.handle.isEmpty ? "Conectado" : spotify.handle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                if let err = spotify.lastProfileError, spotify.displayName.isEmpty, !loadingProfiles {
                                    Text(err)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            if spotify.displayName.isEmpty || spotify.profileFailed {
                                Button("Reintentar") {
                                    Task { await reloadProfiles() }
                                }
                                .font(.caption)
                            }
                        }
                        Button("Quitar Spotify", role: .destructive) { spotify.signOut() }
                    } else {
                        Button {
                            dismiss()
                            showSpotify = true
                        } label: {
                            Label("Agregar cuenta de Spotify", systemImage: "music.note")
                        }
                    }
                } header: {
                    Text("Spotify")
                }

                Section {
                    Button {
                        dismiss()
                        showLogin = true
                    } label: {
                        Label("Agregar cuenta", systemImage: "plus")
                    }
                    Button {
                        showManage = true
                    } label: {
                        Label("Administrar cuentas", systemImage: "xmark")
                    }
                    Button {
                        dismiss()
                        showSettings = true
                    } label: {
                        Label("Ajustes", systemImage: "gearshape")
                    }
                }

                Section {
                    Text(AppVersionInfo.label)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .listRowBackground(Color.clear)
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Cambiar cuenta")
                        .font(.headline)
                        .onLongPressGesture(minimumDuration: 0.6) {
                            AccountLog.info("diagnostic sheet opened")
                            showAccountDiagnostics = true
                        }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .task { await reloadProfiles() }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $showManage) {
            ManageAccountsView(showLogin: $showLogin)
        }
        .sheet(isPresented: $showAccountDiagnostics) {
            AccountDiagnosticsView()
        }
    }

    private func reloadProfiles() async {
        loadingProfiles = true
        defer { loadingProfiles = false }
        AccountLog.info("Cambiar cuenta: reloadProfiles ytSignedIn=\(account.signedIn) spotify=\(spotify.connected)")
        if account.signedIn { await account.refreshIdentity() }
        if spotify.connected { await spotify.refreshProfile() }
    }
}

private struct AccountDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [String] = []
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                if lines.isEmpty {
                    Text("Sin registros todavía. Abre Cambiar cuenta o toca Reintentar.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Diagnóstico cuenta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(copied ? "Copiado" : "Copiar todo") {
                        UIPasteboard.general.string = AccountLog.exportText()
                        copied = true
                        AccountLog.info("diagnostic log copied lines=\(lines.count)")
                    }
                }
            }
            .onAppear { lines = AccountLog.recentLines() }
        }
    }
}

/// Foto de cuenta remota (yt3 / Spotify). AsyncImage a veces falla con esas URLs.
private struct AccountPhoto: View {
    let url: URL?
    var fallbackName: String = ""
    var size: CGFloat = 38
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.16))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if !fallbackName.isEmpty {
                Text(String(fallbackName.prefix(1)).uppercased())
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundColor(.white.opacity(0.9))
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: url?.absoluteString) {
            image = nil
            guard let url = AccountStore.normalizePhotoURL(url) ?? url else { return }
            if url.isFileURL {
                image = UIImage(contentsOfFile: url.path)
                return
            }
            if let data = await AccountStore.downloadPhotoData(url),
               let loaded = UIImage(data: data) {
                image = loaded
            }
        }
    }
}

struct ManageAccountsView: View {
    @Binding var showLogin: Bool
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var account = AccountStore.shared
    @State private var pendingDelete: StoredAccount?

    var body: some View {
        NavigationStack {
            List {
                if account.accounts.isEmpty {
                    Text(account.signedIn ? "Hay una sesión activa, pero todavía no está en la lista guardada." : "No hay cuentas guardadas. Agrega una con tu sesión de Google.")
                }
                ForEach(account.accounts) { item in
                    HStack {
                        ProfileAvatar(size: 40, photo: item.avatar.flatMap(URL.init(string:)))
                        VStack(alignment: .leading) {
                            Text(item.name)
                            if !item.handle.isEmpty {
                                Text(item.handle).font(.caption).foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        if account.activeAccountId == item.id {
                            Image(systemName: "checkmark").foregroundColor(.red)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { account.activate(item) }
                    .swipeActions {
                        Button("Eliminar", role: .destructive) { pendingDelete = item }
                    }
                }
                Button {
                    dismiss()
                    showLogin = true
                } label: {
                    Label("Agregar cuenta", systemImage: "plus")
                }
            }
            .navigationTitle("Administrar cuentas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
            .alert("¿Eliminar esta cuenta de Plavia?", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )) {
                Button("Eliminar", role: .destructive) {
                    if let pendingDelete { account.remove(pendingDelete) }
                    pendingDelete = nil
                }
                Button("Cancelar", role: .cancel) { pendingDelete = nil }
            } message: {
                Text("Se quita de este iPhone. YouTube Music no cierra la sesión de Google en el navegador.")
            }
        }
    }
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> VolumeSliderBox {
        let box = VolumeSliderBox()
        box.slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        context.coordinator.box = box
        return box
    }

    func updateUIView(_ uiView: VolumeSliderBox, context: Context) {
        context.coordinator.box = uiView
        uiView.syncFromSystem()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        weak var box: VolumeSliderBox?

        @objc func changed(_ slider: UISlider) {
            box?.apply(slider.value)
        }
    }
}

final class VolumeSliderBox: UIView {
    let slider = UISlider()
    private let volumeView = MPVolumeView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        volumeView.showsRouteButton = false
        volumeView.alpha = 0.02
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.35)
        slider.thumbTintColor = .white
        addSubview(volumeView)
        addSubview(slider)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        volumeView.frame = bounds
        slider.frame = bounds
        syncFromSystem()
    }

    func syncFromSystem() {
        guard let system = volumeView.subviews.compactMap({ $0 as? UISlider }).first else { return }
        if !slider.isTracking { slider.value = system.value }
    }

    func apply(_ value: Float) {
        guard let system = volumeView.subviews.compactMap({ $0 as? UISlider }).first else { return }
        system.value = value
    }
}
