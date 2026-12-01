import SwiftUI

/// Volet des pages, à gauche : miniatures, aller à une page, sélection multiple
/// (exporter, pivoter, supprimer…), appui long puis glisser pour réorganiser.
struct PagesSidebar: View {
    let model: NotebookEditorModel
    let onSelect: (Int) -> Void
    let onExport: (ExportFormat, [UUID]) -> Void
    let onClose: () -> Void

    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var confirmDelete = false

    private var orderedSelection: [UUID] { model.pageIDs.filter { selected.contains($0) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pages").font(.headline)
                Text("\(model.pageIDs.count)").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button(selecting ? "OK" : "Sélectionner") {
                    withAnimation(Motion.snappy) { selecting.toggle(); selected = [] }
                }
                .font(.subheadline.weight(.semibold))
                Button { onClose() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).frame(width: 30, height: 30)
                        .background(Theme.ink.opacity(0.1), in: Circle())
                }
                .accessibilityLabel("Fermer le volet des pages")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)

            List {
                ForEach(Array(model.pageIDs.enumerated()), id: \.element) { index, id in
                    row(index: index, id: id)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                }
                .onMove { from, to in withAnimation(Motion.snappy) { model.movePages(fromOffsets: from, toOffset: to) } }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)

            if selecting {
                actionBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Text("Maintiens une page puis glisse-la pour la déplacer.")
                    .font(.caption2).foregroundStyle(.secondary).padding(10)
            }
        }
        .frame(width: 230)
        .frame(maxHeight: .infinity)
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        .background(Theme.panel)          // volet uni (pas de flou)
        .environment(\.colorScheme, .light)
        .overlay(alignment: .trailing) { Divider() }
        .confirmationDialog("Supprimer \(selected.count) page\(selected.count > 1 ? "s" : "") ?", isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                model.deletePages(orderedSelection)
                selected = []
            }
        }
    }

    private func row(index: Int, id: UUID) -> some View {
        let isOn = selected.contains(id)
        let landscape = model.slide(id)?.isLandscape ?? false
        return HStack(alignment: .center, spacing: 10) {
            if selecting {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20)).foregroundStyle(isOn ? Color.indigo : Color.secondary)
                    .transition(.scale.combined(with: .opacity))
            }
            PageThumb(model: model, pageID: id)
                .aspectRatio(landscape ? PageMetrics.minHeight / PageMetrics.width : PageMetrics.width / PageMetrics.minHeight,
                             contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .stroke(index == model.currentPage || isOn ? Color.indigo : Color.gray.opacity(0.3),
                            lineWidth: index == model.currentPage || isOn ? 2.5 : 0.5))
                .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                .overlay(alignment: .bottomLeading) {
                    Text("\(index + 1)").font(.caption2.weight(.bold)).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.thinMaterial, in: Capsule()).padding(5)
                }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if selecting {
                withAnimation(Motion.snappy) { if isOn { selected.remove(id) } else { selected.insert(id) } }
            } else {
                onSelect(index)
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 4) {
            Menu {
                Button("PDF (vers GoodNotes)", systemImage: "doc.richtext") { onExport(.pdf, orderedSelection) }
                Button(ExportFormat.png.label, systemImage: ExportFormat.png.icon) { onExport(.png, orderedSelection) }
                Button(ExportFormat.native.label, systemImage: ExportFormat.native.icon) { onExport(.native, orderedSelection) }
            } label: { action("square.and.arrow.up", "Exporter") }
            Menu {
                Button("Portrait", systemImage: "rectangle.portrait") { model.setLandscape(false, pages: orderedSelection) }
                Button("Paysage", systemImage: "rectangle") { model.setLandscape(true, pages: orderedSelection) }
            } label: { action("rotate.right", "Pivoter") }
            Menu {
                Button("Tout sélectionner", systemImage: "checkmark.circle") { selected = Set(model.pageIDs) }
                Button("Dupliquer", systemImage: "plus.square.on.square") {
                    for id in orderedSelection { model.duplicatePage(id) }
                }
                Menu("Type de page", systemImage: "doc.text") {
                    ForEach(PaperStyle.allCases) { p in
                        Button(p.label, systemImage: p.icon) { for id in orderedSelection { model.setPaper(p, for: id) } }
                    }
                }
                Button("Supprimer", systemImage: "trash", role: .destructive) { confirmDelete = true }
            } label: { action("ellipsis.circle", "Plus") }
        }
        .disabled(selected.isEmpty)
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(Theme.lavender)
    }

    private func action(_ icon: String, _ label: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium))
            Text(label).font(.caption2.weight(.medium))
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
}
