import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

extension NotebookEditorModel {
    // MARK: Tableaux

    func tables(_ page: UUID) -> [PageTable] { draftTablesOnPage(page) ?? slide(page)?.tables ?? [] }

    func setTables(_ list: [PageTable], on page: UUID) {
        setTableDraft(list, on: page)
        scheduleTableSave()
    }

    private func scheduleTableSave() {
        tableSaveTask?.cancel()
        tableSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            guard let self, self.directDragPreview == nil || self.selection?.tables.isEmpty != false else { return }
            _ = await self.saveNowOffMain()
        }
    }

    func flushTables() {
        tableSaveTask?.cancel()
        // Un tableau soulevé appartient encore à sa page avant le dépôt.
        guard directDragPreview == nil || selection?.tables.isEmpty != false else { return }
        let drafts = tableDrafts
        for (page, list) in drafts { store.setTables(list, page: page, in: docID) }
        tableDrafts = [:]
        relayout()
    }

    /// Nouveau tableau sur la page affichée, sous ce qui s'y trouve déjà.
    func insertTable(rows: Int, columns: Int, header: Bool = true, headerHex: String? = nil) {
        guard let page = currentPageID else { return }
        let m = PageMetrics.margin
        let width = (slide(page)?.pageWidth ?? PageMetrics.width) - 2 * m
        var bottom = m
        bottom = max(bottom, (pagePhotos[page] ?? []).map(\.frame.maxY).max().map { $0 + 16 } ?? m)
        bottom = max(bottom, (pageImages[page] ?? []).map(\.frame.maxY).max().map { $0 + 16 } ?? m)
        bottom = max(bottom, tables(page).map(\.frame.maxY).max().map { $0 + 16 } ?? m)
        var table = PageTable.make(rows: rows, columns: columns, at: CGPoint(x: m, y: bottom), width: width)
        table.headerRow = header
        table.headerHex = headerHex
        setTables(tables(page) + [table], on: page)
        fitIntoPage(page, only: [table.id])      // page pleine : remonté dans la page
        flushTables()
        commit()
        // Ne pas changer l’outil ni ouvrir le clavier à la création.
        toast = "Tableau ajouté · outil Texte pour écrire dans une case"
    }

    /// Poignée de maintien-déplacement en mode Texte : pas de mutation avant le dépôt.
    func moveTable(_ id: UUID, on page: UUID, by delta: CGSize) {
        guard delta.width.isFinite, delta.height.isFinite,
              hypot(delta.width, delta.height) > 3,
              tables(page).contains(where: { $0.id == id }) else { return }
        updateTable(id, on: page) {
            $0.origin.x += delta.width
            $0.origin.y += delta.height
        }
        fitIntoPage(page, only: [id])
        flushTables()
        commit()
    }

    func updateTable(_ id: UUID, on page: UUID, _ change: (inout PageTable) -> Void) {
        if !hasTableDraft(on: page) {
            var list = slide(page)?.tables ?? []
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            let previous = list[i]
            change(&list[i])
            if previous != list[i] { setTables(list, on: page) }
        } else if updateDraftTable(id, on: page, change) {
            scheduleTableSave()
        }
    }

    func deleteTable(_ id: UUID, on page: UUID) {
        setTables(tables(page).filter { $0.id != id }, on: page)
        flushTables()
    }

}
