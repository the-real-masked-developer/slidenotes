import UIKit
import PencilKit
import CryptoKit

// MARK: - Format sur disque
//
// <carnet>/document.json        → StoredNotebook : métadonnées + ordre des pages (+ révision)
// <carnet>/pages/<page>.json    → StoredPage     : une page (+ révision, empreinte de l'encre)
// <carnet>/<page>-drawing.pk    → encre de la page
// <carnet>/presence/<appareil>.json → « ce carnet est ouvert sur tel appareil »
//
// Une page = un fichier : deux appareils qui modifient des pages différentes n'entrent jamais en conflit.
// Même page modifiée des deux côtés → fusion à 3 voies (base commune, ma version, l'autre) :
// rien n'est perdu (traits, zones de texte, images, photos des deux appareils).

struct StoredNotebook: Codable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var coverHex: String?
    var folderID: UUID?
    var defaultPaper: String?
    var defaultTone: String?
    var deletedAt: Date?
    var decks: [FlashcardDeck] = []
    var pageOrder: [UUID] = []
    var rev = ""
    var device = ""
    var slides: [Slide]?          // ancien format (tout dans un fichier) : migré au chargement
    var horizontal: Bool?
    var landscape: Bool?
    var favorite: Bool?
    var coverFont: String?
    var coverStyle: String?
    var aiNotes: Bool?
    var lectureLayout: String?
    var aiInPanel: Bool?
    var showSlideText: Bool?
    var schemaText: Bool?
    var coverLabel: String?
    var keyboardFingerLasso: Bool?
    var captureRequest: CaptureRequest?
    var lectureTemplate: LectureTemplate?
    var pressureCurve: [Double]?
    var lectureNoteAppearance: LectureNoteAppearance?
    var typingFont: String?
    var typingSize: CGFloat?
    var format: Int?               // génération du format (NotebookFormat) ; absent = 1 (v1.0.147 et avant)

    init(_ d: ScanDocument, rev: String) {
        id = d.id; title = d.title; createdAt = d.createdAt; updatedAt = d.updatedAt
        coverHex = d.coverHex; folderID = d.folderID; defaultPaper = d.defaultPaper; defaultTone = d.defaultTone
        deletedAt = d.deletedAt; decks = d.decks; pageOrder = d.slides.map(\.id)
        horizontal = d.horizontal; landscape = d.landscape; favorite = d.favorite; coverFont = d.coverFont
        coverStyle = d.coverStyle
        aiNotes = d.aiNotes
        lectureLayout = d.lectureLayout
        aiInPanel = d.aiInPanel
        showSlideText = d.showSlideText
        schemaText = d.schemaText
        coverLabel = d.coverLabel
        keyboardFingerLasso = d.keyboardFingerLasso
        captureRequest = d.captureRequest
        lectureTemplate = d.lectureTemplate
        pressureCurve = d.pressureCurve
        lectureNoteAppearance = d.lectureNoteAppearance
        typingFont = d.typingFont; typingSize = d.typingSize
        format = NotebookFormat.required(hasAITranscription: d.slides.contains { page in
            page.photos.contains { $0.aiTranscription != nil }
        }, hasCaptureRevision: d.slides.contains { page in
            page.photos.contains { $0.captureMediaID != nil || $0.captureMediaHistory?.isEmpty == false }
        })
        self.rev = rev; device = SyncIO.deviceID
    }

    enum CodingKeys: String, CodingKey {
        case id, title, createdAt, updatedAt, coverHex, folderID, defaultPaper, defaultTone, deletedAt, decks,
             pageOrder, rev, device, slides, horizontal, landscape, favorite, coverFont, coverStyle, aiNotes, lectureLayout, aiInPanel, showSlideText, schemaText, coverLabel, captureRequest, lectureTemplate, format, keyboardFingerLasso, pressureCurve, lectureNoteAppearance, typingFont, typingSize
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        coverHex = try c.decodeIfPresent(String.self, forKey: .coverHex)
        folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        defaultPaper = try c.decodeIfPresent(String.self, forKey: .defaultPaper)
        defaultTone = try c.decodeIfPresent(String.self, forKey: .defaultTone)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        decks = try c.decodeIfPresent([FlashcardDeck].self, forKey: .decks) ?? []
        pageOrder = try c.decodeIfPresent([UUID].self, forKey: .pageOrder) ?? []
        rev = try c.decodeIfPresent(String.self, forKey: .rev) ?? ""
        device = try c.decodeIfPresent(String.self, forKey: .device) ?? ""
        slides = try c.decodeIfPresent([Slide].self, forKey: .slides)
        horizontal = try c.decodeIfPresent(Bool.self, forKey: .horizontal)
        landscape = try c.decodeIfPresent(Bool.self, forKey: .landscape)
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite)
        coverFont = try c.decodeIfPresent(String.self, forKey: .coverFont)
        coverStyle = try c.decodeIfPresent(String.self, forKey: .coverStyle)
        aiNotes = try c.decodeIfPresent(Bool.self, forKey: .aiNotes)
        lectureLayout = try c.decodeIfPresent(String.self, forKey: .lectureLayout)
        aiInPanel = try c.decodeIfPresent(Bool.self, forKey: .aiInPanel)
        showSlideText = try c.decodeIfPresent(Bool.self, forKey: .showSlideText)
        schemaText = try c.decodeIfPresent(Bool.self, forKey: .schemaText)
        coverLabel = try c.decodeIfPresent(String.self, forKey: .coverLabel)
        keyboardFingerLasso = try c.decodeIfPresent(Bool.self, forKey: .keyboardFingerLasso)
        captureRequest = try? c.decodeIfPresent(CaptureRequest.self, forKey: .captureRequest)
        lectureTemplate = try? c.decodeIfPresent(LectureTemplate.self, forKey: .lectureTemplate)
        pressureCurve = try? c.decodeIfPresent([Double].self, forKey: .pressureCurve)
        lectureNoteAppearance = try? c.decodeIfPresent(LectureNoteAppearance.self, forKey: .lectureNoteAppearance)
        typingFont = try? c.decodeIfPresent(String.self, forKey: .typingFont)
        typingSize = try? c.decodeIfPresent(CGFloat.self, forKey: .typingSize)
        format = try? c.decodeIfPresent(Int.self, forKey: .format)
    }

    func apply(to d: inout ScanDocument) {
        d.title = title; d.coverHex = coverHex; d.folderID = folderID; d.defaultPaper = defaultPaper
        d.defaultTone = defaultTone; d.deletedAt = deletedAt; d.decks = decks
        d.horizontal = horizontal; d.landscape = landscape; d.favorite = favorite; d.coverFont = coverFont
        d.coverStyle = coverStyle
        d.aiNotes = aiNotes
        d.lectureLayout = lectureLayout
        d.aiInPanel = aiInPanel
        d.showSlideText = showSlideText
        d.schemaText = schemaText
        d.coverLabel = coverLabel
        d.keyboardFingerLasso = keyboardFingerLasso
        d.captureRequest = captureRequest
        d.lectureTemplate = lectureTemplate
        d.pressureCurve = pressureCurve
        d.lectureNoteAppearance = lectureNoteAppearance
        d.typingFont = typingFont; d.typingSize = typingSize
        d.updatedAt = max(d.updatedAt, updatedAt)
    }
}

struct StoredPage: Codable, Equatable {
    var slide: Slide
    var inkHash: String
    var rev: String
    var device: String
    var modified: Date
    /// Pointeur optionnel ; les anciens clients continuent de lire le miroir .pk.
    var inkSnapshotHash: String? = nil
}

// MARK: - Fusion à 3 voies

enum Merge {
    /// Champ simple : ma valeur si je l'ai changée, sinon celle de l'autre appareil.
    private static func pick<T: Equatable, R>(_ kp: WritableKeyPath<R, T>, base: R, ours: R, into r: inout R) {
        if ours[keyPath: kp] != base[keyPath: kp] { r[keyPath: kp] = ours[keyPath: kp] }
    }

    /// Listes d'éléments identifiés : ajouts et modifications des deux côtés conservés ;
    /// une suppression n'est appliquée que si l'autre n'a pas modifié l'élément entre-temps.
    static func list<T: Identifiable & Equatable>(base: [T], ours: [T], theirs: [T]) -> [T] where T.ID == UUID {
        var result = theirs
        let b = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let o = Dictionary(ours.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for x in base where o[x.id] == nil {
            if let t = theirs.first(where: { $0.id == x.id }), t == x { result.removeAll { $0.id == x.id } }
        }
        for x in ours where b[x.id] != x {
            if let i = result.firstIndex(where: { $0.id == x.id }) { result[i] = x } else { result.append(x) }
        }
        return result
    }

    /// Fusion à granularité photo pour une révision de capture concurrente à
    /// une édition de notes. Le média, son quad et son aspect restent cohérents.
    static func coursePhoto(base: SlidePhoto, ours: SlidePhoto, theirs: SlidePhoto) -> SlidePhoto {
        let ownMedia = ours.mediaID != base.mediaID, otherMedia = theirs.mediaID != base.mediaID
        guard ownMedia || otherMedia else { return ours == base ? theirs : ours }
        let media = ownMedia ? ours : theirs
        var result = media
        // Une correction explicite de la géométrie ou du recadrage a priorité
        // sur la révision automatique concurrente ; garder les autres originaux.
        if ownMedia && !otherMedia && theirs.quad != base.quad {
            result = theirs
        } else if otherMedia && !ownMedia && ours.quad != base.quad {
            result = ours
        }
        let preserved = ours.retainedMediaIDs + theirs.retainedMediaIDs
        var seen = Set<UUID>()
        let history = preserved.filter { $0 != result.id && $0 != result.mediaID && seen.insert($0).inserted }
        result.captureMediaHistory = history.isEmpty ? nil : history
        // Les champs saisis par l'utilisateur ne sont pas un effet du média.
        let other = ownMedia ? theirs : ours
        if other.text != base.text { result.text = other.text }
        if other.showText != base.showText { result.showText = other.showText }
        if other.notes != base.notes { result.notes = other.notes }
        if other.aiTranscription != base.aiTranscription { result.aiTranscription = other.aiTranscription }
        if other.diagram != base.diagram { result.diagram = other.diagram }
        if other.showNotes != base.showNotes { result.showNotes = other.showNotes }
        if other.notesInBox != base.notesInBox { result.notesInBox = other.notesInBox }
        if other.textSize != base.textSize { result.textSize = other.textSize }
        if other.notesSize != base.notesSize { result.notesSize = other.notesSize }
        if other.origin != base.origin { result.origin = other.origin }
        if other.width != base.width { result.width = other.width }
        if other.rotation != base.rotation { result.rotation = other.rotation }
        if other.layerOrder != base.layerOrder { result.layerOrder = other.layerOrder }
        if other.slot != base.slot { result.slot = other.slot; result.slotFrameAspect = other.slotFrameAspect }
        result.version = max(ours.version, theirs.version) + 1
        return result
    }

    static func slide(base: Slide, ours: Slide, theirs: Slide) -> Slide {
        var r = theirs
        pick(\Slide.text, base: base, ours: ours, into: &r)
        pick(\Slide.ocrText, base: base, ours: ours, into: &r)
        pick(\Slide.quad, base: base, ours: ours, into: &r)
        pick(\Slide.enhance, base: base, ours: ours, into: &r)
        pick(\Slide.paper, base: base, ours: ours, into: &r)
        pick(\Slide.tone, base: base, ours: ours, into: &r)
        pick(\Slide.isCover, base: base, ours: ours, into: &r)
        pick(\Slide.exportedAt, base: base, ours: ours, into: &r)
        pick(\Slide.landscape, base: base, ours: ours, into: &r)
        pick(\Slide.richText, base: base, ours: ours, into: &r)
        pick(\Slide.keyboardMargin, base: base, ours: ours, into: &r)
        pick(\Slide.pdfAspect, base: base, ours: ours, into: &r)
        pick(\Slide.bookmarked, base: base, ours: ours, into: &r)
        pick(\Slide.lecture, base: base, ours: ours, into: &r)
        r.lectureNoteOverrides = LectureNoteOverride.merged(base: base.lectureNoteOverrides, ours: ours.lectureNoteOverrides, theirs: theirs.lectureNoteOverrides)
        r.tables = list(base: base.tables ?? [], ours: ours.tables ?? [], theirs: theirs.tables ?? [])
        if r.tables?.isEmpty == true && theirs.tables == nil && ours.tables == nil { r.tables = nil }
        r.aiChat = list(base: base.aiChat ?? [], ours: ours.aiChat ?? [], theirs: theirs.aiChat ?? [])
        if r.aiChat?.isEmpty == true && theirs.aiChat == nil && ours.aiChat == nil { r.aiChat = nil }
        r.version = max(ours.version, theirs.version) + (ours.version != base.version && theirs.version != base.version ? 1 : 0)
        r.textBoxes = list(base: base.textBoxes, ours: ours.textBoxes, theirs: theirs.textBoxes)
        r.images = list(base: base.images, ours: ours.images, theirs: theirs.images)
        // Comparer des géométries canoniques : ne pas confondre une ancienne position avec une édition.
        let basePhotos = base.aligningLecturePhotos().photos, ownPhotos = ours.aligningLecturePhotos().photos
        let otherPhotos = theirs.aligningLecturePhotos().photos
        r.photos = list(base: basePhotos, ours: ownPhotos, theirs: otherPhotos)
        for i in r.photos.indices {
            let id = r.photos[i].id
            guard let b = basePhotos.first(where: { $0.id == id }),
                  let o = ownPhotos.first(where: { $0.id == id }),
                  let t = otherPhotos.first(where: { $0.id == id }),
                  o.mediaID != b.mediaID || t.mediaID != b.mediaID else { continue }
            r.photos[i] = coursePhoto(base: b, ours: o, theirs: t)
        }
        r.blocks = list(base: base.blocks, ours: ours.blocks, theirs: theirs.blocks)
        return r.aligningLecturePhotos()
    }

    static func meta(base: StoredNotebook, ours: StoredNotebook, theirs: StoredNotebook, deleted: Set<UUID>) -> StoredNotebook {
        var r = theirs
        pick(\StoredNotebook.title, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.coverHex, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.folderID, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.defaultPaper, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.defaultTone, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.deletedAt, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.horizontal, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.landscape, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.favorite, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.coverFont, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.coverStyle, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.aiNotes, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.lectureLayout, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.aiInPanel, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.showSlideText, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.coverLabel, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.keyboardFingerLasso, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.lectureTemplate, base: base, ours: ours, into: &r)
        r.lectureNoteAppearance = LectureNoteAppearance.merged(base: base.lectureNoteAppearance, ours: ours.lectureNoteAppearance, theirs: theirs.lectureNoteAppearance)
        pick(\StoredNotebook.pressureCurve, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.typingFont, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.typingSize, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.captureRequest, base: base, ours: ours, into: &r)
        pick(\StoredNotebook.schemaText, base: base, ours: ours, into: &r)
        r.decks = list(base: base.decks, ours: ours.decks, theirs: theirs.decks)
        r.pageOrder = order(base: base.pageOrder, ours: ours.pageOrder, theirs: theirs.pageOrder, deleted: deleted)
        r.updatedAt = max(ours.updatedAt, theirs.updatedAt)
        r.format = max(ours.format ?? 1, theirs.format ?? 1)
        return r
    }

    /// Ordre des pages : mes ajouts placés après la même page que chez moi ; mes suppressions explicites appliquées.
    static func order(base: [UUID], ours: [UUID], theirs: [UUID], deleted: Set<UUID>) -> [UUID] {
        let common = Set(base)
        // Si l'autre n'a pas réordonné, mon ordre fait foi ; sinon le sien.
        let theirsCommon = theirs.filter { common.contains($0) }
        let baseCommon = base.filter { Set(theirs).contains($0) }
        var result = (theirsCommon == baseCommon ? ours.filter { Set(theirs).contains($0) || !common.contains($0) } : theirs)
        result.removeAll { deleted.contains($0) }
        // Pages ajoutées de part et d'autre.
        for (i, id) in ours.enumerated() where !result.contains(id) && !deleted.contains(id) {
            let prev = ours[..<i].last { result.contains($0) }
            if let prev, let j = result.firstIndex(of: prev) { result.insert(id, at: j + 1) } else { result.insert(id, at: 0) }
        }
        for (i, id) in theirs.enumerated() where !result.contains(id) && !deleted.contains(id) {
            let prev = theirs[..<i].last { result.contains($0) }
            if let prev, let j = result.firstIndex(of: prev) { result.insert(id, at: j + 1) } else { result.append(id) }
        }
        return result
    }

    /// Encre : traits ajoutés des deux côtés conservés ; un trait effacé d'un côté n'est retiré que s'il était dans la base.
    static func ink(base: PKDrawing, ours: PKDrawing, theirs: PKDrawing) -> PKDrawing {
        let b = Dictionary(grouping: base.strokes, by: fingerprint)
        let o = Dictionary(grouping: ours.strokes, by: fingerprint)
        let t = Set(theirs.strokes.map(fingerprint))
        var strokes = theirs.strokes.compactMap { s -> PKStroke? in
            let f = fingerprint(s)
            if b[f] != nil && o[f] == nil { return nil }
            guard let own = o[f]?.first else { return s }
            if own.mask == nil && s.mask == nil && b[f]?.first?.mask == nil { return s }
            return InkMask.merge(base: b[f]?.first, ours: own, theirs: s)
        }
        strokes += ours.strokes.filter { s in let f = fingerprint(s); return b[f] == nil && !t.contains(f) }
        return PKDrawing(strokes: strokes)
    }

    /// Empreinte stable d'un trait (identique sur tous les appareils).
    static func fingerprint(_ s: PKStroke) -> String {
        let p = s.path
        let first = p.first?.location ?? .zero
        let last = p.last?.location ?? .zero
        let t = s.transform
        // Pas de nombre de points ni de décimales fines : PencilKit compresse les points à l'enregistrement,
        // un trait relu depuis le disque doit garder la même empreinte (sinon la fusion le croirait effacé).
        func r(_ v: CGFloat) -> String { String(format: "%.0f", v) }
        return [s.ink.inkType.rawValue, String(format: "%.2f", p.creationDate.timeIntervalSince1970),
                r(first.x), r(first.y), r(last.x), r(last.y), String(format: "%.2f", t.a), String(format: "%.2f", t.d),
                r(t.tx), r(t.ty)].joined(separator: "|")
    }
}

// MARK: - Lecture / écriture coordonnées, conflits iCloud, présence

/// Une absence de fichier n'est un dessin vierge que si aucune encre n'est annoncée
/// et qu'aucun fichier différé n'est connu. Les deux états d'échec interdisent l'écriture.
enum InkReadIssue: Equatable {
    case unavailable, corrupt
}

enum InkReadResult {
    case blank, loaded(PKDrawing), unavailable, corrupt

    var issue: InkReadIssue? {
        switch self {
        case .blank, .loaded: return nil
        case .unavailable: return .unavailable
        case .corrupt: return .corrupt
        }
    }
}

enum SyncIO {
    static let deviceID: String = {
        let d = UserDefaults.standard
        if let id = d.string(forKey: "sync.deviceID") { return id }
        let id = UUID().uuidString
        d.set(id, forKey: "sync.deviceID")
        return id
    }()

    static var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    static func newRev() -> String { UUID().uuidString }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Une encre annoncée ne doit pas être remplacée ou fusionnée à partir d'un fichier
    /// décalé par iCloud ou corrompu. Une empreinte absente (ancien carnet) autorise
    /// toujours la lecture d'un PKDrawing valide, sans modifier son format.
    static func verifiedDrawing(_ data: Data, expectedHash: String) throws -> PKDrawing {
        guard !data.isEmpty, expectedHash.isEmpty || hash(data) == expectedHash else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try PKDrawing(data: data)
    }

    static func hasDownloadPlaceholder(at url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    static func readInk(at url: URL, expectedHash: String, snapshotHash: String? = nil) -> InkReadResult {
        if let snapshotHash {
            do {
                return .loaded(try InkRevisionStore.committed(mirror: url, legacyHash: expectedHash, snapshotHash: snapshotHash).drawing)
            } catch {
                return (error as? CocoaError)?.code == .fileReadCorruptFile ? .corrupt : .unavailable
            }
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let code = (error as? CocoaError)?.code
            if expectedHash.isEmpty, (code == .fileReadNoSuchFile || code == .fileNoSuchFile),
               !hasDownloadPlaceholder(at: url) {
                return .blank
            }
            return .unavailable
        }
        guard !data.isEmpty else { return .corrupt }
        // Un fichier différent peut simplement précéder ou suivre ses métadonnées iCloud.
        guard expectedHash.isEmpty || hash(data) == expectedHash else { return .unavailable }
        do { return .loaded(try PKDrawing(data: data)) }
        catch { return .corrupt }
    }

    static func metaURL(_ dir: URL) -> URL { dir.appendingPathComponent("document.json") }
    static func pagesDir(_ dir: URL) -> URL { dir.appendingPathComponent("pages", isDirectory: true) }
    static func pageURL(_ dir: URL, _ id: UUID) -> URL { pagesDir(dir).appendingPathComponent("\(id.uuidString).json") }
    static func presenceDir(_ dir: URL) -> URL { dir.appendingPathComponent("presence", isDirectory: true) }

    static func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        var result: T?
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { u in
            if let data = try? Data(contentsOf: u) { result = try? JSONDecoder().decode(T.self, from: data) }
        }
        return result
    }

    /// Préparation complète, écritures atomiques unitaires, puis publication.
    /// Aucun appel de publication si une entrée manque ou une écriture échoue.
    /// Les fichiers déjà écrits restent récupérables : pas de rollback destructif
    /// sur un stockage partagé. Ce n'est pas une transaction multi-fichiers iCloud.
    static func commitMedia<T>(_ entries: [(url: URL, data: Data?)],
                               publish: () -> T) throws -> T {
        var seen = Set<URL>()
        let prepared = try entries.map { entry -> (URL, Data) in
            guard seen.insert(entry.url.standardizedFileURL).inserted else {
                throw CocoaError(.fileWriteUnknown)
            }
            return (entry.url, try requireMedia(entry.data))
        }
        for (url, data) in prepared { try writeData(data, to: url) }
        return publish()
    }

    /// Un média sans octets encodés ne doit jamais devenir une référence persistante.
    static func writeMedia(_ data: Data?, to url: URL) throws {
        guard let data, !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try writeData(data, to: url)
    }

    /// Les deux médias sont validés avant la première écriture. Les destinations
    /// sont des UUID neufs ; aucune référence n'est publiée avant le retour réussi.
    /// En cas de panne du second fichier, conserver le premier pour récupération.
    static func requireMedia(_ data: Data?) throws -> Data {
        guard let data, !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    /// Lire tous les médias obligatoires avant de préparer une copie.
    static func readRequiredMedia(at url: URL) throws -> Data {
        try requireMedia(Data(contentsOf: url))
    }

    static func validateClipMedia(_ files: [String: Data], required: [String]) throws {
        for name in required { _ = try requireMedia(files[name]) }
    }

    static func writePhotoPair(original: Data, cropped: Data?,
                               originalURL: URL, croppedURL: URL) throws {
        guard !original.isEmpty, let cropped, !cropped.isEmpty,
              originalURL != croppedURL else { throw CocoaError(.fileWriteUnknown) }
        try writeMedia(original, to: originalURL)
        try writeMedia(cropped, to: croppedURL)
    }

    static func writeData(_ data: Data, to url: URL) throws {
        _ = try writeDataStamped(data, to: url, captureDate: false)
    }

    /// Lire la date sous la même coordination que l'écriture : ne pas
    /// acquitter une modification distante arrivée ensuite.
    private static func writeDataStamped(_ data: Data, to url: URL, captureDate: Bool = true) throws -> Date? {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var writeError: Error?
        var wrote = false
        var writtenDate: Date?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { u in
            do {
                try data.write(to: u, options: .atomic)
                if captureDate { writtenDate = modificationDate(u) }
                wrote = true
            }
            catch { writeError = error }
        }
        if let error = coordinationError { throw error }
        if let error = writeError { throw error }
        guard wrote else { throw CocoaError(.fileWriteUnknown) }
        return writtenDate
    }

    static func writeStamped<T: Encodable>(_ value: T, to url: URL) -> (written: Bool, date: Date?) {
        do { return (true, try writeDataStamped(JSONEncoder().encode(value), to: url)) }
        catch { return (false, nil) }
    }

    @discardableResult
    static func write<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do { try writeData(JSONEncoder().encode(value), to: url); return true }
        catch { return false }
    }

    static func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Une fusion de dessins sans base commune conserve les traits des deux
    /// versions, mais ne peut pas déduire une intention de suppression.
    /// La paire résultante doit toujours annoncer l'empreinte du dessin écrit.
    static func resolvedInkConflict(current: Data, other: Data, page: StoredPage) throws -> (drawing: Data, page: StoredPage) {
        let a = try InkRevisionStore.verifyMirror(current, page: page)
        // Un hash vide et des traits présents peuvent être une ancienne version
        // ou un téléchargement incomplet : ne pas résoudre automatiquement.
        guard !page.inkHash.isEmpty || a.strokes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let b = try verifiedDrawing(other, expectedHash: "")
        let merged = Merge.ink(base: PKDrawing(), ours: b, theirs: a)
        let bytes = merged.dataRepresentation()
        var next = page
        next.inkHash = merged.strokes.isEmpty ? "" : hash(bytes)
        next.inkSnapshotHash = InkRevisionStore.digest(bytes)
        next.rev = newRev()
        next.device = deviceID
        next.modified = .now
        return (bytes, next)
    }

    /// Versions en conflit créées par iCloud (deux appareils hors ligne qui écrivent le même fichier) :
    /// on les fusionne toutes dans la version courante, puis on les marque résolues.
    static func resolveConflicts(in dir: URL) {
        var urls = [metaURL(dir)]
        let fm = FileManager.default
        urls += ((try? fm.contentsOfDirectory(at: pagesDir(dir), includingPropertiesForKeys: nil)) ?? [])
        urls += ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "pk" }
        for url in urls {
            guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty else { continue }
            for v in versions {
                guard let other = try? Data(contentsOf: v.url), let mine = try? Data(contentsOf: url) else { continue }
                // Une fusion sans base commune peut perdre des champs. Conserver les deux versions
                // dans le carnet avant toute résolution ; copies immuables, dédupliquées par contenu.
                let recovery = dir.appendingPathComponent("conflict-recovery", isDirectory: true)
                do {
                    try fm.createDirectory(at: recovery, withIntermediateDirectories: true)
                    for data in [mine, other] {
                        let saved = recovery.appendingPathComponent(url.lastPathComponent + "-" + hash(data))
                        if fm.fileExists(atPath: saved.path) {
                            guard try Data(contentsOf: saved) == data else { throw CocoaError(.fileReadCorruptFile) }
                        } else { try data.write(to: saved, options: .atomic) }
                    }
                } catch { continue }
                var mergedSuccessfully = false
                if url.lastPathComponent == "document.json",
                   let a = try? JSONDecoder().decode(StoredNotebook.self, from: mine),
                   let b = try? JSONDecoder().decode(StoredNotebook.self, from: other),
                   NotebookFormat.canWrite(stored: a.format), NotebookFormat.canWrite(stored: b.format) {
                    var empty = a; empty.pageOrder = []; empty.decks = []
                    var m = Merge.meta(base: empty, ours: b, theirs: a, deleted: [])
                    m.rev = newRev()
                    mergedSuccessfully = write(m, to: url)
                } else if url.pathExtension == "json",
                          let a = try? JSONDecoder().decode(StoredPage.self, from: mine),
                          let b = try? JSONDecoder().decode(StoredPage.self, from: other), a.slide.id == b.slide.id,
                          let meta = read(StoredNotebook.self, at: metaURL(dir)), NotebookFormat.canWrite(stored: meta.format),
                          readInk(at: dir.appendingPathComponent(a.slide.id.uuidString + "-drawing.pk"), expectedHash: a.inkHash, snapshotHash: a.inkSnapshotHash).issue == nil {
                    var empty = a.slide; empty.textBoxes = []; empty.images = []; empty.photos = []; empty.blocks = []
                    let merged = Merge.slide(base: empty, ours: b.slide, theirs: a.slide)
                    if a.inkHash == b.inkHash, a.inkSnapshotHash == b.inkSnapshotHash {
                        var record = StoredPage(slide: merged, inkHash: a.inkHash, rev: newRev(), device: deviceID, modified: .now)
                        record.inkSnapshotHash = a.inkSnapshotHash
                        mergedSuccessfully = write(record, to: url)
                    } else if let otherHash = b.inkSnapshotHash {
                        // La métadonnée concurrente désigne sa propre encre ;
                        // ne jamais acquitter ce conflit en ne fusionnant que le texte.
                        do {
                            let mirror = dir.appendingPathComponent(a.slide.id.uuidString + "-drawing.pk")
                            let currentInk = try CoordinatedPairJournal.readExisting(mirror)
                            let currentDrawing = try InkRevisionStore.verifyMirror(currentInk, page: a)
                            let otherDrawing = try InkRevisionStore.committed(mirror: mirror, legacyHash: b.inkHash,
                                                                              snapshotHash: otherHash).drawing
                            let drawing = Merge.ink(base: PKDrawing(), ours: otherDrawing, theirs: currentDrawing)
                            let bytes = drawing.dataRepresentation()
                            var record = StoredPage(slide: merged, inkHash: drawing.strokes.isEmpty ? "" : hash(bytes),
                                                    rev: newRev(), device: deviceID, modified: .now)
                            record.inkSnapshotHash = InkRevisionStore.digest(bytes)
                            try PageWriteJournal.commit(notebook: dir, page: a.slide.id, beforeInk: currentInk,
                                                        beforePage: mine, afterInk: bytes, afterPage: record)
                            mergedSuccessfully = true
                        } catch { /* attendre la révision, conserver les deux versions */ }
                    }
                } else if url.lastPathComponent.hasSuffix("-drawing.pk"),
                          let id = UUID(uuidString: String(url.lastPathComponent.dropLast("-drawing.pk".count))),
                          let meta = read(StoredNotebook.self, at: metaURL(dir)), NotebookFormat.canWrite(stored: meta.format) {
                    do {
                        guard let pageBytes = try CoordinatedPairJournal.readExisting(pageURL(dir, id)) else {
                            throw CocoaError(.fileReadNoSuchFile)
                        }
                        let current = try JSONDecoder().decode(StoredPage.self, from: pageBytes)
                        guard current.slide.id == id else { throw CocoaError(.fileReadCorruptFile) }
                        let result = try resolvedInkConflict(current: mine, other: other, page: current)
                        try PageWriteJournal.commit(notebook: dir, page: id, beforeInk: mine, beforePage: pageBytes,
                                                    afterInk: result.drawing, afterPage: result.page)
                        mergedSuccessfully = true
                    } catch { /* conserver conflit et éventuel journal, ne jamais acquitter une paire incomplète */ }
                }
                if mergedSuccessfully { v.isResolved = true }
            }
            // Ne jamais supprimer globalement les autres versions : certaines sont encore illisibles.
        }
    }

    // Présence : « ouvert sur l'iPad depuis 10 s »
    struct Presence: Codable { var device: String; var name: String; var date: Date }

    static func announce(in dir: URL) {
        write(Presence(device: deviceID, name: deviceName, date: .now),
              to: presenceDir(dir).appendingPathComponent("\(deviceID).json"))
    }

    static func leave(_ dir: URL) {
        try? FileManager.default.removeItem(at: presenceDir(dir).appendingPathComponent("\(deviceID).json"))
    }

    static func othersPresent(in dir: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: presenceDir(dir), includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { read(Presence.self, at: $0) }
            .filter { $0.device != deviceID && $0.date > Date.now.addingTimeInterval(-120) }
            .map(\.name)
    }
}
