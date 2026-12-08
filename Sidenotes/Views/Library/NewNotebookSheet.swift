import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import GameController

// MARK: - Nouveau carnet

struct NewNotebookSheet: View {
    let folderID: UUID?
    var startAsLecture = false
    let onCreate: (UUID) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @FocusState private var titleFocused: Bool
    @State private var cover = true
    @State private var coverHex = FolderContentView.coverColors[0]
    @State private var paper: PaperStyle = .defaultStyle
    @State private var tone: PaperTone = .defaultTone
    @State private var coverFont: String = "system-serif"
    @State private var coverStyle: CoverStyle = .classic
    @State private var coverLabel: String?
    @State private var landscape = false
    @State private var horizontal = false
    @State private var lecture = false                 // « Cours avec diapos » : pages à cadres du mode cours
    @State private var lectureTemplate = LectureTemplate()
    @State private var lectureAppearance = LectureTemplate.legacyNoteAppearance
    @State private var lectureRole: LectureModeSheet.Role = UIDevice.current.userInterfaceIdiom == .phone ? .both : .notes
    @State private var lectureAI: LectureModeSheet.AIChoice = SideNotes.autoEnabled ? .panel : .off
    @State private var directCamera = false
    @State private var creating = false
    @State private var pendingCreation: UUID?
    @State private var creationError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    preview
                    card {
                        Label("Type de carnet", systemImage: "rectangle.split.2x1").font(.subheadline.weight(.bold))
                        HStack(spacing: 12) {
                            kindTile("Carnet libre", detail: "Pages blanches, photos libres", icon: "book.closed", on: !lecture) { lecture = false }
                                .accessibilityIdentifier("newNotebook.kind.free")
                            kindTile("Cours avec diapos", detail: "Diapos dans des cadres, notes à côté", icon: "doc.text.image", on: lecture) { lecture = true }
                                .accessibilityIdentifier("newNotebook.kind.lecture")
                        }

                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Titre", systemImage: "character.cursor.ibeam").font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink)
                        TextField("ex. : Droit constitutionnel", text: $title)
                            .focused($titleFocused)
                            .submitLabel(.done)
                            .onSubmit { titleFocused = false }
                            .font(.title3)
                            .padding(12)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.ink.opacity(0.15)))
                    }
                    if lecture {
                        card {
                            LectureRolePicker(role: $lectureRole)
                            LecturePageConfiguration(template: $lectureTemplate, appearance: $lectureAppearance,
                                                     role: lectureRole, keyboardConnected: GCKeyboard.coalesced != nil)
                                .disabled(lectureRole == .camera)
                                .opacity(lectureRole == .camera ? 0.45 : 1)
                            if lectureRole != .camera { LectureAIOptions(aiChoice: $lectureAI) }
                            Text(lectureRole == .camera
                                 ? "La caméra déportée rejoint un carnet existant sur l'autre appareil, sans créer de carnet ici."
                                 : "Pendant le cours, chaque diapo va dans le cadre suivant. Ces réglages restent accessibles dans Diapos et notes.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    card {
                        Toggle(isOn: $cover.animation(Motion.snappy)) {
                            Label("Page de couverture", systemImage: "book.closed.fill").font(.subheadline.weight(.bold))
                        }
                        .tint(Theme.lavenderDeep)
                        CoverColorPicker(hex: $coverHex)
                        if cover {
                            CoverStylePicker(style: $coverStyle, title: title, hex: coverHex, font: coverFont, label: coverLabel)
                            CoverLabelPicker(label: $coverLabel, title: title, hex: coverHex, font: coverFont,
                                             style: coverStyle, tone: tone)
                            CoverFontPicker(font: $coverFont)
                        }
                        Text("La couleur sert aussi pour la tuile du carnet dans la bibliothèque.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    card {
                        PaperTypePicker(style: $paper, tone: tone)
                        PaperTonePicker(tone: $tone)
                        LayoutPickers(landscape: $landscape, horizontal: $horizontal)
                    }
                }
                .padding(20)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("newNotebook.form")
            .scrollDismissesKeyboard(.interactively)
            .disabled(creating || pendingCreation != nil)
            .safeAreaInset(edge: .bottom) {
                if let creationError {
                    Text(creationError)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.card)
                        .accessibilityIdentifier("newNotebook.creationError")
                }
            }
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle("Nouveau carnet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pendingCreation == nil ? "Annuler" : "Fermer") { dismiss() }
                        .disabled(creating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if creating {
                        ProgressView().accessibilityLabel("Création du carnet")
                    } else {
                        Button(pendingCreation != nil ? "Réessayer" : lecture && lectureRole == .camera ? "Jumeler" : "Créer") {
                            if pendingCreation == nil && lecture && lectureRole == .camera { directCamera = true }
                            else { createNotebook() }
                        }
                            .bold()
                            .accessibilityIdentifier("newNotebook.create")
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationCornerRadius(28)
        .modifier(PageSizedSheet())
        .interactiveDismissDisabled(creating)
        .onAppear { if startAsLecture { lecture = true } }
        .fullScreenCover(isPresented: $directCamera) {
            DirectPhotoView(onFinish: { directCamera = false })
        }
        .lavenderPanel()       // fenêtre claire : texte foncé lisible même en mode sombre
    }

    private func createNotebook() {
        guard !creating else { return }
        creating = true
        creationError = nil
        Task { @MainActor in
            await Task.yield()
            let id: UUID
            if let pendingCreation {
                id = pendingCreation
            } else {
                let doc = store.createDocument(title: title, cover: cover, coverHex: coverHex,
                                               paper: paper, tone: tone, folderID: folderID,
                                               coverFont: coverFont, landscape: landscape, horizontal: horizontal,
                                               coverStyle: cover ? coverStyle.rawValue : nil, coverLabel: coverLabel,
                                               lectureTemplate: lecture ? lectureTemplate : nil,
                                               lectureAppearance: lecture ? lectureAppearance : nil,
                                               lectureAI: lecture ? (lectureAI == .panel) : nil)
                id = doc.id
                pendingCreation = id
                if store.hasPendingWrites(for: id) {
                    creating = false
                    creationError = store.persistenceError ?? "Impossible d'enregistrer le carnet."
                    return
                }
            }
            guard store.retryNotebookCreation(id) else {
                creating = false
                creationError = store.persistenceError ?? "Impossible d'enregistrer le carnet. Réessaie."
                return
            }
            if lecture {
                UserDefaults.standard.set(lectureRole.rawValue, forKey: "lecture.role")
                PhotoMode.shared.pendingCreatedLecture = (id, lectureRole)
            }
            onCreate(id)
        }
    }

    /// Aperçu en direct : couverture + première page, dans l'orientation choisie.
    private var preview: some View {
        let w: CGFloat = landscape ? 190 : 140
        let pageH = landscape ? PageMetrics.width : PageMetrics.minHeight
        let pageW = landscape ? PageMetrics.minHeight : PageMetrics.width
        let s = w / pageW
        return HStack(spacing: 18) {
            Spacer(minLength: 0)
            if cover {
                CoverThumb(cover: CoverInfo(title: title.isEmpty ? "Mon cours" : title, colorHex: coverHex, date: .now,
                                            font: coverFont, style: coverStyle.rawValue, label: coverLabel),
                           tone: tone, width: 140)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("newNotebook.coverPreview")
                    .accessibilityValue(coverLabel ?? "auto")
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                    .transition(.scale.combined(with: .opacity))
            } else {
                RoundedRectangle(cornerRadius: 8).fill(Color(hex: coverHex)).frame(width: 40, height: 140 * 1.41)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
            }
            PaperBackground(style: paper, tone: tone)
                .frame(width: pageW, height: pageH)
                .scaleEffect(s).frame(width: w, height: pageH * s)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
            Spacer(minLength: 0)
        }
        .frame(height: 210)
        .animation(Motion.snappy, value: landscape)
    }

    private func kindTile(_ title: String, detail: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(Motion.snappy) { action() } } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.subheadline.weight(.bold))
                Text(detail).font(.caption).foregroundStyle(Theme.ink.opacity(0.7)).multilineTextAlignment(.leading)
            }
            .foregroundStyle(Theme.ink)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(on ? Theme.lavender.opacity(0.4) : Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(on ? Theme.ink.opacity(0.7) : Theme.ink.opacity(0.14), lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 18) { content() }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Sur iPad, une grande fenêtre (format page) plutôt que la petite fiche par défaut.
struct PageSizedSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.presentationSizing(.page) } else { content }
    }
}

