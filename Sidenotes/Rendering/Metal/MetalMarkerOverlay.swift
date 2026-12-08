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
    @AppStorage("render.metal4.experimental") private var enabled = false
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
            let eligible = enabled && phase == .active && thermalOK && source.markerVisible
            let demand = Demand(scene: scene, eligible: eligible, allowsWork: source.markerWorkAllowed)
            PageMarkerOverlay(paints: source.paints, dark: dark, erasure: source.erasure,
                              activePaints: source.active,
                              committedTiles: eligible ? cache.currentImages(for: scene) : nil)
                .onChange(of: demand, initial: true) { _, next in
                    cache.schedule(scene: next.scene, paints: source.paints, appendedFrom: source.appendedFrom,
                                   eligible: next.eligible, allowsWork: next.allowsWork)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    cache.suspend()
                }
                .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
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
            Toggle("Moteur Metal 4 (expérimental)", isOn: $enabled)
                .disabled(!supported)
        } header: {
            Text("Rendu graphique")
        } footer: {
            Text(supported
                 ? "Composition incrémentale des surlignages. Désactivé par défaut pendant la validation ; retour automatique au rendu natif en cas d'indisponibilité."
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
