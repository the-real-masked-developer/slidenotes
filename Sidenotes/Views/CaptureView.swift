import SwiftUI
import AVFoundation

struct CaptureView: View {
    let docID: UUID
    var insertAfter: UUID? = nil
    /// Mode « photo sur la page » : la photo est renvoyée telle quelle et l'appareil se ferme.
    var onCapture: ((Data, Quad?) -> Void)? = nil
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CameraService()
    @State private var review: ReviewModel?
    @State private var processing = false
    @State private var flash = false
    @State private var pinchBase: CGFloat = 1
    @State private var focusPoint: CGPoint?
    @State private var lastInserted: UUID?
    /// Mode Sélection : après la photo, on entoure soi-même la zone à garder (diapo en partie masquée…).
    @State private var selectionMode = false
    @State private var pendingSelection: PendingSelection?

    struct PendingSelection: Identifiable {
        let id = UUID()
        let data: Data
        let image: UIImage
    }

    private var slides: [Slide] { store.document(docID)?.slides ?? [] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 14) {
                topBar
                preview
                hint
                bottomBar
            }
            .padding(.horizontal, 12)

            if flash { Color.white.ignoresSafeArea().transition(.opacity) }
            if processing {
                ProgressView().controlSize(.large).tint(.white)
                    .padding(26).glass(RoundedRectangle(cornerRadius: 22))
            }
            if camera.authorized == false { permissionView }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear {
            camera.onPhoto = handlePhoto
            // Capture automatique activée par défaut ; flash toujours éteint par défaut (remis à zéro une fois).
            let d = UserDefaults.standard
            camera.autoCapture = d.object(forKey: SettingsKeys.autoCaptureDefault) as? Bool ?? true
            if !d.bool(forKey: "flash.offByDefault") {
                d.set(0, forKey: SettingsKeys.flashMode)
                d.set(true, forKey: "flash.offByDefault")
            }
            camera.start()
        }
        .onDisappear { camera.stop() }
        .fullScreenCover(item: $pendingSelection) { pending in
            SelectionCaptureView(image: pending.image,
                                 onCancel: { pendingSelection = nil; camera.detectionPaused = false },
                                 onConfirm: { quad in
                                     pendingSelection = nil
                                     finish(pending.data, chosen: quad)
                                 })
        }
        .fullScreenCover(item: $review, onDismiss: { camera.detectionPaused = false }) { model in
            PageEditorView(model: model, isNew: true,
                       onCancel: { review = nil },
                       onValidate: {
                           lastInserted = store.addSlide(to: docID, model: model, after: lastInserted ?? insertAfter)
                           UINotificationFeedbackGenerator().notificationOccurred(.success)
                           review = nil
                       })
        }
    }

    // MARK: Sous-vues

    private var topBar: some View {
        HStack {
            GlassIconButton(systemName: "xmark", size: 44) { dismiss() }
            Spacer()
            if UserDefaults.standard.integer(forKey: SettingsKeys.flashMode) != 0 {
                Image(systemName: "bolt.circle.fill").foregroundStyle(.yellow).font(.title3)
            }
            Text("\(slides.count) page\(slides.count > 1 ? "s" : "")")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassCapsule()
            Spacer()
            Button {
                selectionMode.toggle()
                if selectionMode { camera.autoCapture = false }
                UISelectionFeedbackGenerator().selectionChanged()
            } label: {
                Label("Sélection", systemImage: "selection.pin.in.out")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selectionMode ? Color.white : Color.primary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .buttonStyle(PressStyle())
            .glassCapsule(tint: selectionMode ? .indigo : nil, interactive: true)
            .accessibilityHint("Après la photo, entoure la partie à garder")
            Button {
                camera.autoCapture.toggle()
                UISelectionFeedbackGenerator().selectionChanged()
            } label: {
                Label("Auto", systemImage: camera.autoCapture ? "timer" : "hand.tap")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(camera.autoCapture ? Color.white : Color.primary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .buttonStyle(PressStyle())
            .glassCapsule(tint: camera.autoCapture ? .indigo : nil, interactive: true)
        }
        .padding(.top, 8)
    }

    private var preview: some View {
        ZStack {
            CameraPreview(camera: camera)
            QuadShape(points: camera.livePoints ?? [])
                .fill(Color.indigo.opacity(0.18))
            QuadShape(points: camera.livePoints ?? [])
                .stroke(Color.indigo, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
            if let p = focusPoint {
                RoundedRectangle(cornerRadius: 6).stroke(.yellow, lineWidth: 1.5)
                    .frame(width: 70, height: 70).position(p).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { loc in
            camera.focus(at: loc)
            withAnimation { focusPoint = loc }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { withAnimation { focusPoint = nil } }
        }
        .gesture(MagnifyGesture()
            .onChanged { camera.setZoom(pinchBase * $0.magnification) }
            .onEnded { _ in pinchBase = camera.zoom })
        .overlay(alignment: .bottom) {
            Button {
                let next: CGFloat = camera.zoom < 1.9 ? 2 : (camera.zoom < 2.9 ? 3 : 1)
                camera.setZoom(next); pinchBase = next
            } label: {
                Text(String(format: camera.zoom < 10 ? "%.1f×" : "%.0f×", camera.zoom))
                    .font(.footnote.weight(.bold)).monospacedDigit()
                    .frame(width: 48, height: 32)
            }
            .buttonStyle(PressStyle())
            .glassCapsule(interactive: true)
            .padding(.bottom, 12)
        }
    }

    private var hint: some View {
        let found = camera.livePoints != nil
        return Label(found ? "Diapo détectée" : "Vise la diapo projetée",
                     systemImage: found ? "checkmark.circle.fill" : "viewfinder")
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, value: found)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(found ? Color.green : Color.secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassCapsule()
            .animation(.easeInOut(duration: 0.2), value: found)
    }

    private var bottomBar: some View {
        HStack {
            Group {
                if let last = slides.last {
                    SlideThumbnail(url: store.croppedURL(docID, last.id), key: "\(last.id)-\(last.version)")
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onTapGesture { dismiss() }
                } else {
                    Color.clear.frame(width: 56, height: 56)
                }
            }
            Spacer()
            Button { camera.capture() } label: {
                ZStack {
                    Circle().stroke(.white.opacity(0.35), lineWidth: 4)
                    Circle()
                        .trim(from: 0, to: camera.autoCapture ? camera.stability : 0)
                        .stroke(Color.indigo, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.1), value: camera.stability)
                    Circle().fill(.white).padding(8)
                }
                .frame(width: 80, height: 80)
            }
            .buttonStyle(PressStyle())
            .disabled(camera.isCapturing || processing)
            Spacer()
            Button { dismiss() } label: {
                Text("OK").font(.headline).foregroundStyle(.white).frame(width: 56, height: 56)
            }
            .buttonStyle(PressStyle())
            .glass(Circle(), tint: .indigo, interactive: true)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var permissionView: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill").font(.largeTitle)
            Text("Accès à l'appareil photo refusé").font(.headline)
            Button("Ouvrir les Réglages") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(28).glass(RoundedRectangle(cornerRadius: 24))
    }

    // MARK: Logique

    private func handlePhoto(_ data: Data) {
        if selectionMode {
            camera.detectionPaused = true
            Task {
                let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    ImageProcessor.uprightImage(from: data).map { UIImage(cgImage: $0) }
                }.value
                if let image { pendingSelection = PendingSelection(data: data, image: image) } else { camera.detectionPaused = false }
            }
            return
        }
        finish(data, chosen: nil)
    }

    private func finish(_ data: Data, chosen: Quad?) {
        if let onCapture {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCapture(data, chosen)
            dismiss()
            return
        }
        camera.detectionPaused = true
        withAnimation(.easeOut(duration: 0.08)) { flash = true }
        withAnimation(.easeIn(duration: 0.25).delay(0.08)) { flash = false }
        processing = true
        Task {
            let model = await ReviewModel.fromCapture(data, chosen: chosen)
            processing = false
            if let model { review = model } else { camera.detectionPaused = false }
        }
    }
}

struct QuadShape: Shape {
    var points: [CGPoint]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard points.count == 4 else { return p }
        p.addLines(points)
        p.closeSubpath()
        return p
    }
}

private final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private struct CameraPreview: UIViewRepresentable {
    let camera: CameraService
    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.backgroundColor = .black
        v.previewLayer.session = camera.session
        v.previewLayer.videoGravity = .resizeAspect
        camera.attach(v.previewLayer)
        return v
    }
    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

/// Mode Sélection : la photo figée, on tire un cadre (au stylet ou au doigt) autour de la partie à garder.
struct SelectionCaptureView: View {
    let image: UIImage
    let onCancel: () -> Void
    let onConfirm: (Quad) -> Void
    @State private var start: CGPoint?
    @State private var rect: CGRect?

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button("Annuler", action: onCancel).foregroundStyle(.white)
                Spacer()
                Text("Entoure la partie à garder").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                Button("Toute la photo") { onConfirm(.full) }.foregroundStyle(.white)
            }
            .padding(.horizontal, 16).padding(.top, 8)
            GeometryReader { g in
                let fit = fitted(in: g.size)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: fit.width, height: fit.height)
                        .position(x: fit.midX, y: fit.midY)
                    if let r = rect {
                        Path { p in
                            p.addRect(CGRect(origin: .zero, size: g.size))
                            p.addRect(r)
                        }
                        .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
                        Rectangle().stroke(Color.indigo, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                            .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        let s = clamp(v.startLocation, fit), e = clamp(v.location, fit)
                        rect = CGRect(x: min(s.x, e.x), y: min(s.y, e.y), width: abs(e.x - s.x), height: abs(e.y - s.y))
                    })
                .onChange(of: g.size) { _, _ in rect = nil }
                .overlay(alignment: .bottom) {
                    Button {
                        guard let r = rect, r.width > 12, r.height > 12 else { return }
                        // Cadre → coordonnées normalisées de la photo (origine en haut à gauche).
                        func n(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - fit.minX) / fit.width, y: (p.y - fit.minY) / fit.height) }
                        onConfirm(Quad(topLeft: n(CGPoint(x: r.minX, y: r.minY)), topRight: n(CGPoint(x: r.maxX, y: r.minY)),
                                       bottomRight: n(CGPoint(x: r.maxX, y: r.maxY)), bottomLeft: n(CGPoint(x: r.minX, y: r.maxY))))
                    } label: {
                        Label("Garder cette partie", systemImage: "checkmark")
                            .font(.headline).foregroundStyle(.white)
                            .padding(.horizontal, 24).padding(.vertical, 14)
                    }
                    .buttonStyle(PressStyle())
                    .glassCapsule(tint: .indigo, interactive: true)
                    .opacity((rect?.width ?? 0) > 12 ? 1 : 0.4)
                    .padding(.bottom, 16)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func fitted(in size: CGSize) -> CGRect {
        let s = min(size.width / max(image.size.width, 1), size.height / max(image.size.height, 1))
        let w = image.size.width * s, h = image.size.height * s
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func clamp(_ p: CGPoint, _ r: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }
}
