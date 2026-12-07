import SwiftUI
import PDFKit
import UniformTypeIdentifiers

// MARK: - Emplacement de la bibliothèque (premier lancement / reconnexion)

struct StorageSetupView: View {
    var onFinish: () -> Void = {}
    @Environment(LibraryStore.self) private var store
    @State private var message: String?
    @State private var ok = true
    @State private var reconnecting = StorageManager.shared.needsReconnect
    private var storage: StorageManager { StorageManager.shared }
    private var backup: BackupManager { BackupManager.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: reconnecting ? "arrow.triangle.2.circlepath.icloud" : "folder.badge.gearshape")
                    .font(.system(size: 46)).foregroundStyle(Theme.ink)
                Text(reconnecting ? "Retrouve ta bibliothèque" : "Où ranger tes carnets ?")
                    .font(.title.bold()).foregroundStyle(Theme.ink)
                Text(reconnecting
                     ? "Ta bibliothèque est dans un dossier hors de l'app (souvent après une réinstallation). Choisis-le à nouveau : tout revient tel quel, réglages compris."
                     : Platform.isMac
                        ? "Choisis le même dossier que sur ton iPad, dans iCloud Drive : le Mac, l'iPad et l'iPhone partagent tes carnets, et ils ne sont jamais perdus, même si l'app est supprimée."
                        : "Choisis un dossier hors de l'app (iCloud Drive pour la synchro iPhone ↔ iPad, ou « Sur mon iPad ») : tes carnets ne sont jamais perdus, même si l'app est supprimée.")
                    .foregroundStyle(Theme.ink.opacity(0.75))

                VStack(alignment: .leading, spacing: 8) {
                    if Platform.isMac {
                        Label("Clique sur « Choisir… »", systemImage: "1.circle")
                        Label("Dans la fenêtre, va dans **iCloud Drive** (colonne de gauche)", systemImage: "2.circle")
                        Label("**Sélectionne le dossier** de ta bibliothèque, puis clique sur **Ouvrir**", systemImage: "3.circle")
                    } else {
                        Label("Touche « Choisir… »", systemImage: "1.circle")
                        Label("Va dans **iCloud Drive** ou **Sur mon iPad**", systemImage: "2.circle")
                        Label("**Entre dans le dossier** voulu (touche-le), puis touche **Ouvrir** en haut à droite", systemImage: "3.circle")
                    }
                }
                .font(.subheadline).foregroundStyle(Theme.ink)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                row(title: "Bibliothèque", icon: "books.vertical.fill",
                    value: storage.isExternal ? storage.locationDescription : "Dans l'app (pas encore choisie)") {
                    choose(.library)
                }
                row(title: "Sauvegardes", icon: "externaldrive.fill.badge.timemachine",
                    value: backup.usesExternalFolder ? backup.folderDescription : "Dans l'app (facultatif)") {
                    choose(.backup)
                }

                if let message {
                    Text(message).font(.footnote).foregroundStyle(ok ? Color.green : Color.red)
                }

                Button {
                    if reconnecting && !storage.isExternal { storage.dismissReconnect(); store.load() }
                    else if !storage.isExternal { storage.markConfigured() }
                    onFinish()
                } label: {
                    Text(storage.isExternal ? "Terminer" : (reconnecting ? "Continuer sans (bibliothèque vide pour l'instant)" : "Plus tard : garder dans l'app"))
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.ink)
            }
            .padding(24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .environment(\.colorScheme, .light)
    }

    private func row(title: String, icon: String, value: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(Theme.ink).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Theme.ink)
                Text(value).font(.footnote).foregroundStyle(Theme.ink.opacity(0.7)).lineLimit(2)
            }
            Spacer()
            Button("Choisir…", action: action).buttonStyle(.bordered).tint(Theme.ink)
        }
        .padding(14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func choose(_ purpose: DataFolderPurpose) {
        message = nil
        DataFolderAction.choose(purpose, store: store) { text, success in
            message = text; ok = success
        }
    }
}

