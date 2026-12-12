import SwiftUI

/// Éditeur de rognage : quatre coins et quatre côtés, loupe, redétection explicite.
struct CropEditorView: View {
    let model: ReviewModel
    @Environment(\.dismiss) private var dismiss
    @State private var quad: Quad
    @State private var active: Int?
    @State private var dragStart: Quad?
    @State private var detecting = false
    @State private var applying = false
    @State private var notice: String?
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
                Text("Glisse les coins ou les côtés de la diapo")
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
                            handle(i + 4, at: point(midpoint(i), in: rect), rect: rect)
                        }
                        ForEach(0..<4, id: \.self) { i in
                            handle(i, at: pts[i], rect: rect)
                        }
                        if let i = active {
                            loupe(for: i < 4 ? quad[i] : midpoint(i - 4), rect: rect, area: geo.size)
                        }
                    }
                    .coordinateSpace(name: "cropCanvas")
                    .allowsHitTesting(!detecting && !applying)
                }
                if let notice {
                    Text(notice).font(.footnote).foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center).padding(.horizontal, 12)
                }

                HStack(spacing: 10) {
                    pill("Annuler") { dismiss() }.disabled(applying)
                    pill(detecting ? "Analyse…" : "Auto", icon: "sparkles") { redetect() }
                        .disabled(detecting || applying)
                    pill("Tout", icon: "arrow.up.left.and.arrow.down.right") {
                        notice = nil; withAnimation(.snappy) { quad = .full }
                    }.disabled(detecting || applying)
                    Button { confirm() } label: {
                        Group {
                            if applying { ProgressView().tint(.white) }
                            else { Text("OK").font(.headline).foregroundStyle(.white) }
                        }
                        .padding(.horizontal, 22).padding(.vertical, 13)
                    }
                    .disabled(detecting || applying || !CropHandleGeometry.valid(quad.points))
                    .buttonStyle(PressStyle())
                    .glassCapsule(tint: .indigo, interactive: true)
                }
                .padding(.bottom, 8)
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(applying)
    }

    private func midpoint(_ i: Int) -> CGPoint {
        let a = quad[i], b = quad[(i + 1) % 4]
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    private func redetect() {
        guard !detecting, !applying, let original = model.original else { return }
        detecting = true; notice = nil
        let preferred = quad
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                QuadDetector.detect(in: original, preferred: preferred, thorough: true)
            }.value
            detecting = false
            if let result { withAnimation(.snappy) { quad = result } }
            else { notice = "Contour incertain : ajuste les poignées, le cadre actuel est conservé." }
        }
    }

    private func confirm() {
        guard !detecting, !applying else { return }
        guard quad != model.quad else { dismiss(); return }
        applying = true; notice = nil
        let previous = model.quad
        model.quad = quad
        Task {
            let succeeded = await model.recrop()
            applying = false
            if succeeded { model.cropConfirmed = true; dismiss() }
            else {
                model.quad = previous
                notice = model.processingError ?? "Recadrage impossible : photo précédente conservée."
            }
        }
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
        let isSide = i >= 4
        let side = i % 4
        let a = point(quad[side], in: rect), b = point(quad[(side + 1) % 4], in: rect)
        let angle = Angle(radians: Double(atan2(b.y - a.y, b.x - a.x)))
        return Group {
            if isSide {
                Capsule().fill(.white)
                    .frame(width: active == i ? 36 : 28, height: 10)
                    .overlay(Capsule().stroke(Color.indigo, lineWidth: 2))
                    .rotationEffect(angle)
            } else {
                Circle().fill(.white)
                    .frame(width: active == i ? 28 : 22, height: active == i ? 28 : 22)
                    .overlay(Circle().stroke(Color.indigo, lineWidth: 3))
            }
        }
        .shadow(radius: 3)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .position(p)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("cropCanvas"))
                .onChanged { value in
                    if active != i {
                        active = i
                        dragStart = quad
                        notice = nil
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    guard let initial = dragStart else { return }
                    let moved = CropHandleGeometry.drag(initial.points, handle: i,
                                                        translation: value.translation, display: rect.size)
                    for index in 0..<4 { quad[index] = moved[index] }
                }
                .onEnded { _ in active = nil; dragStart = nil }
        )
        .accessibilityLabel(isSide ? ["Côté supérieur", "Côté droit", "Côté inférieur", "Côté gauche"][side]
                            : ["Coin supérieur gauche", "Coin supérieur droit", "Coin inférieur droit", "Coin inférieur gauche"][side])
        .accessibilityIdentifier("crop.handle.\(i)")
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
        guard img.width > 0, img.height > 0 else { return .zero }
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
