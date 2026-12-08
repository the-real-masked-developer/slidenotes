import SwiftUI
import Observation

/// Mode photo : depuis l'accueil (ou l'icône de l'app), la caméra du cours s'ouvre sur un carnet de cours en un geste.
/// Le carnet s'ouvre, la caméra par-dessus ; « Terminer » ramène dans le carnet. Pensé pour l'iPhone qui ne fait
/// que photographier les diapos (rôle « Je photographie seulement », mémorisé).
@MainActor @Observable
final class PhotoMode {
    static let shared = PhotoMode()
    static let lastKey = "photoMode.lastCourse"
    static let shortcutType = "photoMode"

    /// Carnet dont la caméra du cours doit s'ouvrir dès son ouverture.
    var pendingCamera: UUID?
    /// Carnet à ouvrir (action rapide de l'icône de l'app).
    var openRequest: UUID?
    /// Fenêtre « Mode photo » (choix du cours) affichée sur l'accueil.
    var showPicker = false

    var lastCourse: UUID? {
        get { UUID(uuidString: UserDefaults.standard.string(forKey: Self.lastKey) ?? "") }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: Self.lastKey) }
    }

    /// Carnet de cours ouvert : il devient « le dernier cours » du mode photo.
    func remember(_ doc: ScanDocument) {
        if doc.lectureTemplate != nil { lastCourse = doc.id }
    }

    /// Ouvre le carnet et sa caméra du cours (rôle « Je photographie seulement » mémorisé sur cet appareil).
    func start(_ id: UUID) {
        UserDefaults.standard.set(LectureModeSheet.Role.camera.rawValue, forKey: "lecture.role")
        pendingCamera = id
        openRequest = id
    }

    /// Action rapide de l'icône de l'app : la caméra du dernier cours, sinon le choix du cours.
    @discardableResult
    func handle(_ item: UIApplicationShortcutItem, documents: [ScanDocument]? = nil) -> Bool {
        guard item.type == Self.shortcutType else { return false }
        // Le raccourci ne dépend plus d'un carnet local ou synchronisé.
        showPicker = true
        return true
    }
}

/// Fenêtre « Mode photo » : le dernier cours en grand, les autres cours, ou un nouveau cours.
struct PhotoModeSheet: View {
    let onStart: (UUID) -> Void
    let onNewCourse: () -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var directCamera = false

    private var courses: [ScanDocument] {
        let last = PhotoMode.shared.lastCourse
        return store.documents
            .filter { $0.lectureTemplate != nil && $0.deletedAt == nil }
            .sorted { a, b in
                if a.id == last { return true }
                if b.id == last { return false }
                return a.updatedAt > b.updatedAt
            }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Photographie les diapos et envoie-les directement vers ton iPad, même si ce carnet n'existe pas ici.")
                        .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.75))
                    if !Platform.isMac {
                        Button { directCamera = true } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "iphone.radiowaves.left.and.right").font(.title2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Photographier vers un autre appareil").font(.headline)
                                    Text("Connexion directe · sans iCloud").font(.caption)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(18)
                            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 18))
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityIdentifier("photoMode.direct")
                    }
                    Divider()
                    Text("Photographier dans un carnet local").font(.headline)
                    if let first = courses.first {
                        Button { onStart(first.id) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "camera.fill").font(.title2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Photographier").font(.headline)
                                    Text(first.title).font(.subheadline).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.subheadline.weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .padding(18)
                            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityIdentifier("photoMode.start")
                        if courses.count > 1 {
                            Text("Autres cours").font(.headline)
                            ForEach(courses.dropFirst()) { doc in
                                Button { onStart(doc.id) } label: { row(doc) }
                                    .buttonStyle(PressStyle())
                            }
                        }
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "rectangle.split.2x1").font(.system(size: 40)).foregroundStyle(Theme.ink.opacity(0.6))
                            Text("Aucun carnet de cours local").font(.headline)
                            Text("La caméra déportée n'en a pas besoin. Crée un carnet seulement si tu veux photographier sur cet appareil.")
                                .font(.caption).multilineTextAlignment(.center).foregroundStyle(Theme.ink.opacity(0.7))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    }
                    Button { onNewCourse() } label: {
                        Label("Nouveau cours avec diapos", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("photoMode.newCourse")
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Mode photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
        }
        .fullScreenCover(isPresented: $directCamera) {
            DirectPhotoView(onFinish: { directCamera = false })
        }
        .foregroundStyle(Theme.ink)
        .presentationDetents([.medium, .large])
        .lavenderPanel()
    }

    private func row(_ doc: ScanDocument) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4).fill(Color(hex: doc.coverHex ?? "#5856D6")).frame(width: 26, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(doc.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                let n = doc.slides.reduce(0) { $0 + $1.photos.filter { $0.slot != nil }.count }
                Text("\(n) diapo\(n > 1 ? "s" : "")").font(.caption).foregroundStyle(Theme.ink.opacity(0.65))
            }
            Spacer(minLength: 0)
            Image(systemName: "camera").foregroundStyle(Theme.ink.opacity(0.7))
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Icône de l'app : action rapide « Mode photo »

/// Reçoit l'action rapide de l'icône (appui long sur Sidenotes › Mode photo), au lancement ou app ouverte.
final class SidenotesAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem {
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = PhotoMode.shared.handle(item) } }
        }
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = QuickActionSceneDelegate.self
        return config
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { completionHandler(PhotoMode.shared.handle(shortcutItem)) }
        }
    }
}
