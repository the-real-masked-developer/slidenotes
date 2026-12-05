import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Présentation unique pour les dossiers et les fichiers. Le service Fichiers
/// appartient à iOS : pas de vue privée, d'entitlement ajouté ni de chemin forcé.
@MainActor
enum NativeDocumentPicker {
    private static var active: Delegate?
    private static weak var activePicker: UIDocumentPickerViewController?
    private static var activeToken: UUID?

    private enum Failure: LocalizedError {
        case busy, noPresenter
        var errorDescription: String? {
            switch self {
            case .busy: return "Un explorateur est déjà ouvert. Ferme-le avant de réessayer."
            case .noPresenter: return "L'explorateur n'a pas pu s'ouvrir. Réessaie depuis l'écran actif."
            }
        }
    }

    /// nil signifie une annulation explicite. Les URL restent security-scoped ;
    /// les services d'import et de stockage acquièrent eux-mêmes leurs accès.
    static func present(types: [UTType], completion: @escaping (Result<URL?, Error>) -> Void) {
        if let old = active {
            if activePicker?.presentingViewController != nil || activePicker?.isBeingPresented == true {
                completion(.failure(Failure.busy)); return
            }
            // Si Fichiers a disparu sans callback, libérer l'ancienne session.
            old.cancelIfNeeded()
            active = nil
            activePicker = nil
            activeToken = nil
        }
        guard let top = topViewController(), top.viewIfLoaded?.window != nil,
              !top.isBeingDismissed, !top.isBeingPresented else {
            completion(.failure(Failure.noPresenter))
            return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        // Une seule présentation UIKit, sans feuille SwiftUI imbriquée.
        // Le plein écran évite la réduction du navigateur en formSheet sur iPad.
        // Un import PDF ne doit pas rouvrir par défaut le dossier des archives.
        // L'URL est une indication publique : le système reste maître de Fichiers.
        if types == [.pdf] { picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first }
        picker.modalPresentationStyle = .fullScreen
        let token = UUID()
        let d = Delegate { result in
            // Le delegate peut être rappelé avant la fin de l'animation système.
            // Garder le verrou jusqu'à la fermeture évite deux explorateurs.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if activeToken == token {
                    active = nil
                    activePicker = nil
                    activeToken = nil
                }
                completion(result)
            }
        }
        active = d
        activePicker = picker
        activeToken = token
        picker.delegate = d
        picker.presentationController?.delegate = d
        top.present(picker, animated: true)
        picker.presentationController?.delegate = d
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        guard let window = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }),
              var top = window.rootViewController else { return nil }
        while let next = top.presentedViewController {
            guard !next.isBeingDismissed else { return nil }
            top = next
        }
        return top
    }

    private final class Delegate: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        let done: (Result<URL?, Error>) -> Void
        private var finished = false
        init(done: @escaping (Result<URL?, Error>) -> Void) { self.done = done }

        private func finish(_ result: Result<URL?, Error>) {
            guard !finished else { return }
            finished = true
            done(result)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { finish(.success(url)) }
            else { finish(.failure(CocoaError(.fileReadUnknown))) }
        }

        func cancelIfNeeded() { finish(.success(nil)) }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(.success(nil)) }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish(.success(nil)) }
    }
}

extension View {
    /// Même contrat de résultat que fileImporter ; une annulation ferme
    /// seulement la présentation. Le type demandé est capturé à l'ouverture.
    @MainActor
    func nativeFileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType],
                            onCompletion: @escaping (Result<URL, Error>) -> Void) -> some View {
        onChange(of: isPresented.wrappedValue, initial: true) { _, open in
            guard open else { return }
            NativeDocumentPicker.present(types: allowedContentTypes) { result in
                isPresented.wrappedValue = false
                switch result {
                case .success(let url?): onCompletion(.success(url))
                case .success(nil): break
                case .failure(let error): onCompletion(.failure(error))
                }
            }
        }
    }
}
