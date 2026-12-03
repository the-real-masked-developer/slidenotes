import SwiftUI

/// Éditeur de rognage : 4 coins à glisser, loupe de précision, retour auto / plein cadre.
struct CropEditorView: View {
    let model: ReviewModel
    @Environment(\.dismiss) private var dismiss
    @State private var quad: Quad
    @State private var active: Int?
    @State private var dragStart: CGPoint?
    private let image: UIImage

    init(model: ReviewModel) {
        self.model = model
        _quad = State(initialValue: model.quad)
        image = model.original.map { UIImage(cgImage: $0) } ?? UIImage()
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Text("Glisse les coins sur les bords de la diapo")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassCapsule()
                    .padding(.top, 8)

                GeometryReader { geo in
                    let rect = fitRect(image.size, in: geo.size)
                    let pts = (0..<4).map { point(quad[$0], in: rect) }
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        Image(uiImage: image).resizable()
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                        MaskShape(rect: rect, points: pts)
                            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                        QuadShape(points: pts)
                            .stroke(Color.indigo, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                        ForEach(0..<4, id: \.self) { i in
                            handle(i, at: pts[i], rect: rect)
                        }
                        if let i = active {
                            loupe(for: quad[i], rect: rect, area: geo.size)
                        }
                    }
                }

                HStack(spacing: 10) {
                    pill("Annuler") { dismiss() }
                    pill("Auto", icon: "sparkles") { withAnimation(.snappy) { quad = model.detectedQuad } }
                    pill("Tout", icon: "arrow.up.left.and.arrow.down.right") { withAnimation(.snappy) { quad = .full } }
                    Button {
                        let changed = quad != model.quad
                        model.quad = quad
                        dismiss()
                        if changed { Task { await model.recrop() } }
                    } label: {
                        Text("OK").font(.headline).foregroundStyle(.white)
                            .padding(.horizontal, 22).padding(.vertical, 13)
                    }
                    .buttonStyle(PressStyle())
                    .glassCapsule(tint: .indigo, interactive: true)
                }
                .padding(.bottom, 8)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func pill(_ title: String, icon: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 13)
        }
        .buttonStyle(PressStyle())
        .glassCapsule(interactive: true)
    }

    private func handle(_ i: Int, at p: CGPoint, rect: CGRect) -> some View {
        Circle()
            .fill(.white)
            .frame(width: active == i ? 28 : 22, height: active == i ? 28 : 22)
            .overlay(Circle().stroke(Color.indigo, lineWidth: 3))
            .shadow(radius: 3)
            .frame(width: 54, height: 54)
            .contentShape(Circle())
            .position(p)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if active != i {
                            active = i
                            dragStart = quad[i]
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        let s = dragStart ?? quad[i]
                        quad[i] = CGPoint(x: min(max(s.x + v.translation.width / rect.width, 0), 1),
                                          y: min(max(s.y + v.translation.height / rect.height, 0), 1))
                    }
                    .onEnded { _ in active = nil; dragStart = nil }
            )
            .animation(.spring(response: 0.2), value: active)
    }

    /// Loupe ×3 affichée du côté opposé au doigt.
    private func loupe(for p: CGPoint, rect: CGRect, area: CGSize) -> some View {
        let size: CGFloat = 120, zoom: CGFloat = 3
        let w = rect.width * zoom, h = rect.height * zoom
        let fingerOnLeft = rect.minX + p.x * rect.width < area.width / 2
        return Image(uiImage: image).resizable()
            .frame(width: w, height: h)
            .offset(x: size / 2 - p.x * w, y: size / 2 - p.y * h)
            .frame(width: size, height: size, alignment: .topLeading)
            .background(Color.black)
            .clipShape(Circle())
            .overlay {
                ZStack {
                    Rectangle().fill(Color.indigo).frame(width: 1.5, height: 22)
                    Rectangle().fill(Color.indigo).frame(width: 22, height: 1.5)
                }
            }
            .overlay(Circle().stroke(.white, lineWidth: 3))
            .shadow(radius: 8)
            .position(x: fingerOnLeft ? area.width - size / 2 - 12 : size / 2 + 12, y: size / 2 + 4)
            .allowsHitTesting(false)
    }

    private func point(_ n: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + n.x * rect.width, y: rect.minY + n.y * rect.height)
    }

    private func fitRect(_ img: CGSize, in area: CGSize, inset: CGFloat = 28) -> CGRect {
        let aw = max(area.width - 2 * inset, 1), ah = max(area.height - 2 * inset, 1)
        let s = min(aw / img.width, ah / img.height)
        let w = img.width * s, h = img.height * s
        return CGRect(x: (area.width - w) / 2, y: (area.height - h) / 2, width: w, height: h)
    }
}

private struct MaskShape: Shape {
    let rect: CGRect
    let points: [CGPoint]
    func path(in _: CGRect) -> Path {
        var p = Path(rect)
        p.addLines(points)
        p.closeSubpath()
        return p
    }
}
