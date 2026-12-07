import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

// MARK: - Bulles d'aide

extension View {
    /// Bulle d'aide : appui long sur l'icône (tablette et iPhone, sans survol), survol au pointeur sur iPad.
    func tip(_ title: String, _ detail: String, icon: String) -> some View {
        self
            .help(title)
            .contextMenu {
                Section(title) {
                    Label(detail, systemImage: icon)
                }
            }
    }
}

/// Indicateur « tirer pour créer une page » : l'icône se remplit à mesure qu'on tire.
struct PullToAddIndicator: View {
    let progress: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.indigo.opacity(0.18), lineWidth: 3)
                Circle().trim(from: 0, to: progress)
                    .stroke(Color.indigo, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: progress >= 1 ? "doc.fill.badge.plus" : "doc.badge.plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.indigo)
                    .scaleEffect(0.8 + 0.25 * progress)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 46, height: 46)
            Text(progress >= 1 ? "Relâche pour ajouter une page" : "Tire pour ajouter une page")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(12)
        .glass(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(Motion.snappy, value: progress >= 1)
        .allowsHitTesting(false)
    }
}

/// Désactive le glissement depuis le bord gauche qui ramène à l'accueil, tant que le carnet est ouvert.
struct BackSwipeBlocker: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            setPopGestures(enabled: false)
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            setPopGestures(enabled: true)
        }
        /// Glissement depuis le bord, et (iOS 26) glissement depuis n'importe où sur l'écran.
        private func setPopGestures(enabled: Bool) {
            guard let nav = navigationController else { return }
            nav.interactivePopGestureRecognizer?.isEnabled = enabled
            let key = "interactiveContentPopGestureRecognizer"
            if nav.responds(to: NSSelectorFromString(key)), let g = nav.value(forKey: key) as? UIGestureRecognizer {
                g.isEnabled = enabled
            }
        }
    }
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ c: Controller, context: Context) {}
}

/// Barres flottantes : gris chaud uni (pas de flou, peu coûteux à afficher) ; coins plus carrés en écriture clavier.
struct FloatingBarStyle: ViewModifier {
    let keyboard: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: keyboard ? 16 : 22, style: .continuous)
        content
            .foregroundStyle(Theme.ink)
            .tint(Theme.ink)
            .background(Theme.floating, in: shape)
            .overlay(shape.stroke(Theme.floatingBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
            .environment(\.colorScheme, .light)
    }
}

/// Pression et rotation du stylet, réglables depuis les options du stylo (mêmes réglages que dans Réglages › Pages).

struct SaveDiskIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let x = rect.width, y = rect.height
        var p = Path()
        p.move(to: CGPoint(x: x * 0.1, y: y * 0.06))
        p.addLine(to: CGPoint(x: x * 0.72, y: y * 0.06))
        p.addLine(to: CGPoint(x: x * 0.94, y: y * 0.28))
        p.addLine(to: CGPoint(x: x * 0.94, y: y * 0.94))
        p.addLine(to: CGPoint(x: x * 0.1, y: y * 0.94))
        p.closeSubpath()
        p.addRect(CGRect(x: x * 0.26, y: y * 0.06, width: x * 0.4, height: y * 0.32))
        p.addRect(CGRect(x: x * 0.25, y: y * 0.57, width: x * 0.54, height: y * 0.37))
        return p
    }
}
