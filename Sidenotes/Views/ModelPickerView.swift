import SwiftUI

/// Sélecteur de modèle : liste à jour chez le fournisseur, recherche, prix, et saisie libre.
struct ModelPickerView: View {
    let title: String
    let provider: ModelCatalog.Provider
    let kind: ModelCatalog.Kind
    @Binding var selection: String
    @State private var query = ""
    @State private var custom = ""
    private var catalog: ModelCatalog { ModelCatalog.shared }

    private var all: [ModelCatalog.Model] { catalog.list(provider, kind) }
    private var filtered: [ModelCatalog.Model] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? all : all.filter { $0.id.localizedCaseInsensitiveContains(q) || $0.name.localizedCaseInsensitiveContains(q) }
    }
    private var recommended: [ModelCatalog.Model] {
        let ids = ModelCatalog.builtIn(provider, kind)
        return filtered.filter { ids.contains($0.id) }
    }

    var body: some View {
        List {
            if !recommended.isEmpty {
                Section("Recommandés") { ForEach(recommended) { row($0) } }
            }
            Section("Tous les modèles (\(filtered.count))") {
                ForEach(filtered) { row($0) }
            }
            Section {
                HStack {
                    TextField("Autre (nom exact du modèle)", text: $custom)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Utiliser") { selection = custom.trimmingCharacters(in: .whitespaces); custom = "" }
                        .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let d = catalog.lastSuccess(provider) {
                        Text("Liste mise à jour \(d.formatted(.relative(presentation: .named))) depuis le fournisseur. Actualisée automatiquement chaque jour.")
                    } else {
                        Text("Liste par défaut : enregistre ta clé puis actualise pour voir tous les modèles disponibles.")
                    }
                    ForEach(catalog.errors, id: \.self) { Text($0).foregroundStyle(.orange) }
                }
            }
        }
        .searchable(text: $query, prompt: "Rechercher un modèle")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await catalog.refresh() } } label: {
                    if catalog.isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .accessibilityLabel("Actualiser la liste")
            }
        }
        .refreshable { await catalog.refresh() }
        .animation(Motion.snappy, value: filtered.map(\.id))
    }

    private func row(_ m: ModelCatalog.Model) -> some View {
        Button { selection = m.id } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.name).font(.body)
                    Text(m.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Text(ModelCatalog.priceLabel(m))
                        if m.kind == .text && m.readsImages { Label("lit les images", systemImage: "eye").labelStyle(.titleAndIcon) }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if selection == m.id {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.indigo)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .animation(Motion.bouncy, value: selection)
    }
}

/// Ligne de réglage qui ouvre le sélecteur.
struct ModelPickerRow: View {
    let label: String
    let provider: ModelCatalog.Provider
    let kind: ModelCatalog.Kind
    @Binding var selection: String

    var body: some View {
        NavigationLink {
            ModelPickerView(title: label, provider: provider, kind: kind, selection: $selection)
        } label: {
            LabeledContent(label) {
                Text(ModelCatalog.shared.list(provider, kind).first { $0.id == selection }?.name ?? selection)
                    .lineLimit(1)
            }
        }
    }
}
