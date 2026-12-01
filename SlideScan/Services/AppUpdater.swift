import SwiftUI
import Observation
import AVFoundation

private struct UpdateManifest: Decodable {
    let version: String
    let build: String
    let bundleIdentifier: String
    let minOSVersion: String
    let localizedDescription: String
    let downloadURL: URL
    let releaseURL: URL
    let sha256: String
    let size: Int
}

@MainActor @Observable
final class AppUpdater {
    static let shared = AppUpdater()
    private static let base = "https://github.com/the-real-masked-developer/slidenotes/releases"
    private static let pendingKey = "update.preflight"
    private var lastCheck: Date?
    private var manifest: UpdateManifest?
    private(set) var checking = false
    private(set) var preparing = false
    private(set) var status: String?
    private(set) var verification: String?

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }
    var availableVersion: String? { manifest?.version }
    var notes: String? { manifest?.localizedDescription }
    var releaseURL: URL? { manifest?.releaseURL }
    var sourceURL: URL {
        var components = URLComponents()
        components.scheme = "sidestore"
        components.host = "source"
        components.queryItems = [URLQueryItem(name: "url", value: Self.base + "/latest/download/source.json")]
        return components.url!
    }

    private static func parts(_ value: String) -> [Int]? {
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = segments.compactMap { Int($0) }
        guard !numbers.isEmpty, numbers.count == segments.count, numbers.count <= 3,
              numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        return numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    static func newer(_ candidate: String, than installed: String) -> Bool {
        guard let a = parts(candidate), let b = parts(installed) else { return false }
        return b.lexicographicallyPrecedes(a)
    }

    func checkIfNeeded() async {
        if let lastCheck, Date.now.timeIntervalSince(lastCheck) < 6 * 3600 { return }
        await check()
    }

    func check() async {
        guard !checking, !preparing else { return }
        checking = true
        defer { checking = false }
        do {
            var request = URLRequest(url: URL(string: Self.base + "/latest/download/update.json")!)
            request.timeoutInterval = 15
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  data.count < 64_000 else { throw URLError(.badServerResponse) }
            let candidate = try JSONDecoder().decode(UpdateManifest.self, from: data)
            guard Self.parts(candidate.version) != nil,
                  Int(candidate.build).map({ $0 > 0 }) == true,
                  candidate.bundleIdentifier == "com.monnom.slidescan",
                  candidate.downloadURL.absoluteString == Self.base + "/download/v\(candidate.version)/SlideScan.ipa",
                  candidate.releaseURL.absoluteString == Self.base + "/tag/v\(candidate.version)",
                  candidate.sha256.count == 64,
                  candidate.sha256.allSatisfy({ $0.isHexDigit }),
                  candidate.size > 0,
                  Self.parts(candidate.minOSVersion) != nil else { throw URLError(.cannotParseResponse) }
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let installedOS = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            guard !Self.newer(candidate.minOSVersion, than: installedOS) else {
                manifest = nil
                status = "Cette version nécessite un iOS plus récent."
                lastCheck = .now
                return
            }
            if Self.newer(candidate.version, than: currentVersion) {
                manifest = candidate
                status = nil
            } else {
                manifest = nil
                status = "SlideNotes est à jour."
            }
            lastCheck = .now
        } catch {
            if Task.isCancelled { return }
            status = manifest == nil ? "Impossible de vérifier les mises à jour. Réessaie plus tard." : "Dernière mise à jour connue conservée ; vérification réseau impossible."
        }
    }

    private struct Snapshot: Codable {
        let build: String
        let version: String
        let externalLibrary: Bool
        let externalBackup: Bool
        let camera: Int
        let keyNames: [String]
        let notebookIDs: [UUID]
    }

    func prepareUpdate() async -> URL? {
        guard let manifest, !preparing, !checking else { return nil }
        preparing = true
        defer { preparing = false }
        do {
            guard let store = BackupManager.shared.store, store.openNotebookID == nil else {
                status = "Ferme ton carnet avant de mettre à jour."
                return nil
            }
            let snapshot = Snapshot(
                build: currentBuild, version: currentVersion,
                externalLibrary: StorageManager.shared.isExternal,
                externalBackup: BackupManager.shared.usesExternalFolder,
                camera: AVCaptureDevice.authorizationStatus(for: .video).rawValue,
                keyNames: [SettingsKeys.apiKey, SettingsKeys.githubToken, SettingsKeys.geminiKey]
                    .filter { Keychain.get($0) != nil },
                notebookIDs: store.documents.map(\.id)
            )
            try await BackupManager.shared.backupBeforeUpdate()
            let data = try JSONEncoder().encode(snapshot)
            UserDefaults.standard.set(data, forKey: Self.pendingKey)
            var components = URLComponents()
            components.scheme = "sidestore"
            components.host = "install"
            components.queryItems = [URLQueryItem(name: "url", value: manifest.downloadURL.absoluteString)]
            status = "Sauvegarde terminée. Termine l’installation dans SideStore."
            return components.url
        } catch {
            status = "Mise à jour non lancée : \(error.localizedDescription)"
            return nil
        }
    }

    func verifyAfterUpdate() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: Self.pendingKey),
              let previous = try? JSONDecoder().decode(Snapshot.self, from: data),
              previous.version != currentVersion || previous.build != currentBuild else {
            verification = defaults.string(forKey: "update.verification")
            return
        }
        var issues: [String] = []
        if previous.externalLibrary && !StorageManager.shared.isExternal { issues.append("reconnecter la bibliothèque") }
        if previous.externalBackup && !BackupManager.shared.usesExternalFolder { issues.append("reconnecter les sauvegardes") }
        if previous.keyNames.contains(where: { Keychain.get($0) == nil }) { issues.append("ressaisir les clés API manquantes") }
        if previous.camera == AVAuthorizationStatus.authorized.rawValue,
           AVCaptureDevice.authorizationStatus(for: .video) != .authorized { issues.append("vérifier l’autorisation caméra") }
        if let store = BackupManager.shared.store,
           !Set(previous.notebookIDs).isSubset(of: Set(store.documents.map(\.id))) {
            issues.append("vérifier les cahiers et la synchronisation iCloud")
        }
        let message = issues.isEmpty
            ? "Contrôle après mise à jour : aucun écart détecté."
            : "Contrôle après mise à jour : " + issues.joined(separator: " ; ") + "."
        verification = message
        defaults.set(message, forKey: "update.verification")
        defaults.removeObject(forKey: Self.pendingKey)
    }
}

struct UpdateSection: View {
    @Environment(\.openURL) private var openURL
    private var updater: AppUpdater { .shared }

    var body: some View {
        Section {
            LabeledContent("Version installée", value: "\(updater.currentVersion) (\(updater.currentBuild))")
            if let version = updater.availableVersion {
                VStack(alignment: .leading, spacing: 10) {
                    Label("SlideNotes \(version) disponible", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                    if let notes = updater.notes { Text(notes).font(.footnote).foregroundStyle(.secondary) }
                    Button {
                        Task {
                            if let url = await updater.prepareUpdate() {
                                openURL(url) { accepted in
                                    if !accepted { openURL(URL(string: "https://docs.sidestore.io/docs/installation/prerequisites")!) }
                                }
                            }
                        }
                    } label: {
                        HStack {
                            if updater.preparing { ProgressView() }
                            Text(updater.preparing ? "Sauvegarde en cours…" : "Sauvegarder et mettre à jour")
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                    }
                    .buttonStyle(PressStyle())
                    .glassCapsule(tint: .indigo.opacity(0.18), interactive: true)
                    .disabled(updater.preparing || updater.checking)
                    if let url = updater.releaseURL { Link("Notes de version", destination: url) }
                }
            }
            Button {
                Task { await updater.check() }
            } label: {
                HStack {
                    Label("Rechercher les mises à jour", systemImage: "arrow.clockwise")
                    if updater.checking { Spacer(); ProgressView() }
                }
            }
            .disabled(updater.checking || updater.preparing)
            if let status = updater.status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            if let verification = updater.verification { Text(verification).font(.footnote) }
            Link("Ajouter le catalogue à SideStore", destination: updater.sourceURL)
                .disabled(updater.preparing)
            Link("Installer et configurer SideStore", destination: URL(string: "https://docs.sidestore.io/docs/installation/prerequisites")!)
        } header: {
            Text("Mises à jour")
        } footer: {
            Text("Choisis un dossier de sauvegarde hors de l’app avant de mettre à jour. Active LocalDevVPN et utilise SideStore pour installer ou renouveler la signature. Ne supprime pas SlideNotes.")
        }
        .task { await updater.checkIfNeeded() }
    }
}
