import SwiftUI
import UIKit

/// Clon de Android `SupportSheet.kt`.
enum SupportMail {
    static let address = "soporte@perezsystems.com"
    static let subjectLimit = 120
    static let messageLimit = 5_000
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#
    )

    static func isEmail(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return emailRegex.firstMatch(in: trimmed, range: range) != nil
    }

    static func sourceName(label: String, fallback: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let unsafe = trimmed.contains("://") || trimmed.contains("@") || trimmed.contains("?")
            || trimmed.contains("=")
            || trimmed.range(of: #"(?i)(token|key|password|secret)"#, options: .regularExpression) != nil
        return (trimmed.isEmpty || unsafe) ? fallback : trimmed
    }

    static func diagnostics(
        versionName: String,
        versionCode: String,
        model: String,
        systemName: String,
        systemVersion: String,
        language: String,
        sources: [String]
    ) -> String {
        var lines = [
            "App: Plavia",
            "Version: \(versionName) (\(versionCode))",
            "Model: \(model)",
            "\(systemName): \(systemVersion)",
            "Language: \(language)",
            "Sources: \(sources.isEmpty ? "—" : sources.joined(separator: ", "))"
        ]
        return lines.joined(separator: "\n")
    }

    static func body(name: String, email: String, message: String, diagnostics: String?) -> String {
        var s = "Nombre: \(name.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        s += "Correo: \(email.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
        s += message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let diagnostics {
            s += "\n\n— Información técnica —\n"
            s += diagnostics
        }
        return s
    }

    static func mailtoURL(subject: String, body: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = address
        comps.queryItems = [
            URLQueryItem(name: "subject", value: "[Plavia iOS] \(subject)"),
            URLQueryItem(name: "body", value: body)
        ]
        return comps.url
    }
}

struct SupportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var sources = SourceRegistry.shared

    @State private var name = ""
    @State private var email = ""
    @State private var subject = ""
    @State private var message = ""
    @State private var attachDiagnostics = true
    @State private var emailTouched = false
    @State private var subjectTouched = false
    @State private var messageTouched = false
    @State private var noMailApp = false

    var onMailOpening: () -> Void = {}
    var onMailCancelled: () -> Void = {}

    private var emailValid: Bool { SupportMail.isEmail(email) }
    private var subjectValid: Bool {
        let t = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.count <= SupportMail.subjectLimit
    }
    private var messageValid: Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var canSend: Bool { emailValid && subjectValid && messageValid }

    private var diagnosticsText: String? {
        guard attachDiagnostics else { return nil }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        let device = UIDevice.current
        let model = [device.model, device.name].filter { !$0.isEmpty }.joined(separator: " ")
        let src = sources.configs.filter(\.enabled).map {
            SupportMail.sourceName(label: $0.label, fallback: $0.kind.label)
        }
        return SupportMail.diagnostics(
            versionName: version,
            versionCode: build,
            model: model.isEmpty ? device.model : model,
            systemName: "iOS",
            systemVersion: device.systemVersion,
            language: Locale.current.identifier,
            sources: Array(Set(src)).sorted()
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nombre", text: $name)
                    TextField("Correo", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: email) { _ in }
                        .onSubmit { emailTouched = true }
                    if emailTouched && !email.trimmingCharacters(in: .whitespaces).isEmpty && !emailValid {
                        Text("Escribe un correo válido").font(.caption).foregroundColor(.red)
                    }
                    TextField("Asunto", text: $subject)
                        .onChange(of: subject) { v in
                            if v.count > SupportMail.subjectLimit {
                                subject = String(v.prefix(SupportMail.subjectLimit))
                            }
                        }
                    if subjectTouched && !subjectValid {
                        Text("El asunto es obligatorio").font(.caption).foregroundColor(.red)
                    }
                    TextField("Mensaje", text: $message, axis: .vertical)
                        .lineLimit(4...10)
                        .onChange(of: message) { v in
                            if v.count > SupportMail.messageLimit {
                                message = String(v.prefix(SupportMail.messageLimit))
                            }
                        }
                    Text("\(message.count) / \(SupportMail.messageLimit)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if messageTouched && !messageValid {
                        Text("El mensaje es obligatorio").font(.caption).foregroundColor(.red)
                    }
                    Toggle("Adjuntar información técnica", isOn: $attachDiagnostics)
                }
                Section {
                    Button("Enviar") { send() }
                        .disabled(!canSend)
                }
            }
            .navigationTitle("Soporte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
            .onAppear(perform: prefill)
            .alert("No hay ninguna app de correo", isPresented: $noMailApp) {
                Button("Copiar dirección") {
                    UIPasteboard.general.string = SupportMail.address
                }
                Button("Copiar mensaje") {
                    UIPasteboard.general.string = currentBody()
                    clearForm()
                    noMailApp = false
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Escríbenos a \(SupportMail.address) desde otro dispositivo, o copia la dirección y el mensaje.")
            }
        }
    }

    private func prefill() {
        let profile = account.accountName.isEmpty ? account.channelName : account.accountName
        name = profile
        // YouTube session no expone correo; el usuario lo escribe (Android usa Account.email si hay).
        if email.isEmpty { email = "" }
        subject = ""
        message = ""
        attachDiagnostics = true
        emailTouched = false
        subjectTouched = false
        messageTouched = false
        // QA: rellenar formulario para capturas (sin persistir).
        if UserDefaults.standard.bool(forKey: "debugFillSupport") {
            UserDefaults.standard.set(false, forKey: "debugFillSupport")
            if name.isEmpty { name = "Luis Pérez" }
            email = "luis@perezsystems.com"
            subject = "Prueba de calidad y soporte"
            message = "Mensaje de verificación del formulario de Soporte en iOS."
        }
    }

    private func clearForm() { prefill() }

    private func currentBody() -> String {
        SupportMail.body(name: name, email: email, message: message, diagnostics: diagnosticsText)
    }

    private func send() {
        emailTouched = true
        subjectTouched = true
        messageTouched = true
        guard canSend else { return }
        let body = currentBody()
        let subj = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = SupportMail.mailtoURL(subject: subj, body: body) else {
            noMailApp = true
            return
        }
        onMailOpening()
        UIApplication.shared.open(url, options: [:]) { success in
            DispatchQueue.main.async {
                if success {
                    clearForm()
                    dismiss()
                } else {
                    onMailCancelled()
                    noMailApp = true
                }
            }
        }
    }
}
