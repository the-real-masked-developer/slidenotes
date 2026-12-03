import SwiftUI

/// Tableaux en cours d'édition (outil Texte) : toucher une case pour écrire, barre au-dessus du tableau pour
/// ajouter ou retirer des lignes et colonnes, le déplacer ou le supprimer.
struct TableEditorLayer: View {
    let model: NotebookEditorModel
    let pageID: UUID
    @FocusState private var focused: NotebookEditorModel.CellRef?
    @State private var dragStart: [UUID: CGPoint] = [:]

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(model.tables(pageID)) { t in
                VStack(alignment: .leading, spacing: 4) {
                    toolbar(t)
                        .scaleEffect(1 / max(model.viewZoom, 0.05), anchor: .bottomLeading)   // taille d'écran constante
                    TableGrid(table: t, cell: { r, c in
                        TextField("", text: binding(t.id, r, c), axis: .vertical)
                            .font(.system(size: t.fontSize, weight: (t.headerRow && r == 0) ? .semibold : .regular))
                            .foregroundStyle(.black)
                            .focused($focused, equals: NotebookEditorModel.CellRef(table: t.id, row: r, column: c))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(PageTable.padding)
                            .contentShape(Rectangle())
                            .onTapGesture { focused = NotebookEditorModel.CellRef(table: t.id, row: r, column: c) }
                    })
                    // Quand une cellule est active, son appui long reste réservé à la
                    // sélection de texte. Sinon maintenir puis déplacer depuis la grille.
                    .simultaneousGesture(tableMove(t), including: focused?.table == t.id ? .subviews : .all)
                }
                .offset(x: t.origin.x, y: t.origin.y - 34)
            }
        }
        .onChange(of: model.focusTableCell) { _, ref in
            if let ref { DispatchQueue.main.async { focused = ref; model.focusTableCell = nil } }
        }
        .onAppear {
            if let ref = model.focusTableCell { DispatchQueue.main.async { focused = ref; model.focusTableCell = nil } }
        }
        .onDisappear { model.setObjectDrag(false); model.flushTables() }
    }

    private func tableMove(_ t: PageTable) -> some Gesture {
        LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: DragGesture(minimumDistance: 4, coordinateSpace: .named("tablepage")))
            .onChanged { value in
                guard case .second(true, let drag?) = value, focused?.table != t.id else { return }
                let start = dragStart[t.id] ?? t.origin
                if dragStart[t.id] == nil { dragStart[t.id] = t.origin; model.setObjectDrag(true) }
                model.updateTable(t.id, on: pageID) {
                    $0.origin = CGPoint(x: max(0, start.x + drag.translation.width),
                                        y: max(0, start.y + drag.translation.height))
                }
            }
            .onEnded { _ in
                guard dragStart.removeValue(forKey: t.id) != nil else { return }
                model.setObjectDrag(false)
                model.fitIntoPage(pageID, only: [t.id])
                model.flushTables()
            }
    }

    private func binding(_ id: UUID, _ r: Int, _ c: Int) -> Binding<String> {
        Binding(get: {
            guard let t = model.tables(pageID).first(where: { $0.id == id }), t.cells.indices.contains(r),
                  t.cells[r].indices.contains(c) else { return "" }
            return t.cells[r][c]
        }, set: { v in
            model.updateTable(id, on: pageID) { t in
                guard t.cells.indices.contains(r), t.cells[r].indices.contains(c) else { return }
                t.cells[r][c] = v
            }
        })
    }

    private func toolbar(_ t: PageTable) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 13, weight: .bold))
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .named("tablepage"))
                    .onChanged { v in
                        let start = dragStart[t.id] ?? t.origin
                        if dragStart[t.id] == nil { dragStart[t.id] = t.origin }
                        model.updateTable(t.id, on: pageID) {
                            $0.origin = CGPoint(x: max(0, start.x + v.translation.width), y: max(0, start.y + v.translation.height))
                        }
                    }
                    .onEnded { _ in dragStart[t.id] = nil; model.flushTables() })
                .accessibilityLabel("Déplacer le tableau")
            Divider().frame(height: 18)
            button("plus.rectangle", "Ajouter une ligne") {
                model.updateTable(t.id, on: pageID) { $0.cells.append(Array(repeating: "", count: $0.columns)) }
            }
            button("minus.rectangle", "Retirer la dernière ligne") {
                model.updateTable(t.id, on: pageID) { if $0.rows > 1 { $0.cells.removeLast() } }
            }
            .disabled(t.rows <= 1)
            button("plus.rectangle.portrait", "Ajouter une colonne") {
                model.updateTable(t.id, on: pageID) { tb in
                    let w = (tb.width / CGFloat(tb.columns + 1)).rounded()
                    tb.columnWidths = Array(repeating: w, count: tb.columns + 1)
                    for i in tb.cells.indices { tb.cells[i].append("") }
                }
            }
            button("minus.rectangle.portrait", "Retirer la dernière colonne") {
                model.updateTable(t.id, on: pageID) { tb in
                    guard tb.columns > 1 else { return }
                    let total = tb.width
                    tb.columnWidths = Array(repeating: (total / CGFloat(tb.columns - 1)).rounded(), count: tb.columns - 1)
                    for i in tb.cells.indices { tb.cells[i].removeLast() }
                }
            }
            .disabled(t.columns <= 1)
            button(t.headerRow ? "rectangle.topthird.inset.filled" : "rectangle", "Ligne d'en-tête") {
                model.updateTable(t.id, on: pageID) { $0.headerRow.toggle() }
            }
            Divider().frame(height: 18)
            button("trash", "Supprimer le tableau") { model.deleteTable(t.id, on: pageID) }
                .foregroundStyle(Color(hex: "#B23A48"))
        }
        .padding(.horizontal, 6).frame(height: 30)
        .background(Theme.floating, in: Capsule())
        .overlay(Capsule().stroke(Theme.floatingBorder, lineWidth: 1))
        .foregroundStyle(Theme.ink)
        .environment(\.colorScheme, .light)
    }

    private func button(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Choisir la taille d'un nouveau tableau (comme dans un traitement de texte) : toucher ou glisser sur la grille.
struct TableSizePicker: View {
    let onPick: (_ rows: Int, _ columns: Int, _ header: Bool, _ headerHex: String) -> Void
    @State private var rows = 3
    @State private var columns = 3
    @State private var header = true
    @State private var headerHex = "#9C8FC9"
    private let maxRows = 8, maxColumns = 6
    private let cell = CGSize(width: 30, height: 22), gap: CGFloat = 4
    private let headerColors = ["#9C8FC9", "#2E5BBA", "#1F7A6D", "#C2502E", "#D9A441", "#5B6472"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Tableau", systemImage: "tablecells").font(.headline)
                Spacer()
                Text("\(rows) × \(columns)").font(.headline.monospacedDigit())
                    .contentTransition(.numericText())
                    .animation(Motion.snappy, value: rows * 10 + columns)
            }
            VStack(spacing: gap) {
                ForEach(1...maxRows, id: \.self) { r in
                    HStack(spacing: gap) {
                        ForEach(1...maxColumns, id: \.self) { c in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(r <= rows && c <= columns
                                      ? (header && r == 1 ? Color(hex: headerHex) : Theme.ink.opacity(0.75))
                                      : Theme.card)
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.ink.opacity(0.25), lineWidth: 0.5))
                                .frame(width: cell.width, height: cell.height)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            // Toucher ou glisser le doigt : la sélection suit le doigt.
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let c = Int(v.location.x / (cell.width + gap)) + 1
                let r = Int(v.location.y / (cell.height + gap)) + 1
                let nr = min(max(r, 1), maxRows), nc = min(max(c, 1), maxColumns)
                if nr != rows || nc != columns { rows = nr; columns = nc; UISelectionFeedbackGenerator().selectionChanged() }
            })
            Toggle(isOn: $header.animation(Motion.snappy)) { Label("Ligne d'en-tête", systemImage: "rectangle.topthird.inset.filled") }
            if header {
                HStack(spacing: 8) {
                    ForEach(headerColors, id: \.self) { hex in
                        Circle().fill(Color(hex: hex)).frame(width: 24, height: 24)
                            .overlay(Circle().stroke(Theme.ink, lineWidth: headerHex == hex ? 2.5 : 0).padding(-3))
                            .onTapGesture { headerHex = hex }
                    }
                }
            }
            Button { onPick(rows, columns, header, headerHex) } label: {
                Text("Insérer le tableau").font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(Theme.ink, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Theme.panel)
            }
            .buttonStyle(PressStyle())
        }
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        .padding(18)
        .frame(width: 270)
    }
}
