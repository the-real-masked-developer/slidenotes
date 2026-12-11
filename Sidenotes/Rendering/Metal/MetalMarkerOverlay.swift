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
    private let energy = RenderEnergyEnvironment.shared

    private struct Demand: Equatable {
        let scene: MarkerMetalScene
        let eligible: Bool
        let allowsWork: Bool
    }

    var body: some View {
        GeometryReader { geometry in
            let scene = MarkerMetalScene(page: pageID, size: geometry.size, scale: source.markerScale,
                                         dark: dark, revision: source.markerRevision)
            let eligible = phase == .active && energy.profile.allowed && source.markerVisible
            let demand = Demand(scene: scene, eligible: eligible, allowsWork: source.markerWorkAllowed)
            let exact = eligible && cache.currentTiles(for: scene) != nil
            let showTiles = exact
            let erasure = source.erasure
            let hasActive = !source.active.isEmpty
            let snapshot = cache.snapshot
            ZStack(alignment: .topLeading) {
                if let snapshot, eligible {
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        ForEach(snapshot.tiles, id: \.key) { tile in
                            let r = tile.rect
                            // Les tuiles non touchées ne changent pas de clé
                            // quand la gomme progresse dans une autre région.
                            let tileMask: CGPath? = erasure.flatMap { path in
                                path.boundingBoxOfPath.insetBy(dx: -2 / snapshot.scene.scale,
                                                               dy: -2 / snapshot.scene.scale).intersects(r) ? path : nil
                            }
                            let request = MetalPlaneRequest(kind: dark ? .screen : .multiply,
                                size: r.size, scale: snapshot.scene.scale, inputs: [.tile(tile)],
                                erasure: tileMask, origin: r.origin, interactive: tileMask != nil)
                            MetalPlanePresentation(request: request,
                                visible: source.markerViewport.intersects(r),
                                allowsNewWork: showTiles && (source.markerWorkAllowed || erasure != nil)) {
                                if showTiles {
                                    if let image = cache.image(for: tile, scale: snapshot.scene.scale) {
                                        ErasableInkLayer(erasure: tileMask.map {
                                            var transform = CGAffineTransform(translationX: -r.minX, y: -r.minY)
                                            return $0.copy(using: &transform) ?? $0
                                        }) {
                                            Image(uiImage: image.image).resizable()
                                        }
                                    } else {
                                        // Un format CGImage refusé ne peut faire disparaître
                                        // les marques. Le Canvas natif est rogné à la tuile.
                                        PageMarkerOverlay(paints: source.paints, dark: dark, erasure: tileMask, applyFinalBlend: false)
                                            .frame(width: geometry.size.width, height: geometry.size.height)
                                            .offset(x: -r.minX, y: -r.minY)
                                            .frame(width: r.width, height: r.height, alignment: .topLeading)
                                            .clipped()
                                    }
                                }
                            }
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                        }
                        if showTiles && hasActive {
                            // Le facteur vivant est fusionné une fois avec
                            // le facteur commis ; ne pas redessiner les marques anciennes.
                            PageMarkerOverlay(paints: [], dark: dark, erasure: erasure,
                                              activePaints: source.active)
                        }
                    }
                    .compositingGroup()
                    .opacity(showTiles ? 1 : 0)
                    .blendMode(dark ? .screen : .multiply)
                }
                // Pendant le geste ou une reconstruction, la composition
                // native exacte (y compris les bords du masque) fait foi.
                if !showTiles {
                    PageMarkerOverlay(paints: source.paints, dark: dark,
                                      erasure: source.erasure, activePaints: source.active)
                }
            }
                .onChange(of: demand, initial: true) { _, next in
                    cache.tileBatch = energy.profile.tileBatch
                    cache.coverageLimit = min(24 * 1024 * 1024, energy.profile.surfaceBytes / 2)
                    cache.schedule(scene: next.scene, paints: source.paints, appendedFrom: source.appendedFrom,
                                   eligible: next.eligible, allowsWork: next.allowsWork)
                }
                .onChange(of: energy.pressureEpoch) { _, _ in cache.suspend() }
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
                 ? "Cache d’encre GPU régional et fusion des surlignages Metal, avec repli de référence si nécessaire. Désactivé par défaut. Ferme puis rouvre le carnet pour changer de moteur ; retour au rendu natif en cas d'indisponibilité."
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
