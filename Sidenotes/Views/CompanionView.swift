import SwiftUI

/// Réglages du compagnon (le petit trombone).
enum CompanionSettings {
    static let enabledKey = "companion.enabled"
    static let bubblesKey = "companion.bubbles"
    /// Position choisie par l'utilisateur, en part de la zone libre (0 à 1) ; x < 0 : position par défaut
    /// (à gauche, dans le vide à côté de la page s'il y en a).
    static let posXKey = "companion.posX"
    static let posYKey = "companion.posY"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var bubbles: Bool { UserDefaults.standard.object(forKey: bubblesKey) as? Bool ?? true }
    /// Une bulle au plus toutes les 2 minutes : le compagnon propose, il ne dérange pas.
    static let bubbleCooldown: TimeInterval = 120
    /// Une bulle disparaît toute seule après ce délai.
    static let bubbleDuration: Double = 8
}

/// Le fil du trombone : boucles d'un trombone de bureau, dessinées dans une boîte de 28 × 60.
struct PaperclipWire: Shape {
    func path(in r: CGRect) -> Path {
        let s = min(r.width / 28, r.height / 60)
        let ox = r.midX - 14 * s, oy = r.midY - 30 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var path = Path()
        path.move(to: p(11, 42))                                          // bout intérieur
        path.addLine(to: p(11, 17))
        path.addArc(tangent1End: p(11, 13), tangent2End: p(15, 13), radius: 4 * s)     // petite boucle du haut
        path.addArc(tangent1End: p(19, 13), tangent2End: p(19, 17), radius: 4 * s)
        path.addLine(to: p(19, 50))
        path.addArc(tangent1End: p(19, 57.5), tangent2End: p(11.5, 57.5), radius: 7.5 * s)   // boucle du bas
        path.addArc(tangent1End: p(4, 57.5), tangent2End: p(4, 50), radius: 7.5 * s)
        path.addLine(to: p(4, 12))
        path.addArc(tangent1End: p(4, 2), tangent2End: p(14, 2), radius: 10 * s)        // grande boucle du haut
        path.addArc(tangent1End: p(24, 2), tangent2End: p(24, 12), radius: 10 * s)
        path.addLine(to: p(24, 36))                                       // bout extérieur
        return path
    }
}

/// Le compagnon dessiné : trombone lavande foncé, deux yeux (clignement, regard), petit sourire quand il parle.
struct PaperclipBuddy: View {
    var blink = false
    var look: CGFloat = 0            // -1 regarde à gauche, 1 à droite
    var smiling = false

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width / 28, g.size.height / 60)
            let ox = g.size.width / 2 - 14 * s, oy = g.size.height / 2 - 30 * s
            ZStack(alignment: .topLeading) {
                PaperclipWire()
                    .stroke(Theme.ink, style: StrokeStyle(lineWidth: 3 * s, lineCap: .round, lineJoin: .round))
                PaperclipWire()          // reflet du métal
                    .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 0.9 * s, lineCap: .round))
                    .offset(x: -0.6 * s, y: -0.6 * s)
                ForEach([CGFloat(10), CGFloat(19.5)], id: \.self) { x in
                    eye(s: s)
                        .position(x: ox + x * s, y: oy + 26 * s)
                }
                if smiling {
                    Path { p in
                        p.move(to: CGPoint(x: ox + 12.6 * s, y: oy + 33 * s))
                        p.addQuadCurve(to: CGPoint(x: ox + 17 * s, y: oy + 33 * s),
                                       control: CGPoint(x: ox + 14.8 * s, y: oy + 35.6 * s))
                    }
                    .stroke(Theme.ink, style: StrokeStyle(lineWidth: 1.1 * s, lineCap: .round))
                    .transition(.opacity)
                }
            }
        }
        .aspectRatio(28.0 / 60.0, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func eye(s: CGFloat) -> some View {
        ZStack {
            Circle().fill(.white)
            Circle().stroke(Theme.ink, lineWidth: 0.9 * s)
            Circle().fill(Theme.ink)
                .frame(width: 3.8 * s, height: 3.8 * s)
                .offset(x: look * 1.3 * s, y: 0.4 * s)
        }
        .frame(width: 8.4 * s, height: 8.4 * s)
        .scaleEffect(x: 1, y: blink ? 0.12 : 1)
    }
}

/// Le compagnon flottant : par défaut à gauche, dans le vide à côté de la page ; déplaçable au doigt (position retenue). Après une nouvelle diapo, une bulle
/// propose de temps en temps une action (« Tu veux décrire cette diapo ? :) ») ; toucher la bulle ou le trombone
/// ouvre les options de la dernière diapo. Aucune animation en continu (batterie) : un clignement de temps en temps.
struct CompanionOverlay: View {
    let model: NotebookEditorModel
    var topInset: CGFloat
    var bottomInset: CGFloat = 70
    var onCamera: () -> Void

    @AppStorage(CompanionSettings.enabledKey) private var enabled = true
    @AppStorage(CompanionSettings.posXKey) private var xFraction = -1.0
    @AppStorage(CompanionSettings.posYKey) private var yFraction = 0.62
    @State private var drag: CGSize = .zero
    @State private var dragging = false
    @State private var blink = false
    @State private var hop = false
    @State private var showMenu = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let size = CGSize(width: 54, height: 90)
    private let bubbleWidth: CGFloat = 214
    @State private var onRight = false            // bulle et menu du côté du milieu de l'écran

    var body: some View {
        if enabled {
            GeometryReader { g in
                let area = CGRect(x: 0, y: topInset, width: g.size.width,
                                  height: max(g.size.height - topInset - bottomInset, size.height + 20))
                let home = homePoint(in: area)
                let pos = clamped(CGPoint(x: home.x + drag.width, y: home.y + drag.height), in: area)
                let right = pos.x > area.midX
                ZStack(alignment: .topLeading) {
                    if let nudge = model.companionNudge, !showMenu, !dragging {
                        bubble(nudge)
                            .position(x: onRight ? pos.x - size.width / 2 - 6 - bubbleWidth / 2
                                                 : pos.x + size.width / 2 + 6 + bubbleWidth / 2,
                                      y: pos.y - 14)
                            .transition(.scale(scale: 0.6, anchor: onRight ? .trailing : .leading).combined(with: .opacity))
                            .task(id: nudge.token) {
                                try? await Task.sleep(for: .seconds(CompanionSettings.bubbleDuration))
                                withAnimation(Motion.snappy) {
                                    if model.companionNudge?.token == nudge.token { model.companionNudge = nil }
                                }
                            }
                    }
                    buddy
                        .position(pos)
                        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .local)
                            .onChanged { v in
                                dragging = true
                                drag = v.translation
                            }
                            .onEnded { v in
                                // Posé où on l'a lâché, et retenu (en part de l'écran : il garde sa place en tournant l'iPad).
                                let end = clamped(CGPoint(x: home.x + v.translation.width, y: home.y + v.translation.height), in: area)
                                let spanX = max(area.width - size.width, 1), spanY = max(area.height - size.height, 1)
                                withAnimation(Motion.bouncy) {
                                    xFraction = Double(min(max((end.x - area.minX - size.width / 2) / spanX, 0), 1))
                                    yFraction = Double(min(max((end.y - area.minY - size.height / 2) / spanY, 0), 1))
                                    drag = .zero
                                    dragging = false
                                }
                            })
                }
                .animation(Motion.snappy, value: model.companionNudge?.token)
                .onAppear { onRight = right }
                .onChange(of: right) { _, r in onRight = r }
            }
            .onChange(of: model.companionNudge?.token) { _, token in
                guard token != nil, !reduceMotion else { return }
                withAnimation(.spring(response: 0.28, dampingFraction: 0.45)) { hop = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { hop = false }
                }
            }
            .task {
                // Clignement de temps en temps : une seule petite animation toutes les quelques secondes.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Double.random(in: 3.5...7)))
                    guard !Task.isCancelled else { break }
                    withAnimation(.easeInOut(duration: 0.09)) { blink = true }
                    try? await Task.sleep(for: .milliseconds(130))
                    withAnimation(.easeInOut(duration: 0.12)) { blink = false }
                }
            }
        }
    }

    /// Position retenue, sinon par défaut : à gauche, au milieu du vide entre le bord de l'écran et la page
    /// (s'il est assez large pour lui), sinon contre le bord gauche.
    private func homePoint(in area: CGRect) -> CGPoint {
        let y = area.minY + size.height / 2 + CGFloat(yFraction) * max(area.height - size.height, 0)
        if xFraction >= 0 {
            return CGPoint(x: area.minX + size.width / 2 + CGFloat(xFraction) * max(area.width - size.width, 0), y: y)
        }
        let pageWidth = (model.currentPageID.flatMap { model.slide($0) }?.pageWidth ?? PageMetrics.width) * model.viewZoom
        let gap = (area.width - pageWidth) / 2
        let x = gap >= 38 ? area.minX + gap / 2 : area.minX + size.width / 2 + 4
        return CGPoint(x: x, y: y)
    }

    private func clamped(_ p: CGPoint, in area: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, area.minX + 16), area.maxX - 16),
                y: min(max(p.y, area.minY + size.height / 2), area.maxY - size.height / 2))
    }

    private var buddy: some View {
        // Sans fond : juste le trombone (une ombre légère le détache de la page, même sur papier Nuit).
        PaperclipBuddy(blink: blink, look: onRight ? -1 : 1, smiling: model.companionNudge != nil || showMenu)
            .frame(width: 31, height: 66)
            .shadow(color: .white.opacity(0.9), radius: 1)
            .shadow(color: .black.opacity(dragging ? 0.3 : 0.18), radius: dragging ? 6 : 2.5, y: dragging ? 3 : 1)
            .frame(width: size.width, height: size.height)
            .scaleEffect(dragging ? 1.1 : 1)
            .offset(y: hop ? -8 : 0)
            .contentShape(Rectangle())
            .onTapGesture { openMenu() }
            // Flèche du côté du trombone : le menu s'ouvre vers le milieu de l'écran (jamais hors de l'écran).
            .popover(isPresented: $showMenu, arrowEdge: onRight ? .trailing : .leading) {
                CompanionMenu(model: model, onCamera: onCamera) { showMenu = false }
                    .presentationCompactAdaptation(.popover)
                    .lavenderPanel()
            }
            .accessibilityElement()
            .accessibilityLabel("Compagnon")
            .accessibilityHint("Options de la dernière diapo")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { openMenu() }
    }

    private func bubble(_ nudge: NotebookEditorModel.CompanionNudge) -> some View {
        Button { openMenu() } label: {
            Text(nudge.message)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(
                    BubbleShape(tailOnRight: onRight)
                        .fill(Color.white)
                        .overlay(BubbleShape(tailOnRight: onRight).stroke(Theme.lavenderDeep, lineWidth: 1.2))
                        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                )
        }
        .buttonStyle(PressStyle())
        .frame(width: bubbleWidth, alignment: onRight ? .trailing : .leading)
        .environment(\.colorScheme, .light)
        .accessibilityLabel(nudge.message)
    }

    private func openMenu() {
        withAnimation(Motion.snappy) { model.companionNudge = nil }
        showMenu = true
    }
}

/// Bulle de bande dessinée, avec une petite pointe vers le compagnon.
struct BubbleShape: Shape {
    var tailOnRight: Bool

    func path(in r: CGRect) -> Path {
        let body = r.insetBy(dx: 6, dy: 0)
        var p = Path(roundedRect: body, cornerRadius: 14, style: .continuous)
        let y = min(max(r.midY + 6, body.minY + 14), body.maxY - 10)
        if tailOnRight {
            p.move(to: CGPoint(x: body.maxX - 1, y: y - 7))
            p.addLine(to: CGPoint(x: r.maxX, y: y + 2))
            p.addLine(to: CGPoint(x: body.maxX - 1, y: y + 5))
        } else {
            p.move(to: CGPoint(x: body.minX + 1, y: y - 7))
            p.addLine(to: CGPoint(x: r.minX, y: y + 2))
            p.addLine(to: CGPoint(x: body.minX + 1, y: y + 5))
        }
        return p
    }
}

/// Options proposées par le compagnon : celles de la dernière diapo ajoutée, sinon de quoi commencer.
struct CompanionMenu: View {
    let model: NotebookEditorModel
    let onCamera: () -> Void
    let close: () -> Void
    @AppStorage(CompanionSettings.enabledKey) private var enabled = true
    @AppStorage(CompanionSettings.bubblesKey) private var bubbles = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let id = model.companionPhoto, let p = model.photo(id) {
                Label("La dernière diapo", systemImage: "rectangle.on.rectangle")
                    .font(.headline)
                    .padding(.bottom, 6)
                if p.notes.isEmpty {
                    row("Décrire la diapo", detail: "Notes de l'IA : compléments, explication simple…", icon: "sparkles") {
                        model.generateNotes(for: id)
                    }
                } else {
                    let onPage = model.hasNotesBox(id)
                    row(onPage ? "Retirer les notes de la page" : "Afficher les notes de l'IA", icon: "note.text") {
                        model.toggleNotesBox(id)
                    }
                }
                if !p.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !p.ocrText.isEmpty {
                    row(p.showText ? "Masquer le texte lu" : "Afficher le texte lu", icon: "text.below.photo") {
                        model.togglePhotoText(id)
                    }
                }
                row("Corriger le texte", icon: "character.cursor.ibeam") { model.photoRequest = .editText(id) }
                row("Rogner", icon: "crop") { model.photoRequest = .crop(id) }
                row("Poser une question à l'IA", icon: "bubble.left.and.text.bubble.right") { model.photoRequest = .ai(id) }
                row("Aller à la diapo", icon: "scope") { model.revealPhoto(id) }
            } else {
                Label("Coucou ! :)", systemImage: "hand.wave")
                    .font(.headline)
                Text("Prends une diapo en photo : je te proposerai ses options ici.")
                    .font(.caption).foregroundStyle(Theme.ink.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
                row("Photographier une diapo", icon: "camera") { onCamera() }
            }
            Divider().padding(.vertical, 6)
            Toggle(isOn: $bubbles) {
                Label("Bulles de temps en temps", systemImage: "bubble.left")
                    .font(.subheadline.weight(.medium))
            }
            .tint(Theme.lavenderDeep)
            .padding(.horizontal, 8)
            row("Masquer le compagnon", icon: "eye.slash") {
                enabled = false
                model.toast = "Compagnon masqué · Réglages › App pour le revoir"
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(14)
        .frame(width: 300)
    }

    /// Une ligne d'action : le menu se ferme d'abord (une fenêtre ne peut pas s'ouvrir pendant qu'une autre se ferme).
    private func row(_ title: String, detail: String? = nil, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            close()
            model.finalizeSelection()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { action() }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if let detail { Text(detail).font(.caption2).foregroundStyle(Theme.ink.opacity(0.6)) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7).padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? "")
    }
}
