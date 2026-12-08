#if !targetEnvironment(simulator)
import SwiftUI
import Metal
import Combine

@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor
struct MetalMarkerOverlay: View {
    let source: PageMarkerSource
    let pageID: UUID
    let dark: Bool
    @State private var cache = MarkerMetalPageCache()
    @Environment(\.scenePhase) private var phase
    @State private var thermalOK = ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue

    private struct Demand: Equatable {
        let scene: MarkerMetalScene
        let eligible: Bool
        let allowsWork: Bool
    }

    var body: some View {
        GeometryReader { geometry in
            let scene = MarkerMetalScene(page: pageID, size: geometry.size, scale: source.markerScale,
                                         dark: dark, revision: source.markerRevision)
            let eligible = phase == .active && thermalOK && source.markerVisible
            let demand = Demand(scene: scene, eligible: eligible, allowsWork: source.markerWorkAllowed)
            // Ne pas retesseller le geste actif à une fréquence arbitraire :
            // son aperçu natif reste la référence ; le masque GPU s'applique
            // aux facteurs validés tant que leur révision est exacte.
            let tiles = eligible && source.active.isEmpty ? cache.currentTiles(for: scene) : nil
            let frame = tiles.map {
                MetalPlaneRequest(kind: dark ? .screen : .multiply, size: geometry.size,
                                  scale: source.markerScale, inputs: $0.map { .tile($0) }, erasure: source.erasure)
            }
            MetalPlanePresentation(request: frame, visible: eligible) {
                // Fusion appliquée au ZStack complet une seule fois.
                PageMarkerOverlay(paints: source.paints, dark: dark, erasure: source.erasure,
                                  activePaints: source.active, applyFinalBlend: false)
            }
            .blendMode(dark ? .screen : .multiply)
                .onChange(of: demand, initial: true) { _, next in
                    cache.schedule(scene: next.scene, paints: source.paints, appendedFrom: source.appendedFrom,
                                   eligible: next.eligible, allowsWork: next.allowsWork)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification).receive(on: DispatchQueue.main)) { _ in
                    cache.suspend()
                }
                .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification).receive(on: DispatchQueue.main)) { _ in
                    thermalOK = ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
                }
                .onDisappear { cache.suspend() }
        }
        .allowsHitTesting(false)
    }
}

/// Disponible uniquement pour la validation A/B ; ne modifie aucun carnet.
/// L'utilisateur peut revenir au rendu de référence instantanément.
@available(iOS 26.0, macCatalyst 26.0, *)
struct ExperimentalMetalSettingsSection: View {
    @AppStorage("render.metal4.experimental") private var enabled = false
    @State private var supported = false
    var body: some View {
        Section {
            Picker("Moteur graphique", selection: $enabled) {
                Text("Normal").tag(false)
                Text("Metal 4 (expérimental)").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(!supported)
        } header: {
            Text("Rendu graphique")
        } footer: {
            Text(supported
                 ? "Encre, gomme et composition incrémentale Metal. Désactivé par défaut. Ferme puis rouvre le carnet pour changer de moteur ; retour au rendu natif en cas d'indisponibilité."
                 : "Metal 4 n’est pas disponible sur cet appareil. Le rendu natif reste actif.")
        }
        .task {
            if let device = MTLCreateSystemDefaultDevice() {
                supported = device.supportsFamily(.metal4) && device.hasUnifiedMemory
            }
        }
    }
}
#endif
