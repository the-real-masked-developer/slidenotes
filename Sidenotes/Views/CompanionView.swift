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
    /// Petites figures (danse, yoga, chenille) de temps en temps : désactivables.
    static let tricksKey = "companion.tricks"
    /// Pas souvent : une figure toutes les 4 à 8 minutes environ (et jamais pendant une bulle ou un menu).
    static let trickInterval: ClosedRange<Double> = 240...480
}

/// Les figures du compagnon.
enum CompanionTrick: CaseIterable { case dance, yoga, walk }

/// Pose du trombone à un instant d'une figure (valeurs animées par images clés ; repos = valeurs par défaut).
struct BuddyPose {
    var rotation: Double = 0          // degrés, autour du pied
    var offsetY: CGFloat = 0
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var look: CGFloat = 0             // regard (ajouté au regard habituel)
    var eyesClosed: CGFloat = 0       // yoga : yeux fermés
    var unfold: CGFloat = 0           // 0 trombone, 1 déplié en chenille
    var walk: CGFloat = 0             // pas de la chenille (0 → 6 : 3 à l'aller, 3 au retour)
    var notes: CGFloat = 0            // danse : notes de musique qui montent (0 → 1)
    var om: CGFloat = 0               // yoga : « ommm… »
    var mat: CGFloat = 0              // yoga : tapis

    /// Trois figures superposées (une seule joue à la fois ; les autres sont au repos).
    func combined(_ o: BuddyPose) -> BuddyPose {
        var r = self
        r.rotation += o.rotation; r.offsetY += o.offsetY
        r.scaleX *= o.scaleX; r.scaleY *= o.scaleY; r.look += o.look
        r.eyesClosed = max(eyesClosed, o.eyesClosed); r.unfold = max(unfold, o.unfold); r.walk += o.walk
        r.notes = max(notes, o.notes); r.om = max(om, o.om); r.mat = max(mat, o.mat)
        return r
    }
}

/// Le trombone dans une pose : trombone (danse, yoga) ou chenille (marche), avec notes, tapis, « ommm ».
struct BuddyBody: View {
    let pose: BuddyPose
    let blink: Bool
    let look: CGFloat
    let smiling: Bool
    /// Sens de la marche : vers le milieu de l'écran (1 = vers la droite).
    let walkDir: CGFloat

    var body: some View {
        ZStack {
            if pose.mat > 0.01 {
                Capsule().fill(Theme.lavenderDeep.opacity(0.75))
                    .frame(width: 46 * pose.mat, height: 5)
                    .offset(y: 35)
            }
            PaperclipBuddy(blink: blink || pose.eyesClosed > 0.5, look: max(min(look + pose.look, 1), -1),
                           smiling: smiling || pose.notes > 0.01 || pose.om > 0.01)
                .frame(width: 31, height: 66)
                .scaleEffect(x: pose.scaleX * (1 - 0.6 * pose.unfold), y: pose.scaleY * (1 - 0.8 * pose.unfold), anchor: .bottom)
                .rotationEffect(.degrees(pose.rotation), anchor: .bottom)
                .opacity(Double(1 - pose.unfold))
            if pose.unfold > 0.01 {
                InchwormView(walk: pose.walk, dir: walkDir)
                    .scaleEffect(x: 0.4 + 0.6 * pose.unfold, y: 1, anchor: .bottom)
                    .opacity(Double(pose.unfold))
            }
            if pose.notes > 0.01 {
                let rise = 26 * pose.notes
                let fade = Double(sin(Double.pi * Double(pose.notes)))
                Text("♪").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.lavenderDeep)
                    .offset(x: -16, y: -36 - rise).opacity(fade)
                Text("♫").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.ink.opacity(0.7))
                    .offset(x: 17, y: -30 - rise * 1.2).opacity(fade)
            }
            if pose.om > 0.01 {
                Text("ommm…").font(.system(size: 11, weight: .semibold).italic()).foregroundStyle(Theme.ink.opacity(0.75))
                    .fixedSize()
                    .offset(y: -50)
                    .opacity(Double(pose.om))
            }
        }
        .offset(y: pose.offsetY)
    }
}

/// Le trombone déplié en chenille arpenteuse : un fil qui fait une bosse puis se remet à plat, les yeux devant.
struct InchwormView: View {
    let walk: CGFloat
    let dir: CGFloat
    static let length: Double = 46, step: Double = 16, steps = 3

    var body: some View {
        let p = InchwormMath.pose(t: Double(walk), length: Self.length, step: Self.step, steps: Self.steps)
        let tail = CGFloat(p.tail) * dir, head = CGFloat(p.head) * dir, hump = CGFloat(p.hump)
        let facing: CGFloat = head >= tail ? 1 : -1
        ZStack {
            InchwormShape(tail: tail, head: head, hump: hump)
                .stroke(Theme.ink, style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
            InchwormShape(tail: tail, head: head, hump: hump)
                .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
                .offset(x: -0.5, y: -0.5)
            HStack(spacing: 1) { wormEye(facing); wormEye(facing) }
                .offset(x: head - facing * 2, y: InchwormShape.baseline - 7)
        }
        .frame(width: 54, height: 90)
    }

    private func wormEye(_ facing: CGFloat) -> some View {
        ZStack {
            Circle().fill(.white)
            Circle().stroke(Theme.ink, lineWidth: 0.9)
            Circle().fill(Theme.ink).frame(width: 2.6, height: 2.6).offset(x: facing * 0.9)
        }
        .frame(width: 6.5, height: 6.5)
    }
}

/// Corps de la chenille : courbe de la queue à la tête, posée sur une ligne (pas de découpe : il peut sortir du cadre).
struct InchwormShape: Shape {
    let tail: CGFloat
    let head: CGFloat
    let hump: CGFloat
    /// Ligne du sol, par rapport au centre du cadre.
    static let baseline: CGFloat = 33

    func path(in r: CGRect) -> Path {
        let oy = r.midY + Self.baseline, ox = r.midX
        let span = head - tail
        var p = Path()
        p.move(to: CGPoint(x: ox + tail, y: oy))
        p.addCurve(to: CGPoint(x: ox + head, y: oy),
                   control1: CGPoint(x: ox + tail + span * 0.12, y: oy - hump * 1.33),
                   control2: CGPoint(x: ox + head - span * 0.12, y: oy - hump * 1.33))
        return p
    }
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
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(CompanionSettings.tricksKey) private var tricks = true
    // Figures : chaque changement de jeton joue la figure une fois.
    @State private var danceToken = 0
    @State private var yogaToken = 0
    @State private var walkToken = 0
    @State private var lastTrick: CompanionTrick?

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
            .task {
                // De temps en temps, pas souvent : une petite figure toutes les 4 à 8 minutes (désactivable).
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Double.random(in: CompanionSettings.trickInterval)))
                    guard !Task.isCancelled else { break }
                    if tricks, !reduceMotion, scenePhase == .active, !dragging, !showMenu, model.companionNudge == nil {
                        perform(nil)
                    }
                }
            }
        }
    }

    /// Joue une figure (au hasard, jamais deux fois la même de suite ; ou la suivante pour « Fais une figure ! »).
    private func perform(_ trick: CompanionTrick?) {
        let all = CompanionTrick.allCases
        let next: CompanionTrick
        if let trick {
            next = trick
        } else {
            next = all.filter { $0 != lastTrick }.randomElement() ?? .dance
        }
        lastTrick = next
        switch next {
        case .dance: danceToken += 1
        case .yoga: yogaToken += 1
        case .walk: walkToken += 1
        }
    }

    /// Figure suivante dans l'ordre danse → yoga → chenille (bouton « Fais une figure ! »).
    private func performNext() {
        let all = CompanionTrick.allCases
        let i = lastTrick.flatMap { all.firstIndex(of: $0) }.map { ($0 + 1) % all.count } ?? 0
        perform(all[i])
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
        KeyframeAnimator(initialValue: BuddyPose(), trigger: danceToken) { dance in
            KeyframeAnimator(initialValue: BuddyPose(), trigger: yogaToken) { yoga in
                KeyframeAnimator(initialValue: BuddyPose(), trigger: walkToken) { walk in
                    BuddyBody(pose: dance.combined(yoga).combined(walk), blink: blink, look: onRight ? -1 : 1,
                              smiling: model.companionNudge != nil || showMenu, walkDir: onRight ? -1 : 1)
                } keyframes: { _ in
                    // Chenille : il se déplie, fait 3 pas vers le milieu de l'écran, demi-tour, 3 pas, se replie.
                    KeyframeTrack(\.unfold) {
                        CubicKeyframe(1, duration: 0.45)
                        LinearKeyframe(1, duration: 3.6)
                        CubicKeyframe(0, duration: 0.45)
                    }
                    KeyframeTrack(\.walk) {
                        LinearKeyframe(0, duration: 0.45)
                        LinearKeyframe(6, duration: 3.6)
                        LinearKeyframe(6, duration: 0.45)
                        MoveKeyframe(0)
                    }
                }
            } keyframes: { _ in
                // Yoga : yeux fermés, tapis, il s'étire vers le haut, puis se penche d'un côté et de l'autre.
                KeyframeTrack(\.eyesClosed) {
                    MoveKeyframe(1)
                    LinearKeyframe(1, duration: 4.2)
                    MoveKeyframe(0)
                }
                KeyframeTrack(\.mat) {
                    CubicKeyframe(1, duration: 0.35)
                    LinearKeyframe(1, duration: 3.6)
                    CubicKeyframe(0, duration: 0.35)
                }
                KeyframeTrack(\.scaleY) {
                    CubicKeyframe(1.22, duration: 0.7)
                    LinearKeyframe(1.22, duration: 0.5)
                    CubicKeyframe(1, duration: 0.5)
                    LinearKeyframe(1, duration: 2.1)
                    SpringKeyframe(1, duration: 0.4)
                }
                KeyframeTrack(\.scaleX) {
                    CubicKeyframe(0.88, duration: 0.7)
                    LinearKeyframe(0.88, duration: 0.5)
                    CubicKeyframe(1, duration: 0.5)
                }
                KeyframeTrack(\.rotation) {
                    LinearKeyframe(0, duration: 1.7)
                    CubicKeyframe(24, duration: 0.6)
                    LinearKeyframe(24, duration: 0.5)
                    CubicKeyframe(-24, duration: 0.8)
                    LinearKeyframe(-24, duration: 0.5)
                    SpringKeyframe(0, duration: 0.5)
                }
                KeyframeTrack(\.om) {
                    LinearKeyframe(0, duration: 0.6)
                    LinearKeyframe(1, duration: 0.6)
                    LinearKeyframe(1, duration: 2.4)
                    LinearKeyframe(0, duration: 0.5)
                }
            }
        } keyframes: { _ in
            // Danse : il se dandine en rythme, saute, regarde à gauche et à droite, des notes s'envolent.
            KeyframeTrack(\.rotation) {
                CubicKeyframe(-14, duration: 0.2)
                CubicKeyframe(14, duration: 0.3)
                CubicKeyframe(-14, duration: 0.3)
                CubicKeyframe(14, duration: 0.3)
                CubicKeyframe(-10, duration: 0.3)
                SpringKeyframe(0, duration: 0.5)
            }
            KeyframeTrack(\.offsetY) {
                CubicKeyframe(-10, duration: 0.15)
                CubicKeyframe(0, duration: 0.15)
                CubicKeyframe(-10, duration: 0.15)
                CubicKeyframe(0, duration: 0.15)
                CubicKeyframe(-12, duration: 0.15)
                CubicKeyframe(0, duration: 0.15)
                CubicKeyframe(-8, duration: 0.15)
                CubicKeyframe(0, duration: 0.15)
                SpringKeyframe(0, duration: 0.4)
            }
            KeyframeTrack(\.scaleY) {
                CubicKeyframe(1.06, duration: 0.15)
                CubicKeyframe(0.9, duration: 0.15)
                CubicKeyframe(1.06, duration: 0.15)
                CubicKeyframe(0.9, duration: 0.15)
                CubicKeyframe(1.06, duration: 0.15)
                CubicKeyframe(0.9, duration: 0.15)
                SpringKeyframe(1, duration: 0.5)
            }
            KeyframeTrack(\.look) {
                LinearKeyframe(-1, duration: 0.3)
                LinearKeyframe(1, duration: 0.6)
                LinearKeyframe(-1, duration: 0.6)
                LinearKeyframe(0, duration: 0.4)
            }
            KeyframeTrack(\.notes) {
                LinearKeyframe(0, duration: 0.1)
                LinearKeyframe(1, duration: 2.0)
                MoveKeyframe(0)
            }
        }
            .shadow(color: .white.opacity(0.9), radius: 1)
            .shadow(color: .black.opacity(dragging ? 0.3 : 0.18), radius: dragging ? 6 : 2.5, y: dragging ? 3 : 1)
            .frame(width: size.width, height: size.height)
            .scaleEffect(dragging ? 1.1 : 1)
            .offset(y: hop ? -8 : 0)
            .contentShape(Rectangle())
            .onTapGesture { openMenu() }
            // Flèche du côté du trombone : le menu s'ouvre vers le milieu de l'écran (jamais hors de l'écran).
            .popover(isPresented: $showMenu, arrowEdge: onRight ? .trailing : .leading) {
                CompanionMenu(model: model, onCamera: onCamera, onTrick: { performNext() }) { showMenu = false }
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
    let onTrick: () -> Void
    let close: () -> Void
    @AppStorage(CompanionSettings.enabledKey) private var enabled = true
    @AppStorage(CompanionSettings.bubblesKey) private var bubbles = true
    @AppStorage(CompanionSettings.tricksKey) private var tricks = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            Toggle(isOn: $tricks) {
                Label("Petites figures de temps en temps", systemImage: "figure.dance")
                    .font(.subheadline.weight(.medium))
            }
            .tint(Theme.lavenderDeep)
            .padding(.horizontal, 8)
            if !reduceMotion {
                row("Fais une figure !", detail: "Danse, yoga ou chenille, chacun son tour", icon: "sparkles") { onTrick() }
            }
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
