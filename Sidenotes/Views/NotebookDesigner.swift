import SwiftUI

// MARK: - Sélecteurs visuels (création de carnet, personnalisation de couverture)

/// Une vignette sélectionnable : aperçu + nom, bordure marquée quand elle est choisie.
struct OptionTile<Preview: View>: View {
    let label: String
    let selected: Bool
    var width: CGFloat = 76
    @ViewBuilder let preview: () -> Preview
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                preview()
                    .frame(width: width, height: width * 1.414)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(selected ? Theme.ink : Theme.ink.opacity(0.18), lineWidth: selected ? 3 : 1))
                    .shadow(color: Theme.ink.opacity(selected ? 0.2 : 0.08), radius: selected ? 6 : 3, y: 2)
                    .scaleEffect(selected ? 1.03 : 1)
                    .animation(Motion.snappy, value: selected)
                Text(label).font(.caption.weight(selected ? .bold : .medium)).foregroundStyle(Theme.ink)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: width + 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Miniature fidèle d'une couverture : rendue à la taille réelle d'une page, puis réduite.
struct CoverThumb: View {
    let cover: CoverInfo
    var tone: PaperTone = .white
    let width: CGFloat
    var body: some View {
        let s = width / PageMetrics.width
        CoverPageView(cover: cover, tone: tone)
            .frame(width: PageMetrics.width, height: PageMetrics.minHeight)
            .scaleEffect(s)
            .frame(width: width, height: PageMetrics.minHeight * s)
            .allowsHitTesting(false)
    }
}

/// Section titrée d'un concepteur.
struct DesignerSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) { content() }.padding(.vertical, 4).padding(.horizontal, 2)
            }
        }
    }
}

/// Couleurs par famille (« Classiques », puis la collection Horizons 2026). L'identifiant d'accessibilité
/// garde l'index global dans `Swatches.covers` (les 12 couleurs historiques d'abord).
struct CoverColorPicker: View {
    @Binding var hex: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Couleur de la couverture", systemImage: "paintpalette").font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink)
            ForEach(Array(Swatches.coverFamilies.enumerated()), id: \.offset) { f, family in
                let start = Swatches.coverFamilies.prefix(f).reduce(0) { $0 + $1.hexes.count }
                VStack(alignment: .leading, spacing: 4) {
                    Text(family.name).font(.caption.weight(.semibold)).foregroundStyle(Theme.ink.opacity(0.7))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(family.hexes.indices, id: \.self) { j in
                                swatch(family.hexes[j], name: family.names[j], index: start + j)
                            }
                        }
                        .padding(.vertical, 4).padding(.horizontal, 2)
                    }
                }
            }
        }
    }

    private func swatch(_ h: String, name: String, index i: Int) -> some View {
        Button { withAnimation(Motion.snappy) { hex = h } } label: {
            VStack(spacing: 5) {
                Circle().fill(Color(hex: h)).frame(width: 40, height: 40)
                    .overlay(Circle().stroke(Color.black.opacity(0.12), lineWidth: 1))
                    .overlay(Circle().stroke(Theme.ink, lineWidth: hex == h ? 3 : 0).padding(-4))
                Text(name).font(.caption2).foregroundStyle(Theme.ink.opacity(0.8)).lineLimit(1)
            }
            .frame(width: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("coverColor.\(i)")
        .accessibilityAddTraits(hex == h ? .isSelected : [])
    }
}

struct CoverStylePicker: View {
    @Binding var style: CoverStyle
    let title: String
    let hex: String
    let font: String?
    var label: String? = nil
    var body: some View {
        DesignerSection(title: "Style de couverture", icon: "book.closed") {
            ForEach(CoverStyle.allCases) { st in
                OptionTile(label: st.label, selected: style == st) {
                    CoverThumb(cover: CoverInfo(title: title.isEmpty ? "Mon cours" : title, colorHex: hex, date: .now,
                                                font: font, style: st.rawValue, label: label), width: 76)
                } action: { withAnimation(Motion.snappy) { style = st } }
                .accessibilityIdentifier("coverStyle.\(st.rawValue)")
            }
        }
    }
}

/// Étiquette du titre de la couverture : « Auto » (celle du style), carte, pastille, étiquette, ruban, cadre ou aucune.
/// Chaque choix montre la couverture telle qu'elle sera.
struct CoverLabelPicker: View {
    @Binding var label: String?
    let title: String
    let hex: String
    let font: String?
    let style: CoverStyle
    var tone: PaperTone = .white
    var body: some View {
        DesignerSection(title: "Étiquette du titre", icon: "tag") {
            tile(nil, "Auto")
            ForEach(CoverLabel.allCases) { lb in tile(lb.rawValue, lb.label) }
        }
    }

    private func tile(_ raw: String?, _ name: String) -> some View {
        OptionTile(label: name, selected: label == raw) {
            CoverThumb(cover: CoverInfo(title: title.isEmpty ? "Mon cours" : title, colorHex: hex, date: .now,
                                        font: font, style: style.rawValue, label: raw), tone: tone, width: 76)
        } action: { withAnimation(Motion.snappy) { label = raw } }
        .accessibilityIdentifier("coverLabel.\(raw ?? "auto")")
    }
}

struct CoverFontPicker: View {
    @Binding var font: String
    @State private var showAll = false
    var body: some View {
        DesignerSection(title: "Police du titre", icon: "textformat") {
            ForEach(NoteFonts.curated) { f in
                OptionTile(label: f.label, selected: font == f.id, width: 70) {
                    ZStack {
                        Theme.card
                        Text("Aa").font(NoteFonts.font(f.id, size: 30, bold: true)).foregroundStyle(Theme.ink)
                    }
                } action: { withAnimation(Motion.snappy) { font = f.id } }
                .accessibilityIdentifier("coverFont.\(f.id)")
            }
            Button { showAll = true } label: {
                VStack(spacing: 5) {
                    Image(systemName: "textformat")
                    Text("Toutes").font(.caption)
                }
                .frame(width: 70, height: 64)
            }
            .accessibilityLabel("Toutes les polices du titre")
            .popover(isPresented: $showAll) {
                FontPanel(selected: font) { id in font = id; showAll = false }
                    .presentationCompactAdaptation(.popover)
                    .lavenderPanel()
            }
        }
    }
}

struct PaperTypePicker: View {
    @Binding var style: PaperStyle
    let tone: PaperTone
    var body: some View {
        DesignerSection(title: "Type de page", icon: "doc.text") {
            ForEach(PaperStyle.allCases) { p in
                OptionTile(label: p.label, selected: style == p, width: 64) {
                    PaperPreview(style: p, tone: tone)
                } action: { withAnimation(Motion.snappy) { style = p } }
                .accessibilityIdentifier("paperStyle.\(p.rawValue)")
            }
        }
    }
}

struct PaperTonePicker: View {
    @Binding var tone: PaperTone
    var body: some View {
        DesignerSection(title: "Couleur du papier", icon: "drop") {
            ForEach(PaperTone.allCases) { t in
                OptionTile(label: t.label, selected: tone == t, width: 56) {
                    PaperPreview(style: .blank, tone: t)
                } action: { withAnimation(Motion.snappy) { tone = t } }
                .accessibilityIdentifier("paperTone.\(t.rawValue)")
            }
        }
    }
}

/// Orientation et défilement, dessinés.
struct LayoutPickers: View {
    @Binding var landscape: Bool
    @Binding var horizontal: Bool
    var body: some View {
        DesignerSection(title: "Mise en page", icon: "rectangle.portrait.on.rectangle.portrait") {
            OptionTile(label: "Portrait", selected: !landscape, width: 64) {
                ZStack { Theme.card; RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 30, height: 42).shadow(radius: 1) }
            } action: { withAnimation(Motion.snappy) { landscape = false } }
            .accessibilityIdentifier("layout.portrait")
            OptionTile(label: "Paysage", selected: landscape, width: 64) {
                ZStack { Theme.card; RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 46, height: 32).shadow(radius: 1) }
            } action: { withAnimation(Motion.snappy) { landscape = true } }
            .accessibilityIdentifier("layout.landscape")
            Divider().frame(height: 80)
            OptionTile(label: "Défilement vertical", selected: !horizontal, width: 64) {
                ZStack {
                    Theme.card
                    VStack(spacing: 4) { ForEach(0..<3, id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 24, height: 18) } }
                    Image(systemName: "arrow.down").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ink).offset(x: 22)
                }
            } action: { withAnimation(Motion.snappy) { horizontal = false } }
            OptionTile(label: "Défilement horizontal", selected: horizontal, width: 64) {
                ZStack {
                    Theme.card
                    HStack(spacing: 4) { ForEach(0..<3, id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 14, height: 22) } }
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ink).offset(y: 22)
                }
            } action: { withAnimation(Motion.snappy) { horizontal = true } }
        }
    }
}

// MARK: - Personnaliser la couverture d'un carnet existant

struct CoverEditTarget: Identifiable { let id: UUID }

struct CoverCustomizer: View {
    let docID: UUID
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var hex = Swatches.covers[0]
    @State private var style: CoverStyle = .classic
    @State private var font = "system-serif"
    @State private var label: String?

    var body: some View {
        let doc = store.document(docID)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        Spacer()
                        CoverThumb(cover: CoverInfo(title: doc?.title ?? "", colorHex: hex, date: doc?.createdAt ?? .now,
                                                    font: font, style: style.rawValue, label: label), width: 170)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                        Spacer()
                    }
                    CoverColorPicker(hex: $hex)
                    CoverStylePicker(style: $style, title: doc?.title ?? "", hex: hex, font: font, label: label)
                    CoverLabelPicker(label: $label, title: doc?.title ?? "", hex: hex, font: font, style: style)
                    CoverFontPicker(font: $font)
                }
                .padding(20)
            }
            .background(Theme.panel)
            .navigationTitle("Couverture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        store.setCover(hex, for: docID)
                        store.setCoverStyle(style.rawValue, for: docID)
                        store.setCoverFont(font, for: docID)
                        store.setCoverLabel(label, for: docID)
                        dismiss()
                    }
                    .bold()
                }
            }
        }
        .lavenderPanel()
        .onAppear {
            hex = doc?.coverHex ?? Swatches.covers[0]
            style = doc?.coverStyle.flatMap(CoverStyle.init(rawValue:)) ?? .classic
            font = doc?.coverFont ?? "system-serif"
            label = doc?.coverLabel
        }
    }
}
