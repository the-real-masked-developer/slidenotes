import Foundation
import CoreGraphics

/// Politique déterministe de persistance : aucune échéance tant que le lot est vide.
struct SaveBatch {
    static let maxDelay: TimeInterval = 1200
    static let retryDelay: TimeInterval = 10
    private(set) var firstChange: TimeInterval?
    var isDirty: Bool { firstChange != nil }

    mutating func record(at now: TimeInterval) {
        if firstChange == nil { firstChange = now }
    }

    func delay(at now: TimeInterval) -> TimeInterval? {
        firstChange.map { max(0, Self.maxDelay - (now - $0)) }
    }

    mutating func markSaved() { firstChange = nil }
}


/// Prévenir l'extinction sans sondage périodique ; -1 signifie batterie inconnue.
enum EmergencySavePolicy {
    static func needsSave(level: Float, charging: Bool) -> Bool {
        !charging && level >= 0 && level <= 0.05
    }

    /// Une notification lors de l'entrée en zone critique, puis au seuil de 1 %.
    /// Une mesure inconnue ne réarme pas les seuils déjà franchis.
    struct Tracker {
        private var previousBand = 0

        mutating func crossed(level: Float, charging: Bool) -> Bool {
            guard level >= 0 else { return false }
            let band = charging || level > 0.05 ? 0 : (level <= 0.01 ? 2 : 1)
            defer { previousBand = band }
            return band > previousBand
        }
    }
}

/// Une archive réussie ne valide que la génération réellement capturée.
/// Les changements survenus pendant son écriture restent à sauvegarder.
struct BackupRevisions {
    private(set) var dirty: [UUID: UInt64] = [:]
    private var revision: UInt64 = 0

    init(pending: [UUID] = []) {
        for id in pending { markChanged(id) }
    }

    mutating func markChanged(_ id: UUID) {
        revision &+= 1
        dirty[id] = revision
    }

    @discardableResult
    mutating func markSaved(_ id: UUID, revision captured: UInt64?) -> Bool {
        guard dirty[id] == captured else { return false }
        dirty.removeValue(forKey: id)
        return true
    }
}

/// Le sous-dossier évite de mélanger les archives et les documents actifs.
enum BackupDestination {
    static func isOutsideLibrary(_ destination: URL, library: URL) -> Bool {
        let source = library.standardizedFileURL.resolvingSymlinksInPath().path
        let chosen = destination.standardizedFileURL.resolvingSymlinksInPath().path
        return chosen != source && !chosen.hasPrefix(source + "/")
    }

    static func resolve(_ selected: URL, library: URL) -> URL {
        let source = library.standardizedFileURL.resolvingSymlinksInPath()
        let chosen = selected.standardizedFileURL.resolvingSymlinksInPath()
        let isNotebookFolder = chosen.deletingLastPathComponent().path == source.path
            && UUID(uuidString: chosen.lastPathComponent) != nil
        return chosen.path == source.path || isNotebookFolder
            ? selected.appendingPathComponent("Sauvegardes", isDirectory: true) : selected
    }
}



/// Où garder une donnée prévue pour le trousseau.
/// Sur un Mac où l'app est installée sans compte développeur Apple, le trousseau refuse l'app (erreur -34018) :
/// les données sans secret (signet du dossier de la bibliothèque) vont dans les préférences de l'app,
/// les secrets (clés API, jetons) restent en mémoire seulement : jamais écrits sur le disque.
enum SecretPlacement: Equatable {
    case keychain, preferences, memory

    static func choose(keychainAvailable: Bool, secret: Bool) -> SecretPlacement {
        if keychainAvailable { return .keychain }
        return secret ? .memory : .preferences
    }
}


/// Génération du format des carnets. Un appareil resté sur une version plus ancienne (ex. le Mac, mis à jour à part)
/// ne doit jamais réécrire un carnet d'une version plus récente : il effacerait ce qu'il ne connaît pas (les cadres
/// du mode cours, par exemple). Il l'ouvre en lecture seule et demande la mise à jour.
enum NotebookFormat {
    /// 1 : jusqu'à la v1.0.147 (sans numéro). 2 : pages à cadres du mode cours (modèle, cadre de chaque diapo). 3 : plans d'image, police de texte libre et lasso par carnet.
    // 4 : préférences par carnet et par bloc de notes, que les anciens clients ne doivent pas effacer.
    // 5 : choix typographiques propres au carnet, protégés des clients antérieurs.
    // 6 : retranscription IA distincte du texte OCR ; les carnets sans ce champ restent au format 5.
    // 7 : identité logique stable et médias de capture révisables, originaux conservés.
    static let current = 7
    static func required(hasAITranscription: Bool, hasCaptureRevision: Bool = false) -> Int {
        hasCaptureRevision ? 7 : hasAITranscription ? 6 : 5
    }

    static func canWrite(stored: Int?, app: Int = current) -> Bool { (stored ?? 1) <= app }
}


/// Journal de mutations par page. Un lot ne peut confirmer une mutation survenue après sa capture.
/// Les opérations de structure ou non localisées demandent explicitement une réconciliation complète.
struct PageMutationJournal {
    struct Ticket {
        let revision: UInt64
        let pages: Set<UUID>?
    }
    private var revision: UInt64 = 0
    private(set) var pages: Set<UUID> = []
    private(set) var needsFullScan = true

    mutating func mark(_ page: UUID) {
        revision &+= 1
        if !needsFullScan { pages.insert(page) }
    }

    mutating func invalidate() {
        revision &+= 1
        needsFullScan = true
        pages.removeAll(keepingCapacity: true)
    }

    func capture() -> Ticket { Ticket(revision: revision, pages: needsFullScan ? nil : pages) }

    @discardableResult
    mutating func confirm(_ ticket: Ticket) -> Bool {
        guard ticket.revision == revision else { return false }
        needsFullScan = false
        pages.removeAll(keepingCapacity: true)
        return true
    }
}

/// Même sémantique que l'ordre historique, avec appartenance en O(1) en moyenne.
/// Le cas courant (aucune page distante manquante) est linéaire.
enum PageOrderReconciliation {
    static func preservingMissing(ours: [UUID], base: [UUID], deleted: Set<UUID>) -> [UUID] {
        var result = ours
        var present = Set(ours)
        var previous: UUID?
        for id in base {
            if present.contains(id) { previous = id; continue }
            guard !deleted.contains(id) else { continue }
            if let previous, let position = result.firstIndex(of: previous) {
                result.insert(id, at: position + 1)
            } else { result.insert(id, at: 0) }
            present.insert(id)
            previous = id
        }
        return result
    }
}
