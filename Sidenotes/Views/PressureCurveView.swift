import SwiftUI

struct PressureCurveButton: View {
    let title: String
    let curve: PressureCurve
    var resetCurve: PressureCurve = .linear
    let onSave: (PressureCurve) -> Void
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: { Label(title, systemImage: "chart.xyaxis.line") }
            .sheet(isPresented: $showing) {
                PressureCurveEditor(title: title, curve: curve, resetCurve: resetCurve, onSave: onSave)
                    .presentationDetents([.large])
            }
    }
}

private struct PressureCurveEditor: View {
    let title: String
    let onSave: (PressureCurve) -> Void
    let resetCurve: PressureCurve
    @State private var draft: PressureCurve
    @Environment(\.dismiss) private var dismiss
    init(title: String, curve: PressureCurve, resetCurve: PressureCurve, onSave: @escaping (PressureCurve) -> Void) {
        self.title = title; self.onSave = onSave; self.resetCurve = resetCurve
        _draft = State(initialValue: curve)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Réponse du stylet").font(.title2.bold())
                        Spacer(minLength: 8)
                        Button { draft = resetCurve } label: {
                            Label("Réinitialiser", systemImage: "arrow.counterclockwise")
                                .font(.subheadline.weight(.semibold))
                        }.buttonStyle(.borderless)
                        .accessibilityHint("Rétablir la courbe par défaut. Appliquer pour enregistrer.")
                    }
                    Text("Déplace les trois points intermédiaires. Les extrémités restent fixes.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack { preset("Souple", .soft); preset("Linéaire", .linear); preset("Ferme", .firm) }
                    Text("Réponse").font(.caption.weight(.semibold))
                    GeometryReader { geo in
                        let w = max(1, geo.size.width - 36), h = max(1, geo.size.height - 36)
                        ZStack(alignment: .topLeading) {
                            Path { path in
                                for i in 0...4 {
                                    let t = CGFloat(i) / 4
                                    path.move(to: CGPoint(x: 18, y: 18+t*h))
                                    path.addLine(to: CGPoint(x: 18+w, y: 18+t*h))
                                    path.move(to: CGPoint(x: 18+t*w, y: 18))
                                    path.addLine(to: CGPoint(x: 18+t*w, y: 18+h))
                                }
                            }.stroke(Theme.ink.opacity(0.13), lineWidth: 1)
                            Path { path in
                                path.move(to: CGPoint(x: 18, y: 18+h))
                                path.addLine(to: CGPoint(x: 18+w, y: 18))
                            }.stroke(Theme.ink.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4,4]))
                            Path { path in
                                path.move(to: CGPoint(x: 18, y: 18+h))
                                for i in 0..<4 {
                                    let s = draft.segment(i), dx = w/4
                                    let x = 18 + CGFloat(i)*dx
                                    func y(_ v: Double) -> CGFloat { 18+(1-CGFloat(v))*h }
                                    path.addCurve(to: CGPoint(x: x+dx, y: y(s.end)),
                                                  control1: CGPoint(x: x+dx/3, y: y(s.control1)),
                                                  control2: CGPoint(x: x+2*dx/3, y: y(s.control2)))
                                }
                            }.stroke(Theme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                            ForEach(0..<5, id: \.self) { i in
                                Circle().fill(i == 0 || i == 4 ? Theme.ink : Color.white)
                                    .overlay(Circle().strokeBorder(Theme.ink, lineWidth: 2))
                                    .frame(width: 19, height: 19).frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                                    .position(x: 18+CGFloat(i)*w/4, y: 18+(1-CGFloat(draft.values[i]))*h)
                                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("curve")).onChanged { v in
                                        draft.move(i, to: Double(1-(v.location.y-18)/h))
                                    }).accessibilityHidden(true)
                            }
                        }.coordinateSpace(name: "curve")
                    }.frame(height: 220)
                    Text("Force appliquée →").font(.caption.weight(.semibold)).frame(maxWidth: .infinity, alignment: .trailing)
                    ForEach(1...3, id: \.self) { i in
                        HStack {
                            Text("\(i*25) %").monospacedDigit().frame(width: 48, alignment: .leading)
                            Slider(value: Binding(get: { draft.values[i] }, set: { draft.move(i, to: $0) }), in: 0...1)
                                .accessibilityLabel("Réponse à \(i*25) pour cent de pression")
                            Text("\(Int((draft.values[i]*100).rounded())) %").monospacedDigit().frame(width: 52)
                        }.font(.caption)
                    }
                    Text("Aperçu de la réponse").font(.headline)
                    Canvas { context, size in
                        for i in 0..<96 {
                            let t = CGFloat(i)/95, width = 1 + draft.response(t)*13
                            let x = 14 + (size.width-28)*t, y = size.height/2 + sin(t*CGFloat.pi*3)*9
                            context.fill(Path(ellipseIn: CGRect(x: x-width/2, y: y-width/2, width: width, height: width)), with: .color(Theme.ink))
                        }
                    }.frame(height: 54)
                    Text("La courbe est lissée automatiquement entre les points. Réinitialiser restaure le réglage par défaut ; Appliquer enregistre le choix. Les anciens traits restent inchangés. Une courbe personnalisée utilise GPen T pour les plumes et pinceaux sensibles à la pression.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Appliquer") { onSave(draft); dismiss() }.bold() }
            }
        }.tint(Theme.ink)
    }
    private func preset(_ label: String, _ value: PressureCurve) -> some View {
        Button { draft = value } label: {
            Text(label).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(draft == value ? Theme.lavender : Theme.card, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityAddTraits(draft == value ? .isSelected : [])
    }
}
