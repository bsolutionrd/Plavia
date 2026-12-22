import SwiftUI

/// Orden y visibilidad del inicio. Una lista vacía es el orden del feed,
/// igual que `HomeLayout` en Android. Clave persistida: `home_layout`.
struct HomeSectionPref: Codable, Identifiable, Equatable {
    var key: String
    var title: String
    var visible: Bool
    var id: String { key }
}

enum HomeLayoutEngine {
    static let recents = "recents"

    static func shelfKey(_ title: String) -> String {
        "shelf:" + title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func keyForShelf(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.compare("Recents", options: .caseInsensitive) == .orderedSame
            || trimmed.compare("Recientes", options: .caseInsensitive) == .orderedSame {
            return recents
        }
        return shelfKey(title)
    }

    /// Títulos con los que YouTube manda el estante de Marcación rápida.
    static let speedDialTitles: [String] = [
        "Speed dial",
        "Panggilan cepat",
        "Quay số nhanh",
        "スピードダイヤル",
        "스피드 다이얼",
        "Listen again",
        "Nghe lại",
        "もう一度聴く",
        "Dengarkan lagi",
        "Putar ulang",
        "다시 듣기",
        "Volver a escuchar",
        "Escuchar de nuevo",
        "Escuchar otra vez"
    ]

    static func isSpeedDialSource(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return speedDialTitles.contains { $0.compare(trimmed, options: .caseInsensitive) == .orderedSame }
    }

    static func distinct(_ rows: [HomeSectionPref]) -> [HomeSectionPref] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.key).inserted }
    }

    static func arrange(saved: [HomeSectionPref], natural: [HomeSectionPref]) -> [HomeSectionPref] {
        let rows = distinct(natural)
        if saved.isEmpty { return rows.filter(\.visible) }
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0) })
        let arranged = distinct(saved).compactMap { savedRow -> HomeSectionPref? in
            guard var naturalRow = byKey[savedRow.key] else { return nil }
            naturalRow.visible = savedRow.visible
            return naturalRow
        }
        let known = Set(arranged.map(\.key))
        let unseen = rows.filter { !known.contains($0.key) && $0.visible }
        return arranged.filter(\.visible) + unseen
    }

    static func editable(saved: [HomeSectionPref], natural: [HomeSectionPref]) -> [HomeSectionPref] {
        let rows = distinct(natural)
        if saved.isEmpty { return rows }
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0) })
        let kept = distinct(saved).map { pref -> HomeSectionPref in
            guard var live = byKey[pref.key] else { return pref }
            live.visible = pref.visible
            return live
        }
        let known = Set(kept.map(\.key))
        return kept + rows.filter { !known.contains($0.key) }
    }

    /// Sube Marcación rápida al inicio si el usuario aún no la colocó.
    static func leading(_ rows: [HomeSectionPref], key: String?, alreadyPlaced: Bool) -> [HomeSectionPref] {
        guard let key, !alreadyPlaced, let index = rows.firstIndex(where: { $0.key == key }), index > 0 else {
            return rows
        }
        var copy = rows
        let row = copy.remove(at: index)
        copy.insert(row, at: 0)
        return copy
    }
}

@MainActor
final class HomeLayoutStore: ObservableObject {
    static let shared = HomeLayoutStore()

    @Published private(set) var sections: [HomeSectionPref] = []
    @Published private(set) var snapshot: [HomeSectionPref] = []

    private let layoutKey = "home_layout"
    private let snapshotKey = "home_layout_snapshot"

    private init() {
        if let data = UserDefaults.standard.data(forKey: layoutKey),
           let decoded = try? JSONDecoder().decode([HomeSectionPref].self, from: data) {
            sections = decoded
        }
        if let data = UserDefaults.standard.data(forKey: snapshotKey),
           let decoded = try? JSONDecoder().decode([HomeSectionPref].self, from: data) {
            snapshot = decoded
        }
    }

    func arrange(_ natural: [HomeSectionPref]) -> [HomeSectionPref] {
        HomeLayoutEngine.arrange(saved: sections, natural: natural)
    }

    var editable: [HomeSectionPref] {
        let natural = snapshot.isEmpty ? Self.fallback : snapshot
        return HomeLayoutEngine.editable(saved: sections, natural: natural)
    }

    func remember(_ natural: [HomeSectionPref]) {
        let unique = HomeLayoutEngine.distinct(natural)
        guard unique != snapshot else { return }
        snapshot = unique
        if let data = try? JSONEncoder().encode(unique) {
            UserDefaults.standard.set(data, forKey: snapshotKey)
        }
    }

    func setVisible(key: String, _ visible: Bool) {
        var next = editable
        guard let index = next.firstIndex(where: { $0.key == key }) else { return }
        next[index].visible = visible
        replace(next)
    }

    func move(from offsets: IndexSet, to offset: Int) {
        var next = editable
        next.move(fromOffsets: offsets, toOffset: offset)
        replace(next)
    }

    func replace(_ next: [HomeSectionPref]) {
        sections = HomeLayoutEngine.distinct(next)
        persistLayout()
    }

    func restoreDefault() {
        sections = []
        persistLayout()
    }

    private func persistLayout() {
        if let data = try? JSONEncoder().encode(sections) {
            UserDefaults.standard.set(data, forKey: layoutKey)
        }
    }

    private static let fallback: [HomeSectionPref] = [
        HomeSectionPref(key: "daily_mix", title: "Tu mezcla del día", visible: true),
        HomeSectionPref(key: "moods", title: "Estados de ánimo y géneros", visible: true)
    ]
}

struct CustomizeHomeSheet: View {
    @ObservedObject private var store = HomeLayoutStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L10n.text("customize_home_subtitle"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Section {
                    ForEach(store.editable) { section in
                        Toggle(isOn: Binding(
                            get: { section.visible },
                            set: { store.setVisible(key: section.key, $0) }
                        )) {
                            Text(section.title)
                        }
                    }
                    .onMove { offsets, destination in
                        store.move(from: offsets, to: destination)
                    }
                }
                Section {
                    Button(L10n.text("restore_default")) {
                        store.restoreDefault()
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(L10n.text("customize_home"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
    }
}
