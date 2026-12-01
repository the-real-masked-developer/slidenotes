import SwiftUI

// MARK: - Forme d'onglet (façon navigateur)

/// Onglet aux coins hauts arrondis, avec de petits arrondis évasés en bas qui le relient à la barre d'outils.
struct ChromeTabShape: Shape {
    var radius: CGFloat = 9
    var flare: CGFloat = 7

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX - flare, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - flare), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addQuadCurve(to: CGPoint(x: r.minX + radius, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + radius), control: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - flare))
        p.addQuadCurve(to: CGPoint(x: r.maxX + flare, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Éléments communs des fenêtres maison

private struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.bold)).tracking(0.6).foregroundStyle(Theme.ink.opacity(0.6))
            content
        }
    }
}

private struct PanelRow: View {
    let icon: String
    let title: String
    var destructive = false
    var trailing: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).frame(width: 24)
                Text(title).font(.body)
                Spacer(minLength: 0)
                if let trailing { Text(trailing).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.55)) }
            }
            .foregroundStyle(destructive ? Color(hex: "#B23A48") : Theme.ink)
            .padding(.horizontal, 12).frame(height: 44)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

// MARK: - Ajouter une page

/// Ajout de page visuel : type de papier et couleur du papier, avec un mini aperçu dans chaque choix.
struct AddPagePanel: View {
    let model: NotebookEditorModel
    let onImage: () -> Void
    let onPDF: () -> Void
    let onDone: () -> Void
    @State private var tone: PaperTone = .defaultTone

    private let columns = [GridItem(.adaptive(minimum: 74), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Nouvelle page après celle-ci").font(.headline).foregroundStyle(Theme.ink)

                PanelSection(title: "Couleur du papier") {
                    HStack(spacing: 10) {
                        ForEach(PaperTone.allCases) { t in
                            Button { withAnimation(Motion.snappy) { tone = t } } label: {
                                VStack(spacing: 5) {
                                    PaperBackground(style: .blank, tone: t)
                                        .frame(width: 44, height: 30)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .overlay(RoundedRectangle(cornerRadius: 6)
                                            .stroke(tone == t ? Theme.ink : Theme.ink.opacity(0.2), lineWidth: tone == t ? 2.5 : 1))
                                    Text(t.label).font(.caption2.weight(tone == t ? .bold : .regular))
                                }
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                }

                PanelSection(title: "Type de papier") {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(PaperStyle.allCases) { p in
                            tile(p.label) {
                                ZStack {
                                    PaperBackground(style: p, tone: tone)
                                        .frame(width: PageMetrics.width, height: PageMetrics.minHeight)
                                        .scaleEffect(0.1)
                                        .frame(width: 60, height: 84)
                                    if p == .keyboard {
                                        Text("Aa").font(.system(size: 20, weight: .bold, design: .serif)).foregroundStyle(Theme.ink)
                                    }
                                }
                            } action: {
                                model.addBlankPage(p, tone: tone)
                                onDone()
                            }
                        }
                    }
                }

                PanelSection(title: "Importer") {
                    HStack(spacing: 12) {
                        tile("Image") {
                            Image(systemName: "photo").font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.ink)
                                .frame(width: 60, height: 84).background(Theme.card)
                        } action: { onImage() }
                        tile("PDF") {
                            Image(systemName: "doc.richtext").font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.ink)
                                .frame(width: 60, height: 84).background(Theme.card)
                        } action: { onPDF() }
                    }
                }
            }
            .padding(18)
        }
        .frame(width: 360)
        .frame(maxHeight: 560)
        .onAppear {
            tone = model.document?.defaultTone.flatMap(PaperTone.init(rawValue:)) ?? .defaultTone
        }
    }

    private func tile<P: View>(_ label: String, @ViewBuilder preview: () -> P, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                preview()
                    .frame(width: 60, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.ink.opacity(0.25), lineWidth: 1))
                    .shadow(color: Theme.ink.opacity(0.12), radius: 3, y: 1)
                Text(label).font(.caption.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(PressStyle())
    }
}

// MARK: - Plus d'options

enum MoreAction { case ai, pageText, flashcards, exportNew, exportPNG, exportNative, search, rename, deletePage, newTab }

struct MorePanel: View {
    @Bindable var model: NotebookEditorModel
    let compact: Bool
    let action: (MoreAction) -> Void
    @Environment(LibraryStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PanelSection(title: "Cette page") {
                    PanelRow(icon: "sparkles", title: "Assistant IA") { action(.ai) }
                    if model.currentPageID.flatMap(model.slide)?.hasPhoto == true {
                        PanelRow(icon: "text.viewfinder", title: "Texte & rognage de la diapo") { action(.pageText) }
                    }
                    paperChooser
                    if let id = model.currentPageID, model.slide(id)?.isCover == false {
                        let land = model.slide(id)?.isLandscape ?? false
                        PanelRow(icon: land ? "rectangle.portrait" : "rectangle",
                                 title: land ? "Passer en portrait" : "Passer en paysage") { model.setLandscape(!land, pages: [id]) }
                    }
                    PanelRow(icon: "plus.square.on.square", title: "Dupliquer la page") {
                        if let id = model.currentPageID { model.duplicatePage(id) }
                    }
                    PanelRow(icon: "trash", title: "Supprimer la page", destructive: true) { action(.deletePage) }
                }

                PanelSection(title: "Carnet") {
                    PanelRow(icon: "rectangle.on.rectangle.angled", title: "Flashcards") { action(.flashcards) }
                    if compact { PanelRow(icon: "magnifyingglass", title: "Rechercher") { action(.search) } }
                    PanelRow(icon: "plus.rectangle.on.rectangle", title: "Ouvrir un autre carnet") { action(.newTab) }
                    PanelRow(icon: "pencil", title: "Renommer") { action(.rename) }
                    toggleRow("Page de couverture", icon: "book.closed", isOn: Binding(
                        get: { store.hasCoverPage(model.docID) },
                        set: { on in model.saveNow(); store.setCoverPage(on, for: model.docID); model.reload() }))
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Défilement des pages", systemImage: "scroll").font(.subheadline.weight(.medium))
                        Picker("Défilement", selection: Binding(get: { model.horizontalScroll }, set: { model.horizontalScroll = $0 })) {
                            Text("Vertical").tag(false)
                            Text("Horizontal").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    toggleRow("Dessiner avec le doigt", icon: "hand.draw", isOn: $model.fingerDrawing)
                }

                PanelSection(title: "Exporter") {
                    PanelRow(icon: "square.and.arrow.up.on.square", title: "Nouvelles pages vers GoodNotes",
                             trailing: "\(store.newPagesCount(model.docID))") { action(.exportNew) }
                    PanelRow(icon: ExportFormat.png.icon, title: ExportFormat.png.label) { action(.exportPNG) }
                    PanelRow(icon: ExportFormat.native.icon, title: ExportFormat.native.label) { action(.exportNative) }
                }
            }
            .padding(18)
        }
        .foregroundStyle(Theme.ink)
        .frame(width: 340)
        .frame(maxHeight: 620)
    }

    private func toggleRow(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Label(title, systemImage: icon).font(.body) }
            .padding(.horizontal, 12).frame(height: 44)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Papier de la page affichée : motif et couleur, en mini aperçus.
    @ViewBuilder
    private var paperChooser: some View {
        if let id = model.currentPageID, let slide = model.slide(id), !slide.isCover {
            let spec = PaperSpec.of(slide, in: model.document)
            VStack(alignment: .leading, spacing: 8) {
                Label("Papier de la page", systemImage: "doc.text").font(.subheadline.weight(.medium))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(PaperStyle.allCases) { p in
                            Button { model.setPaper(p, for: id) } label: {
                                PaperBackground(style: p, tone: spec.tone)
                                    .frame(width: PageMetrics.width, height: PageMetrics.minHeight)
                                    .scaleEffect(0.06).frame(width: 36, height: 50)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4)
                                        .stroke(spec.style == p ? Theme.ink : Theme.ink.opacity(0.2), lineWidth: spec.style == p ? 2 : 1))
                                    .overlay { if p == .keyboard { Text("Aa").font(.system(size: 12, weight: .bold, design: .serif)) } }
                            }
                            .accessibilityLabel(p.label)
                        }
                        Divider().frame(height: 36)
                        ForEach(PaperTone.allCases) { t in
                            Button { model.setPaper(nil, tone: t, for: id) } label: {
                                PaperBackground(style: .blank, tone: t)
                                    .frame(width: 30, height: 30)
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(spec.tone == t ? Theme.ink : Theme.ink.opacity(0.2), lineWidth: spec.tone == t ? 2 : 1))
                            }
                            .accessibilityLabel(t.label)
                        }
                    }
                    .padding(2)
                }
            }
            .padding(12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

// MARK: - Couleurs rapides et palettes

/// Toutes les couleurs rapides (modifier, ajouter avec le sélecteur complet et sa pipette, supprimer) et les palettes.
/// Modifier une palette intégrée en crée une copie personnelle ; une palette personnelle est modifiée directement.
struct QuickColorsPanel: View {
    @Bindable var model: NotebookEditorModel
    let highlighter: Bool
    @State private var editing = false
    @State private var newColor = Color(hex: "#5B6472")
    private var palettes: PaletteStore { PaletteStore.shared }
    private let columns = Array(repeating: GridItem(.fixed(38), spacing: 10), count: 6)

    private var colors: [String] { highlighter ? model.highlighterColors : model.penColors }
    private var selected: Int {
        get { highlighter ? model.highlighterColorIndex : model.penColorIndex }
    }
    private func select(_ i: Int) {
        if highlighter { model.highlighterColorIndex = i } else { model.penColorIndex = i }
    }
    private var currentPaletteID: UUID? { highlighter ? model.highlighterPaletteID : model.penPaletteID }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Couleurs rapides").font(.headline)
                    Spacer()
                    Button(editing ? "OK" : "Supprimer…") { withAnimation(Motion.snappy) { editing.toggle() } }
                        .font(.subheadline.weight(.semibold))
                }
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(Array(colors.enumerated()), id: \.offset) { i, hex in
                        Circle().fill(Color(hex: hex))
                            .frame(width: 34, height: 34)
                            .overlay(Circle().stroke(Color.gray.opacity(0.35), lineWidth: 0.5))
                            .overlay(Circle().stroke(Theme.ink, lineWidth: selected == i && !editing ? 2.5 : 0).padding(-4))
                            .overlay(alignment: .topTrailing) {
                                if editing && colors.count > 1 {
                                    Image(systemName: "minus.circle.fill").font(.system(size: 16))
                                        .foregroundStyle(.white, Color(hex: "#B23A48"))
                                        .offset(x: 5, y: -5)
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                            .onTapGesture {
                                if editing {
                                    guard colors.count > 1 else { return }
                                    withAnimation(Motion.snappy) { model.editQuickColors(highlighter: highlighter) { $0.remove(at: i) } }
                                } else {
                                    select(i)
                                }
                            }
                            .accessibilityLabel(editing ? "Supprimer la couleur \(i + 1)" : "Couleur \(i + 1)")
                    }
                }

                VStack(spacing: 10) {
                    ColorPicker(selection: Binding(
                        get: { Color(hex: colors[min(selected, colors.count - 1)]) },
                        set: { c in let i = selected; model.editQuickColors(highlighter: highlighter) { $0[i] = c.hexString } }),
                                supportsOpacity: false) {
                        Label("Modifier la couleur choisie", systemImage: "eyedropper")
                    }
                    HStack {
                        ColorPicker(selection: $newColor, supportsOpacity: false) {
                            Label("Nouvelle couleur", systemImage: "plus.circle")
                        }
                        Button("Ajouter") {
                            withAnimation(Motion.snappy) {
                                model.editQuickColors(highlighter: highlighter) { $0.append(newColor.hexString) }
                                select(colors.count - 1)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Theme.ink, in: Capsule())
                        .foregroundStyle(Theme.panel)
                    }
                    Text("Le sélecteur de couleur contient une pipette pour prendre une couleur à l'écran.")
                        .font(.caption2).foregroundStyle(Theme.ink.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    Text("Palettes").font(.headline)
                    Text("Touche une palette : elle remplace toutes tes couleurs rapides. Modifier une palette intégrée crée ta propre palette.")
                        .font(.caption2).foregroundStyle(Theme.ink.opacity(0.6))
                    ForEach(palettes.all) { p in
                        Button { withAnimation(Motion.snappy) { model.applyPalette(p, highlighter: highlighter) } } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        Text(p.name).font(.subheadline.weight(.semibold))
                                        if !p.builtIn {
                                            Text("PERSO").font(.system(size: 9, weight: .heavy))
                                                .padding(.horizontal, 5).padding(.vertical, 2)
                                                .background(Theme.lavender, in: Capsule())
                                        }
                                    }
                                    HStack(spacing: 3) {
                                        ForEach(Array(p.colors.prefix(12).enumerated()), id: \.offset) { _, h in
                                            Circle().fill(Color(hex: h)).frame(width: 14, height: 14)
                                                .overlay(Circle().stroke(Color.gray.opacity(0.3), lineWidth: 0.5))
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                                if currentPaletteID == p.id {
                                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18))
                                }
                            }
                            .padding(10)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                        .contextMenu {
                            if !p.builtIn {
                                Button("Supprimer la palette", systemImage: "trash", role: .destructive) { palettes.delete(p.id) }
                            }
                        }
                    }
                    Button {
                        let n = palettes.custom.count + 1
                        let p = palettes.create(named: "Ma palette \(n)", colors: colors)
                        if highlighter { model.highlighterPaletteID = p.id } else { model.penPaletteID = p.id }
                    } label: {
                        Label("Enregistrer ces couleurs comme palette", systemImage: "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .background(Theme.lavender, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(18)
        }
        .foregroundStyle(Theme.ink)
        .frame(width: 340)
        .frame(maxHeight: 620)
    }
}
