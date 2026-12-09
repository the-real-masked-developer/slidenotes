import SwiftUI
import AVFoundation
import UIKit

struct CaptureView: View {
    let docID: UUID
    var insertAfter: UUID? = nil
    /// Mode « photo sur la page » : la photo est renvoyée telle quelle et l'appareil se ferme.
    var onCapture: ((Data, Quad?) -> Void)? = nil
    /// Disponible uniquement dans un carnet en mode cours actif. Renvoie false si la photo doit rester en attente.
    var onCaptureBatch: ((URL) async -> Bool)? = nil
    @State private var multiple = false
    @State private var batch: [CaptureGalleryItem] = []
    @State private var showBatch = false
    @State private var discardBatch = false
    @State private var batchError: String?
    @State private var insertingBatch = false
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var suspendedCamera = false
    @StateObject private var camera = CameraService()
    @State private var review: ReviewModel?
    @State private var processing = false
    @State private var flash = false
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

            GeometryReader { geometry in
                let sideShutter = UIDevice.current.userInterfaceIdiom == .pad && geometry.size.width > geometry.size.height
                VStack(spacing: 14) {
                    topBar
                    CameraPreviewLayout(sideShutter: sideShutter, preview: preview, shutter: shutter)
                    hint
                    bottomBar(sideShutter: sideShutter)
                }
                .padding(.horizontal, 12)
            }

            if flash { Color.white.ignoresSafeArea().transition(.opacity).allowsHitTesting(false) }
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
            camera.autoCapture = !selectionMode && (d.object(forKey: SettingsKeys.autoCaptureDefault) as? Bool ?? true)
            if !d.bool(forKey: "flash.offByDefault") {
                d.set(0, forKey: SettingsKeys.flashMode)
                d.set(true, forKey: "flash.offByDefault")
            }
            camera.start()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                suspendedCamera = true
                camera.stop()
            } else if phase == .active && suspendedCamera {
                suspendedCamera = false
                camera.start()
                camera.detectionPaused = processing || insertingBatch || showBatch || discardBatch || pendingSelection != nil || review != nil
            }
        }
        .onDisappear { camera.stop(); if !insertingBatch { batch.forEach { $0.discardTemporary() } } }
        .sheet(isPresented: $showBatch, onDismiss: { camera.detectionPaused = false }) {
            CaptureGallerySheet(items: batch, remove: removeBatchPhoto, live: false)
        }
        .alert("Abandonner la capture ?", isPresented: $discardBatch) {
            Button("Continuer", role: .cancel) { camera.detectionPaused = false }
            Button("Abandonner", role: .destructive) {
                batch.forEach { $0.discardTemporary() }; batch = []; dismiss()
            }
        } message: {
            Text(batch.count == 1 ? "La photo en attente sera supprimée." : "Les \(batch.count) photos en attente seront supprimées.")
        }
        .alert("Capture multiple", isPresented: Binding(get: { batchError != nil }, set: { if !$0 { batchError = nil } })) {
            Button("OK", role: .cancel) { batchError = nil }
        } message: { Text(batchError ?? "") }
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
            GlassIconButton(systemName: "xmark", size: 44) {
                if batch.isEmpty { dismiss() }
                else { camera.detectionPaused = true; discardBatch = true }
            }.disabled(insertingBatch || camera.isCapturing)
            Spacer()
            if UserDefaults.standard.integer(forKey: SettingsKeys.flashMode) != 0 {
                Image(systemName: "bolt.circle.fill").foregroundStyle(.yellow).font(.title3)
            }
            Text("\(slides.count) page\(slides.count > 1 ? "s" : "")")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassCapsule()
            Spacer()
            if onCaptureBatch != nil {
            Button {
                multiple = false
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
            .accessibilityHint("Après la photo, trace le cadre au Pencil ; zoome et déplace avec les doigts")
            .disabled(!batch.isEmpty || insertingBatch || camera.isCapturing)
            }
            if onCaptureBatch != nil {
                Button {
                    multiple.toggle()
                    if multiple { selectionMode = false; camera.autoCapture = false }
                } label: {
                    Image(systemName: "photo.stack").font(.headline).padding(10)
                }
                .buttonStyle(PressStyle())
                .glassCapsule(tint: multiple ? .indigo : nil, interactive: true)
                .accessibilityLabel("Multiple")
                .accessibilityAddTraits(multiple ? .isSelected : [])
                .disabled(!batch.isEmpty || insertingBatch || camera.isCapturing)
            }
            Button {
                camera.autoCapture.toggle()
                if camera.autoCapture { selectionMode = false; multiple = false }
                UISelectionFeedbackGenerator().selectionChanged()
            } label: {
                Label("Auto", systemImage: camera.autoCapture ? "timer" : "hand.tap")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(camera.autoCapture ? Color.white : Color.primary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .buttonStyle(PressStyle())
            .glassCapsule(tint: camera.autoCapture ? .indigo : nil, interactive: true)
            .disabled(!batch.isEmpty || insertingBatch || camera.isCapturing)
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
        .modifier(CameraZoomControls(camera: camera))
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

    private func bottomBar(sideShutter: Bool) -> some View {
        HStack {
            Group {
                if multiple {
                    CaptureGalleryButton(items: batch) {
                        camera.detectionPaused = true; showBatch = true
                    }.disabled(insertingBatch || camera.isCapturing)
                } else if let last = slides.last {
                    SlideThumbnail(url: store.croppedURL(docID, last.id), key: "\(last.id)-\(last.version)")
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onTapGesture { dismiss() }
                } else {
                    Color.clear.frame(width: 56, height: 56)
                }
            }
            Spacer()
            if !sideShutter { shutter }
            Spacer()
            // Capture simple : déclencheur et croix ; la sélection se valide sur la photo figée.
            if multiple {
                Button { commitBatch() } label: {
                    if insertingBatch { ProgressView().frame(width: 56, height: 56) }
                    else { Text("OK").font(.headline).frame(width: 56, height: 56) }
                }
                .buttonStyle(PressStyle()).glassCapsule(tint: .indigo, interactive: true)
                .disabled(batch.isEmpty || insertingBatch || camera.isCapturing)
            } else {
                Color.clear.frame(width: 56, height: 56).allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var shutter: some View {
        Button { camera.capture() } label: {
            ZStack {
                Circle().stroke(.white.opacity(0.35), lineWidth: 4)
                CameraAutoProgressRing(progress: camera.automaticProgress, tint: .indigo, lineWidth: 4)
                Circle().fill(.white).padding(8)
            }
            .frame(width: 80, height: 80)
        }
        .buttonStyle(PressStyle())
        .disabled(camera.isCapturing || camera.isZooming || processing || insertingBatch)
        .accessibilityLabel("Prendre une photo")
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

    private func removeBatchPhoto(_ id: UUID) {
        if let item = batch.first(where: { $0.id == id }) { item.discardTemporary() }
        batch.removeAll { $0.id == id }
    }

    private func commitBatch() {
        guard let insert = onCaptureBatch, !insertingBatch, !batch.isEmpty else { return }
        insertingBatch = true; camera.autoCapture = false; camera.detectionPaused = true
        Task { @MainActor in
            while let first = batch.first, let url = first.url {
                guard await insert(url) else {
                    batchError = "L’insertion a échoué. Les photos restantes sont conservées dans la galerie : réessaie."
                    break
                }
                removeBatchPhoto(first.id)
            }
            insertingBatch = false
            if batch.isEmpty { dismiss() } else { camera.detectionPaused = false }
        }
    }

    private func handlePhoto(_ data: Data) {
        if multiple {
            do {
                let item = try CaptureGalleryItem.make(data, temporary: true)
                withAnimation(.snappy) { batch.append(item) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                withAnimation(.easeOut(duration: 0.08)) { flash = true }
                withAnimation(.easeIn(duration: 0.2).delay(0.08)) { flash = false }
            } catch { batchError = "Impossible de conserver cette photo : " + error.localizedDescription }
            return
        }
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

/// Le contenu vidéo conserve son identité SwiftUI pendant la rotation.
/// Seule la largeur réservée au déclencheur change ; l'aperçu UIKit ne
/// traverse jamais une branche conditionnelle portrait/paysage.
struct CameraAutoProgressRing: View {
    let progress: Double
    var tint: Color = .white
    var lineWidth: CGFloat = 3
    var body: some View {
        Circle()
            .trim(from: 0, to: min(1, max(0, progress)))
            .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .animation(.linear(duration: 0.1), value: progress)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Contrôles communs : zoom AVFoundation, jamais scaleEffect sur la vidéo.
struct CameraZoomControls: ViewModifier {
    @ObservedObject var camera: CameraService
    var onInteract: () -> Void = {}
    @GestureState private var pinching = false
    @State private var base: CGFloat?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(MagnifyGesture()
                .updating($pinching) { _, state, _ in state = true }
                .onChanged { value in
                    guard camera.canZoom else { return }
                    if base == nil {
                        base = camera.zoom
                        camera.beginZoomInteraction()
                    }
                    onInteract()
                    camera.setZoom((base ?? camera.zoom) * value.magnification)
                }
                .onEnded { _ in finishPinch() })
            .onChange(of: pinching) { _, active in
                if !active { finishPinch() }
            }
            .onDisappear { finishPinch() }
            .overlay(alignment: .bottom) {
                if !camera.lensStops.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(camera.lensStops, id: \.self) { factor in
                            let selected = abs(camera.zoom - factor) < 0.05
                            Button {
                                onInteract()
                                camera.setZoom(factor)
                            } label: {
                                Text(Self.label(factor))
                                    .font(.footnote.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(selected ? Color.black : Color.white)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .background(selected ? Color.white : Color.clear, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Objectif " + Self.label(factor))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                        if !camera.lensStops.contains(where: { abs(camera.zoom - $0) < 0.05 }) {
                            Text(Self.label(camera.zoom)).font(.footnote.weight(.bold)).monospacedDigit()
                                .foregroundStyle(.white).padding(.horizontal, 8)
                                .accessibilityLabel("Zoom " + Self.label(camera.zoom))
                        }
                    }
                    .padding(3)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .glassCapsule()
                    .disabled(!camera.canZoom || camera.isZooming)
                    .padding(.bottom, 12)
                }
            }
    }

    private func finishPinch() {
        guard base != nil else { return }
        base = nil
        camera.endZoomInteraction()
    }

    private static func label(_ factor: CGFloat) -> String {
        String(format: abs(factor.rounded() - factor) < 0.05 ? "%.0f×" : "%.1f×", factor)
    }
}

struct CameraPreviewLayout<Preview: View, Shutter: View>: View {
    let sideShutter: Bool
    let preview: Preview
    let shutter: Shutter

    var body: some View {
        preview
            .padding(.trailing, sideShutter ? 104 : 0)
            .overlay(alignment: .trailing) {
                if sideShutter { shutter.frame(width: 88) }
            }
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

struct CameraPreview: UIViewRepresentable {
    let camera: CameraService
    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.backgroundColor = .black
        v.previewLayer.session = camera.session
        v.previewLayer.videoGravity = .resizeAspect
        camera.attach(v.previewLayer)
        return v
    }
    func makeCoordinator() -> CameraService { camera }
    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
    static func dismantleUIView(_ uiView: PreviewUIView, coordinator: CameraService) {
        coordinator.detach(uiView.previewLayer)
    }
}

/// Sélection d'une photo figée : Pencil pour le cadre, doigts pour naviguer.
/// Le rectangle est exprimé dans l'image normalisée, indépendant du zoom et de la rotation de l'écran.
struct SelectionCaptureView: View {
    let image: UIImage
    let onCancel: () -> Void
    let onConfirm: (Quad) -> Void
    @State private var rect: CGRect?

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button("Annuler", action: onCancel).foregroundStyle(.white)
                Spacer()
                Text("Sélection").font(.headline).foregroundStyle(.white)
                Spacer()
                Button("Toute la photo") { onConfirm(.full) }.foregroundStyle(.white)
            }
            .padding(.horizontal, 16).padding(.top, 8)
            Text("Apple Pencil : cadre · Doigts : zoom et déplacement")
                .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            PencilCropCanvas(image: image, selection: $rect)
                .accessibilityLabel("Photo à sélectionner au stylet")
            Button {
                guard let r = rect, CameraCropGeometry.isValid(r) else { return }
                onConfirm(Quad(topLeft: CGPoint(x: r.minX, y: r.minY), topRight: CGPoint(x: r.maxX, y: r.minY),
                               bottomRight: CGPoint(x: r.maxX, y: r.maxY), bottomLeft: CGPoint(x: r.minX, y: r.maxY)))
            } label: {
                Label("OK", systemImage: "checkmark")
                    .font(.headline).foregroundStyle(.white)
                    .padding(.horizontal, 28).padding(.vertical, 14)
            }
            .buttonStyle(PressStyle())
            .glassCapsule(tint: .indigo, interactive: true)
            .disabled(!(rect.map(CameraCropGeometry.isValid) ?? false))
            .accessibilityLabel("Garder cette partie")
            .padding(.bottom, 16)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

/// Les deux recognizers filtrent le vrai type UIKit, pas le nombre de touches.
/// Le zoom transforme image et cadre ensemble, sans rééchantillonnage de la sélection.
private struct PencilCropCanvas: UIViewRepresentable {
    let image: UIImage
    @Binding var selection: CGRect?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CropScrollView {
        let scroll = CropScrollView()
        scroll.backgroundColor = .black
        scroll.delegate = context.coordinator
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delaysContentTouches = false
        scroll.bouncesZoom = true
        scroll.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scroll.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let imageView = context.coordinator.imageView
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: image.size)
        imageView.isUserInteractionEnabled = true
        imageView.contentMode = .scaleToFill
        scroll.addSubview(imageView)
        scroll.contentSize = image.size
        context.coordinator.attach(to: scroll)
        let pencil = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.draw(_:)))
        pencil.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pencil.minimumNumberOfTouches = 1
        pencil.maximumNumberOfTouches = 1
        pencil.requiresExclusiveTouchType = true
        imageView.addGestureRecognizer(pencil)
        scroll.onLayout = { [weak coordinator = context.coordinator, weak scroll] in
            if let scroll { coordinator?.fit(scroll) }
        }
        return scroll
    }

    func updateUIView(_ uiView: CropScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.render()
    }

    final class CropScrollView: UIScrollView {
        var onLayout: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: PencilCropCanvas
        let imageView = UIImageView()
        private let shade = CAShapeLayer()
        private let border = CAShapeLayer()
        private weak var scroll: UIScrollView?
        private var lastBounds: CGSize = .zero
        private var start: CGPoint?
        private var initialSelection: CGRect?

        init(_ parent: PencilCropCanvas) { self.parent = parent }

        func attach(to scroll: UIScrollView) {
            self.scroll = scroll
            shade.fillRule = .evenOdd
            shade.fillColor = UIColor.black.withAlphaComponent(0.50).cgColor
            border.fillColor = UIColor.clear.cgColor
            border.strokeColor = UIColor.systemIndigo.cgColor
            imageView.layer.addSublayer(shade)
            imageView.layer.addSublayer(border)
        }

        func fit(_ scroll: UIScrollView) {
            let size = scroll.bounds.size
            guard size.width > 0, size.height > 0, size != lastBounds else { return }
            let previous = lastBounds == .zero ? 1 : scroll.zoomScale / max(scroll.minimumZoomScale, 0.0001)
            lastBounds = size
            let image = parent.image.size
            let scale = min(size.width / max(image.width, 1), size.height / max(image.height, 1))
            scroll.maximumZoomScale = max(scroll.minimumZoomScale, scale * 8)
            scroll.minimumZoomScale = scale
            scroll.maximumZoomScale = scale * 8
            scroll.setZoomScale(min(scale * 8, max(scale, scale * previous)), animated: false)
            scrollViewDidZoom(scroll)
            render()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let x = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
            let y = max(0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
            let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if scrollView.contentInset != inset { scrollView.contentInset = inset }
            render()
        }

        @objc func draw(_ recognizer: UIPanGestureRecognizer) {
            let point = recognizer.location(in: imageView)
            switch recognizer.state {
            case .began:
                initialSelection = parent.selection
                let t = recognizer.translation(in: imageView)
                start = CGPoint(x: point.x - t.x, y: point.y - t.y)
                fallthrough
            case .changed, .ended:
                if let start {
                    parent.selection = CameraCropGeometry.normalizedRect(from: start, to: point, imageSize: imageView.bounds.size)
                }
                if recognizer.state == .ended { start = nil; initialSelection = nil }
            case .cancelled, .failed:
                parent.selection = initialSelection
                start = nil
                initialSelection = nil
            default: break
            }
            render()
        }

        func render() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let bounds = imageView.bounds
            shade.frame = bounds
            border.frame = bounds
            guard let r = parent.selection, CameraCropGeometry.isValid(r) else {
                shade.path = nil; border.path = nil; return
            }
            let pixel = CGRect(x: r.minX * bounds.width, y: r.minY * bounds.height,
                               width: r.width * bounds.width, height: r.height * bounds.height)
            let path = UIBezierPath(rect: bounds)
            path.append(UIBezierPath(rect: pixel))
            shade.path = path.cgPath
            border.path = UIBezierPath(rect: pixel).cgPath
            let zoom = max(scroll?.zoomScale ?? 1, 0.0001)
            border.lineWidth = 2.5 / zoom
            border.lineDashPattern = [NSNumber(value: Double(8 / zoom)), NSNumber(value: Double(5 / zoom))]
        }
    }
}
