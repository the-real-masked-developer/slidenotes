import SwiftUI

/// Animations de l'app : courtes, déclenchées par une action (aucune boucle permanente coûteuse),
/// et désactivées si l'utilisateur a activé « Réduire les animations ».
enum Motion {
    static let snappy = Animation.spring(response: 0.32, dampingFraction: 0.82)
    static let bouncy = Animation.spring(response: 0.45, dampingFraction: 0.68)
    static let gentle = Animation.easeOut(duration: 0.25)
}

/// Apparition en cascade (tuiles, miniatures) : glisse légèrement vers le haut en fondu.
struct StaggeredAppear: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.94)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .onAppear {
                guard !shown else { return }
                withAnimation(reduceMotion ? .linear(duration: 0.15)
                              : Motion.bouncy.delay(Double(min(index, 12)) * 0.035)) { shown = true }
            }
    }
}

extension View {
    func staggeredAppear(_ index: Int) -> some View { modifier(StaggeredAppear(index: index)) }

    /// Ouverture d'un carnet « qui s'agrandit » depuis sa couverture (iOS 18+).
    @ViewBuilder
    func zoomSource(_ id: some Hashable, in ns: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) { self.matchedTransitionSource(id: id, in: ns) } else { self }
    }

    @ViewBuilder
    func zoomDestination(_ id: some Hashable, in ns: Namespace.ID) -> some View {
        // Ouverture classique : la transition « zoom » d'iOS permettait de quitter le carnet en pinçant ou en
        // glissant, ce que l'utilisateur ne veut pas (on quitte seulement par le bouton Accueil).
        self
    }

    /// Petit rebond d'icône à chaque changement de `value`.
    func bounce<V: Equatable>(on value: V) -> some View {
        symbolEffect(.bounce, value: value)
    }
}
