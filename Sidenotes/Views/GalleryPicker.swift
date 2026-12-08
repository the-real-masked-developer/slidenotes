import SwiftUI
import Photos

/// Accès à la galerie de l'iPad / de l'iPhone.
/// Sans accès : le bouton 🖼 ouvre le sélecteur d'iOS (une photo à la fois, Sidenotes ne voit rien d'autre).
/// Avec l'accès (complet ou limité) : la galerie s'ouvre dans Sidenotes (plusieurs photos, filtre « Aujourd'hui »).
enum GalleryAccess {
    enum Access { case full, limited, denied, notAsked }

    /// Choix « garder le sélecteur d'iOS » (ne plus proposer l'accès à la galerie).
    static let systemPickerKey = "gallery.systemPicker"

    static var state: Access {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: return .full
        case .limited: return .limited
        case .denied, .restricted: return .denied
        default: return .notAsked
        }
    }

    static func label(_ s: Access) -> String {
        switch s {
        case .full: return "Toute la galerie"
        case .limited: return "Photos choisies seulement"
        case .denied: return "Refusé"
        case .notAsked: return "Pas encore demandé"
        }
    }

    /// Demande l'accès à iOS (une seule fois : ensuite, cela se change dans les Réglages de l'iPad).
    static func request() async -> Access {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return state
    }

    /// Réglages de l'iPad › Sidenotes › Photos (pour passer à « Accès complet »).
    @MainActor static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    /// Accès limité : choisir d'autres photos visibles par Sidenotes.
    @MainActor static func chooseMorePhotos() {
        guard let vc = topController() else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: vc)
    }

    @MainActor private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var vc = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }

    /// Données de la photo d'origine (téléchargée d'iCloud si besoin).
    static func data(for asset: PHAsset) async -> Data? {
        await withCheckedContinuation { cont in
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .highQualityFormat
            o.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: o) { data, _, _, _ in
                cont.resume(returning: data)
            }
        }
    }
}

/// Prévient quand la galerie change (photo prise, accès limité modifié) pour rafraîchir la grille.
@MainActor
final class GalleryObserver: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published var tick = 0
    private var registered = false

    func start() {
        guard !registered else { return }
        registered = true
        PHPhotoLibrary.shared().register(self)
    }

    deinit { if registered { PHPhotoLibrary.shared().unregisterChangeObserver(self) } }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in self?.tick += 1 }
    }
}

/// Galerie dans Sidenotes : plusieurs photos d'un coup, en diapos (texte lu) ou en images.
struct GalleryPickerView: View {
    /// Photos choisies (données d'origine) et mode : `true` = diapos (texte lu), `false` = images simples.
    let onPick: ([Data], Bool) -> Void
    /// L'utilisateur préfère le sélecteur d'iOS (ou a refusé l'accès).
    let onSystemPicker: () -> Void
    @State private var asSlides: Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var observer = GalleryObserver()
    @State private var access = GalleryAccess.state
    @State private var assets: [PHAsset] = []
    @State private var selected: [String] = []
    @State private var todayOnly = false
    @State private var importing = false
    @AppStorage(GalleryAccess.systemPickerKey) private var preferSystem = false
    @State private var manager = PHCachingImageManager()
    static let maxSelection = 30

    init(asSlides: Bool, onPick: @escaping ([Data], Bool) -> Void, onSystemPicker: @escaping () -> Void) {
        _asSlides = State(initialValue: asSlides)
        self.onPick = onPick
        self.onSystemPicker = onSystemPicker
    }

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case .full, .limited: grid
                case .notAsked, .denied: askAccess
                }
            }
            .background(Theme.panel.ignoresSafeArea())
            .navigationTitle("Galerie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                if access == .full || access == .limited {
                    ToolbarItem(placement: .primaryAction) {
                        Toggle(isOn: $todayOnly) { Label("Aujourd'hui", systemImage: "calendar") }
                            .toggleStyle(.button)
                            .accessibilityHint("Seulement les photos prises aujourd'hui")
                    }
                }
            }
        }
        .lavenderPanel()
        .onAppear { if access == .full || access == .limited { start() } }
        .onChange(of: observer.tick) { _, _ in reload() }
        .onChange(of: todayOnly) { _, _ in reload() }
    }

    // MARK: Accès

    private var askAccess: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 54)).foregroundStyle(Theme.lavenderDeep)
            Text("Ta galerie dans Sidenotes").font(.title3.weight(.bold))
            Text("Donne l'accès à toute ta galerie pour choisir plusieurs photos d'un coup, retrouver tout de suite celles d'aujourd'hui (les diapos prises en cours) et les ajouter en diapos ou en images. Sidenotes ne lit que les photos que tu ajoutes à tes carnets.")
                .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(Theme.ink.opacity(0.75))
                .frame(maxWidth: 440)
            if access == .denied {
                Button { GalleryAccess.openSettings() } label: {
                    Label("Autoriser dans les Réglages de l'iPad", systemImage: "gear").frame(maxWidth: 320)
                }
                .buttonStyle(.borderedProminent).tint(Theme.ink)
                Text("Réglages › Sidenotes › Photos › Accès complet").font(.caption).foregroundStyle(.secondary)
            } else {
                Button {
                    Task {
                        access = await GalleryAccess.request()
                        if access == .full || access == .limited { start() }
                    }
                } label: {
                    Label("Donner l'accès à toute la galerie", systemImage: "checkmark.shield").frame(maxWidth: 320)
                }
                .buttonStyle(.borderedProminent).tint(Theme.ink)
            }
            Button("Utiliser le sélecteur d'iOS (une photo à la fois)") {
                preferSystem = true
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { onSystemPicker() }
            }
            .font(.subheadline)
        }
        .foregroundStyle(Theme.ink)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Grille

    private var grid: some View {
        VStack(spacing: 0) {
            if access == .limited {
                HStack(spacing: 10) {
                    Image(systemName: "lock.rectangle.on.rectangle")
                    Text("Sidenotes ne voit que les photos que tu as choisies.").font(.caption)
                    Spacer(minLength: 4)
                    Button("Choisir d'autres photos") { GalleryAccess.chooseMorePhotos() }.font(.caption.weight(.semibold))
                    Button("Tout autoriser") { GalleryAccess.openSettings() }.font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Theme.lavender.opacity(0.35))
            }
            if assets.isEmpty {
                ContentUnavailableView(todayOnly ? "Aucune photo aujourd'hui" : "Aucune photo",
                                       systemImage: "photo",
                                       description: Text(todayOnly ? "Les photos prises aujourd'hui apparaîtront ici." : ""))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 3)], spacing: 3) {
                        ForEach(assets, id: \.localIdentifier) { asset in
                            GalleryCell(asset: asset, manager: manager,
                                        index: selected.firstIndex(of: asset.localIdentifier))
                                .onTapGesture { toggle(asset) }
                        }
                    }
                    .padding(3)
                }
            }
            bottomBar
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Picker("Ajouter comme", selection: $asSlides) {
                Text("Diapos (texte lu)").tag(true)
                Text("Images").tag(false)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 300)
            Spacer()
            Button {
                Task { await addSelection() }
            } label: {
                if importing {
                    ProgressView().frame(minWidth: 120)
                } else {
                    Text(selected.isEmpty ? "Ajouter" : "Ajouter (\(selected.count))").bold().frame(minWidth: 120)
                }
            }
            .buttonStyle(.borderedProminent).tint(Theme.ink)
            .disabled(selected.isEmpty || importing)
        }
        .padding(12)
        .background(Theme.floating)
    }

    private func toggle(_ asset: PHAsset) {
        let id = asset.localIdentifier
        if let i = selected.firstIndex(of: id) {
            selected.remove(at: i)
        } else if selected.count < Self.maxSelection {
            selected.append(id)
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    private func start() {
        observer.start()
        reload()
    }

    /// Les photos les plus récentes d'abord (les 3 000 dernières ; « Aujourd'hui » : celles du jour).
    private func reload() {
        access = GalleryAccess.state
        guard access == .full || access == .limited else { return }
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if todayOnly {
            o.predicate = NSPredicate(format: "creationDate >= %@", Calendar.current.startOfDay(for: .now) as NSDate)
        } else {
            o.fetchLimit = 3000
        }
        let result = PHAsset.fetchAssets(with: .image, options: o)
        var list: [PHAsset] = []
        list.reserveCapacity(result.count)
        result.enumerateObjects { a, _, _ in list.append(a) }
        assets = list
        selected = selected.filter { id in list.contains { $0.localIdentifier == id } }
    }

    private func addSelection() async {
        importing = true
        let byID = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
        var datas: [Data] = []
        for id in selected {
            guard let asset = byID[id], let d = await GalleryAccess.data(for: asset) else { continue }
            datas.append(d)
        }
        importing = false
        let slides = asSlides
        dismiss()
        if !datas.isEmpty { onPick(datas, slides) }
    }
}

/// Une vignette de la galerie (chargée seulement quand elle est visible), avec son numéro de sélection.
private struct GalleryCell: View {
    let asset: PHAsset
    let manager: PHCachingImageManager
    let index: Int?
    @State private var image: UIImage?
    @State private var request: PHImageRequestID?

    var body: some View {
        Color.gray.opacity(0.15)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipped()
            .overlay {
                if index != nil { Rectangle().stroke(Theme.ink, lineWidth: 3) }
            }
            .overlay(alignment: .topTrailing) {
                ZStack {
                    Circle().fill(index != nil ? Theme.ink : Color.black.opacity(0.25))
                    Circle().stroke(.white, lineWidth: 1.5)
                    if let index { Text("\(index + 1)").font(.caption2.bold()).foregroundStyle(.white) }
                }
                .frame(width: 24, height: 24)
                .padding(6)
            }
            .contentShape(Rectangle())
            .onAppear { load() }
            .onDisappear {
                if let r = request { manager.cancelImageRequest(r) }
                request = nil
            }
            .accessibilityElement()
            .accessibilityLabel(asset.creationDate.map { "Photo du \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Photo")
            .accessibilityAddTraits(index != nil ? [.isButton, .isSelected] : .isButton)
    }

    private func load() {
        guard image == nil, request == nil else { return }
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.resizeMode = .fast
        o.isNetworkAccessAllowed = true
        request = manager.requestImage(for: asset, targetSize: CGSize(width: 320, height: 320),
                                       contentMode: .aspectFill, options: o) { img, _ in
            guard let img else { return }
            DispatchQueue.main.async { image = img }
        }
    }
}

/// Réglages › Photo : accès à la galerie.
struct GalleryAccessSection: View {
    @State private var access = GalleryAccess.state
    @AppStorage(GalleryAccess.systemPickerKey) private var preferSystem = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Section {
            HStack {
                Label("Accès à la galerie", systemImage: "photo.on.rectangle")
                Spacer()
                Text(GalleryAccess.label(access)).foregroundStyle(.secondary)
            }
            switch access {
            case .notAsked:
                Button("Donner l'accès à toute la galerie") {
                    Task { access = await GalleryAccess.request(); if access != .denied { preferSystem = false } }
                }
            case .limited:
                Button("Donner l'accès à toute la galerie") { GalleryAccess.openSettings() }
                Button("Choisir d'autres photos") { GalleryAccess.chooseMorePhotos() }
            case .denied:
                Button("Autoriser dans les Réglages de l'iPad") { GalleryAccess.openSettings() }
            case .full:
                EmptyView()
            }
            if access == .full || access == .limited {
                Toggle("Galerie dans Sidenotes (sinon : sélecteur d'iOS)", isOn: Binding(get: { !preferSystem }, set: { preferSystem = !$0 }))
            }
        } header: {
            Text("Galerie")
        } footer: {
            Text("Avec l'accès à toute la galerie, le bouton 🖼 ouvre ta galerie directement dans Sidenotes : plusieurs photos d'un coup, filtre « Aujourd'hui » pour retrouver les diapos prises en cours, ajout en diapos (texte lu) ou en images. Sans accès, c'est le sélecteur d'iOS (une photo à la fois). Pour changer d'avis : Réglages de l'iPad › Sidenotes › Photos. Sidenotes ne lit que les photos que tu ajoutes.")
        }
        .onChange(of: phase) { _, p in if p == .active { access = GalleryAccess.state } }
    }
}
