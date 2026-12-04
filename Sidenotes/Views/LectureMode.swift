import SwiftUI

// MARK: - Mode cours : réglages

/// Mode cours : récupérer chaque diapo pendant le cours, automatiquement, et écrire ses notes en même temps.
struct LectureModeSheet: View {
    @Bindable var model: NotebookEditorModel
    let onStartCamera: () -> Void
    let onImportPDF: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    enum AIChoice: String, CaseIterable, Identifiable {
        case panel, page, off
        var id: String { rawValue }
        var label: String {
            switch self {
            case .panel: return "Dans le volet"
            case .page: return "Sur la page"
            case .off: return "Désactivées"
            }
        }
    }

    private var aiChoice: Binding<AIChoice> {
        Binding(get: {
            !model.autoAINotes ? .off : (model.aiInPanel ? .panel : .page)
        }, set: { c in
            switch c {
            case .panel: model.aiInPanel = true; if !model.autoAINotes { model.autoAINotes = true }
            case .page: model.aiInPanel = false; if !model.autoAINotes { model.autoAINotes = true }
            case .off: model.autoAINotes = false
            }
        })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Pendant le cours, chaque diapo arrive toute seule dans ce carnet, avec son texte. Tu écris tes notes à côté, au stylet ou au clavier.")
                        .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.75))

                    VStack(alignment: .leading, spacing: 10) {
                        Label("Comment tu travailles ?", systemImage: "person.crop.rectangle").font(.headline)
                        // Sur Mac, pas de caméra : les diapos viennent de l'iPhone ou de l'iPad.
                        if !Platform.isMac {
                            choice(icon: "iphone.rear.camera", title: "Cet appareil filme les diapos",
                                   detail: isPhone
                                   ? "Pose l'iPhone sur un support, face à l'écran. Ouvre ce carnet sur l'iPad : chaque nouvelle diapo y arrive toute seule (iCloud)."
                                   : "iPad seul, posé sur un support face à l'écran : chaque nouvelle diapo est prise toute seule. Une diapo déjà prise n'est jamais reprise.",
                                   recommended: isPhone) { dismiss(); onStartCamera() }
                        }
                        choice(icon: "pencil.and.scribble", title: "J'écris, les diapos arrivent",
                               detail: Platform.isMac
                               ? "Sur le Mac, garde ce carnet ouvert ; sur l'iPhone (ou l'iPad), Mode cours › « Cet appareil filme les diapos » : les diapos arrivent à la fin du carnet. Un bouton « Voir » t'y emmène quand tu veux."
                               : "Sur l'iPad, garde ce carnet ouvert : les diapos prises par l'iPhone arrivent à la fin du carnet. Un bouton « Voir » t'y emmène quand tu veux, sans interrompre ton écriture.",
                               recommended: !isPhone) { dismiss() }
                        choice(icon: "doc.richtext", title: "J'ai le PDF du prof",
                               detail: "Importe-le : chaque page devient une fiche avec son texte, et le volet IA marche aussi.",
                               recommended: false) { dismiss(); onImportPDF() }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Label("Mise en page des fiches", systemImage: "rectangle.split.2x1").font(.headline)
                        HStack(spacing: 14) {
                            OptionTile(label: "Photo au-dessus", selected: model.lectureLayout == .stack, width: 90) {
                                LayoutPreview(side: false)
                            } action: { model.lectureLayout = .stack }
                            OptionTile(label: "Photo à gauche", selected: model.lectureLayout == .side, width: 90) {
                                LayoutPreview(side: true)
                            } action: { model.lectureLayout = .side }
                        }
                        Text(model.lectureLayout == .stack
                             ? "Page en portrait : la diapo en haut, son texte dessous (touche-le pour le corriger), tes notes ensuite."
                             : "Page en paysage : la diapo à gauche, son texte à droite dans une zone modifiable (outil Texte : corriger, compléter, réorganiser), tes notes autour.")
                            .font(.caption).foregroundStyle(Theme.ink.opacity(0.7))
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Label("Notes de l'IA", systemImage: "sparkles").font(.headline)
                        Picker("Notes de l'IA", selection: aiChoice) {
                            ForEach(AIChoice.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Text("Dans le volet : les notes et tes questions à l'IA restent dans un volet à droite (bouton ✨ de la barre), la page reste libre. Copier, exporter ou poser dans la page en un geste.")
                            .font(.caption).foregroundStyle(Theme.ink.opacity(0.7))
                    }
                }
                .padding(20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Mode cours")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() }.bold() } }
        }
        .foregroundStyle(Theme.ink)
    }

    private func choice(icon: String, title: String, detail: String, recommended: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 36)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title).font(.subheadline.weight(.bold))
                        if recommended {
                            Text("Conseillé").font(.caption2.weight(.bold)).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.ink, in: Capsule())
                        }
                    }
                    Text(detail).font(.caption).foregroundStyle(Theme.ink.opacity(0.75)).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.ink.opacity(0.4))
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// Miniature d'une fiche : diapo + texte + lignes de notes.
private struct LayoutPreview: View {
    let side: Bool
    var body: some View {
        ZStack {
            Theme.card
            if side {
                RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 80, height: 58)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(Theme.lavenderDeep).frame(width: 34, height: 24).padding(.leading, 5)
                    }
                    .overlay(alignment: .trailing) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(0..<6, id: \.self) { i in Capsule().fill(Theme.ink.opacity(i < 3 ? 0.5 : 0.15)).frame(width: 30, height: 2) }
                        }
                        .padding(.trailing, 5)
                    }
            } else {
                RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 58, height: 82)
                    .overlay(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            RoundedRectangle(cornerRadius: 2).fill(Theme.lavenderDeep).frame(width: 48, height: 27)
                            ForEach(0..<7, id: \.self) { i in Capsule().fill(Theme.ink.opacity(i < 2 ? 0.5 : 0.15)).frame(width: 46, height: 2) }
                        }
                        .padding(.top, 5)
                    }
            }
        }
    }
}

// MARK: - Mode cours : caméra

/// Caméra du mode cours : prend chaque NOUVELLE diapo toute seule et l'ajoute en fiche à la fin du carnet.
/// Économe : analyses espacées, écran assombri, et rien n'est envoyé deux fois pour la même diapo.
struct LectureCameraView: View {
    let model: NotebookEditorModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CameraService()
    @State private var captured = 0
    @State private var paused = false
    @State private var dimmed = false
    @State private var flash = false
    @State private var lastTouch = Date()
    @State private var savedBrightness: CGFloat = UIScreen.main.brightness
    /// « Quand je veux » : c'est toi qui prends la photo (envoyée aussitôt) ; sinon chaque nouvelle diapo est prise seule.
    @AppStorage("lecture.manual") private var manual = false
    /// Rognage automatique : seule la diapo est gardée ; sinon la photo entière.
    @AppStorage("lecture.autoCrop") private var autoCrop = true
    private let dimTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                HStack {
                    Label("Mode cours", systemImage: "graduationcap.fill").font(.headline).foregroundStyle(.white)
                    Spacer()
                    Text("\(captured) diapo\(captured > 1 ? "s" : "") envoyée\(captured > 1 ? "s" : "")")
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .padding(.horizontal, 14).padding(.vertical, 8).glassCapsule()
                }
                .foregroundStyle(.white)
                HStack(spacing: 10) {
                    Picker("Prise", selection: Binding(get: { manual }, set: { manual = $0; applyMode() })) {
                        Text("Continu").tag(false)
                        Text("Quand je veux").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Button { autoCrop.toggle(); lastTouch = Date() } label: {
                        Label("Rogner", systemImage: autoCrop ? "crop" : "rectangle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(autoCrop ? Color.white : Color.white.opacity(0.7))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    .buttonStyle(PressStyle())
                    .glassCapsule(tint: autoCrop ? .indigo : nil, interactive: true)
                    .accessibilityLabel(autoCrop ? "Rognage automatique activé" : "Rognage automatique désactivé : photo entière")
                }
                ZStack {
                    CameraPreview(camera: camera)
                    if autoCrop {
                        QuadShape(points: camera.livePoints ?? []).fill(Color.indigo.opacity(0.18))
                        QuadShape(points: camera.livePoints ?? []).stroke(Color.indigo, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
                    }
                    if paused {
                        Label("En pause", systemImage: "pause.circle.fill").font(.title3.bold()).foregroundStyle(.white)
                            .padding(16).glass(RoundedRectangle(cornerRadius: 16))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                Text(manual ? "Touche le déclencheur : la photo part aussitôt dans le carnet (et sur l'iPad)."
                     : paused ? "Reprends quand le cours recommence."
                     : (camera.livePoints == nil ? "Vise l'écran du prof" : "Diapo suivie : chaque nouvelle diapo est prise toute seule"))
                    .font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                HStack(spacing: 14) {
                    if !manual {
                        Button { togglePause() } label: {
                            Label(paused ? "Reprendre" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                        }
                        .buttonStyle(PressStyle()).glassCapsule(interactive: true)
                    }
                    Button { camera.capture(); lastTouch = Date() } label: {
                        Image(systemName: "camera.fill").font(manual ? .largeTitle : .title2)
                            .frame(width: manual ? 96 : 64, height: manual ? 64 : 50)
                    }
                    .buttonStyle(PressStyle()).glassCapsule(tint: .indigo, interactive: true)
                    .disabled(camera.isCapturing)
                    .accessibilityLabel("Prendre cette diapo maintenant")
                    Button { dismiss() } label: {
                        Text("Terminer").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .buttonStyle(PressStyle()).glassCapsule(interactive: true)
                }
                .foregroundStyle(.white)
            }
            .padding(14)
            if flash { Color.white.opacity(0.6).ignoresSafeArea().transition(.opacity) }
            // Écran assombri : un toucher le rallume (la capture continue dans tous les cas).
            if dimmed {
                Color.black.opacity(0.85).ignoresSafeArea()
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "moon.fill").font(.title)
                            Text("Écran assombri pour la batterie\n\(captured) diapo\(captured > 1 ? "s" : "") · touche pour rallumer")
                                .multilineTextAlignment(.center).font(.footnote)
                        }
                        .foregroundStyle(.white.opacity(0.6))
                    }
                    .onTapGesture { wake() }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { lastTouch = Date() })
        .onReceive(dimTimer) { _ in
            // Mode continu, 20 s sans toucher : écran très sombre (la caméra continue).
            if !manual, !dimmed, Date().timeIntervalSince(lastTouch) > 20 {
                withAnimation { dimmed = true }
                UIScreen.main.brightness = 0.02
            }
        }
        .onAppear {
            savedBrightness = UIScreen.main.brightness
            UIApplication.shared.isIdleTimerDisabled = true      // l'appareil ne se verrouille pas pendant le cours
            camera.continuous = true                   // analyses espacées (batterie), anti-doublon en mode continu
            applyMode()
            camera.onPhoto = { data in
                model.addLectureSlide(data, autoCrop: autoCrop)
                captured += 1
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                withAnimation(.easeOut(duration: 0.08)) { flash = true }
                withAnimation(.easeIn(duration: 0.3).delay(0.1)) { flash = false }
            }
            camera.start()
        }
        .onDisappear {
            camera.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            UIScreen.main.brightness = savedBrightness
        }
    }

    private func applyMode() {
        paused = false
        camera.detectionPaused = false
        camera.autoCapture = !manual
        lastTouch = Date()
    }

    private func togglePause() {
        paused.toggle()
        camera.autoCapture = !paused
        camera.detectionPaused = paused
        lastTouch = Date()
    }

    private func wake() {
        withAnimation { dimmed = false }
        UIScreen.main.brightness = savedBrightness
        lastTouch = Date()
    }
}

// MARK: - Volet IA de la page

/// Volet IA à droite : notes de l'IA de la diapo affichée et questions-réponses, comme une conversation.
/// S'ouvre et se ferme ; tout se copie, s'exporte ou se pose dans la page.
struct LectureAIPanel: View {
    @Bindable var model: NotebookEditorModel
    let onClose: () -> Void
    @State private var question = ""
    @FocusState private var focused: Bool

    var body: some View {
        let page = model.currentPageID
        VStack(spacing: 0) {
            header(page)
            Divider()
            if let page {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            notes(page)
                            ForEach(model.chat(page)) { m in bubble(m, page: page).id(m.id) }
                            if model.chatBusy.contains(page) {
                                HStack(spacing: 8) { ProgressView(); Text("L'IA réfléchit…").font(.caption) }
                                    .id("busy")
                            }
                        }
                        .padding(14)
                    }
                    .onChange(of: model.chat(page).count) { _, _ in
                        withAnimation { proxy.scrollTo(model.chat(page).last?.id, anchor: .bottom) }
                    }
                }
                input(page)
            } else {
                ContentUnavailableView("Aucune page", systemImage: "doc")
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(width: 340)
        .frame(maxHeight: .infinity)
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        .background(Theme.panel)
        .environment(\.colorScheme, .light)
    }

    private func header(_ page: UUID?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
            Text(page.flatMap { model.pageIDs.firstIndex(of: $0) }.map { "IA · page \($0 + 1)" } ?? "IA")
                .font(.headline)
            Spacer()
            if let page {
                Menu {
                    Button("Copier tout le volet", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = model.panelText(page)
                        model.toast = "Volet copié"
                    }
                    ShareLink(item: model.panelText(page)) { Label("Exporter le texte…", systemImage: "square.and.arrow.up") }
                    if let photo = model.pagePhotos[page]?.first(where: { !$0.notes.isEmpty }) {
                        Button("Poser les notes dans la page", systemImage: "note.text") {
                            if !model.hasNotesBox(photo.id) { model.toggleNotesBox(photo.id) }
                        }
                    }
                    if !model.chat(page).isEmpty {
                        Button("Effacer la conversation", systemImage: "trash", role: .destructive) { model.clearChat(page) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 17, weight: .semibold)).frame(width: 32, height: 32)
                }
            }
            Button { onClose() } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 30, height: 30)
                    .background(Theme.ink.opacity(0.1), in: Circle())
            }
            .accessibilityLabel("Fermer le volet IA")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder
    private func notes(_ page: UUID) -> some View {
        let photos = model.pagePhotos[page] ?? []
        ForEach(photos) { p in
            if model.pendingNotes.contains(p.id) {
                Label("L'IA rédige les notes…", systemImage: "sparkles").font(.caption.weight(.semibold))
                    .symbolEffect(.pulse, options: .repeating)
            } else if p.notes.isEmpty {
                Button { model.generateNotes(for: p.id) } label: {
                    Label("Générer les notes de cette diapo", systemImage: "wand.and.stars")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .buttonStyle(PressStyle())
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                ForEach(p.notes) { n in
                    SideNoteCard(note: n, scale: 1, fontSize: 13)
                        .contextMenu {
                            Button("Copier", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = Self.plain(NotebookEditorModel.notesText([n]))
                            }
                        }
                }
            }
        }
        if photos.isEmpty && model.chat(page).isEmpty {
            Text("Pose une question sur cette page : l'IA s'appuie sur son texte (diapo, PDF, tes zones de texte).")
                .font(.caption).foregroundStyle(Theme.ink.opacity(0.6))
        }
    }

    private func bubble(_ m: AIChatMessage, page: UUID) -> some View {
        let mine = m.role == .user
        return HStack {
            if mine { Spacer(minLength: 30) }
            Text(TextBoxText.rich(m.text))
                .font(.subheadline)
                .textSelection(.enabled)
                .padding(10)
                .background(mine ? Theme.lavender : Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contextMenu {
                    Button("Copier", systemImage: "doc.on.doc") { UIPasteboard.general.string = Self.plain(m.text) }
                    if !mine {
                        Button("Poser dans la page", systemImage: "text.badge.plus") { model.insertAIText(m.text, page: page) }
                    }
                }
            if !mine { Spacer(minLength: 30) }
        }
    }

    private func input(_ page: UUID) -> some View {
        HStack(spacing: 8) {
            TextField("Pose une question sur cette diapo…", text: $question, axis: .vertical)
                .lineLimit(1...4)
                .focused($focused)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.ink.opacity(0.15)))
                .onSubmit { send(page) }
            Button { send(page) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
            }
            .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || model.chatBusy.contains(page))
            .accessibilityLabel("Envoyer la question")
        }
        .padding(10)
        .background(Theme.card)
    }

    private func send(_ page: UUID) {
        let q = question
        question = ""
        model.askAI(q, page: page)
    }

    static func plain(_ s: String) -> String { s.replacingOccurrences(of: "**", with: "") }
}
