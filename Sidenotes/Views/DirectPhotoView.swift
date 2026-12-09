import SwiftUI

/// Mode photo indépendant de la bibliothèque de l'iPhone.
/// Le dernier carnet authentifié peut être repris même hors connexion.
struct DirectPhotoView: View {
    let onFinish: () -> Void
    @State private var service = DirectCaptureService.shared
    @State private var cameraOpen = false

    var body: some View {
        Group {
            if cameraOpen, service.destination != nil {
                LectureCameraView(model: nil, onFinish: onFinish, direct: service)
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Caméra déportée", systemImage: "camera.fill").font(.title2.bold())
                                Text("Sur l'iPad, ouvre ton carnet et choisis « J'écris, les diapos arrivent » dans Diapos et notes.")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Text(service.status).font(.footnote.weight(.medium))
                                Button("Reconnecter", systemImage: "arrow.clockwise") { service.reconnectNow() }
                                    .buttonStyle(.bordered)
                            }
                            if let target = service.destination {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(target.title, systemImage: "book.closed.fill").font(.headline)
                                    Text("\(service.pendingCount) photo(s) en attente").font(.caption)
                                    Button {
                                        cameraOpen = true
                                    } label: {
                                        Label(service.connected ? "Ouvrir la caméra" : "Photographier hors connexion", systemImage: "camera")
                                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                                            .foregroundStyle(Color.white)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(Theme.ink)
                                    .accessibilityIdentifier("directCapture.openCamera")
                                }
                                .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
                            }
                            if service.hasUnsavedCapture {
                                Button("Réessayer l'enregistrement de la dernière photo") { service.retryUnsavedCapture() }
                                    .buttonStyle(.borderedProminent)
                            }
                            Text("Appareils à proximité").font(.headline)
                            if service.peers.isEmpty {
                                HStack { ProgressView(); Text("Recherche en cours…").font(.subheadline) }
                                Text("Active le Wi-Fi et autorise le réseau local dans les réglages iOS. Aucun réseau commun ni Internet nécessaire.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(service.peers) { peer in
                                HStack {
                                    Button { service.select(peer) } label: {
                                        HStack {
                                            Image(systemName: "ipad").font(.title2)
                                            VStack(alignment: .leading) {
                                                Text(peer.label).font(.subheadline.weight(.semibold))
                                                if service.connected && service.destination?.device == peer.id {
                                                    Text("Connecté").font(.caption).foregroundStyle(.green)
                                                } else if service.pairedDevices.contains(peer.id) {
                                                    Text("Jumelé").font(.caption).foregroundStyle(.secondary)
                                                }
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                        }
                                        .padding(12)
                                    }.buttonStyle(PressStyle())
                                    Menu {
                                        Button("Oublier le jumelage", role: .destructive) { service.forget(peer) }
                                    } label: { Image(systemName: "ellipsis.circle").padding(10) }
                                }
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                            }
                            let offline = service.pairedDevices.filter { id in !service.peers.contains(where: { $0.id == id }) }
                            if !offline.isEmpty {
                                Text("Appareils jumelés hors ligne").font(.headline)
                                ForEach(offline, id: \.self) { id in
                                    Button { service.selectDevice(id) } label: {
                                        HStack {
                                            Label(service.deviceLabel(id), systemImage: "ipad")
                                            Spacer()
                                            Text("Reconnecter").font(.caption)
                                        }
                                        .padding(12)
                                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                                    }
                                    .buttonStyle(PressStyle())
                                    .disabled(service.hasUnsavedCapture || (service.pendingCount > 0 && service.destination?.device != id))
                                }
                            }
                            if let error = service.captureError {
                                Text(error).font(.footnote).foregroundStyle(.red)
                            }
                        }
                        .padding(20).frame(maxWidth: 560).frame(maxWidth: .infinity)
                    }
                    .navigationTitle("Caméra déportée")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fermer", action: onFinish).disabled(service.hasUnsavedCapture)
                        }
                    }
                }
                .foregroundStyle(Theme.ink)
                .background(Theme.panel.ignoresSafeArea())
                .environment(\.colorScheme, .light)
            }
        }
        .tint(.primary)
        .interactiveDismissDisabled()
        .onAppear {
            #if DEBUG
            // Le simulateur UI utilise des diapos d'exemple ; la connexion
            // physique est vérifiée séparément, sans faux état connecté.
            if ProcessInfo.processInfo.arguments.contains("-SidenotesSampleSlides") { return }
            #endif
            service.startBrowsing()
        }
        .onDisappear { service.stop() }
        .onChange(of: service.connected) { _, value in
            if value && service.destination != nil { cameraOpen = true }
        }
        .alert("Comparer le code de jumelage", isPresented: Binding(
            get: { service.pairing != nil }, set: { if !$0 && service.pairing != nil { service.answerPairing(false) } }
        )) {
            Button("Les codes sont identiques") { service.answerPairing(true) }
            Button("Refuser", role: .cancel) { service.answerPairing(false) }
        } message: {
            Text("Vérifie que ce code est aussi affiché sur ton iPad :\n\n\(service.pairing?.code ?? "")")
        }
        .sheet(isPresented: Binding(
            get: { service.offeredDestination != nil }, set: { if !$0 && service.offeredDestination != nil { service.answerDestination(false) } }
        )) {
            VStack(alignment: .leading, spacing: 20) {
                Label("Carnet de destination", systemImage: "book.closed").font(.title2.bold())
                Text(service.offeredDestination?.title ?? "").font(.headline)
                Button("Envoyer vers ce carnet") { service.answerDestination(true) }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                Button("Annuler", role: .cancel) { service.answerDestination(false) }
                    .buttonStyle(.bordered)
            }
            .foregroundStyle(.primary)
            .tint(.primary)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .presentationBackground(Color(uiColor: .systemBackground))
            .presentationDetents([.medium, .large])
        }
    }
}

struct DirectCaptureCameraStatus: View {
    let service: DirectCaptureService
    let canSwitch: Bool
    let onSelect: (UUID) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(service.connected ? Color.green : Color.orange).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.connected ? "Connecté directement" : "Hors connexion · photos conservées")
                        .font(.caption.weight(.semibold))
                    Text(service.destination?.title ?? "Aucun carnet").font(.subheadline).lineLimit(1)
                }
                Spacer()
                Text("\(service.pendingCount) en attente").font(.caption.monospacedDigit())
                Menu {
                    Button("Reconnecter", systemImage: "arrow.clockwise") { service.reconnectNow() }
                    ForEach(service.peers) { peer in
                        Button { onSelect(peer.id) } label: {
                            Label(peer.label, systemImage: service.destination?.device == peer.id ? "checkmark.circle.fill" : "ipad")
                        }
                        .disabled(!canSwitch || service.hasUnsavedCapture || (service.pendingCount > 0 && service.destination?.device != peer.id))
                    }
                    ForEach(service.pairedDevices.filter { id in !service.peers.contains(where: { $0.id == id }) }, id: \.self) { id in
                        Button { onSelect(id) } label: {
                            Label(service.deviceLabel(id) + " · hors ligne", systemImage: "arrow.clockwise")
                        }
                        .disabled(!canSwitch || service.hasUnsavedCapture || (service.pendingCount > 0 && service.destination?.device != id))
                    }
                } label: {
                    Image(systemName: "iphone.radiowaves.left.and.right").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Appareils et connexion")
            }
            if service.hasUnsavedCapture {
                Text(service.captureError ?? "Enregistrement impossible").font(.caption).foregroundStyle(.orange)
                Button("Réessayer l'enregistrement") { service.retryUnsavedCapture() }
                    .buttonStyle(.borderedProminent)
            } else if !service.connected || service.status != "Connecté directement" {
                Text(service.status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .glass(RoundedRectangle(cornerRadius: 16))
    }
}

/// Réception active dans le carnet ouvert, statut accessible sans couvrir les notes.
struct DirectCaptureReceiverStatus: View {
    let model: NotebookEditorModel
    private var service: DirectCaptureService { .shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(service.connected ? Color.green : Color.orange).frame(width: 8, height: 8)
                Text(service.status).font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(service.deliveredCount) reçues").font(.caption.monospacedDigit())
            }
            Text(service.receiverLabel).font(.caption)
            Text("Ouvre Caméra déportée sur l'iPhone et choisis cet appareil. Les photos vont dans ce carnet.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = service.captureError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button("Reconnecter", systemImage: "arrow.clockwise") { service.reconnectNow() }.font(.caption)
                Button("Oublier l'iPhone") { service.forgetReceiverPairing() }
                    .font(.caption)
                Spacer()
                Button("Arrêter la réception", role: .destructive) { service.stopReceiving(notebook: model.docID) }
                    .font(.caption)
            }
        }
        .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct DirectCaptureReceiverPrompt: ViewModifier {
    let model: NotebookEditorModel
    private var service: DirectCaptureService { .shared }
    func body(content: Content) -> some View {
        content.alert("Jumeler l'iPhone", isPresented: Binding(
            get: { service.receiverDoc == model.docID && service.pairing != nil },
            set: { if !$0 && service.receiverDoc == model.docID && service.pairing != nil { service.answerPairing(false) } }
        )) {
            Button("Les codes sont identiques") { service.answerPairing(true) }
            Button("Refuser", role: .cancel) { service.answerPairing(false) }
        } message: {
            Text("Vérifie que ce code est aussi affiché sur l'iPhone :\n\n\(service.pairing?.code ?? "")")
        }
    }
}
