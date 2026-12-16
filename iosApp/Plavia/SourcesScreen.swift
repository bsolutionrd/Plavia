import SwiftUI

/// Clon de Android `SourcesScreen` + `AddonEditorAlert`.
struct SourcesScreen: View {
    @ObservedObject private var registry = SourceRegistry.shared
    @ObservedObject private var theme = ThemeManager.shared
    @AppStorage("directSourceStream") private var directSourceStream = true
    @AppStorage("webdavUrl") private var webdavUrl = ""
    @AppStorage("webdavUsername") private var webdavUsername = ""
    @AppStorage("webdavPassword") private var webdavPassword = ""
    @AppStorage("smbHost") private var smbHost = ""
    @AppStorage("smbShare") private var smbShare = ""
    @AppStorage("smbUsername") private var smbUsername = ""
    @AppStorage("smbPassword") private var smbPassword = ""
    @AppStorage("upgradeLengthSlackSeconds") private var upgradeLengthSlackSeconds = 12

    @State private var showAddAddon = false
    @State private var editing: SourceConfig?
    @State private var pendingJioEnable = false
    @State private var healthNotes: [String: String] = [:]

    private var addons: [SourceConfig] { registry.configs.filter(\.kind.isUserAdded) }
    private var fixed: [SourceConfig] {
        registry.configs.filter { !$0.kind.isUserAdded }.sorted { $0.kind.rank < $1.kind.rank }
    }

    var body: some View {
        List {
            Section {
                Text("Fuentes")
                    .font(.largeTitle.bold())
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
            }

            Section {
                ForEach(Array(addons.enumerated()), id: \.element.id) { index, config in
                    sourceRow(position: index + 1, config: config)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                registry.remove(id: config.id)
                            } label: { Label("Eliminar", systemImage: "trash") }
                            Button {
                                editing = config
                            } label: { Label("Detalles", systemImage: "info.circle") }
                            .tint(.gray)
                        }
                        .contextMenu {
                            Button("Ver detalles") { editing = config }
                            Button("Eliminar", role: .destructive) { registry.remove(id: config.id) }
                        }
                }
                .onMove(perform: moveAddons)

                ForEach(Array(fixed.enumerated()), id: \.element.id) { index, config in
                    sourceRow(position: addons.count + index + 1, config: config)
                }

                Button {
                    showAddAddon = true
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "plus")
                            .font(.title3.weight(.semibold))
                            .foregroundColor(theme.currentAccentColor)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Añadir un complemento")
                                .foregroundColor(theme.currentAccentColor)
                            Text("Apunta Plavia a un servidor de complementos que alojes o te hayan dado")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("FUENTES, EN ORDEN DE PRIORIDAD")
            } footer: {
                Text("Si una fuente no tiene una canción o no responde, Plavia prueba la siguiente. Las fuentes situadas antes de YouTube pueden reemplazar su grabación si devuelven una versión mejor.")
            }

            Section {
                remoteRow(
                    title: "WebDAV",
                    subtitle: webdavUrl.isEmpty
                        ? "Conecta un servidor en Fuentes"
                        : (webdavUsername.isEmpty ? webdavUrl : "\(webdavUrl) · \(webdavUsername)"),
                    systemImage: "cloud"
                ) {
                    WebDavEditorView()
                }
            } header: {
                Text("WebDAV")
            } footer: {
                Text("Conecta Plavia a una carpeta de música WebDAV: tu directorio de música de Nextcloud o cualquier servidor compatible con WebDAV.")
            }

            Section {
                remoteRow(
                    title: "SMB",
                    subtitle: (smbHost.isEmpty || smbShare.isEmpty)
                        ? "Conecta un recurso compartido"
                        : (smbUsername.isEmpty ? "\(smbHost) · \(smbShare)" : "\(smbHost) · \(smbShare) · \(smbUsername)"),
                    systemImage: "externaldrive"
                ) {
                    SmbEditorView()
                }
            } header: {
                Text("SMB")
            } footer: {
                Text("Conecta Plavia a una carpeta de música en un recurso compartido SMB/CIFS de tu red.")
            }

            Section {
                HStack {
                    Text("Margen de duración al sustituir")
                    Spacer()
                    Text("\(upgradeLengthSlackSeconds) s").foregroundColor(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(upgradeLengthSlackSeconds) },
                    set: { upgradeLengthSlackSeconds = Int($0.rounded()) }
                ), in: 5...30, step: 1)
            } header: {
                Text("Coincidencia de grabaciones")
            } footer: {
                Text("Al reemplazar YouTube por una fuente mejor, permite esta diferencia de duración entre grabaciones.")
            }
        }
        .environment(\.editMode, .constant(addons.count > 1 ? .active : .inactive))
        .navigationTitle("Fuentes")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAddAddon) {
            NavigationStack {
                AddonEditorView(existing: nil) { showAddAddon = false }
            }
        }
        .sheet(item: $editing) { config in
            NavigationStack {
                AddonEditorView(existing: config) { editing = nil }
            }
        }
        .task {
            await probeHealth()
        }
    }

    private func moveAddons(from source: IndexSet, to destination: Int) {
        var ids = addons.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        registry.reorderAddons(orderedIds: ids)
    }

    @ViewBuilder
    private func sourceRow(position: Int, config: SourceConfig) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(position)")
                .font(.body.monospacedDigit().weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: 22, alignment: .trailing)

            Image(systemName: iconName(for: config.kind))
                .font(.title3)
                .foregroundColor(theme.currentAccentColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(config.displayName)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                if config.kind == .addon {
                    // Android: nombre (ya trae host del manifest) + versión del probe.
                    let version = healthNotes[config.id] ?? ""
                    let detail = [config.displayName, version].filter { !$0.isEmpty }.joined(separator: " · ")
                    Text(detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    ForEach(config.kind.qualityLabels, id: \.self) { tag in
                        Text(tag)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                if config.kind == .addon && config.allowDownloads {
                    Text("Descargas permitidas")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if config.kind == .youtube {
                    Text("Siempre activo")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(theme.currentAccentColor)
                }
            }

            Spacer(minLength: 8)

            if config.kind != .youtube {
                Toggle("", isOn: Binding(
                    get: { config.enabled },
                    set: { on in
                        registry.setEnabled(id: config.id, enabled: on)
                    }
                ))
                .labelsHidden()
            }
        }
        .padding(.vertical, 4)
    }

    private func iconName(for kind: SourceKind) -> String {
        switch kind {
        case .addon, .customModule, .module: return "puzzlepiece.extension"
        case .youtube: return "play.circle"
        }
    }

    private func remoteRow<Dest: View>(title: String, subtitle: String, systemImage: String, @ViewBuilder dest: () -> Dest) -> some View {
        NavigationLink(destination: dest) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            } icon: {
                Image(systemName: systemImage)
            }
        }
    }

    private func probeHealth() async {
        for config in registry.configs where config.kind == .addon && config.isComplete {
            do {
                let manifest = try await AddonClient.manifest(baseUrl: config.baseUrl)
                await MainActor.run {
                    healthNotes[config.id] = manifest.version.isEmpty ? "" : "v\(manifest.version)"
                    if !manifest.displayName.isEmpty && manifest.displayName != config.label {
                        var updated = config
                        updated.label = manifest.displayName
                        updated.allowDownloads = manifest.downloadsAllowed
                        updated.checkValidLossless = manifest.requiresLosslessOutput
                        updated.qualityOptions = manifest.qualityOptions
                        updated.bitchordAuth = manifest.requiresBitChordAuth
                        registry.update(updated)
                    }
                }
            } catch {
                await MainActor.run { healthNotes[config.id] = "" }
            }
        }
    }
}

// MARK: - Añadir / editar complemento

struct AddonEditorView: View {
    let existing: SourceConfig?
    var onDone: () -> Void

    @ObservedObject private var registry = SourceRegistry.shared
    @ObservedObject private var theme = ThemeManager.shared
    @State private var urlText = ""
    @State private var status: String?
    @State private var statusGood = false
    @State private var testing = false
    @State private var candidate: SourceConfig?

    var body: some View {
        Form {
            Section {
                TextField("https://…/manifest.json", text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Text("Pega la URL del complemento, ya sea la raíz o manifest.json. Plavia leerá qué puede buscar y reproducir.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } header: {
                Text(existing == nil ? "Añadir un complemento" : "Editar complemento")
            }

            if let status {
                Section {
                    Text(status)
                        .foregroundColor(statusGood ? .green : .red)
                }
            }

            Section {
                Button(testing ? "Probando…" : "Probar") {
                    Task { await test() }
                }
                .disabled(testing || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Guardar") {
                    guard let candidate else { return }
                    if let dup = registry.duplicateOf(url: candidate.baseUrl, exceptId: existing?.id) {
                        status = "Ya tienes este complemento: \(dup.displayName)"
                        statusGood = false
                        return
                    }
                    registry.update(candidate)
                    onDone()
                }
                .disabled(candidate == nil)

                if let existing {
                    Button("Eliminar esta fuente", role: .destructive) {
                        registry.remove(id: existing.id)
                        onDone()
                    }
                }
            }
        }
        .navigationTitle(existing == nil ? "Añadir un complemento" : "Complemento")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cerrar") { onDone() }
            }
        }
        .onAppear {
            if let existing {
                urlText = existing.baseUrl.hasSuffix("/manifest.json")
                    ? existing.baseUrl
                    : AddonClient.manifestURL(existing.baseUrl)
            }
        }
    }

    private func test() async {
        testing = true
        status = nil
        candidate = nil
        defer { testing = false }
        do {
            let built = try await registry.identifyAndBuild(url: urlText, existing: existing)
            let manifest = try await AddonClient.manifest(baseUrl: built.baseUrl)
            candidate = built
            status = "Conectado · \(manifest.displayName) · v\(manifest.version.isEmpty ? "?" : manifest.version)"
            statusGood = true
        } catch {
            status = error.localizedDescription
            statusGood = false
        }
    }
}

// MARK: - WebDAV / SMB editors (ajustes; sin cliente completo de archivos)

struct WebDavEditorView: View {
    @AppStorage("webdavUrl") private var webdavUrl = ""
    @AppStorage("webdavUsername") private var webdavUsername = ""
    @AppStorage("webdavPassword") private var webdavPassword = ""
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                TextField("URL del servidor", text: $webdavUrl)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("Usuario", text: $webdavUsername)
                    .textInputAutocapitalization(.never)
                SecureField("Contraseña", text: $webdavPassword)
            } footer: {
                Text("https://cloud.example.com/remote.php/dav/files/user/Music")
            }
            Section {
                Button("Probar") { Task { await test() } }
                if let status { Text(status).font(.caption) }
                Button("Desconectar", role: .destructive) {
                    webdavUrl = ""; webdavUsername = ""; webdavPassword = ""; status = nil
                }
            }
        }
        .navigationTitle("WebDAV")
    }

    private func test() async {
        guard let url = URL(string: webdavUrl), !webdavUrl.isEmpty else {
            status = "No se pudo conectar: URL vacía"
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.setValue("0", forHTTPHeaderField: "Depth")
        if !webdavUsername.isEmpty {
            let raw = "\(webdavUsername):\(webdavPassword)"
            let token = Data(raw.utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            status = (200...399).contains(code) ? "Conectado" : "No se pudo conectar: HTTP \(code)"
        } catch {
            status = "No se pudo conectar: \(error.localizedDescription)"
        }
    }
}

struct SmbEditorView: View {
    @AppStorage("smbHost") private var smbHost = ""
    @AppStorage("smbShare") private var smbShare = ""
    @AppStorage("smbUsername") private var smbUsername = ""
    @AppStorage("smbPassword") private var smbPassword = ""
    @AppStorage("smbBasePath") private var smbBasePath = ""
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                TextField("Host", text: $smbHost)
                    .textInputAutocapitalization(.never)
                TextField("Recurso (share)", text: $smbShare)
                    .textInputAutocapitalization(.never)
                TextField("Ruta base", text: $smbBasePath)
                    .textInputAutocapitalization(.never)
                TextField("Usuario", text: $smbUsername)
                    .textInputAutocapitalization(.never)
                SecureField("Contraseña", text: $smbPassword)
            }
            Section {
                Button("Probar") {
                    status = (smbHost.isEmpty || smbShare.isEmpty)
                        ? "No se pudo conectar: host o share vacíos"
                        : "Configuración guardada. El listado SMB completo llega en una siguiente pasada; la reproducción por complementos no lo usa."
                }
                if let status { Text(status).font(.caption) }
                Button("Desconectar", role: .destructive) {
                    smbHost = ""; smbShare = ""; smbUsername = ""; smbPassword = ""; smbBasePath = ""; status = nil
                }
            }
        }
        .navigationTitle("SMB")
    }
}
