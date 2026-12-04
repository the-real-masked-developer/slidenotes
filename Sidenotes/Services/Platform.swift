import Foundation

/// Sur quel appareil tourne l'app.
enum Platform {
    /// Version Mac (Mac Catalyst) : pas de caméra utilisée, les photos viennent de l'iPhone ou de l'iPad.
    static let isMac: Bool = {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }()
}

/// Accès à un dossier ou un fichier choisi par l'utilisateur (signet de sécurité).
/// Sur iPhone et iPad, l'accès doit être ouvert, sinon tout est refusé.
/// Sur Mac, l'app installée hors App Store n'est pas enfermée (« bac à sable ») : l'ouverture peut répondre « non »
/// alors que le dossier est lisible normalement. On vérifie alors simplement qu'il est lisible.
enum SecurityScope {
    static func begin(_ url: URL) -> Bool {
        if url.startAccessingSecurityScopedResource() { return true }
        return Platform.isMac && FileManager.default.isReadableFile(atPath: url.path)
    }
}

#if targetEnvironment(macCatalyst)
/// Auto-test lancé par la compilation GitHub sur l'app Mac (argument `-SidenotesSelfTest`) :
/// trousseau ou repli, signet d'un dossier relu, puis l'app se ferme. Jamais utilisé autrement.
enum MacSelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-SidenotesSelfTest") else { return }
        var failures: [String] = []
        print("SELFTEST trousseau disponible : \(Keychain.isAvailable)")
        let key = "selftest.\(UUID().uuidString)"

        let bookmark = Data("signet de test".utf8)
        if !Keychain.setData(bookmark, for: key, secret: false) || Keychain.data(key, secret: false) != bookmark {
            failures.append("donnée sans secret non relue")
        }
        Keychain.setData(nil, for: key, secret: false)
        if Keychain.data(key, secret: false) != nil { failures.append("donnée sans secret non effacée") }

        let secret = "cle-de-test-\(UUID().uuidString)"
        if !Keychain.set(secret, for: key) || Keychain.get(key) != secret { failures.append("secret non relu") }
        let onDisk = UserDefaults.standard.dictionaryRepresentation().values.contains { value in
            (value as? Data) == Data(secret.utf8) || (value as? String) == secret
        }
        if onDisk { failures.append("secret écrit dans les préférences") }
        Keychain.set("", for: key)
        if Keychain.get(key) != nil { failures.append("secret non effacé") }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !SecurityScope.begin(dir) { failures.append("dossier choisi inaccessible") }
            let data = try dir.bookmarkData()
            var stale = false
            let back = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            if !SecurityScope.begin(back) { failures.append("dossier relu par son signet inaccessible") }
            try Data("test".utf8).write(to: back.appendingPathComponent("test.txt"))
            try? FileManager.default.removeItem(at: dir)
        } catch {
            failures.append("signet de dossier : \(error.localizedDescription)")
        }

        print(failures.isEmpty ? "SELFTEST OK" : "SELFTEST ÉCHEC : " + failures.joined(separator: " ; "))
        fflush(stdout)
        exit(failures.isEmpty ? 0 : 1)
    }

    /// Test de bout en bout du partage avec le PC (CI) : `-SidenotesShareTest <fichier>` rend ce Mac visible
    /// sous le nom « Mac de test », accepte le jumelage sans question, crée un carnet de test et écrit le port
    /// d'écoute dans <fichier>. Le client PC (`pc/Sidenotes.Core.Checks --live`) fait le reste.
    @MainActor static func startShareTestIfRequested(store: LibraryStore) {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-SidenotesShareTest"), i + 1 < args.count else { return }
        let file = args[i + 1]
        if !store.documents.contains(where: { $0.title == "Carnet de test PC" }) {
            _ = store.createDocument(title: "Carnet de test PC", cover: true)
        }
        let share = LocalShareServer.shared
        share.acceptPairingWithoutAsking = true
        share.onReady = { port in try? String(port).write(toFile: file, atomically: true, encoding: .utf8) }
        share.rename("Mac de test")
        share.setEnabled(true)
        share.setForeground(true)
    }
}
#endif
