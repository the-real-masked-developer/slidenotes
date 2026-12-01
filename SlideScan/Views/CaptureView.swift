import SwiftUI
import AVFoundation

struct CaptureView: View {
    let docID: UUID
    var insertAfter: UUID? = nil
    /// Mode « photo sur la page » : la photo est renvoyée telle quelle et l'appareil se ferme.
    var onCapture: ((Data) -> Void)? = nil
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CameraService()
    @State private var review: ReviewModel?
    @State private var processing = false
    @State private var flash = false
    @State private var pinchBase: CGFloat = 1
    @State private var focusPoint: CGPoint?
    @State private var lastInserted: UUID?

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
        if let onCapture {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCapture(data)
            dismiss()
            return
        }
        camera.detectionPaused = true
        withAnimation(.easeOut(duration: 0.08)) { flash = true }
        withAnimation(.easeIn(duration: 0.25).delay(0.08)) { flash = false }
        processing = true
        Task {
            let model = await ReviewModel.fromCapture(data)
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
