import UIKit
import PDFKit
import PencilKit
import Observation
import UniformTypeIdentifiers

enum PDFImportError: LocalizedError {
    case unreadable, locked
    var errorDescription: String? {
        switch self {
        case .unreadable: return "Ce PDF n'a pas pu être lu."
        case .locked: return "Ce PDF est protégé par un mot de passe : déverrouille-le d'abord (par exemple dans Fichiers)."
        }
    }
}

/// Pages PDF déjà ouvertes (évite de relire le fichier à chaque affichage).
@MainActor
enum PDFPageCache {
    private static let cache: NSCache<NSURL, CGPDFDocument> = {
        let cache = NSCache<NSURL, CGPDFDocument>()
        cache.countLimit = 12
        return cache
    }()
    static func page(_ url: URL) -> CGPDFPage? { document(url)?.page(at: 1) }

    /// Une lecture d'export possède son propre document et ne traverse pas
    /// le cache de présentation. Le résultat est transféré, jamais partagé
    /// avec un autre acteur.
    nonisolated static func uncachedPage(_ url: URL) -> CGPDFPage? {
        CGPDFDocument(url as CFURL)?.page(at: 1)
    }
    static func document(_ url: URL) -> CGPDFDocument? {
        if let d = cache.object(forKey: url as NSURL) { return d }
        guard let d = CGPDFDocument(url as CFURL) else { return nil }
        cache.setObject(d, forKey: url as NSURL)
        return d
    }
}
