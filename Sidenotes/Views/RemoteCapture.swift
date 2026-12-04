import SwiftUI

/// Sur quel appareil tourne l'app.
enum Platform {
    /// Version Mac (Mac Catalyst) : pas de caméra utilisée, les photos viennent de l'iPhone ou de l'iPad.
    static let isMac: Bool = {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }()
}

/// Mac : « Prends la photo avec ton iPhone ou ton iPad ». La demande part tout de suite (synchro du carnet) ;
/// la fenêtre se ferme toute seule quand la photo arrive sur la page affichée.
struct RemoteCaptureSheet: View {
    let model: NotebookEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var waitedLong = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: "iphone.rear.camera")
                    Image(systemName: "arrow.right").font(.system(size: 18, weight: .bold))
                    Image(systemName: "laptopcomputer")
                }
                .font(.system(size: 34))
                .foregroundStyle(Theme.lavenderDeep)
                Text("Prends la photo avec ton iPhone ou ton iPad").font(.title3.weight(.bold)).multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "Ouvre ce carnet dans Sidenotes sur ton iPhone ou ton iPad (même bibliothèque iCloud Drive).")
                    step(2, "Touche « Prendre la photo » dans le bandeau qui apparaît en bas de l'écran.")
                    step(3, "La photo arrive ici, sur la page affichée, rognée, avec son texte.")
                }
                .frame(maxWidth: 420, alignment: .leading)
                if model.waitingCapture != nil {
                    VStack(spacing: 8) {
                        ProgressView("En attente de la photo…")
                        Text(model.othersEditing.isEmpty
                             ? "Le carnet n'est ouvert sur aucun autre appareil pour l'instant."
                             : "Ouvert sur : \(model.othersEditing.joined(separator: ", ")).")
                            .font(.caption).foregroundStyle(.secondary)
                        if waitedLong {
                            Text("Rien ne vient ? Vérifie que Sidenotes est ouvert sur ce carnet, et que les deux appareils utilisent la même bibliothèque iCloud Drive.")
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                } else {
                    Button { model.requestRemoteCapture() } label: {
                        Label("Demander une photo", systemImage: "camera").frame(maxWidth: 280)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.ink)
                }
                Text("Beaucoup de diapos pendant un cours ? Sur l'iPhone : Mode cours › « Cet appareil filme les diapos » : elles arrivent ici au fil du cours.")
                    .font(.caption).foregroundStyle(Theme.ink.opacity(0.6)).multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .foregroundStyle(Theme.ink)
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.panel.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { model.cancelRemoteCapture(); dismiss() }
                }
            }
        }
        .lavenderPanel()
        .onAppear { if model.waitingCapture == nil { model.requestRemoteCapture() } }
        .onDisappear { model.cancelRemoteCapture() }
        .onChange(of: model.receivedCaptureToken) { _, _ in dismiss() }
        .task {
            try? await Task.sleep(for: .seconds(30))
            withAnimation { waitedLong = true }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.caption.weight(.bold)).foregroundStyle(.white)
                .frame(width: 22, height: 22).background(Theme.ink, in: Circle())
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// iPhone / iPad : bandeau « Ton Mac attend une photo · Prendre la photo ».
struct CaptureRequestBanner: View {
    let request: CaptureRequest
    let onTake: () -> Void
    let onLater: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTake) {
                Label("Ton \(request.from) attend une photo · Prendre la photo", systemImage: "camera.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.leading, 18).padding(.vertical, 12)
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("capture.request.take")
            Button(action: onLater) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Plus tard")
            .padding(.trailing, 8)
        }
        .background(Theme.ink, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
    }
}
