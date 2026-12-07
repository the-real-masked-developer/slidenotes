import SwiftUI
import PencilKit
import UniformTypeIdentifiers
import Observation

enum EditorTool: String, CaseIterable {
    case hand, pen, highlighter, eraser, lasso, text

    var icon: String {
        switch self {
        case .hand: return "hand.raised"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .text: return "textformat.abc"
        }
    }
    var label: String {
        switch self {
        case .hand: return "Naviguer"
        case .pen: return "Stylo"
        case .highlighter: return "Surligneur"
        case .eraser: return "Gomme"
        case .lasso: return "Lasso"
        case .text: return "Texte"
        }
    }
    /// Bulle d'aide (appui long).
    var tip: String {
        switch self {
        case .hand: return "Faire défiler et zoomer au doigt, sans rien écrire."
        case .pen: return "Écrire et dessiner. Touche à nouveau pour afficher ou masquer la barre du stylo (type, couleurs, épaisseurs)."
        case .highlighter: return "Surligner en transparence, avec stabilisation et « lignes droites »."
        case .eraser: return "Effacer une partie du trait (partielle) ou le trait entier."
        case .lasso: return "Entourer pour sélectionner, déplacer et redimensionner (libre ou rectangle)."
        case .text: return "Toucher la page pour ajouter une zone de texte."
        }
    }
}

/// Types d'écriture proposés (l'ancien « crayon » enregistré est relu comme « bille »).
enum PenStyle: String, CaseIterable, Identifiable {
    case ballpoint, fountain, brush
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ballpoint: return "Stylo bille"
        case .fountain: return "Stylo plume"
        case .brush: return "Stylo pinceau"
        }
    }
    var detail: String {
        switch self {
        case .ballpoint: return "Trait régulier et net, idéal pour écrire vite."
        case .fountain: return "Trait qui varie avec l'angle et la pression."
        case .brush: return "Trait souple qui s'épaissit en appuyant."
        }
    }
    var icon: String {
        switch self {
        case .ballpoint: return "pencil.tip"
        case .fountain: return "pencil.and.outline"
        case .brush: return "paintbrush.pointed"
        }
    }
    var inkType: PKInk.InkType {
        switch self {
        case .ballpoint: return .monoline
        case .fountain: return .fountainPen
        case .brush: return .pen
        }
    }
}

/// Choix local du moteur, indépendant du format d'encre enregistré.
enum PenEngineChoice: String, CaseIterable, Identifiable {
    case native, gpenT
    var id: String { rawValue }
    var label: String {
        switch self {
        case .native: return "Natif"
        case .gpenT: return "GPen T"
        }
    }
}

/// Lasso : à main levée ou rectangle.
enum LassoShape: String, CaseIterable, Identifiable {
    case freehand, rectangle
    var id: String { rawValue }
    var label: String { self == .freehand ? "Libre" : "Rectangle" }
    var icon: String { self == .freehand ? "lasso" : "rectangle.dashed" }
}

/// Carnet ouvert : toutes les pages empilées verticalement sur une seule toile d'encre.
/// L'encre est stockée par page sur disque ; ici elle est fusionnée en coordonnées « carnet ».
@MainActor @Observable
final class NotebookEditorModel {
    let docID: UUID
    @ObservationIgnored let store: LibraryStore
    static let gap: CGFloat = 28

    // Mise en page
    private(set) var pageIDs: [UUID] = []
    @ObservationIgnored private var pageIDIndex = PageIDIndex()
    @ObservationIgnored private var pageLayoutIndex = PageLayoutIndex()
    private(set) var origins: [CGPoint] = []      // coin haut-gauche de chaque page (coordonnées carnet)
    private(set) var widths: [CGFloat] = []
    private(set) var heights: [CGFloat] = []
    private(set) var totalSize = CGSize(width: PageMetrics.width, height: PageMetrics.minHeight)
    /// Sens de défilement utilisé par la mise en page actuelle (pages à la suite vers le bas, ou côte à côte).
    private(set) var layoutHorizontal = false
    /// Tirer au-delà de la dernière page : progression (0…1) avant la création d'une nouvelle page.
    var pullProgress: CGFloat = 0
    private(set) var layoutRevision = 0
    private(set) var currentPage = 0
    private(set) var scrollRequest: (index: Int, token: Int)?

    // Encre et zones de texte
    /// Encre de chaque page, en coordonnées de page (une toile PencilKit par page).
    var inks: [UUID: PKDrawing] = [:]
    private(set) var drawingRevision = 0     // pousse l'encre vers les toiles (annuler, sélection, synchro…)
    private(set) var inkVersion = 0          // change à chaque tracé (miniatures)
    var textBoxes: [UUID: [TextBox]] = [:]
    var pageImages: [UUID: [PageImage]] = [:]
    var pagePhotos: [UUID: [SlidePhoto]] = [:]
    var pendingOCR: Set<UUID> = []
    var pendingNotes: Set<UUID> = []
    var photoRequest: PhotoRequest?            // action demandée depuis la barre de la photo
    var toast: String?

    enum PhotoRequest: Identifiable {
        case crop(UUID), editText(UUID), ai(UUID)
        var id: String {
            switch self {
            case .crop(let i): return "crop\(i)"
            case .editText(let i): return "text\(i)"
            case .ai(let i): return "ai\(i)"
            }
        }
    }
    var selection: Selection?
    var selectedBoxID: UUID?
    var focusBoxID: UUID?

    // Outils (préférences mémorisées)
    var tool: EditorTool = .pen {
        didSet {
            if captionEdit != nil { endCaptionEdit() }
            if tool != .text {
                flushPendingRichEdit?()
                richFocus = nil
                deselectBox()
                if activeRichPage != nil { activeTextView?.resignFirstResponder(); activeRichPage = nil }
                flushRichText()
            }
            if tool != .lasso { finalizeSelection() }
            if oldValue != .eraser && tool != oldValue { previousTool = oldValue }
        }
    }
    @ObservationIgnored private var previousTool: EditorTool = .pen
    var penStyle: PenStyle = .ballpoint { didSet { savePrefs() } }
    /// Stabilisation du trait (0 = brut, 1 = très lissé).
    var penStabilization: Double = 0.45 { didSet { savePrefs() } }
    var highlighterStabilization: Double = 0.5 { didSet { savePrefs() } }
    var highlighterStraight = false { didSet { savePrefs() } }
    var highlighterOpacity: Double = 0.4 { didSet { savePrefs() } }
    var lassoShape: LassoShape = .freehand { didSet { savePrefs() } }
    var lassoPath: [CGPoint] = []
    var lassoPageID: UUID?
    var keyboardFingerLasso: Bool {
        get { document?.keyboardFingerLasso ?? false }
        set { store.setKeyboardFingerLasso(newValue, for: docID) }
    }
    func fingerLasso(on page: UUID) -> Bool {
        keyboardFingerLasso && slide(page)?.isKeyboard == true
    }

    /// Tracé stabilisé en direct (sinon : tracé natif PencilKit, sans filtre).
    /// Moteur d'écriture maison (stabilisation activée) : stylo bille et stylo plume.
    // #59 : les nouveaux gestes utilisent exclusivement GPen T ; les anciennes encres restent lisibles.
    let penEngine: PenEngineChoice = .gpenT
    var penEngineOn: Bool { penEngine != .native }
    var usesGPenT: Bool { tool == .pen || tool == .highlighter }
    var liveStabilization: Bool { usesGPenT }
    // Les quatre mines GPen T sont indépendantes pour chaque type de plume.
    static func gpenRange(_ style: PenStyle) -> ClosedRange<CGFloat> {
        switch style {
        case .ballpoint: return GPenTMath.nominalRange(.ball)
        case .fountain: return GPenTMath.nominalRange(.fountain)
        case .brush: return GPenTMath.nominalRange(.brush)
        }
    }
    static func gpenDefaults(_ style: PenStyle) -> [CGFloat] {
        switch style {
        case .ballpoint: return [0.6, 1.2, 2.2, 4]
        case .fountain: return [0.6, 1.5, 3, 5]
        case .brush: return [0.6, 2.5, 5, 9]
        }
    }
    var gpenWidths: [String: [CGFloat]] = [:] { didSet { savePrefs() } }
    var activePenWidths: [CGFloat] {
        get { gpenWidths[penStyle.rawValue] ?? Self.gpenDefaults(penStyle) }
        set { gpenWidths[penStyle.rawValue] = newValue }
    }
    /// « Lignes droites » pour les stylos (le surligneur a son propre interrupteur).
    var penStraight = false { didSet { savePrefs() } }
    /// Réglages (Réglages › Pages › Écriture au stylet).
    static var pressureOn: Bool { UserDefaults.standard.object(forKey: "ink.pressure") as? Bool ?? true }
    static var tiltOn: Bool { UserDefaults.standard.object(forKey: "ink.tilt") as? Bool ?? true }
    var pressureCurve: PressureCurve { PressureCurve(document?.pressureCurve) }
    func setPressureCurve(_ curve: PressureCurve) {
        saveNow()
        store.setPressureCurve(curve, for: docID)
    }

    /// Lissage appliqué par le moteur maison (0 = aucun).
    var engineSmoothing: Double {
        switch tool {
        case .highlighter: return highlighterStabilization
        case .pen: return penStabilization
        default: return 0
        }
    }
    var engineStraight: Bool { tool == .highlighter ? highlighterStraight : penStraight }
    var penColors = Swatches.penDefaults { didSet { savePrefs() } }
    var penColorIndex = 0 { didSet { savePrefs() } }
    /// Échelle commune à tous les stylos : épaisseur visible du trait, en points de page.
    /// 1,2 pt = écriture standard (stylo 0,5 mm) ; les pastilles vont de fin à très épais.
    static let standardPenWidths: [CGFloat] = [0.5, 1.2, 2, 3.5]
    static let standardHighlighterWidths: [CGFloat] = [5, 14, 20, 30]
    var penWidths: [CGFloat] = NotebookEditorModel.standardPenWidths { didSet { savePrefs() } }
    var penWidthIndex = 1 { didSet { savePrefs() } }
    var highlighterColors = Swatches.highlighterDefaults { didSet { savePrefs() } }
    var highlighterColorIndex = 0 { didSet { savePrefs() } }
    var highlighterWidths: [CGFloat] = NotebookEditorModel.standardHighlighterWidths { didSet { savePrefs() } }
    var highlighterWidthIndex = 1 { didSet { savePrefs() } }
    var eraserPartial = true { didSet { savePrefs() } }
    var eraserWidths: [CGFloat] = [8, 20, 40] { didSet { savePrefs() } }

    /// Plage du curseur d'épaisseur pour chaque outil.
    var penWidthRange: ClosedRange<CGFloat> {
        // Même plage pour tous les stylos : de 0,1 pt à très épais (le moteur maison n'a pas les limites de PencilKit).
        Self.gpenRange(penStyle)
    }
    static let highlighterWidthRange: ClosedRange<CGFloat> = 1...80
    static let eraserWidthRange: ClosedRange<CGFloat> = 4...80
    var eraserWidthIndex = 1 { didSet { savePrefs() } }
    var shapeSnap = true { didSet { savePrefs() } }
    var dashed = false
    var fingerDrawing: Bool {
        didSet {
            UserDefaults.standard.set(fingerDrawing, forKey: "fingerDrawing")
            if tool == .hand && !showHandTool { tool = .pen }
        }
    }
    /// Un Apple Pencil a déjà été utilisé sur cet appareil.
    var pencilSeen = UserDefaults.standard.bool(forKey: "pencilSeen") {
        didSet {
            UserDefaults.standard.set(pencilSeen, forKey: "pencilSeen")
            if tool == .hand && !showHandTool { tool = .pen }
        }
    }
    /// ✋ Naviguer n'a de sens que si le doigt écrit et qu'aucun stylet n'est utilisé.
    var showHandTool: Bool { fingerDrawing && !pencilSeen }

    // Historique
    private struct Snapshot {
        var inks: [UUID: PKDrawing]
        var rich: [UUID: NSAttributedString] = [:]
        var boxes: [UUID: [TextBox]]
        var images: [UUID: [PageImage]]
        var photos: [UUID: [SlidePhoto]]
        var tables: [UUID: [PageTable]] = [:]
        var margins: [UUID: CGFloat] = [:]
    }
    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    @ObservationIgnored private var current = Snapshot(inks: [:], rich: [:], boxes: [:], images: [:], photos: [:])
    private(set) var historyVersion = 0
    var canUndo: Bool { _ = historyVersion; return !undoStack.isEmpty || typingPending }
    /// Frappe au clavier pas encore entrée dans l'historique (annulable quand même).
    private(set) var typingPending = false
    var canRedo: Bool { _ = historyVersion; return !redoStack.isEmpty }

    // Caches
    @ObservationIgnored private var images: [String: UIImage] = [:]
    @ObservationIgnored private var thumbnails: [UUID: (key: String, image: UIImage)] = [:]
    private var thumbnailRevisions = PageThumbnailRevisions()

    /// Les opérations qui touchent plusieurs pages gardent une invalidation
    /// conservatrice. Le trait courant, lui, ne relance que sa propre miniature.
    private func invalidateThumbnails() {
        inkVersion += 1
        thumbnailRevisions.invalidateAll()
    }
    @ObservationIgnored private var saveBatch = SaveBatch()
    @ObservationIgnored var inkGestureActive: (() -> Bool)?
    @ObservationIgnored private var scrollToken = 0

    init(docID: UUID, store: LibraryStore) {
        self.docID = docID
        self.store = store
        let d = UserDefaults.standard
        fingerDrawing = d.object(forKey: "fingerDrawing") as? Bool ?? (UIDevice.current.userInterfaceIdiom == .phone || Platform.isMac)   // Mac : la souris écrit
        loadPrefs()
        // Sur iPhone, le doigt écrit : on ouvre le carnet en mode « Naviguer » pour pouvoir défiler sans gribouiller.
        if UIDevice.current.userInterfaceIdiom == .phone && showHandTool { tool = .hand }
        if tool == .hand && !showHandTool { tool = .pen }
        store.repairKeyboardPages(docID)
        typingStyle = notebookTypingStyle
        reload(keepInk: false)
    }

    var document: ScanDocument? { store.document(docID) }
    func slide(_ id: UUID) -> Slide? {
        guard let slides = document?.slides else { return nil }
        if let i = pageIDIndex[id], slides.indices.contains(i), slides[i].id == id { return slides[i] }
        // Un ajout ou un déplacement dans le store peut précéder reload().
        return slides.first { $0.id == id }
    }

    func indexOfPage(_ id: UUID) -> Int? {
        _ = pageIDs // l'ordre reste une dépendance observée des vues
        return pageIDIndex[id]
    }
    /// Fichier PDF d'une page importée d'un PDF (une page), ouvert une fois (cache).
    /// Couverture en PDF vectoriel (dessinée en tuiles nettes, comme une page PDF importée).
    func coverDocument(_ id: UUID) -> CGPDFDocument? {
        guard let doc = document, let s = slide(id), s.isCover else { return nil }
        var info = CoverInfo(title: doc.title, colorHex: doc.coverHex ?? "#5856D6", date: doc.createdAt)
        info.font = doc.coverFont
        info.style = doc.coverStyle
        info.label = doc.coverLabel
        return CoverPDF.document(for: info, tone: PaperSpec.of(s, in: doc).tone)
    }

    func pdfDocument(_ id: UUID) -> CGPDFDocument? {
        guard let doc = document, let s = slide(id), s.isPDF else { return nil }
        return PDFPageCache.document(store.paths.pdfPage(doc.id, s.id))
    }
    var currentPageID: UUID? { pageIDs.indices.contains(currentPage) ? pageIDs[currentPage] : nil }

    // MARK: Contenu des pages

    func content(for id: UUID) -> PageContent {
        guard let doc = document, let slide = slide(id) else {
            return PageContent(cropped: nil, text: "", blocks: [], blockImages: [:])
        }
        var live = slide
        live.keyboardMargin = explicitPageMargin(id)
        live.images = pageImages[id] ?? slide.images          // positions en cours d'édition
        live.photos = pagePhotos[id] ?? slide.photos
        let versions = live.photos.reduce(slide.version) { $0 &+ $1.version }
        let load: (URL) -> UIImage? = { url in
            self.image(url, key: "\(id.uuidString)|\(url.lastPathComponent)|\(versions)")
        }
        var c = store.paths.content(live, in: doc, load: load)
        if slide.isKeyboard { c.richText = richText(id) }      // texte en cours d'édition (pas encore enregistré)
        if let t = tableDrafts[id] { c.tables = t }
        c.pendingOCR = pendingOCR
        c.pendingNotes = pendingNotes
        c.lectureHints = c.lecture != nil
        return c
    }

    /// UIImage(contentsOfFile:) ne décode qu'à l'affichage : mesurer la page ne coûte presque rien.
    private func image(_ url: URL, key: String) -> UIImage? {
        if let img = images[key] { return img }
        let img = UIImage(contentsOfFile: url.path)
        images[key] = img
        return img
    }

    /// Libère les images des pages qui ne sont plus visibles.
    func releaseImages(for id: UUID) {
        images = images.filter { !$0.key.hasPrefix(id.uuidString) }
    }

    /// Hauteur d'une page : FIXE (format de la page). Ce sont les objets qui s'adaptent à la page
    /// (`fitIntoPage`, `keepSelectionInPage`). Pour ne jamais rien cacher, une page reste plus longue seulement si
    /// elle l'était déjà : ancienne page « diapo » (texte en colonne), objet ou encre posés plus bas par une ancienne version.
    private func measure(_ id: UUID) -> CGFloat {
        guard let s = slide(id) else { return PageMetrics.minHeight }
        let pageH = s.pageMinHeight
        var h = pageH
        let legacy = s.hasPhoto || !s.blocks.isEmpty || (!s.isPDF && !s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if legacy {
            let c = content(for: id)
            let host = UIHostingController(rootView: PageContentView(content: c))
            let size = host.sizeThatFits(in: CGSize(width: c.width, height: .greatestFiniteMagnitude))
            releaseImages(for: id)
            h = max(h, ceil(size.height))
        }
        var bottom: CGFloat = 0
        for p in pagePhotos[id] ?? [] { bottom = max(bottom, p.frame.rotatedBounds(p.rotation).maxY) }
        for i in pageImages[id] ?? [] { bottom = max(bottom, i.frame.rotatedBounds(i.rotation).maxY) }
        for t in tables(id) { bottom = max(bottom, t.frame.rotatedBounds(t.rotation).maxY) }
        for b in textBoxes[id] ?? [] { bottom = max(bottom, Self.frame(of: b, pageHeight: pageH).rotatedBounds(b.rotation).maxY) }
        if bottom > h + 1 { h = ceil(bottom + PageMetrics.margin) }
        if let ink = inks[id], !ink.strokes.isEmpty {
            let inkBottom = ink.bounds.maxY
            if inkBottom > h + 1 { h = ceil(inkBottom + 8) }
        }
        return h
    }

    /// Page de taille fixe : les objets indiqués (tous si `only` est nil) sont gardés dans la page.
    /// Un objet qui dépasse revient dans la page ; plus grand que la page, il est réduit. Rien n'est supprimé.
    @discardableResult
    func fitIntoPage(_ page: UUID, only: Set<UUID>? = nil) -> Bool {
        guard let s = slide(page) else { return false }
        // Hauteur de la page (une page déjà plus longue, d'une ancienne version, garde sa longueur).
        let W = s.pageWidth, H = max(s.pageMinHeight, displaySize(of: page).height), m = PageMetrics.margin / 2
        var changed = false
        func wanted(_ id: UUID) -> Bool { only?.contains(id) ?? true }
        func shift(_ f: CGRect) -> CGPoint {
            var d = CGPoint.zero
            if f.maxX > W - m { d.x = (W - m) - f.maxX }
            if f.minX + d.x < m { d.x = m - f.minX }
            if f.maxY > H - m { d.y = (H - m) - f.maxY }
            if f.minY + d.y < m { d.y = m - f.minY }
            return d
        }
        if var list = pagePhotos[page] {
            for i in list.indices where wanted(list[i].id) {
                var p = list[i]
                for _ in 0..<4 {                    // le texte sous la photo dépend de sa largeur : quelques passes
                    let f = p.frame.rotatedBounds(p.rotation)
                    let k = min(1, (W - 2 * m) / max(f.width, 1), (H - 2 * m) / max(f.height, 1))
                    guard k < 0.995, p.width > 60 else { break }
                    p.width = max(60, (p.width * k).rounded(.down))
                }
                let d = shift(p.frame.rotatedBounds(p.rotation))
                p.origin = CGPoint(x: p.origin.x + d.x, y: p.origin.y + d.y)
                if p != list[i] { list[i] = p; changed = true }
            }
            pagePhotos[page] = list
        }
        if var list = pageImages[page] {
            for i in list.indices where wanted(list[i].id) {
                var img = list[i]
                let f0 = img.frame.rotatedBounds(img.rotation)
                let k = min(1, (W - 2 * m) / max(f0.width, 1), (H - 2 * m) / max(f0.height, 1))
                if k < 0.995 { img.width = max(20, img.width * k) }
                let d = shift(img.frame.rotatedBounds(img.rotation))
                img.center = CGPoint(x: img.center.x + d.x, y: img.center.y + d.y)
                if img != list[i] { list[i] = img; changed = true }
            }
            pageImages[page] = list
        }
        if var list = textBoxes[page] {
            for i in list.indices where wanted(list[i].id) {
                var b = list[i]
                guard b.lectureNoteLayout == nil else { continue } // ancrée à son emplacement de cours
                b.width = min(b.width, W - 2 * m - 12)
                if let bh = b.boxHeight { b.boxHeight = min(bh, H - 2 * m) }
                // Mesurer à taille souhaitée avant l'ajustement près du bord inférieur.
                let f = Self.unfittedBoxFrame(b).rotatedBounds(b.rotation)
                let d = PageContainment.translation(for: f, in: CGSize(width: W, height: H), inset: m)
                b.center = CGPoint(x: b.center.x + d.x, y: b.center.y + d.y)
                if b != list[i] { list[i] = b; changed = true }
            }
            textBoxes[page] = list
        }
        let tbs = tables(page)
        if tbs.contains(where: { wanted($0.id) }) {
            let fitted = tbs.map { t -> PageTable in
                guard wanted(t.id) else { return t }
                var c = t
                let k = min(1, (W - 2 * m) / max(t.width, 1))
                if k < 0.995 { c.columnWidths = t.columnWidths.map { max(24, $0 * k) } }
                let d = shift(c.frame.rotatedBounds(c.rotation))
                c.origin = CGPoint(x: c.origin.x + d.x, y: c.origin.y + d.y)
                return c
            }
            if fitted != tbs { setTables(fitted, on: page); changed = true }
        }
        return changed
    }

    // MARK: Mise en page & synchronisation

    /// Recharge les pages depuis le stockage (après ajout, suppression, réorganisation, édition du texte…).
    /// L'encre en cours est d'abord redécoupée par page pour suivre ses pages.
    func reload(keepInk: Bool = true, resetUndo: Bool = true) {
        if !keepInk {
            richCache = richCache.filter { richDirty.contains($0.key) }   // version de l'autre appareil
            savedInkPrint = [:]                                             // tout revérifier au prochain enregistrement
        }
        let slides = document?.slides ?? []
        let oldIDs = Set(pageIDs)
        pageIDs = slides.map(\.id)
        pageIDIndex = PageIDIndex(pageIDs)
        let activeIDs = Set(pageIDs)

        finalizeSelection(commitHistory: false)
        for s in slides where !oldIDs.contains(s.id) || !keepInk {
            textBoxes[s.id] = s.textBoxes
            pageImages[s.id] = s.images
            pagePhotos[s.id] = s.photos
        }
        textBoxes = textBoxes.filter { activeIDs.contains($0.key) }
        pageImages = pageImages.filter { activeIDs.contains($0.key) }
        pagePhotos = pagePhotos.filter { activeIDs.contains($0.key) }

        heights = pageIDs.map(measure)
        computeOrigins()

        var fresh: [UUID: PKDrawing] = [:]
        for id in pageIDs {
            fresh[id] = (keepInk && oldIDs.contains(id)) ? (inks[id] ?? PKDrawing()) : store.loadInk(docID, id)
        }
        inks = fresh
        drawingRevision += 1
        invalidateThumbnails()
        layoutRevision += 1
        if resetUndo { resetHistory() }
        if currentPage >= pageIDs.count { currentPage = max(pageIDs.count - 1, 0) }
    }

    /// Place les pages : à la suite vers le bas (centrées), ou côte à côte (défilement horizontal).
    private func computeOrigins() {
        layoutHorizontal = document?.horizontal ?? false
        widths = pageIDs.map { slide($0)?.pageWidth ?? PageMetrics.width }
        let maxW = widths.max() ?? PageMetrics.width
        var p: CGFloat = 0
        if layoutHorizontal {
            origins = widths.map { w in defer { p += w + Self.gap }; return CGPoint(x: p, y: 0) }
            totalSize = CGSize(width: max(p - Self.gap, PageMetrics.width), height: max(heights.max() ?? 0, PageMetrics.minHeight))
        } else {
            origins = zip(widths, heights).map { w, h in defer { p += h + Self.gap }; return CGPoint(x: (maxW - w) / 2, y: p) }
            totalSize = CGSize(width: maxW, height: max(p - Self.gap, PageMetrics.minHeight))
        }
        pageLayoutIndex = PageLayoutIndex(origins: origins,
                                          lengths: layoutHorizontal ? widths : heights,
                                          horizontal: layoutHorizontal)
    }

    /// Taille affichée d'une page (largeur, hauteur).
    func displaySize(of id: UUID) -> CGSize {
        let w = slide(id)?.pageWidth ?? PageMetrics.width
        if let i = indexOfPage(id), heights.indices.contains(i) { return CGSize(width: w, height: heights[i]) }
        return CGSize(width: w, height: slide(id)?.pageMinHeight ?? PageMetrics.minHeight)
    }

    /// Doigt posé sur un objet sélectionné (le déplacer, le redimensionner) : le carnet ne défile pas pendant ce temps.
    @ObservationIgnored private(set) var objectDragging = false
    @ObservationIgnored var onObjectDrag: ((Bool) -> Void)?
    func setObjectDrag(_ on: Bool) {
        guard objectDragging != on else { return }
        objectDragging = on
        onObjectDrag?(on)
    }

    func pageFrame(_ i: Int) -> CGRect? {
        guard origins.indices.contains(i), widths.indices.contains(i), heights.indices.contains(i) else { return nil }
        return CGRect(origin: origins[i], size: CGSize(width: widths[i], height: heights[i]))
    }

    func pageIndex(at pt: CGPoint) -> Int {
        pageLayoutIndex.page(at: layoutHorizontal ? pt.x : pt.y, gap: Self.gap)
    }

    /// Seules les pages dans la fenêtre et les pages de saisie épinglées
    /// doivent être visitées par le coordinateur lors d'un défilement.
    func visiblePageIndices(in rect: CGRect) -> [Int] {
        let range = pageLayoutIndex.candidates(minimum: layoutHorizontal ? rect.minX : rect.minY,
                                               maximum: layoutHorizontal ? rect.maxX : rect.maxY)
        var indices = Set(range)
        if tool == .text {
            if let id = activeRichPage, let i = pageIDIndex[id] { indices.insert(i) }
            if let id = richFocus?.page, let i = pageIDIndex[id] { indices.insert(i) }
        }
        return indices.sorted()
    }

    func updateCurrentPage(center: CGPoint) {
        let i = pageIndex(at: center)
        if i != currentPage { currentPage = i }
    }

    func scrollTo(_ index: Int) {
        guard pageIDs.indices.contains(index) else { return }
        scrollToken += 1
        scrollRequest = (index, scrollToken)
        currentPage = index
    }

    /// Encre de chaque page, sélection en cours comprise (coordonnées de page).
    func splitDrawing() -> [UUID: PKDrawing] {
        guard let sel = selection, !sel.strokes.isEmpty else { return inks }
        var r = inks
        r[sel.pageID, default: PKDrawing()].strokes.append(contentsOf: sel.strokes)
        return r
    }

    // MARK: Encre

    /// Un trait a été ajouté ou effacé sur la toile d'une page.
    func drawingChanged(_ d: PKDrawing, page: UUID) {
        inks[page] = d
        inkVersion += 1
        thumbnailRevisions.invalidate(page)
        commit()
    }

    /// Largeur à donner à PencilKit pour que le trait natif ait l'épaisseur choisie (la même qu'avec le moteur maison
    /// et que les pastilles d'épaisseur) : PencilKit dessine chaque encre un peu plus large ou plus fine que demandé.
    func nativeWidth(_ w: CGFloat, _ type: PKInk.InkType) -> CGFloat { w / InkCalibration.ratio(type) }

    var pkTool: PKTool {
        switch tool {
        case .pen:
            let type = penStyle.inkType
            let w = min(max(nativeWidth(activePenWidths[penWidthIndex], type), type.validWidthRange.lowerBound), type.validWidthRange.upperBound)
            return PKInkingTool(type, color: UIColor(Color(hex: penColors[penColorIndex])), width: w)
        case .highlighter, .eraser, .lasso, .text, .hand:
            // Les gestes du surligneur et de la gomme sont traités par le coordinateur.
            return PKLassoTool()
        }
    }

    /// Encre du moteur maison : bille (trait régulier), plume (pression et inclinaison),
    /// surligneur à pointe ronde et transparente (comme GoodNotes).
    var engineInk: (type: PKInk.InkType, color: UIColor, width: CGFloat)? {
        switch tool {
        case .pen:
            // Rendu final : encre « stylo » de PencilKit, avec l'épaisseur de chaque point calculée par le moteur
            // (bille régulière, plume selon l'angle, pinceau selon l'appui).
            return (usesGPenT && penStyle == .ballpoint ? .monoline : .pen, UIColor(Color(hex: penColors[penColorIndex])), activePenWidths[penWidthIndex])
        case .highlighter:
            // Surligneur affiché en mode « produit » : couleur bien vive sur le papier, l'encre dessous reste foncée
            // (juste teintée) et parfaitement lisible.
            let color = UIColor(Color(hex: highlighterColors[highlighterColorIndex])).withAlphaComponent(CGFloat(highlighterOpacity))
            return (.monoline, color, highlighterWidths[highlighterWidthIndex])
        default:
            return nil
        }
    }

    /// Double-tap sur l'Apple Pencil.
    func toggleEraser() { tool = (tool == .eraser) ? previousTool : .eraser }
    func switchToPrevious() { let p = previousTool; tool = p }

    // MARK: Zones de texte

    func boxesBinding(_ page: UUID) -> Binding<[TextBox]> {
        Binding(get: { self.textBoxes[page] ?? [] },
                set: { boxes in
                    let previous = self.textBoxes[page] ?? []
                    self.textBoxes[page] = boxes
                    if let id = self.selectedBoxID, let before = previous.first(where: { $0.id == id }),
                       let after = boxes.first(where: { $0.id == id }) {
                        let font = before.fontFamily != after.fontFamily ? after.fontFamily : nil
                        let size = before.fontSize != after.fontSize ? after.fontSize : nil
                        if font != nil || size != nil { self.setNotebookTypography(font: font, size: size) }
                    }
                    self.scheduleSave()
                })
    }

    func addBox(on page: UUID, at point: CGPoint) {
        let color = penColors[penColorIndex]
        let pageWidth = slide(page)?.pageWidth ?? PageMetrics.width
        var box = TextBox(center: CGPoint(x: min(max(point.x, 80), pageWidth - 80), y: point.y), colorHex: color)
        box.autoFit = true                       // page de taille fixe : la police s'ajuste si le texte arrive en bas
        box.fontFamily = notebookTypingStyle.font
        box.fontSize = notebookTypingStyle.size
        // En portrait, une zone clavier par emplacement, indépendante de la photo qui le remplit.
        if let lt = slide(page)?.lecture, !lt.landscape,
           let index = lt.noteRegions.firstIndex(where: { $0.contains(point) }) {
            if let existing = textBoxes[page]?.first(where: { $0.lectureNoteLayout?.index == index }) {
                selectedBoxID = existing.id
                focusBoxID = existing.id
                return
            }
            let layout = LectureNoteLayout(index: index, region: lt.noteRegions[index])
            box.lectureNoteLayout = layout
            box.autoFit = nil
            box.width = layout.innerSize.width
            box.center = CGPoint(x: layout.bounds.midX, y: layout.bounds.midY)
            // Réutiliser une unique zone libre ancienne entièrement contenue dans le bloc,
            // sans fusionner les textes ou supprimer les anciens objets.
            let candidates = (textBoxes[page] ?? []).filter { old in
                guard old.lectureNoteLayout == nil, old.ai != true, old.linkURL == nil,
                      abs(old.rotation ?? 0) < 0.0001 else { return false }
                let rect = Self.frame(of: old, pageHeight: slide(page)?.pageMinHeight ?? PageMetrics.minHeight)
                return layout.bounds.contains(rect) && [CGPoint(x: rect.minX, y: rect.minY),
                    CGPoint(x: rect.midX, y: rect.midY),
                    CGPoint(x: rect.maxX - 0.01, y: rect.maxY - 0.01)].allSatisfy(layout.contains)
            }
            if candidates.count == 1, var existing = candidates.first,
               let i = textBoxes[page]?.firstIndex(where: { $0.id == existing.id }) {
                existing.lectureNoteLayout = layout
                existing.center = box.center
                existing.width = box.width
                existing.autoFit = nil
                existing.boxHeight = nil
                textBoxes[page]?[i] = existing
                selectedBoxID = existing.id
                focusBoxID = existing.id
                commit()
                return
            }
        // Paysage historique : les zones de texte gardent leur fonctionnement.
        } else if let lt = slide(page)?.lecture {
            let f = lt.frames
            if let zone = (f.notes + (f.extra.map { [$0] } ?? [])).first(where: { $0.contains(point) }) {
                box.width = max(60, zone.width - 24)
                box.center = CGPoint(x: zone.midX, y: max(point.y, zone.minY + 20))
            }
        }
        textBoxes[page, default: []].append(box)
        fitIntoPage(page, only: [box.id])
        selectedBoxID = box.id
        focusBoxID = box.id
        commit()
    }

    func finishBox(_ id: UUID, on page: UUID) {
        guard let box = textBoxes[page]?.first(where: { $0.id == id }) else { return }   // déjà terminée
        if box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, box.lectureNoteLayout == nil {
            textBoxes[page]?.removeAll { $0.id == id }
        } else {
            fitIntoPage(page, only: [id])
        }
        if selectedBoxID == id { selectedBoxID = nil }
        commit()
    }

    func deleteBox(_ id: UUID, on page: UUID) {
        textBoxes[page]?.removeAll { $0.id == id }
        if selectedBoxID == id { selectedBoxID = nil }
        commit()
    }

    func deselectBox() {
        guard let id = selectedBoxID else { return }
        if let page = textBoxes.first(where: { $0.value.contains { $0.id == id } })?.key { finishBox(id, on: page) }
        selectedBoxID = nil
    }

    /// Accès à la zone sélectionnée (barre de style).
    var selectedBoxBinding: Binding<TextBox>? {
        guard let id = selectedBoxID,
              let page = textBoxes.first(where: { $0.value.contains { $0.id == id } })?.key else { return nil }
        return Binding(get: { self.textBoxes[page]?.first { $0.id == id } ?? TextBox(center: .zero) },
                       set: { new in
                           if let i = self.textBoxes[page]?.firstIndex(where: { $0.id == id }) {
                               self.textBoxes[page]?[i] = new
                               self.scheduleSave()
                           }
                       })
    }

    func deleteSelectedBox() {
        guard let id = selectedBoxID,
              let page = textBoxes.first(where: { $0.value.contains { $0.id == id } })?.key else { return }
        deleteBox(id, on: page)
    }

    // MARK: Diapo touchée au doigt, texte reconnu modifié sur place

    struct CaptionEdit: Equatable { var photo: UUID; var page: UUID; var point: CGPoint }
    /// Texte reconnu en cours de modification, directement sur la page (pas de fenêtre).
    var captionEdit: CaptionEdit?

    /// Doigt sur une diapo : son texte → modification sur place ; son image → sélection et mini-barre d'options.
    func hasPhotoOrImage(at p: CGPoint, on page: UUID) -> Bool {
        (pagePhotos[page] ?? []).contains { $0.frame.contains(p) }
            || (pageImages[page] ?? []).contains { $0.frame.contains(p) }
    }

    func hasObject(at p: CGPoint, on page: UUID, includeLectureNotes: Bool = true) -> Bool {
        hasPhotoOrImage(at: p, on: page)
            || tables(page).contains { $0.frame.contains(p) }
            || (textBoxes[page] ?? []).contains {
                if let layout = $0.lectureNoteLayout { return includeLectureNotes && layout.contains(p) }
                return Self.frame(of: $0, pageHeight: slide(page)?.pageMinHeight ?? PageMetrics.minHeight).contains(p)
            }
    }

    func touchPhoto(at p: CGPoint, on page: UUID) {
        if (pageImages[page] ?? []).contains(where: { $0.plane == 2 && $0.frame.rotatedBounds($0.rotation).contains(p) }) {
            selectElement(at: p, on: page)
            return
        }
        if let id = photoTextHit(at: p, on: page) {
            beginCaptionEdit(id, page: page, at: p)
            return
        }
        let onPhoto = (pagePhotos[page] ?? []).contains(where: { $0.frame.contains(p) })
        let onImage = (pageImages[page] ?? []).contains(where: { $0.frame.contains(p) })
        let onTable = tables(page).contains(where: { $0.frame.contains(p) })
        // Zone de texte (de l'IA, texte d'une diapo, ou écrite au clavier) : touchée, elle se sélectionne aussi
        // (déplacer, élargir, allonger, pivoter).
        let pageH = slide(page)?.pageMinHeight ?? PageMetrics.minHeight
        let onBox = (textBoxes[page] ?? []).contains { ($0.lectureNoteLayout?.contains(p) ?? Self.frame(of: $0, pageHeight: pageH).contains(p)) }
        guard onPhoto || onImage || onTable || onBox else { return }
        selectElement(at: p, on: page)            // mode objet : l'outil ne change pas
    }

    /// Fin de sélection voulue par l'utilisateur (toucher ailleurs, ✓) : on revient à l'outil d'avant.
    func dismissSelection() {
        finalizeSelection()
    }

    func beginCaptionEdit(_ id: UUID, page: UUID, at p: CGPoint) {
        finalizeSelection()
        captionEdit = CaptionEdit(photo: id, page: page, point: p)
    }

    /// Texte affiché sous la photo (sans la partie « schéma » masquée).
    func captionText(_ id: UUID) -> String { photo(id)?.displayedText ?? "" }

    func setCaption(_ id: UUID, _ new: String) {
        updatePhoto(id) { p in
            let parts = p.text.components(separatedBy: TextRecognizer.diagramMarker)
            if p.schemaHandled, parts.count > 1 {
                // Rien n'est perdu : la partie « Texte du schéma » masquée est conservée telle quelle.
                p.text = new + "\n\n" + TextRecognizer.diagramMarker + parts.dropFirst().joined(separator: TextRecognizer.diagramMarker)
            } else {
                p.text = new
            }
        }
    }

    func endCaptionEdit() {
        guard let edit = captionEdit else { return }
        captionEdit = nil
        fitIntoPage(edit.page, only: [edit.photo])   // texte allongé : la photo reste dans la page
        commit()
        relayout()
    }

    // MARK: Tableaux

    /// Tableaux en cours de modification (enregistrés peu après la dernière frappe).
    @ObservationIgnored private var tableSaveTask: Task<Void, Never>?
    private(set) var tableDrafts: [UUID: [PageTable]] = [:]
    struct CellRef: Hashable { var table: UUID; var row: Int; var column: Int }
    var focusTableCell: CellRef?

    func tables(_ page: UUID) -> [PageTable] { tableDrafts[page] ?? slide(page)?.tables ?? [] }

    func setTables(_ list: [PageTable], on page: UUID) {
        tableDrafts[page] = list
        tableSaveTask?.cancel()
        tableSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            self?.flushTables()
        }
    }

    func flushTables() {
        tableSaveTask?.cancel()
        // Un tableau soulevé appartient encore à sa page avant le dépôt.
        guard directDragPreview == nil || selection?.tables.isEmpty != false else { return }
        let drafts = tableDrafts
        for (page, list) in drafts { store.setTables(list, page: page, in: docID) }
        tableDrafts = [:]
        relayout()
    }

    /// Nouveau tableau sur la page affichée, sous ce qui s'y trouve déjà.
    func insertTable(rows: Int, columns: Int, header: Bool = true, headerHex: String? = nil) {
        guard let page = currentPageID else { return }
        let m = PageMetrics.margin
        let width = (slide(page)?.pageWidth ?? PageMetrics.width) - 2 * m
        var bottom = m
        bottom = max(bottom, (pagePhotos[page] ?? []).map(\.frame.maxY).max().map { $0 + 16 } ?? m)
        bottom = max(bottom, (pageImages[page] ?? []).map(\.frame.maxY).max().map { $0 + 16 } ?? m)
        bottom = max(bottom, tables(page).map(\.frame.maxY).max().map { $0 + 16 } ?? m)
        var table = PageTable.make(rows: rows, columns: columns, at: CGPoint(x: m, y: bottom), width: width)
        table.headerRow = header
        table.headerHex = headerHex
        setTables(tables(page) + [table], on: page)
        fitIntoPage(page, only: [table.id])      // page pleine : remonté dans la page
        flushTables()
        commit()
        // Ne pas changer l’outil ni ouvrir le clavier à la création.
        toast = "Tableau ajouté · outil Texte pour écrire dans une case"
    }

    /// Poignée de maintien-déplacement en mode Texte : pas de mutation avant le dépôt.
    func moveTable(_ id: UUID, on page: UUID, by delta: CGSize) {
        guard delta.width.isFinite, delta.height.isFinite,
              hypot(delta.width, delta.height) > 3,
              tables(page).contains(where: { $0.id == id }) else { return }
        updateTable(id, on: page) {
            $0.origin.x += delta.width
            $0.origin.y += delta.height
        }
        fitIntoPage(page, only: [id])
        flushTables()
        commit()
    }

    func updateTable(_ id: UUID, on page: UUID, _ change: (inout PageTable) -> Void) {
        var list = tables(page)
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        setTables(list, on: page)
    }

    func deleteTable(_ id: UUID, on page: UUID) {
        setTables(tables(page).filter { $0.id != id }, on: page)
        flushTables()
    }

    // MARK: Pages (volet)

    /// Nouvelle page avant `id` : elle ressemble à la page d'avant (sinon à `id` en tête de carnet).
    func addPage(before id: UUID) {
        saveNow()
        let ref = indexOfPage(id).flatMap { $0 > 0 ? pageIDs[$0 - 1] : nil } ?? id
        guard let new = store.addPage(to: docID, like: ref, before: id) else { return }
        didAddPage(new)
    }

    /// Nouvelle page après `id`, comme elle (papier, teinte, orientation, cadres du mode cours).
    func addPage(after id: UUID) {
        saveNow()
        guard let new = store.addPage(to: docID, like: id, after: id) else { return }
        didAddPage(new)
    }

    /// « Comme cette page » : une page identique à celle affichée, juste après.
    func addPageLikeCurrent() {
        guard let id = currentPageID else { addPageAtEnd(); return }
        addPage(after: id)
    }

    /// Mode cours actif : une page à cadres (modèle du carnet) juste après la page affichée.
    func addLecturePageHere() {
        guard let template = lectureTemplate else { return }
        saveNow()
        guard let new = store.addLecturePage(to: docID, after: currentPageID ?? pageIDs.last, template: template,
                                             paper: lecturePaper) else { return }
        didAddPage(new)
    }

    /// Le mode est actif indépendamment des anciennes pages à cadres.
    var hasLectureMode: Bool { lectureTemplate != nil }

    private func didAddPage(_ id: UUID) {
        reload()
        if let i = indexOfPage(id) { scrollTo(i) }
        if slide(id)?.isKeyboard == true { startTyping(on: id) }
    }

    func setBookmark(_ on: Bool, page id: UUID) {
        saveNow()
        store.setBookmark(on, page: id, in: docID)
    }

    /// Page copiée (pour la coller ensuite, dans ce carnet ou un autre).
    static var pageClipboard: (doc: UUID, page: UUID)?

    func copyPage(_ id: UUID) {
        saveNow()
        Self.pageClipboard = (docID, id)
        toast = "Page copiée"
    }

    func pastePage(after id: UUID) {
        guard let clip = Self.pageClipboard else { return }
        saveNow()
        guard let new = store.copyPage(clip.page, from: clip.doc, to: docID, after: id) else { return }
        reload()
        if let i = indexOfPage(new) { scrollTo(i) }
        toast = "Page collée"
    }

    /// Déplace des pages vers un autre carnet (copiées là-bas, puis retirées d'ici).
    func movePages(_ ids: [UUID], toDocument other: UUID) {
        saveNow()
        var moved: [UUID] = []
        for id in ids where store.copyPage(id, from: docID, to: other) != nil { moved.append(id) }
        if !moved.isEmpty { store.deleteSlides(moved, in: docID) }
        reload()
        toast = moved.count == ids.count ? "Page\(moved.count > 1 ? "s" : "") déplacée\(moved.count > 1 ? "s" : "")" : "Certaines pages n'ont pas pu être déplacées"
    }

    /// Efface tout le contenu d'une page (le papier reste).
    func clearPage(_ id: UUID) {
        saveNow()
        inks[id] = PKDrawing()
        textBoxes[id] = []
        pageImages[id] = []
        pagePhotos[id] = []
        tableDrafts[id] = nil
        richCache[id] = NSAttributedString()
        richDirty.remove(id)
        drawingRevision += 1
        commit()
        saveNow()
        store.clearPage(id, in: docID)
        reload()
    }

    // MARK: Couleurs rapides et palettes

    /// Palette d'origine des couleurs rapides (intégrée ou personnelle).
    var penPaletteID: UUID? { didSet { savePrefs() } }
    var highlighterPaletteID: UUID? { didSet { savePrefs() } }

    /// Remplace toutes les couleurs rapides par celles d'une palette.
    func applyPalette(_ p: UserPalette, highlighter: Bool) {
        guard !p.colors.isEmpty else { return }
        if highlighter {
            highlighterColors = p.colors; highlighterColorIndex = 0; highlighterPaletteID = p.id
        } else {
            penColors = p.colors; penColorIndex = 0; penPaletteID = p.id
        }
    }

    /// Modifie les couleurs rapides. Une palette intégrée n'est jamais modifiée : une palette personnelle est créée
    /// (copie) ; une palette personnelle est modifiée directement.
    func editQuickColors(highlighter: Bool, _ change: (inout [String]) -> Void) {
        var colors = highlighter ? highlighterColors : penColors
        change(&colors)
        guard !colors.isEmpty else { return }
        let palettes = PaletteStore.shared
        let currentID = highlighter ? highlighterPaletteID : penPaletteID
        if let id = currentID, palettes.custom.contains(where: { $0.id == id }) {
            palettes.setColors(colors, for: id)
        } else {
            let n = palettes.custom.count + 1
            let p = palettes.create(named: "Ma palette \(n)", colors: colors)
            if highlighter { highlighterPaletteID = p.id } else { penPaletteID = p.id }
        }
        if highlighter {
            highlighterColors = colors
            highlighterColorIndex = min(highlighterColorIndex, colors.count - 1)
        } else {
            penColors = colors
            penColorIndex = min(penColorIndex, colors.count - 1)
        }
    }

    /// Réorganise les couleurs rapides (glisser-déposer) ; la couleur choisie reste choisie.
    func moveQuickColor(from: Int, to: Int, highlighter: Bool) {
        let list = highlighter ? highlighterColors : penColors
        guard from != to, list.indices.contains(from), list.indices.contains(to) else { return }
        let selectedIndex = highlighter ? highlighterColorIndex : penColorIndex
        let selectedHex = list[selectedIndex]
        editQuickColors(highlighter: highlighter) { c in
            let x = c.remove(at: from)
            c.insert(x, at: to)
        }
        let now = highlighter ? highlighterColors : penColors
        let newIndex = selectedIndex == from ? to : (now.firstIndex(of: selectedHex) ?? 0)
        if highlighter { highlighterColorIndex = newIndex } else { penColorIndex = newIndex }
    }

    // MARK: Pages « écriture clavier »

    struct RichFocus: Equatable { var page: UUID; var location: Int; var token: Int }
    @ObservationIgnored private var richCache: [UUID: NSAttributedString] = [:]
    @ObservationIgnored private var richDirty: Set<UUID> = []
    @ObservationIgnored private var richSaveTask: Task<Void, Never>?
    @ObservationIgnored weak var activeTextView: UITextView?
    private(set) var richVersion = 0
    /// Change quand annuler / rétablir remplace le texte clavier (même pendant la frappe).
    private(set) var richReloadToken = 0
    @ObservationIgnored private var richCommitTask: Task<Void, Never>?
    var activeRichPage: UUID?                  // page clavier en cours d'écriture
    var typingStyle = RichText.defaultStyle    // style affiché dans la barre clavier
    @ObservationIgnored var insertionStyle: RichStyle?
    @ObservationIgnored var applyingTypingStyle = false

    var notebookTypingStyle: RichStyle {
        var style = RichText.defaultStyle
        if let font = document?.typingFont { style.font = font }
        if let size = document?.typingSize, size.isFinite { style.size = min(96, max(6, size)) }
        return style
    }

    private func setNotebookTypography(font: String?, size: CGFloat?) {
        store.setNotebookTypography(font: font, size: size, for: docID)
    }
    var richFocus: RichFocus?                  // demande consommée une fois le curseur placé
    @ObservationIgnored private var richFocusSequence = 0
    @ObservationIgnored var flushPendingRichEdit: (() -> Void)?

    private func requestRichFocus(_ page: UUID, location: Int) {
        richFocusSequence += 1
        richFocus = RichFocus(page: page, location: location, token: richFocusSequence)
    }
    var textEditing: Bool { activeRichPage != nil }
    /// Retrait affiché momentanément en transparence pendant le réglage des marges.
    var marginGuide: CGFloat?
    var marginPageID: UUID? { activeRichPage ?? currentPageID }
    private var marginDrafts: [UUID: CGFloat?] = [:]

    private func explicitPageMargin(_ id: UUID) -> CGFloat? {
        if let pending = marginDrafts[id] { return pending }
        return slide(id)?.keyboardMargin
    }

    func pageMargin(_ id: UUID) -> CGFloat { RichText.pageMargin(explicitPageMargin(id)) }
    var selectedPageMargin: CGFloat { marginPageID.map { pageMargin($0) } ?? 0 }

    private var snapshotMargins: [UUID: CGFloat] {
        Dictionary(uniqueKeysWithValues: pageIDs.compactMap { id in
            explicitPageMargin(id).map { (id, $0) }
        })
    }

    func setPageMargin(_ value: CGFloat) {
        guard let id = marginPageID, slide(id)?.isKeyboard == true else { return }
        guard activeTextView?.markedTextRange == nil else { return }
        flushPendingRichEdit?()
        let margin = RichText.pageMargin(value)
        marginGuide = margin
        guard explicitPageMargin(id) != margin else { return }
        marginDrafts.updateValue(margin, forKey: id)
        let tv = activeRichPage == id ? activeTextView : nil
        let sel = tv?.selectedRange ?? NSRange(location: 0, length: 0)
        let kept = richTextChanged(id, tv?.attributedText ?? richText(id), cursor: sel.location, followCursor: false)
        if let tv {
            tv.attributedText = kept
            let start = min(sel.location, kept.length)
            tv.selectedRange = NSRange(location: start, length: min(sel.length, kept.length - start))
            tv.typingAttributes = typingStyle.attributes
        }
        scheduleRichSave()
    }
    /// Échelle d'affichage des pages (les pastilles d'épaisseur montrent la vraie taille du trait).
    var viewZoom: CGFloat = 1

    var currentIsKeyboard: Bool { currentPageID.flatMap(slide)?.isKeyboard ?? false }

    func richText(_ id: UUID) -> NSAttributedString {
        if let r = richCache[id] { return r }
        let r = RichText.decode(slide(id)?.richText)
        richCache[id] = r
        return r
    }

    private func richSize(_ id: UUID) -> CGSize {
        let s = slide(id)
        return RichText.textSize(pageWidth: s?.pageWidth ?? PageMetrics.width, pageHeight: s?.pageMinHeight ?? PageMetrics.minHeight, pageMargin: pageMargin(id))
    }

    private func storeRich(_ id: UUID, _ text: NSAttributedString) {
        richCache[id] = NSAttributedString(attributedString: text)
        richDirty.insert(id)
    }

    private func nextKeyboardPage(after id: UUID) -> UUID? {
        guard let i = indexOfPage(id), pageIDs.indices.contains(i + 1) else { return nil }
        let n = pageIDs[i + 1]
        return slide(n)?.isKeyboard == true ? n : nil
    }

    /// Le texte d'une page clavier a changé : il « coule » de page en page. Le surplus passe à la page suivante
    /// (créée si besoin) ; s'il reste de la place, le texte de la page suivante remonte.
    /// Renvoie le texte qui reste sur cette page.
    @discardableResult
    func richTextChanged(_ id: UUID, _ text: NSAttributedString, cursor: Int, followCursor: Bool = true) -> NSAttributedString {
        var pageID = id
        var current = text
        var cursorPage = id, cursorLoc = cursor
        var result = text
        var created = false
        var step = 0
        while true {
            let next = nextKeyboardPage(after: pageID)
            let combined = NSMutableAttributedString(attributedString: current)
            if let next { combined.append(richText(next)) }
            let (fit, rest) = RichText.split(combined, size: richSize(pageID))
            if step == 0 { result = fit }
            let samePage = step > 0 && richText(pageID).isEqual(to: fit)
            storeRich(pageID, fit)
            if rest.length == 0 {
                // Tout le texte de la page suivante est remonté : elle se vide, et la suite remonte à son tour.
                guard let next else { break }
                storeRich(next, NSAttributedString())
                guard let after = nextKeyboardPage(after: next), richText(after).length > 0 else { break }
                current = NSAttributedString()
                pageID = next
                step += 1
                continue
            }
            var target = next
            if target == nil {
                // Ne pas sauvegarder une redistribution incomplète (le surplus est encore en mémoire).
                target = store.addPage(to: docID, like: pageID, after: pageID)   // même page clavier (teinte, marge)
                if let t = target { richCache[t] = NSAttributedString(); created = true; reload(resetUndo: false) }
            }
            guard let t = target else {
                // Si la création échoue, garder le surplus sur la page source plutôt que le perdre.
                storeRich(pageID, combined)
                if step == 0 { result = combined }
                break
            }
            if cursorPage == pageID && cursorLoc > fit.length { cursorPage = t; cursorLoc -= fit.length }
            if samePage && richText(t).isEqual(to: rest) { break }      // plus rien ne change plus loin
            current = rest
            pageID = t
            step += 1
        }
        richVersion += 1
        scheduleRichSave()
        // Annuler / rétablir pour le clavier : un pas d'historique par pause dans la frappe.
        richCommitTask?.cancel()
        if !typingPending { typingPending = true }
        richCommitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            self?.richCommitTask = nil
            self?.typingPending = false
            self?.commit()
        }
        if followCursor, tool == .text, cursorPage != id, let i = indexOfPage(cursorPage) {
            requestRichFocus(cursorPage, location: max(cursorLoc, 0))
            scrollTo(i)
        }
        if created { invalidateThumbnails() }
        return result
    }

    /// Le texte brut de la zone est immédiatement sauvegardable ; la pagination attend une courte pause.
    func stageRichEdit(_ id: UUID, _ text: NSAttributedString) {
        storeRich(id, text)
        richCommitTask?.cancel()
        richCommitTask = nil
        typingPending = true
        scheduleRichSave()
    }

    private func scheduleRichSave() {
        richSaveTask?.cancel()
        richSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flushRichText()
        }
    }

    func flushRichText() {
        richSaveTask?.cancel()
        var changes: [UUID: Data] = [:]
        for id in richDirty {
            if let t = richCache[id], pageIDs.contains(id) { changes[id] = RichText.encode(t) }
        }
        store.setRichTexts(changes, margins: marginDrafts, in: docID)
        richDirty = []
        marginDrafts = [:]
    }

    /// Mise en forme depuis la barre clavier : sur la sélection, ou pour la suite de la frappe.
    func applyRichStyle(paragraph: Bool = false, persistTypography: Bool = false, _ change: (inout RichStyle) -> Void) {
        flushPendingRichEdit?()
        let previous = typingStyle
        var next = previous
        change(&next)
        // Ne pas laisser un callback UIKit de sélection écraser le style en cours d'application.
        applyingTypingStyle = true
        defer { applyingTypingStyle = false }
        typingStyle = next
        insertionStyle = next
        if persistTypography {
            setNotebookTypography(font: previous.font != next.font ? next.font : nil,
                                  size: previous.size != next.size ? next.size : nil)
        }
        guard let tv = activeTextView, let page = activeRichPage else { return }
        let ns = tv.attributedText.string as NSString
        var range = tv.selectedRange
        if paragraph { range = ns.paragraphRange(for: range) }
        if range.length > 0 {
            let m = NSMutableAttributedString(attributedString: tv.attributedText)
            m.enumerateAttributes(in: range) { attrs, r, _ in
                var s = RichStyle.of(attrs)
                change(&s)
                m.setAttributes(s.attributes, range: r)
            }
            let sel = tv.selectedRange
            tv.attributedText = m
            tv.selectedRange = sel
            let kept = richTextChanged(page, m, cursor: sel.location)
            if kept.length != m.length { tv.attributedText = kept; tv.selectedRange = NSRange(location: min(sel.location, kept.length), length: 0) }
        }
        typingStyle = next
        tv.typingAttributes = next.attributes
    }

    /// Saut de page (ou de section : la nouvelle page commence par un titre). Le curseur passe sur la page suivante.
    func insertPageBreak(section: Bool) {
        flushPendingRichEdit?()
        guard let tv = activeTextView, let page = activeRichPage else { return }
        let m = NSMutableAttributedString(attributedString: tv.attributedText)
        let at = min(tv.selectedRange.location, m.length)
        var next = typingStyle
        if section { ParagraphKind.heading1.apply(&next, notebook: notebookTypingStyle, overrideFont: document?.typingFont != nil, overrideSize: document?.typingSize != nil) }
        let insert = NSMutableAttributedString(string: RichText.pageBreak, attributes: typingStyle.attributes)
        insert.append(NSAttributedString(string: RichText.pageStart, attributes: next.attributes))
        m.replaceCharacters(in: NSRange(location: at, length: tv.selectedRange.length), with: insert)
        if section { typingStyle = next; insertionStyle = next }
        tv.attributedText = m
        let cursor = at + insert.length
        let kept = richTextChanged(page, m, cursor: cursor)
        if kept.length != m.length { tv.attributedText = kept }
    }

    enum TOCKind { case simple, detailed, numbered }

    /// Table des matières des pages clavier du carnet (titres, titres 1 et 2), insérée au curseur.
    func insertTableOfContents(_ kind: TOCKind) {
        flushPendingRichEdit?()
        guard let tv = activeTextView, let page = activeRichPage else { return }
        flushRichText()
        var entries: [(level: Int, text: String, page: Int)] = []
        for (i, id) in pageIDs.enumerated() where slide(id)?.isKeyboard == true {
            let t = richText(id)
            let ns = t.string as NSString
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { sub, r, _, _ in
                guard let sub, r.length > 0 else { return }
                let clean = sub.replacingOccurrences(of: RichText.pageStart, with: "")
                    .replacingOccurrences(of: RichText.pageBreak, with: "").trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty else { return }
                let style = RichStyle.of(t.attributes(at: r.location, effectiveRange: nil))
                let level: Int?
                switch ParagraphKind.detect(style) {
                case .title: level = 0
                case .heading1: level = 1
                case .heading2: level = 2
                default: level = nil
                }
                if let level { entries.append((level, clean, i + 1)) }
            }
        }
        var body = typingStyle
        ParagraphKind.body.apply(&body)
        var head = body
        ParagraphKind.heading1.apply(&head)
        let out = NSMutableAttributedString(string: "Table des matières\n", attributes: head.attributes)
        if entries.isEmpty {
            out.append(NSAttributedString(string: "(Aucun titre : utilise les styles Titre, Titre 1 ou Titre 2.)\n", attributes: body.attributes))
        }
        var n1 = 0, n2 = 0
        for e in entries {
            if kind == .simple && e.level == 2 { continue }
            var line = body
            line.indent = CGFloat(max(e.level - 1, 0)) * 18
            if e.level <= 1 { line.bold = true }
            var label = e.text
            if kind == .numbered {
                if e.level <= 1 { n1 += 1; n2 = 0; label = "\(n1). " + label } else { n2 += 1; label = "\(n1).\(n2) " + label }
            }
            if kind == .detailed || kind == .numbered { label += "  ·····  \(e.page)" }
            out.append(NSAttributedString(string: label + "\n", attributes: line.attributes))
        }
        let m = NSMutableAttributedString(attributedString: tv.attributedText)
        let at = min(tv.selectedRange.location, m.length)
        m.replaceCharacters(in: NSRange(location: at, length: tv.selectedRange.length), with: out)
        tv.attributedText = m
        let kept = richTextChanged(page, m, cursor: at + out.length)
        if kept.length != m.length { tv.attributedText = kept }
    }

    /// Puces : ajoute ou retire « • » au début des paragraphes sélectionnés.
    func toggleBullets() {
        flushPendingRichEdit?()
        guard let tv = activeTextView, let page = activeRichPage else { return }
        let m = NSMutableAttributedString(attributedString: tv.attributedText)
        let ns = m.string as NSString
        let range = ns.paragraphRange(for: tv.selectedRange)
        var starts: [Int] = []
        ns.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, r, _, _ in starts.append(r.location) }
        if starts.isEmpty { starts = [range.location] }
        let allBulleted = starts.allSatisfy { ns.length >= $0 + 2 && ns.substring(with: NSRange(location: $0, length: 2)) == "• " }
        var shift = 0
        for s in starts {
            let at = s + shift
            if allBulleted {
                m.deleteCharacters(in: NSRange(location: at, length: 2)); shift -= 2
            } else if !(m.length >= at + 2 && (m.string as NSString).substring(with: NSRange(location: at, length: 2)) == "• ") {
                var style = at < m.length ? RichStyle.of(m.attributes(at: at, effectiveRange: nil)) : typingStyle
                style.bullet = true
                m.insert(NSAttributedString(string: "• ", attributes: style.attributes), at: at); shift += 2
            }
        }
        let cursor = max(0, min(tv.selectedRange.location + (allBulleted ? -2 : 2), m.length))
        tv.attributedText = m
        tv.selectedRange = NSRange(location: cursor, length: 0)
        let kept = richTextChanged(page, m, cursor: cursor)
        if kept.length != m.length { tv.attributedText = kept }
    }

    /// Nouvelle page clavier : on passe directement en écriture au clavier.
    func startTyping(on page: UUID) {
        tool = .text
        requestRichFocus(page, location: richText(page).length)
    }

    // MARK: Annuler / rétablir

    private func resetHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        for id in pageIDs where slide(id)?.isKeyboard == true { _ = richText(id) }
        current = Snapshot(inks: inks, rich: richCache, boxes: textBoxes, images: pageImages, photos: pagePhotos,
                           tables: Dictionary(uniqueKeysWithValues: pageIDs.map { ($0, tables($0)) }), margins: snapshotMargins)
        historyVersion += 1
    }

    func commit() {
        // Rien n'a changé depuis le dernier pas : pas de pas d'historique vide (sinon « Annuler » semble ne rien faire).
        if isSameAsCurrent() {
            // La comparaison d'historique est approximative ; ne pas
            // supprimer une demande de persistance sur sa seule foi.
            scheduleSave()
            return
        }
        undoStack.append(current)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
        let next = Snapshot(inks: inks, rich: richCache, boxes: textBoxes, images: pageImages, photos: pagePhotos,
                            tables: Dictionary(uniqueKeysWithValues: pageIDs.map { ($0, tables($0)) }), margins: snapshotMargins)
        current = next
        historyVersion += 1
        scheduleSave()
    }

    private func isSameAsCurrent() -> Bool {
        for id in pageIDs {
            guard (current.boxes[id] ?? []) == (textBoxes[id] ?? []),
                  (current.images[id] ?? []) == (pageImages[id] ?? []),
                  (current.photos[id] ?? []) == (pagePhotos[id] ?? []),
                  (current.tables[id] ?? []) == tables(id),
                  current.margins[id] == explicitPageMargin(id),
                  Self.inkPrint(current.inks[id] ?? PKDrawing()) == Self.inkPrint(inks[id] ?? PKDrawing()),
                  (current.rich[id] ?? NSAttributedString()).isEqual(to: richCache[id] ?? NSAttributedString()) else { return false }
        }
        return true
    }

    func undo() {
        flushPendingRichEdit?()
        if richCommitTask != nil { richCommitTask?.cancel(); richCommitTask = nil; typingPending = false; commit() }   // frappe en cours
        finalizeSelection()
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(current)
        apply(prev)
    }

    func redo() {
        finalizeSelection()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(current)
        apply(next)
    }

    private func apply(_ s: Snapshot) {
        inks = s.inks
        // Texte clavier : on remet les pages qui ont changé, et on les réenregistre.
        for id in pageIDs where slide(id)?.isKeyboard == true {
            if explicitPageMargin(id) != s.margins[id] { marginDrafts.updateValue(s.margins[id], forKey: id) }
            let t = s.rich[id] ?? NSAttributedString()
            if !(richCache[id]?.isEqual(to: t) ?? false) { storeRich(id, t) }
        }
        richVersion += 1
        richReloadToken += 1
        scheduleRichSave()
        textBoxes = s.boxes
        pageImages = s.images
        pagePhotos = s.photos
        for id in pageIDs where tables(id) != (s.tables[id] ?? []) { setTables(s.tables[id] ?? [], on: id) }
        current = s
        selectedBoxID = nil
        drawingRevision += 1
        invalidateThumbnails()
        historyVersion += 1
        scheduleSave()
    }

    // MARK: Enregistrement

    func scheduleSave() {
        saveBatch.record(at: ProcessInfo.processInfo.systemUptime)
        BackupManager.shared.scheduleEditor(docID) { [weak self] in
            guard let self else { return true }
            guard self.inkGestureActive?() != true, !self.objectDragging else { return false }
            self.flushPendingRichEdit?()
            self.saveNow()
            return !self.store.hasPendingWrites(for: self.docID)
        }
    }

    func flushForSceneChange() {
        flushPendingRichEdit?()
        if saveBatch.isDirty || !richDirty.isEmpty || !marginDrafts.isEmpty ||
            !tableDrafts.isEmpty || store.hasPendingWrites(for: docID) {
            saveNow()
        }
        BackupManager.shared.requestImmediate(docID)
    }

    func saveManually() async {
        flushPendingRichEdit?()
        saveNow()
        guard !store.hasPendingWrites(for: docID) else {
            toast = "Enregistrement en attente : sauvegarde non créée."
            return
        }
        let manager = BackupManager.shared
        let ok = await manager.backupManually(docID)
        toast = ok ? "Carnet sauvegardé" : (manager.lastError ?? "Sauvegarde impossible.")
    }

    /// Autres appareils ayant ce carnet ouvert en ce moment.
    var othersEditing: [String] = []

    /// Vérifie régulièrement les changements faits sur l'autre appareil et les intègre en direct.
    @ObservationIgnored private var lastPresence: Date = .distantPast

    func pollRemote() {
        // La présence (« aussi ouvert sur l'iPad ») est un fichier iCloud : on ne la réécrit que toutes les 45 s.
        if Date().timeIntervalSince(lastPresence) > 45 {
            store.announcePresence(docID)
            lastPresence = Date()
        }
        let others = store.othersEditing(docID)
        if others != othersEditing { othersEditing = others }
        guard selection == nil, selectedBoxID == nil, activeRichPage == nil,
              inkGestureActive?() != true else { return }     // jamais pendant une manipulation, une saisie ou un geste d'encre
        if store.hasRemoteChanges(docID) { integrateRemote() }
    }

    private func integrateRemote() {
        saveNow(reloadOnMerge: false)                     // nos changements d'abord (fusionnés si besoin)
        let before = Set(pageIDs)
        store.refresh(docID)
        reload(keepInk: false)
        // Mode cours : une nouvelle diapo est arrivée à la fin (prise par l'autre appareil).
        if let last = pageIDs.last, !before.contains(last), !before.isEmpty {
            newSlideBanner = pageIDs.count - 1
            if let photo = pagePhotos[last]?.first { nudgeCompanion(for: photo.id) }
        }
        checkCaptureRequest()
        toast = "Mis à jour depuis \(othersEditing.first.map { "l'\($0)" } ?? "un autre appareil")"
    }

    func leave() {
        flushForSceneChange()
        store.leavePresence(docID)
    }

    func saveNow() { saveNow(reloadOnMerge: true) }

    @ObservationIgnored private var savedInkPrint: [UUID: Int] = [:]

    /// Empreinte rapide d'un dessin : nombre de traits, positions, couleurs, nombre de points.
    private static func inkPrint(_ d: PKDrawing) -> Int {
        var h = Hasher()
        h.combine(d.strokes.count)
        for s in d.strokes {
            let b = s.renderBounds
            h.combine(b.minX); h.combine(b.minY); h.combine(b.width); h.combine(b.height)
            h.combine(s.path.count)
            h.combine(s.ink.color.hashValue)
            h.combine(s.ink.inkType.rawValue)
            InkMask.hash(s, into: &h)
        }
        return h.finalize()
    }

    func saveNow(reloadOnMerge: Bool) {
        // Un tableau soulevé ne doit jamais être enregistré comme supprimé.
        if directDragPreview != nil, selection?.tables.isEmpty == false { finishDirectMediaDrag(cancelled: true) }
        flushRichText()
        if !tableDrafts.isEmpty {
            tableSaveTask?.cancel()
            for (page, list) in tableDrafts { store.setTables(list, page: page, in: docID) }
            tableDrafts = [:]
        }
        let ink = splitDrawing()
        var notes: [UUID: PageNotes] = [:]
        var nextInkPrint: [UUID: Int] = [:]
        for id in pageIDs {
            var boxes = textBoxes[id] ?? []
            var images = pageImages[id] ?? []
            var photos = pagePhotos[id] ?? []
            if let sel = selection, sel.pageID == id {        // la sélection en cours est enregistrée aussi
                boxes += sel.boxes
                images += sel.images
                photos += sel.photos
            }
            // Empreinte légère de l'encre : seules les pages modifiées sont sérialisées (pas d'à-coup en écrivant).
            let drawingPage = ink[id] ?? PKDrawing()
            let print = Self.inkPrint(drawingPage)
            let dirty = savedInkPrint[id] != print
            notes[id] = PageNotes(drawing: drawingPage, boxes: boxes, images: images, photos: photos, inkDirty: dirty)
            nextInkPrint[id] = print
        }
        let merged = store.saveNotes(docID, notes)
        if store.hasPendingWrites(for: docID) {
            // Les données et les empreintes antérieures restent disponibles.
            // Pas de boucle de réessai agressive en cas de stockage indisponible.
            scheduleSave()
        } else {
            savedInkPrint = nextInkPrint
            saveBatch.markSaved()
            BackupManager.shared.editorSaved(docID)
        }
        // L'encre d'une page a été fusionnée avec l'autre appareil : on affiche le résultat.
        if reloadOnMerge, !merged.isEmpty, selection == nil {
            store.refresh(docID)
            reload(keepInk: false)
            toast = "Fusionné avec l'autre appareil"
        }
    }

    // MARK: Pages

    func addBlankPage(_ paper: PaperStyle, tone: PaperTone? = nil) {
        saveNow()
        store.setDefaultPaperStyle(paper, for: docID)        // les pages suivantes seront du même type
        guard let id = store.addBlankPage(to: docID, after: currentPageID, paper: paper, tone: tone) else { return }
        reload()
        if let i = indexOfPage(id) { scrollTo(i) }
        if paper == .keyboard { startTyping(on: id) }
    }

    /// Type de page par défaut du carnet (ligné si rien n'a été choisi).
    var defaultPaper: PaperStyle { document?.defaultPaper.flatMap(PaperStyle.init(rawValue:)) ?? .defaultStyle }

    /// Nouvelle page à la fin du carnet, comme la dernière page (tirer au-delà de la dernière page).
    func addPageAtEnd() {
        saveNow()
        guard let id = store.addPage(to: docID, like: pageIDs.last, after: pageIDs.last) else { return }
        didAddPage(id)
        toast = "Nouvelle page ajoutée"
    }

    /// Pages d'un PDF ajoutées à la suite de la page affichée.
    /// Import d'un PDF dans ce carnet, en arrière-plan (l'écriture reste possible pendant ce temps).
    func insertPDF(from url: URL) {
        saveNow()
        let after = currentPageID
        toast = "Import du PDF…"
        Task {
            do {
                let ids = try await store.insertPDF(from: url, into: docID, after: after) { [weak self] s in
                    Task { @MainActor in self?.toast = PDFImportStepText.of(s) }
                }
                saveNow()
                reload()
                if let first = ids.first, let i = indexOfPage(first) { scrollTo(i) }
                toast = "\(ids.count) page\(ids.count > 1 ? "s" : "") du PDF ajoutée\(ids.count > 1 ? "s" : "")"
            } catch {
                toast = error.localizedDescription
            }
        }
    }

    func setLandscape(_ on: Bool, pages: [UUID]) {
        saveNow()
        store.setLandscape(on, pages: pages, in: docID)
        reload()
    }

    /// Deux tapes à deux doigts = annuler, à trois doigts = rétablir (activé par défaut).
    static var tapUndoEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "gesture.tapUndo") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "gesture.tapUndo") }
    }
    var tapUndo: Bool = NotebookEditorModel.tapUndoEnabled { didSet { Self.tapUndoEnabled = tapUndo } }

    /// Texte lu affiché sous la photo : choix du carnet, sinon le réglage général (non par défaut).
    var showSlideText: Bool {
        get { document?.showSlideText ?? SettingsKeys.showSlideTextByDefault }
        set { store.setShowSlideText(newValue, for: docID) }
    }

    /// Texte des schémas gardé dans le texte affiché : choix du carnet, sinon le réglage général (non par défaut).
    var keepSchemaText: Bool {
        get { CaptureDisplayDefaults.resolvedSchemaText(notebook: document?.schemaText, device: SettingsKeys.schemaTextByDefault) }
        set { store.setSchemaText(newValue, for: docID) }
    }

    /// Notes de l'IA automatiques après chaque photo : choix du carnet, sinon le réglage général.
    var autoAINotes: Bool {
        get { document?.aiNotes ?? SideNotes.autoEnabled }
        set { store.setAINotes(newValue, for: docID); toast = newValue ? "Notes de l'IA activées pour ce carnet" : "Notes de l'IA coupées pour ce carnet" }
    }

    var horizontalScroll: Bool {
        get { document?.horizontal ?? false }
        set {
            saveNow()
            let page = currentPage
            store.setHorizontal(newValue, for: docID)
            reload()
            scrollTo(page)
        }
    }

    func deletePages(_ ids: [UUID]) {
        saveNow()
        store.deleteSlides(ids, in: docID)
        reload()
    }

    func movePages(fromOffsets source: IndexSet, toOffset destination: Int) {
        let before = pageIDs
        guard !source.isEmpty, source.allSatisfy({ before.indices.contains($0) }),
              (0...before.count).contains(destination), !before.isEmpty else { return }
        let target = before[min(destination, before.count - 1)]
        movePages(Set(source.map { before[$0] }), relativeTo: target, after: destination == before.count)
    }

    /// Résoudre les identifiants après saveNow : une fusion iCloud peut avoir déplacé des indices.
    func movePages(_ ids: Set<UUID>, relativeTo target: UUID, after: Bool) {
        let active = currentPageID
        saveNow()
        guard store.moveSlides(ids, relativeTo: target, after: after, in: docID) else { return }
        reload()
        if let active, let index = indexOfPage(active) { scrollTo(index) }
    }

    func duplicatePage(_ id: UUID) {
        saveNow()
        guard let copy = store.duplicatePage(id, in: docID) else { return }
        reload()
        if let i = indexOfPage(copy) { scrollTo(i) }
    }

    func deletePage(_ id: UUID) {
        saveNow()
        store.deleteSlide(id, in: docID)
        reload()
    }

    func movePage(_ id: UUID, to target: UUID) {
        saveNow()
        store.moveSlide(id, to: target, in: docID)
        reload()
    }

    func setPaper(_ paper: PaperStyle?, tone: PaperTone? = nil, for id: UUID) {
        saveNow()
        if let paper { store.setDefaultPaperStyle(paper, for: docID) }   // toutes les nouvelles pages suivent
        store.setPaper(paper, tone: tone, page: id, in: docID)
        reload()
        if paper == .keyboard { startTyping(on: id) }
    }

    /// Après une modification externe (scan, texte de la diapo, IA…).
    func externalChange() {
        saveNow()
        reload()
    }

    // MARK: Miniatures (avec l'encre)

    func thumbnailKey(for id: UUID) -> String {
        let s = slide(id)
        return "\(id)-\(s?.version ?? 0)-\(thumbnailRevisions.key(for: id))-\(richVersion)-\(s?.isLandscape ?? false)-\(s?.paper ?? "")"
    }

    func thumbnail(for id: UUID) -> UIImage? {
        let key = thumbnailKey(for: id)
        if let t = thumbnails[id], t.key == key { return t.image }
        var drawing = inks[id] ?? PKDrawing()
        if let sel = selection, sel.pageID == id { drawing.strokes.append(contentsOf: sel.strokes) }
        let page = ExportPage(content: content(for: id), textBoxes: (textBoxes[id] ?? []) + (selection?.pageID == id ? selection!.boxes : []),
                              drawing: drawing)
        let renderer = ImageRenderer(content: PageRenderView(page: page))
        renderer.proposedSize = ProposedViewSize(width: page.content.width, height: nil)
        renderer.scale = 0.45
        let img = renderer.uiImage
        if let img {
            // Cache borné, sans parcours de toutes les clés à chaque rendu.
            if thumbnails[id] == nil, thumbnails.count >= 48, let victim = thumbnails.keys.first {
                thumbnails.removeValue(forKey: victim)
            }
            thumbnails[id] = (key, img)
        } else { thumbnails[id] = nil }
        releaseImages(for: id)
        return img
    }

    // MARK: Images libres

    /// Insère une image sur la page courante et la sélectionne (pour la placer / redimensionner).
    func insertImage(_ image: UIImage, offset: CGFloat = 0) {
        guard let page = currentPageID else { return }      // n'importe quelle page, couverture comprise
        finalizeSelection()
        let id = UUID()
        store.writePageImage(image, id: id, in: docID)
        let aspect = image.size.width / max(image.size.height, 1)
        let width = min(320, PageMetrics.width - 80)
        let img = PageImage(id: id, center: CGPoint(x: PageMetrics.width / 2 + offset, y: 300 + offset), width: width, aspect: aspect)
        pageImages[page, default: []].append(img)
        fitIntoPage(page, only: [id])            // image très haute : réduite à la page
        commit()
        // Image ajoutée : l'outil ne change pas (rien à voir avec l'ajout d'une diapo). Touche-la du doigt pour ses options.
        toast = "Image ajoutée · touche-la pour la déplacer"
    }

    // MARK: Sélection (lasso) : déplacer, redimensionner (épaisseur conservée), recolorer, dupliquer, supprimer

    struct Selection {
        var pageID: UUID
        var strokes: [PKStroke]            // coordonnées de page, retirés de la toile pendant la sélection
        var boxes: [TextBox]
        var images: [PageImage]
        var photos: [SlidePhoto] = []
        var tables: [PageTable] = []
        var originalObjectOrder: [UUID]? = nil
        var lectureSourcePage: UUID? = nil  // emplacement initial, même après passage sur une autre page
        var bounds: CGRect
        var preview: UIImage?
    }

    private func objectOrder(_ page: UUID) -> [UUID] {
        let t = tables(page).map { ($0.id, $0.layerOrder) }
        let i = (pageImages[page] ?? []).map { ($0.id, $0.layerOrder) }
        let p = (pagePhotos[page] ?? []).map { ($0.id, $0.layerOrder) }
        let b = (textBoxes[page] ?? []).map { ($0.id, $0.layerOrder) }
        let order = ObjectLayerOrder.sorted(t + i + p + b)
        let planes = Dictionary(uniqueKeysWithValues: (pageImages[page] ?? []).map { ($0.id, $0.plane) })
        return order.filter { planes[$0] == 0 } + [ObjectLayerOrder.keyboardBoundary]
            + order.filter { (planes[$0] ?? 1) == 1 } + [ObjectLayerOrder.inkBoundary]
            + order.filter { planes[$0] == 2 }
    }

    private func setObjectOrder(_ order: [UUID], on page: UUID) {
        let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        if var list = textBoxes[page] {
            for i in list.indices { list[i].layerOrder = ranks[list[i].id] }
            textBoxes[page] = list
        }
        if var list = pageImages[page] {
            let keyboard = ranks[ObjectLayerOrder.keyboardBoundary]
            let ink = ranks[ObjectLayerOrder.inkBoundary]
            for i in list.indices {
                let rank = ranks[list[i].id]
                list[i].layerOrder = rank
                if let rank, let keyboard, let ink {
                    list[i].writingPlane = rank < keyboard ? 0 : (rank > ink ? 2 : 1)
                }
            }
            pageImages[page] = list
        }
        if var list = pagePhotos[page] {
            for i in list.indices { list[i].layerOrder = ranks[list[i].id] }
            pagePhotos[page] = list
        }
        var list = tables(page)
        for i in list.indices { list[i].layerOrder = ranks[list[i].id] }
        if list != tables(page) { setTables(list, on: page) }
    }

    /// Rétablir l'ordre de chaque liste après une simple sélection sans
    /// modifier les rangs ni créer un pas d'historique fictif.
    private func restoreObjectOrder(_ order: [UUID], on page: UUID) {
        let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        func sorted<T: Identifiable>(_ list: [T]) -> [T] where T.ID == UUID {
            list.enumerated().sorted {
                let a = ranks[$0.element.id] ?? Int.max, b = ranks[$1.element.id] ?? Int.max
                return a == b ? $0.offset < $1.offset : a < b
            }.map { $0.element }
        }
        if let list = textBoxes[page] { textBoxes[page] = sorted(list) }
        if let list = pageImages[page] { pageImages[page] = sorted(list) }
        if let list = pagePhotos[page] { pagePhotos[page] = sorted(list) }
        let t = sorted(tables(page))
        if t != tables(page) { setTables(t, on: page) }
    }

    func reorderSelectedObjects(_ action: ObjectLayerOrder.Action) {
        guard let s = selection, s.strokes.isEmpty else { return }
        let picked = Set(s.boxes.map(\.id) + s.images.map(\.id) + s.photos.map(\.id) + s.tables.map(\.id))
        guard !picked.isEmpty else { return }
        finalizeSelection(commitHistory: false)
        let order = objectOrder(s.pageID)
        let imagesOnly = s.images.count == picked.count
        let moved: [UUID]
        if imagesOnly {
            // Les deux repères de texte sont de vraies étapes du déplacement.
            moved = ObjectLayerOrder.move(order, selected: picked, action: action)
        } else {
            // Une sélection mixte ne change pas les plans de ses éléments.
            moved = ObjectLayerOrder.moveWithinPlanes(order, selected: picked, action: action)
        }
        guard moved != order else { commit(); return }
        setObjectOrder(moved, on: s.pageID)
        invalidateThumbnails()
        commit()
        toast = "Ordre des objets modifié"
    }

    /// Sélection au lasso (polygone en coordonnées de page).
    func select(polygon: [CGPoint], on page: UUID) {
        finalizeSelection()
        guard polygon.count > 2, pageIDs.contains(page) else { return }
        let originalOrder = objectOrder(page)
        let lassoBounds = GPenTMath.bounds(polygon)
        var keep: [PKStroke] = []
        var picked: [PKStroke] = []
        for stroke in inks[page]?.strokes ?? [] {
            guard stroke.renderBounds.intersects(lassoBounds) else { keep.append(stroke); continue }
            let scale = max(hypot(stroke.transform.a, stroke.transform.b), hypot(stroke.transform.c, stroke.transform.d))
            let points = stroke.path.map { $0.location.applying(stroke.transform) }
            let radii = stroke.path.map { max($0.size.width, $0.size.height) * scale / 2 }
            if InkHitGeometry.touches(points, radii: radii, polygon: polygon) { picked.append(stroke) }
            else { keep.append(stroke) }
        }
        func hit(_ frame: CGRect, _ rotation: Double?) -> Bool {
            InkHitGeometry.polygonsOverlap(InkHitGeometry.rectangle(frame, rotation: CGFloat(rotation ?? 0)), polygon)
        }
        let boxes = (textBoxes[page] ?? []).filter { $0.lectureNoteLayout == nil && hit(Self.frame(of: $0, pageHeight: slide(page)?.pageMinHeight ?? PageMetrics.minHeight), $0.rotation) }
        let images = (pageImages[page] ?? []).filter { hit($0.frame, $0.rotation) }
        let photos = (pagePhotos[page] ?? []).filter { hit($0.frame, $0.rotation) }
        let tbls = tables(page).filter { hit($0.frame, $0.rotation) }
        guard !picked.isEmpty || !boxes.isEmpty || !images.isEmpty || !photos.isEmpty || !tbls.isEmpty else { return }
        pagePhotos[page]?.removeAll { p in photos.contains { $0.id == p.id } }
        if !tbls.isEmpty { setTables(tables(page).filter { t in !tbls.contains { $0.id == t.id } }, on: page) }

        textBoxes[page]?.removeAll { b in boxes.contains { $0.id == b.id } }
        pageImages[page]?.removeAll { m in images.contains { $0.id == m.id } }
        inks[page] = PKDrawing(strokes: keep)
        drawingRevision += 1
        startSelection(Selection(pageID: page, strokes: picked, boxes: boxes, images: images, photos: photos, tables: tbls, originalObjectOrder: originalOrder, bounds: .zero))
    }

    /// Toucher une image ou une zone de texte la sélectionne seule.
    /// Photo de diapo dont le **texte reconnu** (sous l'image) est à cet endroit.
    func photoTextHit(at p: CGPoint, on page: UUID) -> UUID? {
        var all = pagePhotos[page] ?? []
        if let sel = selection, sel.pageID == page { all += sel.photos }
        return all.last {
            let top = $0.origin.y + $0.imageHeight
            return $0.showText && !$0.displayedText.isEmpty && $0.frame.contains(p) && p.y > top && p.y < top + $0.textHeight + 6
        }?.id
    }

    /// Le geste direct ne sélectionne que le média au premier plan, jamais une cellule ou un texte.
    func directMedia(at point: CGPoint, on page: UUID) -> UUID? {
        let height = slide(page)?.pageMinHeight ?? PageMetrics.minHeight
        for id in objectOrder(page).reversed() {
            if let p = pagePhotos[page]?.first(where: { $0.id == id }), p.frame.contains(point) { return id }
            if let image = pageImages[page]?.first(where: { $0.id == id }), image.frame.contains(point) { return id }
            if tables(page).contains(where: { $0.id == id && $0.frame.contains(point) }) {
                // Dans le mode Texte, les cellules conservent leur édition native.
                return tool == .text ? nil : id
            }
            if (textBoxes[page] ?? []).contains(where: { $0.id == id && ($0.lectureNoteLayout?.contains(point) ?? Self.frame(of: $0, pageHeight: height).contains(point)) }) { return nil }
        }
        return nil
    }

    /// Le cadre d'aperçu seul bouge pendant le maintien. L'objet et ses métadonnées
    /// ne sont transformés qu'au relâchement, via la sélection existante.
    var directDragPreview: CGRect? = nil

    func beginDirectMediaDrag(at point: CGPoint, on page: UUID) -> Bool {
        guard selection == nil, let id = directMedia(at: point, on: page) else { return false }
        let order = objectOrder(page)
        var s: Selection
        if let photo = pagePhotos[page]?.first(where: { $0.id == id }) {
            pagePhotos[page]?.removeAll { $0.id == id }
            s = Selection(pageID: page, strokes: [], boxes: [], images: [], photos: [photo],
                          originalObjectOrder: order, bounds: .zero)
            if photo.slot != nil { s.lectureSourcePage = page }
        } else if let image = pageImages[page]?.first(where: { $0.id == id }) {
            pageImages[page]?.removeAll { $0.id == id }
            s = Selection(pageID: page, strokes: [], boxes: [], images: [image],
                          originalObjectOrder: order, bounds: .zero)
        } else if let table = tables(page).first(where: { $0.id == id }) {
            setTables(tables(page).filter { $0.id != id }, on: page)
            tableSaveTask?.cancel()
            s = Selection(pageID: page, strokes: [], boxes: [], images: [], tables: [table],
                          originalObjectOrder: order, bounds: .zero)
        } else { return false }
        s.bounds = selectionBounds(of: s)
        directDragPreview = s.bounds
        selection = s
        setObjectDrag(true)
        invalidateThumbnails()
        renderPreview()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return true
    }

    func updateDirectMediaDrag(dx: CGFloat, dy: CGFloat) {
        guard let selection, directDragPreview != nil else { return }
        directDragPreview = selection.bounds.offsetBy(dx: dx, dy: dy)
    }

    func directInsertionFrame(on page: UUID) -> CGRect? {
        guard let selection, let preview = directDragPreview,
              let source = selection.lectureSourcePage, let photo = selection.photos.first,
              let a = indexOfPage(source), let b = indexOfPage(page),
              let from = pageFrame(a), let to = pageFrame(b),
              let frames = slide(page)?.lecture?.frames else { return nil }
        let point = CGPoint(x: from.minX - to.minX + photo.origin.x + photo.width / 2 + preview.minX - selection.bounds.minX,
                            y: from.minY - to.minY + photo.origin.y + photo.imageHeight / 2 + preview.minY - selection.bounds.minY)
        guard let slot = LectureGrid.slot(at: point, in: frames) else { return nil }
        return frames.slots[slot]
    }

    func finishDirectMediaDrag(cancelled: Bool) {
        guard let s = selection, let preview = directDragPreview else { setObjectDrag(false); directDragPreview = nil; return }
        let moved = hypot(preview.minX - s.bounds.minX, preview.minY - s.bounds.minY) > 3
        if cancelled || !moved {
            // Annulation : restituer les données exactes, sans reclamp, insertion ni historique.
            selection = nil
            pagePhotos[s.pageID, default: []] += s.photos
            pageImages[s.pageID, default: []] += s.images
            if !s.tables.isEmpty { setTables(tables(s.pageID) + s.tables, on: s.pageID) }
            if let order = s.originalObjectOrder { restoreObjectOrder(order, on: s.pageID) }
            invalidateThumbnails()
        } else {
            // Même chemin que sélectionner puis glisser, avec insertion des diapos encadrées.
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.16)) {
                transformSelection(to: preview)
                finalizeSelection()
            }
        }
        directDragPreview = nil
        setObjectDrag(false)
    }

    func selectElement(at point: CGPoint, on page: UUID) {
        finalizeSelection()
        let order = objectOrder(page)
        let height = slide(page)?.pageMinHeight ?? PageMetrics.minHeight
        for id in order.reversed() {
            if let photo = pagePhotos[page]?.first(where: { $0.id == id && $0.frame.contains(point) }) {
                pagePhotos[page]?.removeAll { $0.id == id }
                startSelection(Selection(pageID: page, strokes: [], boxes: [], images: [], photos: [photo],
                                         originalObjectOrder: order, bounds: .zero))
                return
            }
            if let image = pageImages[page]?.first(where: { $0.id == id && $0.frame.contains(point) }) {
                pageImages[page]?.removeAll { $0.id == id }
                startSelection(Selection(pageID: page, strokes: [], boxes: [], images: [image],
                                         originalObjectOrder: order, bounds: .zero))
                return
            }
            if let table = tables(page).first(where: { $0.id == id && $0.frame.contains(point) }) {
                guard tool != .text else { return }  // ABC : édition des cellules, pas déplacement.
                setTables(tables(page).filter { $0.id != id }, on: page)
                startSelection(Selection(pageID: page, strokes: [], boxes: [], images: [], tables: [table],
                                         originalObjectOrder: order, bounds: .zero))
                return
            }
            if let box = textBoxes[page]?.first(where: { $0.id == id && ($0.lectureNoteLayout?.contains(point) ?? Self.frame(of: $0, pageHeight: height).contains(point)) }) {
                if box.lectureNoteLayout != nil {
                    tool = .text
                    selectedBoxID = box.id
                    focusBoxID = box.id
                    return
                }
                textBoxes[page]?.removeAll { $0.id == id }
                startSelection(Selection(pageID: page, strokes: [], boxes: [box], images: [],
                                         originalObjectOrder: order, bounds: .zero))
                return
            }
        }
    }

    /// Mode objet : une image, une diapo, un tableau ou un texte touché est sélectionné SANS changer d'outil
    /// (rien à voir avec le lasso) ; il se manipule, puis on retrouve son outil en touchant ailleurs.
    var objectMode: Bool { selection != nil && tool != .lasso }

    /// Pivote la sélection autour de son centre (radians). Tout se pivote : encre, images, diapos, textes, tableaux.
    func rotateSelection(by angle: Double) {
        guard var sel = selection, abs(angle) > 0.0001 else { return }
        let c = CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: angle).translatedBy(x: -c.x, y: -c.y)
        sel.strokes = sel.strokes.map { var s = $0; s.transform = $0.transform.concatenating(t); return s }
        sel.boxes = sel.boxes.map { var b = $0; b.center = b.center.applying(t); b.rotation = (b.rotation ?? 0) + angle; return b }
        sel.images = sel.images.map { var i = $0; i.center = i.center.applying(t); i.rotation = (i.rotation ?? 0) + angle; return i }
        sel.photos = sel.photos.map { p in
            var q = p
            let center = CGPoint(x: p.frame.midX, y: p.frame.midY).applying(t)
            q.origin = CGPoint(x: center.x - p.frame.width / 2, y: center.y - p.frame.height / 2)
            q.rotation = (p.rotation ?? 0) + angle
            return q
        }
        sel.tables = sel.tables.map { tb in
            var q = tb
            let center = CGPoint(x: tb.frame.midX, y: tb.frame.midY).applying(t)
            q.origin = CGPoint(x: center.x - tb.frame.width / 2, y: center.y - tb.frame.height / 2)
            q.rotation = (tb.rotation ?? 0) + angle
            return q
        }
        sel.bounds = selectionBounds(of: sel)
        selection = sel
        invalidateThumbnails()
        renderPreview()
        scheduleSave()
    }

    /// Écrire dans le tableau sélectionné : outil Texte, curseur dans la première case.
    func editSelectedTable() {
        guard let t = selection?.tables.first else { return }
        finalizeSelection()
        tool = .text
        focusTableCell = CellRef(table: t.id, row: 0, column: 0)
    }

    /// Tableau sélectionné seul : réglages (en-tête, couleurs, lignes, colonnes).
    /// Modifie la photo sélectionnée (taille de son texte, de ses notes…) ; la sélection suit sa nouvelle taille.
    func updateSelectedPhoto(_ change: (inout SlidePhoto) -> Void) {
        guard var sel = selection, sel.photos.count == 1 else { return }
        let before = sel.photos[0]
        change(&sel.photos[0])
        guard sel.photos[0] != before else { return }
        sel.bounds = selectionBounds(of: sel)
        selection = sel
        renderPreview()
        scheduleSave()
    }

    func updateSelectedTable(_ change: (inout PageTable) -> Void) {
        guard var sel = selection, sel.tables.count == 1 else { return }
        change(&sel.tables[0])
        sel.bounds = selectionBounds(of: sel)
        selection = sel
        renderPreview()
        scheduleSave()
    }

    private func startSelection(_ sel: Selection) {
        var s = sel
        if s.originalObjectOrder != nil, s.photos.contains(where: { $0.slot != nil }) { s.lectureSourcePage = s.pageID }
        s.bounds = selectionBounds(of: s)
        selection = s
        keepSelectionInPage()                    // collé, dupliqué : dans la page (réduit s'il est trop grand)
        invalidateThumbnails()
        renderPreview()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func frame(of box: TextBox, pageHeight: CGFloat = PageMetrics.minHeight) -> CGRect {
        if let layout = box.lectureNoteLayout { return layout.bounds }
        if box.autoFit == true || box.ai == true { return box.fitted(pageHeight: pageHeight).frame }
        let charsPerLine = max(box.width / (box.fontSize * 0.52), 1)
        let lines = box.text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { max(1, Int(ceil(CGFloat($0.count) / charsPerLine))) }.reduce(0, +)
        let h = max(CGFloat(max(lines, 1)) * box.fontSize * 1.3 + 12, box.boxHeight ?? 0)
        return CGRect(x: box.center.x - box.width / 2 - 6, y: box.center.y - h / 2, width: box.width + 12, height: h)
    }

    /// Cadre avant ajustement à la page : préserve la taille de police voulue lors du déplacement.
    static func unfittedBoxFrame(_ b: TextBox) -> CGRect {
        if let layout = b.lectureNoteLayout { return layout.bounds }
        let natural = b.height(fontSize: b.fontSize)
        if b.autoFit == true || b.ai == true {
            return CGRect(x: b.center.x - b.width / 2 - 6, y: b.center.y - natural / 2,
                          width: b.width + 12, height: max(natural, b.boxHeight ?? 0))
        }
        return frame(of: b)
    }

    private func selectionBounds(of s: Selection) -> CGRect {
        var r = CGRect.null
        let height = slide(s.pageID)?.pageMinHeight ?? PageMetrics.minHeight
        for st in s.strokes { r = r.union(st.renderBounds) }
        for b in s.boxes { r = r.union(Self.frame(of: b, pageHeight: height).rotatedBounds(b.rotation)) }
        for i in s.images { r = r.union(i.frame.rotatedBounds(i.rotation)) }
        for p in s.photos { r = r.union(p.frame.rotatedBounds(p.rotation)) }
        for t in s.tables { r = r.union(t.frame.rotatedBounds(t.rotation)) }
        return r.isNull ? .zero : r.insetBy(dx: -4, dy: -4)
    }

    /// Aperçu de la sélection (encre + textes + images) affiché pendant les manipulations.
    private func renderPreview() {
        guard let sel = selection, sel.bounds.width > 0, sel.bounds.height > 0 else { return }
        var inkImage = UIImage()
        let writing = PKDrawing(strokes: sel.strokes.filter { !InkOrder.isHighlight($0) })
        let marks = sel.strokes.filter(InkOrder.isHighlight)
        if !writing.strokes.isEmpty {
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                inkImage = writing.image(from: sel.bounds, scale: 2)
            }
        }
        var files: [UUID: UIImage] = [:]
        for img in sel.images { files[img.id] = UIImage(contentsOfFile: store.pageImageURL(docID, img.id).path) }
        for ph in sel.photos { files[ph.id] = UIImage(contentsOfFile: store.paths.photoCropped(docID, ph.id).path) }
        let view = SelectionPreviewContent(selection: sel, ink: writing.strokes.isEmpty ? nil : inkImage, files: files,
                                           pageHeight: slide(sel.pageID)?.pageMinHeight ?? PageMetrics.minHeight)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        if let base = renderer.uiImage, !marks.isEmpty {
            let dark = document.flatMap { doc in slide(sel.pageID).map { PaperSpec.of($0, in: doc).tone.isDark } } ?? false
            selection?.preview = GPenMarkerRenderer.composite(base, marks: marks, rect: sel.bounds, dark: dark, scale: 2)
        } else {
            selection?.preview = renderer.uiImage
        }
    }

    /// Applique le nouveau cadre (déplacement + mise à l'échelle uniforme). L'épaisseur des traits est conservée.
    func transformSelection(to rect: CGRect) {
        guard selection != nil else { return }
        applySelectionTransform(to: rect)
        relocateSelectionIfNeeded()
        if var s = selection {
            s.bounds = selectionBounds(of: s)
            selection = s
        }
        keepSelectionInPage()
        if var s = selection {
            s.bounds = selectionBounds(of: s)
            selection = s
            // Une diapo seule se réinsère au lâcher, pas au prochain toucher.
            if s.photos.count == 1, s.boxes.isEmpty, s.images.isEmpty, s.tables.isEmpty, s.strokes.isEmpty,
               let source = s.lectureSourcePage, let slot = s.photos[0].slot {
                let photo = s.photos[0]
                let center = CGPoint(x: photo.origin.x + photo.width / 2, y: photo.origin.y + photo.imageHeight / 2)
                let destinationSlot = slide(s.pageID)?.lecture.flatMap { LectureGrid.slot(at: center, in: $0.frames) }
                if s.pageID != source || (destinationSlot != nil && destinationSlot != slot) {
                    finalizeSelection()
                    relayout()
                    return
                }
            }
        }
        invalidateThumbnails()
        renderPreview()
        scheduleSave()
        if let s = selection, let pi = indexOfPage(s.pageID), s.bounds.maxY > heights[pi] { relayout() }
    }

    /// Page de taille fixe : la sélection (déplacée, agrandie, collée) reste dans sa page ;
    /// plus grande que la page, elle est réduite. Une page déjà plus longue (ancienne version) garde sa longueur.
    private func keepSelectionInPage() {
        guard let sel = selection, let s = slide(sel.pageID) else { return }
        let b = sel.bounds
        guard b.width > 0, b.height > 0 else { return }
        let W = s.pageWidth
        let H = max(s.pageMinHeight, displaySize(of: sel.pageID).height)
        let inset: CGFloat = 2
        let k = min(1, (W - 2 * inset) / b.width, (H - 2 * inset) / b.height)
        var r = b
        if k < 0.999 {
            r = CGRect(x: b.midX - b.width * k / 2, y: b.midY - b.height * k / 2, width: b.width * k, height: b.height * k)
        }
        r.origin.x = min(max(r.minX, inset), W - inset - r.width)
        r.origin.y = min(max(r.minY, inset), H - inset - r.height)
        guard k < 0.999 || abs(r.minX - b.minX) > 0.5 || abs(r.minY - b.minY) > 0.5 else { return }
        applySelectionTransform(to: r)
    }

    /// Applique un nouveau cadre à la sélection. Coins : proportionnel. Côtés : largeur OU hauteur seulement
    /// (photo / image étirée, zone de texte plus large ou plus haute : le texte se réorganise, sa taille ne change pas).
    private func applySelectionTransform(to rect: CGRect) {
        guard var sel = selection, sel.bounds.width > 0, sel.bounds.height > 0 else { return }
        let sx = rect.width / sel.bounds.width, sy = rect.height / sel.bounds.height
        let moveOnly = abs(sx - 1) < 0.001 && abs(sy - 1) < 0.001
        let o = sel.bounds.origin, n = rect.origin
        func map(_ p: CGPoint) -> CGPoint { CGPoint(x: n.x + (p.x - o.x) * sx, y: n.y + (p.y - o.y) * sy) }

        sel.strokes = sel.strokes.map { stroke in
            if moveOnly || stroke.mask != nil {
                // Simple déplacement (ou trait gommé partiellement) : on garde le tracé tel quel.
                var c = stroke
                c.transform = stroke.transform
                    .concatenating(CGAffineTransform(translationX: -o.x, y: -o.y))
                    .concatenating(CGAffineTransform(scaleX: sx, y: sy))
                    .concatenating(CGAffineTransform(translationX: n.x, y: n.y))
                return c
            }
            // Redimensionnement : on recalcule la position des points SANS toucher à leur épaisseur.
            let pts = stroke.path.map { p in
                PKStrokePoint(location: map(p.location.applying(stroke.transform)), timeOffset: p.timeOffset,
                              size: p.size, opacity: p.opacity, force: p.force, azimuth: p.azimuth, altitude: p.altitude)
            }
            return PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: pts, creationDate: stroke.path.creationDate),
                            transform: .identity, mask: nil)
        }
        sel.boxes = sel.boxes.map { b in
            guard !moveOnly else { var c = b; c.center = map(b.center); return c }
            // La police garde sa taille : la zone change de largeur / hauteur et le texte se réorganise.
            let f = Self.frame(of: b, pageHeight: slide(sel.pageID)?.pageMinHeight ?? PageMetrics.minHeight)
            let topLeft = map(CGPoint(x: f.minX, y: f.minY))
            var c = b
            c.width = max(40, f.width * sx - 12)
            let h = f.height * sy
            if abs(sy - 1) > 0.001 { c.boxHeight = h > Self.textHeight(of: c) + 1 ? h : nil }
            Self.place(&c, top: topLeft.y, midX: topLeft.x + (c.width + 12) / 2)
            return c
        }
        sel.photos = sel.photos.map { p in
            var c = p
            c.origin = map(p.origin)
            c.width = max(60, p.width * sx)
            // Photo étirée (sauf une diapo dans son cadre : elle garde ses proportions et se réajuste au cadre).
            if abs(sx - sy) > 0.001 && p.slot == nil { c.aspect = c.width / max(p.imageHeight * sy, 1) }
            return c
        }
        sel.images = sel.images.map { i in
            var c = i
            c.center = map(i.center)
            c.width = max(20, i.width * sx)
            if abs(sx - sy) > 0.001 { c.aspect = c.width / max(i.height * sy, 1) }        // image étirée
            return c
        }
        sel.tables = sel.tables.map { t in
            var c = t
            c.origin = map(t.origin)
            if abs(sx - 1) > 0.001 { c.columnWidths = t.columnWidths.map { max(24, $0 * sx) } }   // la police garde sa taille
            return c
        }
        sel.bounds = moveOnly ? rect : selectionBounds(of: sel)
        selection = sel
    }

    /// Hauteur du texte seul d'une zone (sans la hauteur choisie à la main).
    static func textHeight(of box: TextBox) -> CGFloat {
        var b = box
        b.boxHeight = nil
        return frame(of: b).height
    }

    /// Place une zone de texte par son bord haut et son milieu horizontal.
    static func place(_ box: inout TextBox, top: CGFloat, midX: CGFloat) {
        if box.autoFit == true || box.ai == true {
            box.center = CGPoint(x: midX, y: top + box.height(fontSize: box.fontSize) / 2)
        } else {
            box.center = CGPoint(x: midX, y: top + frame(of: box).height / 2)
        }
    }

    /// Sélection glissée sur une autre page (au-dessus ou en dessous) : elle appartient désormais à cette page,
    /// où elle reste visible et sélectionnable.
    private func relocateSelectionIfNeeded() {
        guard var sel = selection, let pi = indexOfPage(sel.pageID), let from = pageFrame(pi) else { return }
        let center = CGPoint(x: from.minX + sel.bounds.midX, y: from.minY + sel.bounds.midY)
        let ti = pageIndex(at: center)
        guard ti != pi, pageIDs.indices.contains(ti), let to = pageFrame(ti),
              slide(pageIDs[ti])?.isCover == false else { return }
        let dx = from.minX - to.minX, dy = from.minY - to.minY
        let shift = CGAffineTransform(translationX: dx, y: dy)
        sel.strokes = sel.strokes.map { var c = $0; c.transform = $0.transform.concatenating(shift); return c }
        sel.boxes = sel.boxes.map { var c = $0; c.center = c.center.applying(shift); return c }
        sel.images = sel.images.map { var c = $0; c.center = c.center.applying(shift); return c }
        sel.photos = sel.photos.map { var c = $0; c.origin = c.origin.applying(shift); return c }
        sel.tables = sel.tables.map { var c = $0; c.origin = c.origin.applying(shift); return c }
        sel.bounds = sel.bounds.offsetBy(dx: dx, dy: dy)
        sel.pageID = pageIDs[ti]
        sel.originalObjectOrder = nil
        for i in sel.boxes.indices { sel.boxes[i].layerOrder = nil }
        for i in sel.images.indices { sel.images[i].layerOrder = nil }
        for i in sel.photos.indices { sel.photos[i].layerOrder = nil }
        for i in sel.tables.indices { sel.tables[i].layerOrder = nil }
        selection = sel
        if directDragPreview == nil { UISelectionFeedbackGenerator().selectionChanged() }
    }

    func recolorSelection(_ hex: String) {
        guard var sel = selection else { return }
        let color = UIColor(Color(hex: hex))
        sel.strokes = sel.strokes.map { st in
            var c = st
            // Un surligneur garde sa transparence (et reste donc sous l'écriture).
            let alpha: CGFloat = InkOrder.isHighlight(st) ? st.ink.color.cgColor.alpha : 1
            c.ink = PKInk(st.ink.inkType, color: color.withAlphaComponent(alpha))
            return c
        }
        sel.boxes = sel.boxes.map { var c = $0; c.colorHex = hex; return c }
        sel.tables = sel.tables.map { var c = $0; c.colorHex = hex; return c }
        selection = sel
        renderPreview()
    }

    /// Duplique : l'original reste en place, la copie (sélectionnée) est décalée.
    func duplicateSelection() {
        guard let sel = selection, let pi = indexOfPage(sel.pageID) else { return }
        inks[sel.pageID, default: PKDrawing()].strokes.append(contentsOf: sel.strokes)
        textBoxes[sel.pageID, default: []] += sel.boxes
        pageImages[sel.pageID, default: []] += sel.images
        pagePhotos[sel.pageID, default: []] += sel.photos
        if !sel.tables.isEmpty { setTables(tables(sel.pageID) + sel.tables, on: sel.pageID) }
        drawingRevision += 1
        var copy = sel
        copy.originalObjectOrder = nil
        copy.lectureSourcePage = nil
        copy.tables = sel.tables.map { var c = $0; c.id = UUID(); c.layerOrder = nil; return c }
        copy.photos = sel.photos.map { ph in
            var c = ph
            c.id = UUID()
            c.layerOrder = nil
            c.slot = nil                                     // la copie d'une diapo encadrée est libre
            for (a, b) in [(store.paths.photoCropped(docID, ph.id), store.paths.photoCropped(docID, c.id)),
                           (store.paths.photoOriginal(docID, ph.id), store.paths.photoOriginal(docID, c.id))] {
                try? FileManager.default.copyItem(at: a, to: b)
            }
            return c
        }
        copy.boxes = sel.boxes.map { var c = $0; c.id = UUID(); c.layerOrder = nil; return c }
        copy.images = sel.images.map { img in
            var c = img
            c.id = UUID()
            try? FileManager.default.copyItem(at: store.pageImageURL(docID, img.id), to: store.pageImageURL(docID, c.id))
            return c
        }
        selection = copy
        commit()
        transformSelection(to: sel.bounds.offsetBy(dx: 24, dy: 24))
    }

    // MARK: Copier / couper / coller

    /// Contenu copié : tout ce qu'il faut pour le recoller ailleurs (autre page, autre carnet), fichiers compris.
    struct ClipPayload: Codable {
        var version = 1
        var bounds: CGRect
        var drawing: Data?
        var boxes: [TextBox] = []
        var images: [PageImage] = []
        var photos: [SlidePhoto] = []
        var tables: [PageTable] = []
        var files: [String: Data] = [:]        // « <id>-img », « <id>-photo », « <id>-photo-original »
    }
    static let clipType = "com.monnom.sidenotes.clip"
    static var pasteTypes: [UTType] { [UTType(exportedAs: clipType), .image, .plainText] }

    /// Copie la sélection : pour Sidenotes (tout le contenu), et pour les autres apps (image + texte).
    func copySelection() {
        guard let sel = selection else { return }
        var clip = ClipPayload(bounds: sel.bounds)
        if !sel.strokes.isEmpty { clip.drawing = PKDrawing(strokes: sel.strokes).dataRepresentation() }
        clip.boxes = sel.boxes
        clip.images = sel.images
        clip.photos = sel.photos
        clip.tables = sel.tables
        let p = store.paths
        for img in sel.images { clip.files["\(img.id.uuidString)-img"] = try? Data(contentsOf: store.pageImageURL(docID, img.id)) }
        for ph in sel.photos {
            clip.files["\(ph.id.uuidString)-photo"] = try? Data(contentsOf: p.photoCropped(docID, ph.id))
            clip.files["\(ph.id.uuidString)-photo-original"] = try? Data(contentsOf: p.photoOriginal(docID, ph.id))
        }
        var item: [String: Any] = [:]
        if let data = try? JSONEncoder().encode(clip) { item[Self.clipType] = data }
        if let png = sel.preview?.pngData() { item[UTType.png.identifier] = png }
        let texts = sel.boxes.map(\.plainText) + sel.photos.map(\.displayedText)
            + sel.tables.map { $0.cells.map { $0.joined(separator: "\t") }.joined(separator: "\n") }
        let text = texts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !text.isEmpty { item[UTType.utf8PlainText.identifier] = text }
        UIPasteboard.general.setItems([item], options: [:])
        toast = "Copié"
    }

    func cutSelection() {
        guard selection != nil else { return }
        copySelection()
        deleteSelection()
        toast = "Coupé"
    }

    /// Le bouton système livre uniquement les objets explicitement autorisés par le toucher.
    /// Les chargements asynchrones ne bloquent pas le fil UI pendant le transfert inter-apps.
    func paste(providers: [NSItemProvider], on requestedPage: UUID? = nil, at point: CGPoint? = nil) {
        guard let page = requestedPage ?? currentPageID, slide(page) != nil else {
            toast = "Ouvre une page pour coller"
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(Self.clipType) {
                    let data: Data? = await withCheckedContinuation { continuation in
                        provider.loadDataRepresentation(forTypeIdentifier: Self.clipType) { data, _ in
                            continuation.resume(returning: data)
                        }
                    }
                    if let data, let clip = try? JSONDecoder().decode(ClipPayload.self, from: data) {
                        self.insertPasted(clip: clip, on: page, at: point)
                        return
                    }
                }
            }
            for provider in providers where provider.canLoadObject(ofClass: UIImage.self) {
                let image: UIImage? = await withCheckedContinuation { continuation in
                    provider.loadObject(ofClass: UIImage.self) { image, _ in
                        continuation.resume(returning: image as? UIImage)
                    }
                }
                if let image { self.insertPasted(image: image, on: page, at: point); return }
            }
            for provider in providers {
                if provider.canLoadObject(ofClass: NSString.self) {
                    let text: String? = await withCheckedContinuation { continuation in
                        provider.loadObject(ofClass: NSString.self) { text, _ in
                            continuation.resume(returning: (text as? NSString).map { $0 as String })
                        }
                    }
                    if let text, !text.isEmpty { self.insertPasted(text: text, on: page, at: point); return }
                }
                // Certains fournisseurs exposent le texte comme données UTF-8 plutôt que NSString.
                for type in [UTType.utf8PlainText, UTType.plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    let data: Data? = await withCheckedContinuation { continuation in
                        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                            continuation.resume(returning: data)
                        }
                    }
                    if let data, let text = String(data: data, encoding: .utf8), !text.isEmpty {
                        self.insertPasted(text: text, on: page, at: point)
                        return
                    }
                }
            }
            self.toast = "Rien à coller"
        }
    }

    /// Menu contextuel existant : lecture seulement après un geste explicite.
    func paste(on requestedPage: UUID? = nil, at point: CGPoint? = nil) {
        guard let page = requestedPage ?? currentPageID, slide(page) != nil else { toast = "Ouvre une page pour coller"; return }
        let pb = UIPasteboard.general
        if let data = pb.data(forPasteboardType: Self.clipType), let clip = try? JSONDecoder().decode(ClipPayload.self, from: data) {
            insertPasted(clip: clip, on: page, at: point)
        } else if let image = pb.image {
            insertPasted(image: image, on: page, at: point)
        } else if let text = pb.string, !text.isEmpty {
            insertPasted(text: text, on: page, at: point)
        } else { toast = "Rien à coller" }
    }

    private func insertPasted(clip: ClipPayload? = nil, image: UIImage? = nil, text: String? = nil,
                              on page: UUID, at point: CGPoint?) {
        guard let slide = slide(page) else { toast = "La page n'est plus disponible"; return }
        let pageSize = CGSize(width: slide.pageWidth, height: slide.pageMinHeight)
        let center = point ?? CGPoint(x: pageSize.width / 2, y: pageSize.height / 2)
        finalizeSelection()
        if let clip {
            pasteClip(clip, on: page, pageSize: pageSize, at: point)
        } else if let image {
            let id = UUID()
            store.writePageImage(image, id: id, in: docID)
            let aspect = image.size.width / max(image.size.height, 1)
            let w = min(pageSize.width - 2 * PageMetrics.margin, 360)
            let img = PageImage(id: id, center: center, width: w, aspect: aspect)
            startSelection(Selection(pageID: page, strokes: [], boxes: [], images: [img], bounds: .zero))
            commit()
            toast = "Image collée"
        } else if let text, !text.isEmpty {
            let full = pageSize.width - 2 * PageMetrics.margin
            var box = TextBox(text: text, center: center, width: text.count > 280 ? full - 12 : min(360, full), fontSize: 13)
            box.autoFit = true
            Self.place(&box, top: point?.y ?? PageMetrics.margin, midX: center.x)
            startSelection(Selection(pageID: page, strokes: [], boxes: [box], images: [], bounds: .zero))
            commit()
            toast = "Texte collé"
        }
    }

    private func pasteClip(_ clip: ClipPayload, on page: UUID, pageSize: CGSize, at point: CGPoint? = nil) {
        // Même page et encore visible à sa place : décalé (comme « Dupliquer ») ; sinon au centre de la page.
        let inPage = CGRect(origin: .zero, size: pageSize).contains(clip.bounds)
        let target: CGRect
        if let point { target = CGRect(origin: point, size: clip.bounds.size) }
        else if inPage { target = clip.bounds.offsetBy(dx: 24, dy: 24) }
        else { target = CGRect(x: (pageSize.width - clip.bounds.width) / 2, y: (pageSize.height - clip.bounds.height) / 2,
                               width: clip.bounds.width, height: clip.bounds.height) }
        let dx = target.minX - clip.bounds.minX, dy = target.minY - clip.bounds.minY
        let shift = CGAffineTransform(translationX: dx, y: dy)
        let p = store.paths
        try? FileManager.default.createDirectory(at: p.folder(docID), withIntermediateDirectories: true)
        var strokes: [PKStroke] = []
        if let data = clip.drawing, let d = try? PKDrawing(data: data) {
            strokes = d.strokes.map { var c = $0; c.transform = $0.transform.concatenating(shift); return c }
        }
        let boxes = clip.boxes.map { b -> TextBox in
            var c = b; c.id = UUID(); c.sourcePhoto = nil
            c.center = CGPoint(x: b.center.x + dx, y: b.center.y + dy); return c
        }
        let images = clip.images.compactMap { img -> PageImage? in
            guard let data = clip.files["\(img.id.uuidString)-img"] else { return nil }
            var c = img; c.id = UUID()
            try? data.write(to: store.pageImageURL(docID, c.id), options: .atomic)
            c.center = CGPoint(x: img.center.x + dx, y: img.center.y + dy); return c
        }
        let photos = clip.photos.compactMap { ph -> SlidePhoto? in
            guard let cropped = clip.files["\(ph.id.uuidString)-photo"] else { return nil }
            var c = ph; c.id = UUID(); c.slot = nil  // une copie n'occupe pas un ancien cadre
            try? cropped.write(to: p.photoCropped(docID, c.id), options: .atomic)
            if let original = clip.files["\(ph.id.uuidString)-photo-original"] {
                try? original.write(to: p.photoOriginal(docID, c.id), options: .atomic)
            }
            c.origin = CGPoint(x: ph.origin.x + dx, y: ph.origin.y + dy); return c
        }
        let tables = clip.tables.map { t -> PageTable in
            var c = t; c.id = UUID(); c.origin = CGPoint(x: t.origin.x + dx, y: t.origin.y + dy); return c
        }
        guard !strokes.isEmpty || !boxes.isEmpty || !images.isEmpty || !photos.isEmpty || !tables.isEmpty else {
            toast = "Rien à coller"; return
        }
        startSelection(Selection(pageID: page, strokes: strokes, boxes: boxes, images: images, photos: photos, tables: tables, bounds: .zero))
        commit()
        toast = "Collé · glisse pour placer"
    }

    func insertLink(_ address: String, title: String, on page: UUID, at point: CGPoint) {
        guard slide(page) != nil else { return }
        let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = raw.contains("://") ? raw : "https://" + raw
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty else {
            toast = "Adresse de lien invalide"; return
        }
        finalizeSelection()
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var box = TextBox(text: label.isEmpty ? url.absoluteString : label, center: point,
                          width: 240, fontSize: 14, colorHex: "#295DC4")
        box.linkURL = url.absoluteString
        textBoxes[page, default: []].append(box)
        fitIntoPage(page, only: [box.id])
        commit()
        toast = "Lien ajouté · sélectionne-le pour l'ouvrir"
    }

    func deleteSelection() {
        guard selection != nil else { return }
        selection = nil
        invalidateThumbnails()
        commit()
    }

    /// Repose la sélection sur la page.
    func finalizeSelection(commitHistory: Bool = true) {
        guard let sel = selection else { return }
        selection = nil
        setObjectDrag(false)
        if let pi = indexOfPage(sel.pageID) {
            inks[sel.pageID, default: PKDrawing()].strokes.append(contentsOf: sel.strokes)
            textBoxes[sel.pageID, default: []] += sel.boxes
            pageImages[sel.pageID, default: []] += sel.images
            var photos = sel.photos
            if photos.count == 1, let source = sel.lectureSourcePage, photos[0].slot != nil {
                if insertFramedPhoto(photos[0], from: source, toward: sel.pageID) { photos = [] }
            }
            // Les sélections mixtes, copies et photos libérées ne doivent jamais écraser un cadre.
            snapToSlots(&photos, page: sel.pageID, source: sel.lectureSourcePage)
            pagePhotos[sel.pageID, default: []] += photos
            if !sel.tables.isEmpty { setTables(tables(sel.pageID) + sel.tables, on: sel.pageID) }
            if let order = sel.originalObjectOrder { restoreObjectOrder(order, on: sel.pageID) }
            // Page de taille fixe : ce qui a été agrandi (texte d'une photo compris) reste dans la page.
            let ids = sel.boxes.map { $0.id } + sel.photos.map { $0.id } + sel.images.map { $0.id } + sel.tables.map { $0.id }
            if !ids.isEmpty { fitIntoPage(sel.pageID, only: Set(ids)) }
        }
        drawingRevision += 1
        invalidateThumbnails()
        if commitHistory { commit() }
    }

    // MARK: Photos de diapo

    /// Photo prise depuis le carnet : rognage auto + texte, posée sur la page affichée (ou la suivante si pleine).
    // MARK: Photo demandée par un autre appareil (le Mac demande, l'iPhone ou l'iPad prend la photo)

    /// Sur l'iPhone / l'iPad : demande d'un autre appareil (bandeau « Prendre la photo »).
    var pendingCaptureRequest: CaptureRequest?
    /// Sur le Mac : demande envoyée, en attente de la photo.
    var waitingCapture: CaptureRequest?
    /// Sur le Mac : la photo demandée vient d'arriver (la fenêtre d'attente se ferme).
    var receivedCaptureToken = 0
    @ObservationIgnored private var handledRequests: Set<UUID> = []

    /// Nom de cet appareil dans les demandes (« Mac », « iPad », « iPhone »).
    static var deviceLabel: String {
        #if targetEnvironment(macCatalyst)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? "iPhone" : "iPad"
        #endif
    }

    /// Mac : demande une photo à l'iPhone / l'iPad qui a ce carnet ouvert ; elle arrivera sur la page affichée.
    func requestRemoteCapture() {
        saveNow()
        let r = CaptureRequest(id: UUID(), page: currentPageID, from: Self.deviceLabel, device: SyncIO.deviceID, date: .now)
        store.setCaptureRequest(r, for: docID)
        waitingCapture = r
    }

    /// Mac : demande annulée (fenêtre fermée sans photo).
    func cancelRemoteCapture() {
        guard let r = waitingCapture else { return }
        waitingCapture = nil
        if document?.captureRequest?.id == r.id { store.setCaptureRequest(nil, for: docID) }
    }

    /// Après une synchro : demande à proposer (iPhone / iPad), ou photo reçue (Mac).
    private func checkCaptureRequest() {
        let current = document?.captureRequest
        if let w = waitingCapture, current?.id != w.id {
            waitingCapture = nil
            receivedCaptureToken += 1
            toast = "Photo reçue ✓"
            if let page = w.page, let i = indexOfPage(page) { scrollTo(i) }
        }
        if let r = current, CaptureRequestRules.shouldAnswer(requestDevice: r.device, myDevice: SyncIO.deviceID, requestDate: r.date,
                                                               now: .now, alreadyHandled: handledRequests.contains(r.id)) {
            if pendingCaptureRequest?.id != r.id { pendingCaptureRequest = r }
        } else if pendingCaptureRequest != nil {
            pendingCaptureRequest = nil
        }
    }

    /// iPhone / iPad : « Plus tard » (le bandeau disparaît ; la demande reste pour un autre appareil).
    func declineCaptureRequest() {
        if let r = pendingCaptureRequest { handledRequests.insert(r.id) }
        pendingCaptureRequest = nil
    }

    /// iPhone / iPad : la photo demandée va sur la page affichée par l'appareil qui l'a demandée, puis la demande est close
    /// et tout est enregistré aussitôt (la photo part vers le Mac sans attendre).
    func answerCaptureRequest(_ r: CaptureRequest, data: Data, chosen: Quad?) {
        handledRequests.insert(r.id)
        pendingCaptureRequest = nil
        insertCapturedPhoto(data, chosen: chosen, onPage: r.page) { [weak self] in
            guard let self else { return }
            if self.document?.captureRequest?.id == r.id { self.store.setCaptureRequest(nil, for: self.docID) }
            self.saveNow()
            self.toast = "Photo envoyée au \(r.from)"
        }
    }

    func insertCapturedPhoto(_ data: Data, chosen: Quad? = nil, onPage target: UUID? = nil, afterPlaced: (() -> Void)? = nil) {
        guard let current = target.flatMap({ pageIDs.contains($0) ? $0 : nil }) ?? currentPageID else { return }
        finalizeSelection()
        let enhance = SettingsKeys.enhanceByDefault
        // Mode cours à cadres : la photo va dans le cadre suivant (sauf photo demandée sur une page ordinaire).
        if lectureTemplate != nil, target == nil || slide(current)?.lecture != nil,
           let reserved = reserveLectureSlot(preferring: target == nil ? nil : current) {
            Task {
                let result = await Task.detached(priority: .userInitiated) { () -> (Quad, UIImage)? in
                    guard let cg = ImageProcessor.uprightImage(from: data) else { return nil }
                    let quad = chosen ?? QuadDetector.detect(in: cg) ?? .full
                    guard let crop = ImageProcessor.crop(cg, quad: quad, enhance: enhance) else { return nil }
                    return (quad, crop)
                }.value
                guard let r = result else { releaseSlot(reserved.slot, on: reserved.page); toast = "Photo illisible"; return }
                await placeInSlot(reserved, data: data, cropped: r.1, quad: r.0, enhance: enhance, afterPlaced: afterPlaced)
            }
            return
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (CGImage, Quad, UIImage)? in
                guard let cg = ImageProcessor.uprightImage(from: data) else { return nil }
                let quad = chosen ?? QuadDetector.detect(in: cg) ?? .full
                guard let crop = ImageProcessor.crop(cg, quad: quad, enhance: enhance) else { return nil }
                return (cg, quad, crop)
            }.value
            guard let r = result else { toast = "Photo illisible"; return }
            let quad = r.1, cropped = r.2

            let id = UUID()
            let paths = store.paths
            try? FileManager.default.createDirectory(at: paths.folder(docID), withIntermediateDirectories: true)
            try? data.write(to: paths.photoOriginal(docID, id), options: .atomic)
            try? cropped.jpegData(compressionQuality: 0.88)?.write(to: paths.photoCropped(docID, id), options: .atomic)

            let aspect = max(cropped.size.width / max(cropped.size.height, 1), 0.25)
            var photo = SlidePhoto(id: id, origin: .zero, width: Self.fittedPhotoWidth(aspect: aspect),
                                   aspect: aspect, quad: quad, detectedQuad: quad, enhance: enhance)
            photo.text = " "                                    // réserve une ligne en attendant la lecture
            let page = place(&photo, preferring: current)
            photo.text = ""
            photo.showText = showSlideText                      // texte lu affiché ou non (réglage)
            pagePhotos[page, default: []].append(photo)
            pendingOCR.insert(id)
            commit()
            if let i = indexOfPage(page) { relayout(); scrollTo(i) }
            // Sur page clavier, le UITextView ne doit pas rendre la photo inaccessible.
            if slide(page)?.isKeyboard == true {
                flushPendingRichEdit?()
                activeTextView?.resignFirstResponder()
                selectElement(at: CGPoint(x: photo.frame.midX, y: photo.origin.y + photo.imageHeight / 2), on: page)
            }
            afterPlaced?()                                          // photo demandée par le Mac : envoyée tout de suite
            await recognizeText(of: id, image: cropped)
        }
    }

    // MARK: Mode cours

    enum LectureLayout: String, CaseIterable, Identifiable {
        case stack, side
        var id: String { rawValue }
        var label: String { self == .stack ? "Photo au-dessus" : "Photo à gauche, texte à droite" }
    }

    /// Mise en page des fiches diapo de ce carnet.
    var lectureLayout: LectureLayout {
        get { LectureLayout(rawValue: document?.lectureLayout ?? "") ?? .stack }
        set { store.setLectureLayout(newValue.rawValue, for: docID) }
    }

    /// Notes de l'IA dans le volet à côté de la page (et non sur la page).
    var aiInPanel: Bool {
        get { document?.aiInPanel ?? false }
        set { store.setAIInPanel(newValue, for: docID) }
    }

    /// Une diapo vient d'arriver de l'autre appareil (mode cours) : indice de sa page, pour « Voir ».
    var newSlideBanner: Int?

    /// Mode cours : chaque diapo capturée devient une **fiche** à la fin du carnet : la photo, son texte lu
    /// (modifiable) et de la place pour les notes, au stylet ou au clavier.
    /// `autoCrop` : la diapo est détectée et rognée ; sinon la photo est gardée entière.
    func addLectureSlide(_ data: Data, autoCrop: Bool = true, onInserted: ((UUID?) -> Void)? = nil) {
        if let reserved = reserveLectureSlot() {
            let enhance = SettingsKeys.enhanceByDefault
            Task {
                let result = await Task.detached(priority: .userInitiated) { () -> (Quad, UIImage)? in
                    guard let cg = ImageProcessor.uprightImage(from: data) else { return nil }
                    let quad = autoCrop ? (QuadDetector.detect(in: cg) ?? .full) : .full
                    guard let crop = ImageProcessor.crop(cg, quad: quad, enhance: enhance) else { return nil }
                    return (quad, crop)
                }.value
                guard let r = result else { releaseSlot(reserved.slot, on: reserved.page); toast = "Photo illisible"; onInserted?(nil); return }
                await placeInSlot(reserved, data: data, cropped: r.1, quad: r.0, enhance: enhance, onInserted: onInserted)
            }
            return
        }
        saveNow()
        let layout = lectureLayout
        guard let page = store.addBlankPage(to: docID, after: pageIDs.last, paper: .lined) else { onInserted?(nil); return }
        if layout == .side { store.setLandscape(true, pages: [page], in: docID) }
        reload()
        if let i = indexOfPage(page) { scrollTo(i) }
        let enhance = SettingsKeys.enhanceByDefault
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (Quad, UIImage)? in
                guard let cg = ImageProcessor.uprightImage(from: data) else { return nil }
                let quad = autoCrop ? (QuadDetector.detect(in: cg) ?? .full) : .full
                guard let crop = ImageProcessor.crop(cg, quad: quad, enhance: enhance) else { return nil }
                return (quad, crop)
            }.value
            guard let r = result, let slide = slide(page) else { toast = "Photo illisible"; onInserted?(nil); return }
            let quad = r.0, cropped = r.1
            let id = UUID()
            let paths = store.paths
            try? FileManager.default.createDirectory(at: paths.folder(docID), withIntermediateDirectories: true)
            try? data.write(to: paths.photoOriginal(docID, id), options: .atomic)
            try? cropped.jpegData(compressionQuality: 0.88)?.write(to: paths.photoCropped(docID, id), options: .atomic)
            let aspect = max(cropped.size.width / max(cropped.size.height, 1), 0.25)
            let m = PageMetrics.margin, pw = slide.pageWidth, ph = slide.pageMinHeight
            let width: CGFloat
            if layout == .side {
                // Colonne de gauche, la photo tient en hauteur dans la page.
                width = min((pw - 3 * m) / 2, (ph - 2 * m) * aspect)
            } else {
                width = min(Self.fittedPhotoWidth(aspect: aspect, pageHeight: ph), pw - 2 * m)
            }
            var photo = SlidePhoto(id: id, origin: CGPoint(x: m, y: m), width: width, aspect: aspect,
                                   quad: quad, detectedQuad: quad, enhance: enhance)
            // Texte lu : affiché seulement si on l'a demandé (sous la photo, ou à droite en mise en page « side »).
            photo.showText = layout == .side ? false : showSlideText
            pagePhotos[page, default: []].append(photo)
            pendingOCR.insert(id)
            commit()
            relayout()
            saveNow()                                         // enregistrée tout de suite : l'iPad la reçoit au plus vite
            onInserted?(id)
            await recognizeText(of: id, image: cropped)
            if layout == .side && showSlideText { placeSlideTextBox(for: id, on: page) }
            saveNow()                                         // puis son texte
        }
    }

    /// Fiche « photo à gauche » : le texte lu va dans une zone de texte modifiable, colonne de droite.
    private func placeSlideTextBox(for id: UUID, on page: UUID) {
        guard let p = photo(id), let slide = slide(page) else { return }
        let text = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let m = PageMetrics.margin
        let x0 = p.origin.x + p.width + m
        let w = max(slide.pageWidth - x0 - m, 120)
        var box = TextBox(text: text, center: .zero, width: w - 12, fontSize: 12, colorHex: "#1C1C1E")
        box.autoFit = true
        box.sourcePhoto = id
        box.center = CGPoint(x: x0 + w / 2, y: m + box.height(fontSize: box.fontSize) / 2)
        textBoxes[page, default: []].append(box)
        fitIntoPage(page, only: [box.id])
        commit()
        relayout()
    }

    // MARK: Mode cours : pages à cadres

    var lectureNoteAppearance: LectureNoteAppearance {
        get { document?.lectureNoteAppearance ?? LectureTemplate.legacyNoteAppearance }
        set {
            saveNow()
            store.setLectureNoteAppearance(newValue, for: docID)
            thumbnails.removeAll()
            invalidateThumbnails()
        }
    }

    func noteRegion(at point: CGPoint, on page: UUID) -> Int? {
        slide(page)?.lecture?.noteRegions.firstIndex { $0.contains(point) }
    }

    func noteOverride(on page: UUID, region: Int) -> LectureNoteOverride? {
        slide(page)?.lectureNoteOverrides?[region]
    }

    func setNoteOverride(_ value: LectureNoteOverride?, on page: UUID, region: Int) {
        saveNow()
        store.setLectureNoteOverride(value, region: region, page: page, in: docID)
        thumbnails.removeAll()
        invalidateThumbnails()
    }

    /// Modèle des pages à cadres de ce carnet (nil : ancien mode cours, photos libres).
    var lectureTemplate: LectureTemplate? {
        get { document?.lectureTemplate }
        set { store.setLectureTemplate(newValue, for: docID) }
    }

    /// Convertit la page affichée uniquement, après persistance des notes ; les anciennes pages de cours restent intactes.
    @discardableResult
    func stopLectureAtCurrentPage() -> Bool {
        guard reservedSlots.isEmpty else { toast = "Une photo est en cours de traitement. Réessaie après son insertion."; return false }
        let page = currentPageID
        finalizeSelection()
        flushPendingRichEdit?()
        saveNow()
        guard !store.hasPendingWrites(for: docID) else { toast = "Enregistrement en attente : réessaie après la sauvegarde."; return false }
        guard store.stopLecture(at: page, in: docID) else { return false }
        // Mettre les brouillons locaux en accord avant reload pour ne pas restaurer des cadres anciens.
        if let page, let updated = slide(page) { pagePhotos[page] = updated.photos }
        reload()
        if let page, let i = indexOfPage(page) { scrollTo(i) }
        toast = store.hasPendingWrites(for: docID) ? "Mode cours arrêté · enregistrement à réessayer" : "Mode cours arrêté · les autres pages de cours sont conservées"
        return true
    }

    /// Cadres réservés par une photo en cours de traitement : deux photos rapprochées ne visent jamais le même cadre.
    @ObservationIgnored private var reservedSlots: [UUID: Set<Int>] = [:]

    private func filledSlots(_ page: UUID) -> Set<Int> {
        var filled = Set((pagePhotos[page] ?? slide(page)?.photos ?? []).compactMap(\.slot))
        if let sel = selection, (sel.lectureSourcePage ?? sel.pageID) == page {
            filled.formUnion(sel.photos.compactMap(\.slot))
        }
        return filled.union(reservedSlots[page] ?? [])
    }

    private var lecturePaper: PaperStyle {
        let p = PaperStyle(rawValue: document?.defaultPaper ?? "") ?? .defaultStyle
        return p == .keyboard ? .lined : p
    }

    /// Cadre de la prochaine diapo : après la dernière diapo de la dernière page à cadres ; page pleine → nouvelle
    /// page à cadres juste après. `target` : page visée (photo demandée par le Mac), si c'est une page à cadres.
    func reserveLectureSlot(preferring target: UUID? = nil) -> (page: UUID, slot: Int)? {
        guard let template = lectureTemplate else { return nil }
        let candidates = [target, pageIDs.last(where: { slide($0)?.lecture != nil })].compactMap { $0 }
        for page in candidates {
            if let lt = slide(page)?.lecture, let slot = LectureGrid.nextSlot(filled: filledSlots(page), count: lt.count) {
                reservedSlots[page, default: []].insert(slot)
                return (page, slot)
            }
        }
        saveNow()
        let after = pageIDs.last(where: { slide($0)?.lecture != nil }) ?? pageIDs.last
        guard let page = store.addLecturePage(to: docID, after: after, template: template, paper: lecturePaper) else { return nil }
        reload()
        reservedSlots[page, default: []].insert(0)
        return (page, 0)
    }

    private func releaseSlot(_ slot: Int, on page: UUID) {
        reservedSlots[page]?.remove(slot)
        if reservedSlots[page]?.isEmpty == true { reservedSlots[page] = nil }
    }

    /// Ajuste la photo à son cadre (le plus grand possible, centrée), sans texte dessous : le cadre reste net.
    func fitPhoto(_ photo: inout SlidePhoto, slot: Int, page: UUID) {
        guard let lt = slide(page)?.lecture else { return }
        let frames = lt.frames
        guard frames.slots.indices.contains(slot) else { return }
        let r = LectureGrid.fit(aspect: photo.aspect, in: frames.slots[slot])
        photo.origin = r.origin
        photo.width = r.width
        photo.slot = slot
        photo.rotation = nil
        photo.showText = false
        photo.showNotes = false
    }

    /// Nouvelle diapo dans le cadre réservé : fichiers écrits, photo posée, texte lu ensuite (pour l'IA et la recherche).
    @discardableResult
    private func placeInSlot(_ reserved: (page: UUID, slot: Int), data: Data, cropped: UIImage, quad: Quad, enhance: Bool,
                             afterPlaced: (() -> Void)? = nil, onInserted: ((UUID?) -> Void)? = nil) async -> Bool {
        let id = UUID()
        let paths = store.paths
        do {
            try FileManager.default.createDirectory(at: paths.folder(docID), withIntermediateDirectories: true)
            guard let jpeg = cropped.jpegData(compressionQuality: 0.9) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: paths.photoOriginal(docID, id), options: .atomic)
            try jpeg.write(to: paths.photoCropped(docID, id), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: paths.photoOriginal(docID, id))
            try? FileManager.default.removeItem(at: paths.photoCropped(docID, id))
            releaseSlot(reserved.slot, on: reserved.page)
            toast = "Photo non enregistrée : " + error.localizedDescription
            onInserted?(nil)
            return false
        }
        let aspect = max(cropped.size.width / max(cropped.size.height, 1), 0.25)
        var photo = SlidePhoto(id: id, origin: .zero, width: 100, aspect: aspect, quad: quad, detectedQuad: quad, enhance: enhance)
        fitPhoto(&photo, slot: reserved.slot, page: reserved.page)
        releaseSlot(reserved.slot, on: reserved.page)
        pagePhotos[reserved.page, default: []].append(photo)
        pendingOCR.insert(id)
        commit()
        relayout()
        if let i = indexOfPage(reserved.page) { scrollTo(i) }
        saveNow()                                          // l'autre appareil la reçoit au plus vite
        afterPlaced?()
        onInserted?(id)
        await recognizeText(of: id, image: cropped)
        saveNow()
        return true
    }

    /// Photos validées dans la galerie : insertion strictement dans l'ordre, une à la fois.
    func insertQueuedLecturePhoto(_ url: URL) async -> Bool {
        guard lectureTemplate != nil else { return false }
        let enhance = SettingsKeys.enhanceByDefault
        let result = await Task.detached(priority: .userInitiated) { () -> (Data, Quad, UIImage)? in
            guard let data = try? Data(contentsOf: url), let cg = ImageProcessor.uprightImage(from: data) else { return nil }
            let quad = QuadDetector.detect(in: cg) ?? .full
            guard let image = ImageProcessor.crop(cg, quad: quad, enhance: enhance) else { return nil }
            return (data, quad, image)
        }.value
        guard let result, let reserved = reserveLectureSlot() else { return false }
        return await placeInSlot(reserved, data: result.0, cropped: result.2, quad: result.1, enhance: enhance)
    }

    /// Retire uniquement la photo identifiée (les notes libres, les autres diapos et l’encre restent).
    func removeCapturedLecturePhoto(_ id: UUID) {
        finalizeSelection()
        guard let page = pageIDs.first(where: { pagePhotos[$0]?.contains(where: { $0.id == id }) == true }) else { return }
        pagePhotos[page]?.removeAll { $0.id == id }
        pendingOCR.remove(id)
        if companionPhoto == id { companionPhoto = nil }
        commit(); relayout(); saveNow()
    }

    /// Emplacements en ordre de lecture, indépendants des objets de notes.
    private struct LectureSlotAddress: Equatable {
        let page: UUID
        let slot: Int
    }

    private func lectureSlots() -> [LectureSlotAddress] {
        pageIDs.flatMap { page in
            (0..<(slide(page)?.lecture?.count ?? 0)).map { LectureSlotAddress(page: page, slot: $0) }
        }
    }

    /// Une diapo unique est insérée dans la suite des cadres, et non échangée.
    /// Les autres objets des pages (notes, texte, encre) ne sont jamais modifiés.
    /// L'intervalle est préparé intégralement avant la moindre mutation.
    @discardableResult
    private func insertFramedPhoto(_ photo: SlidePhoto, from source: UUID, toward destination: UUID) -> Bool {
        guard let oldSlot = photo.slot else { return false }
        let addresses = lectureSlots()
        let old = LectureSlotAddress(page: source, slot: oldSlot)
        guard let from = addresses.firstIndex(of: old) else { return false }
        let center = CGPoint(x: photo.origin.x + photo.width / 2, y: photo.origin.y + photo.imageHeight / 2)
        let target = slide(destination)?.lecture.flatMap { LectureGrid.slot(at: center, in: $0.frames) }
            .map { LectureSlotAddress(page: destination, slot: $0) } ?? old
        guard let to = addresses.firstIndex(of: target) else { return false }

        func restoreSource() -> Bool {
            guard reservedSlots[source]?.contains(oldSlot) != true,
                  !(pagePhotos[source] ?? []).contains(where: { $0.slot == oldSlot }) else { return false }
            var restored = photo
            fitPhoto(&restored, slot: oldSlot, page: source)
            pagePhotos[source, default: []].append(restored)
            return true
        }
        let lo = min(from, to), hi = max(from, to)
        let range = Array(addresses[lo...hi])
        var photos: [SlidePhoto?] = []
        for address in range {
            // Les prises de vue asynchrones gardent leur réservation.
            if reservedSlots[address.page]?.contains(address.slot) == true {
                toast = "Une photo est en cours de traitement · diapo remise dans son cadre"
                return restoreSource()
            }
            let matches = (pagePhotos[address.page] ?? []).filter { $0.slot == address.slot }
            guard matches.count <= 1, address != old || matches.isEmpty else {
                // Ancien carnet incohérent : ne jamais écraser les photos existantes.
                toast = "Cadre déjà occupé · diapo conservée"
                return restoreSource()
            }
            photos.append(address == old ? photo : matches.first)
        }
        guard let moved = LectureSlotInsertion.moving(photos, from: from - lo, to: to - lo) else { return restoreSource() }
        // Les photos déplacées entre pages gardent leur ID et leurs fichiers.
        let originalPages = Dictionary(photos.enumerated().compactMap { i, value in value.map { ($0.id, range[i].page) } },
                                       uniquingKeysWith: { first, _ in first })
        let affected = Set(photos.compactMap { $0?.id })
        for page in Set(range.map(\.page)) {
            pagePhotos[page]?.removeAll { affected.contains($0.id) }
        }
        for (address, value) in zip(range, moved) {
            guard var item = value else { continue }
            if originalPages[item.id] != address.page { item.layerOrder = nil }
            fitPhoto(&item, slot: address.slot, page: address.page)
            pagePhotos[address.page, default: []].append(item)
        }
        return true
    }

    /// Sélection mixte : garder les photos visibles sans écraser un cadre.
    private func snapToSlots(_ photos: inout [SlidePhoto], page: UUID, source: UUID?) {
        guard let lt = slide(page)?.lecture else {
            for i in photos.indices { photos[i].slot = nil }
            return
        }
        var taken = filledSlots(page)
        for k in photos.indices {
            guard let from = photos[k].slot else { continue }
            // Une sélection mixte déplacée entre pages reste libre : pas de collision de cadres.
            guard source == page else { photos[k].slot = nil; continue }
            let center = CGPoint(x: photos[k].origin.x + photos[k].width / 2, y: photos[k].origin.y + photos[k].imageHeight / 2)
            let proposed = LectureGrid.slot(at: center, in: lt.frames) ?? from
            let slot = !taken.contains(proposed) ? proposed : from
            if lt.frames.slots.indices.contains(slot), !taken.contains(slot) {
                fitPhoto(&photos[k], slot: slot, page: page)
                taken.insert(slot)
            } else {
                photos[k].slot = nil
            }
        }
    }

    /// « Sortir du cadre » : la diapo devient une photo libre (déplaçable, redimensionnable), décalée pour le montrer.
    func releaseFromSlot(_ id: UUID) {
        updatePhoto(id) { p in
            p.slot = nil
            p.origin = CGPoint(x: p.origin.x + 16, y: p.origin.y + 16)
        }
        commit()
        relayout()
        toast = "Diapo sortie de son cadre"
    }

    /// « Mettre dans un cadre » : photo libre d'une page à cadres → premier cadre libre de la page.
    func putInSlot(_ id: UUID) {
        guard let page = pageID(ofPhoto: id), let lt = slide(page)?.lecture else { return }
        let filled = filledSlots(page)
        guard let slot = (0..<lt.count).first(where: { !filled.contains($0) }) else { toast = "Tous les cadres de la page sont pris"; return }
        updatePhoto(id) { fitPhoto(&$0, slot: slot, page: page) }
        commit()
        relayout()
    }

    /// « Commencer le cours » : une page à cadres prête (cadres vides, « Diapo suivante »), affichée.
    func prepareLecturePage() {
        guard let template = lectureTemplate else { return }
        if let last = pageIDs.last(where: { slide($0)?.lecture != nil }), slide(last)?.lecture == template,
           LectureGrid.nextSlot(filled: filledSlots(last), count: template.count) != nil {
            if let i = indexOfPage(last) { scrollTo(i) }
            return
        }
        saveNow()
        guard let page = store.addLecturePage(to: docID, after: pageIDs.last, template: template, paper: lecturePaper) else { return }
        reload()
        if let i = indexOfPage(page) { scrollTo(i) }
    }

    #if DEBUG
    /// Tests de l'interface (simulateur sans caméra) : diapos d'exemple envoyées comme par la caméra du cours.
    func insertSampleSlides(_ n: Int) {
        let titles = ["La membrane plasmique", "Transport passif", "Pompe Na+/K+", "Endocytose"]
        for i in 0..<n {
            let size = CGSize(width: 1600, height: 900)
            let img = UIGraphicsImageRenderer(size: size).image { ctx in
                UIColor(red: 0.24, green: 0.2, blue: 0.38, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                NSAttributedString(string: titles[i % titles.count],
                                   attributes: [.font: UIFont.boldSystemFont(ofSize: 92), .foregroundColor: UIColor.white])
                    .draw(at: CGPoint(x: 100, y: 110))
                for j in 0..<3 {
                    NSAttributedString(string: "• Point \(j + 1) de la diapo \(i + 1)",
                                       attributes: [.font: UIFont.systemFont(ofSize: 62), .foregroundColor: UIColor(white: 0.92, alpha: 1)])
                        .draw(at: CGPoint(x: 120, y: 330 + CGFloat(j) * 120))
                }
            }
            if let data = img.jpegData(compressionQuality: 0.9) { addLectureSlide(data, autoCrop: false) }
        }
    }
    #endif

    /// La photo est sur une page à cadres (pour proposer « Mettre dans un cadre »).
    func isOnLecturePage(_ photoID: UUID) -> Bool {
        pageID(ofPhoto: photoID).flatMap { slide($0)?.lecture } != nil
    }

    // MARK: Volet IA (par page)

    var chatBusy: Set<UUID> = []

    func chat(_ page: UUID) -> [AIChatMessage] { slide(page)?.aiChat ?? [] }

    /// Ce que l'IA sait de la page : texte des diapos (ou du PDF), notes déjà rédigées, textes posés.
    func aiContext(_ page: UUID) -> String {
        guard let s = slide(page) else { return "" }
        var parts: [String] = []
        for p in pagePhotos[page] ?? s.photos {
            let t = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { parts.append(t) }
            for n in p.notes { parts.append("\(n.kind.title) : " + n.text.replacingOccurrences(of: "**", with: "")) }
        }
        let pdf = s.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isPDF, !pdf.isEmpty { parts.append(pdf) }
        for b in textBoxes[page] ?? s.textBoxes where b.ai != true { parts.append(b.plainText) }
        return parts.joined(separator: "\n\n")
    }

    static let chatSystem = """
    Tu es l'assistant pédagogique de Sidenotes. Un étudiant suit un cours et te pose une question sur la diapo \
    affichée. Réponds en français, clairement et simplement, en t'appuyant d'abord sur le contenu de la diapo. \
    Sois concis (moins de 150 mots, sauf si on te demande plus). Mets les mots-clés en **gras**. \
    Si la diapo ne permet pas de répondre, dis-le puis réponds avec tes connaissances.
    """

    /// Question à l'IA sur la page : la question et la réponse sont enregistrées dans le volet de la page.
    func askAI(_ question: String, page: UUID) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !chatBusy.contains(page) else { return }
        guard ReviewModel.aiAvailable else { toast = "Configure l'assistant IA dans Réglages"; return }
        saveNow()
        store.appendChat(AIChatMessage(role: .user, text: q), page: page, in: docID)
        chatBusy.insert(page)
        let context = aiContext(page)
        let history = chat(page).suffix(9).dropLast().map { ($0.role == .user ? "Étudiant : " : "Assistant : ") + $0.text }
            .joined(separator: "\n")
        let image = (pagePhotos[page]?.first).flatMap { UIImage(contentsOfFile: store.paths.photoCropped(docID, $0.id).path) }
        let prompt = "Contenu de la diapo :\n\(context.isEmpty ? "(pas de texte reconnu)" : context)\n\n"
            + (history.isEmpty ? "" : "Conversation précédente :\n\(history)\n\n") + "Question : \(q)"
        Task {
            defer { chatBusy.remove(page) }
            do {
                let r = try await AIText.complete(system: Self.chatSystem, prompt: prompt, image: image,
                                                  job: .action(.question, slideText: context, question: q))
                store.appendChat(AIChatMessage(role: .ai, text: r.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                                 page: page, in: docID)
            } catch {
                store.appendChat(AIChatMessage(role: .ai, text: "⚠️ " + error.localizedDescription), page: page, in: docID)
            }
        }
    }

    /// Réponse de l'IA posée sur la page, dans une zone de texte (sélectionnée : on la place où on veut).
    func insertAIText(_ text: String, page: UUID) {
        guard let s = slide(page) else { return }
        finalizeSelection()
        var box = TextBox(text: text, center: .zero, width: min(360, s.pageWidth - 2 * PageMetrics.margin), fontSize: 11,
                          colorHex: "#2B2F3A")
        box.autoFit = true
        box.ai = true
        box.center = CGPoint(x: s.pageWidth / 2, y: s.pageMinHeight * 0.6)
        startSelection(Selection(pageID: page, strokes: [], boxes: [box], images: [], bounds: .zero))
        commit()
        toast = "Posé dans la page · glisse pour placer"
    }

    func clearChat(_ page: UUID) {
        saveNow()
        store.clearChat(page: page, in: docID)
    }

    /// Tout le volet d'une page en texte (copier, exporter).
    func panelText(_ page: UUID) -> String {
        var out: [String] = []
        let n = (indexOfPage(page) ?? 0) + 1
        out.append("Page \(n)")
        for p in pagePhotos[page] ?? [] where !p.notes.isEmpty {
            out.append(Self.notesText(p.notes).replacingOccurrences(of: "**", with: ""))
        }
        for m in chat(page) {
            out.append((m.role == .user ? "❓ " : "💬 ") + m.text.replacingOccurrences(of: "**", with: ""))
        }
        return out.joined(separator: "\n\n")
    }

    /// Lecture du texte d'une diapo en arrière-plan, puis notes en marge automatiques.
    private func recognizeText(of id: UUID, image: UIImage) async {
        guard let cg = image.cgImage else { pendingOCR.remove(id); return }
        let text = await TextRecognizer.recognize(cg)
        pendingOCR.remove(id)
        guard photo(id) != nil else { return }
        // Le texte complet reste toujours enregistré (`ocrText` : recherche, IA, flashcards) ; le texte affiché peut
        // laisser de côté les étiquettes des schémas si on l'a choisi.
        let keep = keepSchemaText
        let shown = keep ? text : text.components(separatedBy: TextRecognizer.diagramMarker)[0]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        updatePhoto(id) { $0.text = shown; $0.ocrText = text }
        relayout()
        // Notes en marge automatiques (pas en mode Raccourcis : il ferait sortir de l'app à chaque photo).
        if autoAINotes, AIProvider.current != .shortcut, ReviewModel.aiAvailable {
            generateNotes(for: id)
        }
        nudgeCompanion(for: id)
    }

    // MARK: Compagnon (le petit trombone)

    struct CompanionNudge: Equatable { var photo: UUID; var message: String; var token: Int }
    /// Bulle du compagnon (nil : pas de bulle).
    var companionNudge: CompanionNudge?
    /// Dernière diapo ajoutée (prise, lue depuis la galerie, reçue de l'autre appareil) : ses options sont chez le compagnon.
    var companionPhoto: UUID?
    @ObservationIgnored private var lastNudge: Date = .distantPast
    @ObservationIgnored private var nudgeCount = 0

    /// Nouvelle diapo : le compagnon la retient et, de temps en temps seulement, propose une action dans une bulle.
    func nudgeCompanion(for id: UUID) {
        companionPhoto = id
        guard CompanionSettings.enabled, CompanionSettings.bubbles, let p = photo(id),
              Date().timeIntervalSince(lastNudge) > CompanionSettings.bubbleCooldown else { return }
        let describe = ["Tu veux décrire cette diapo ? :)", "Je t'explique cette diapo ? :)", "Des notes sur celle-ci ? :)"]
        var message: String?
        if p.notes.isEmpty, !pendingNotes.contains(id), !(autoAINotes && ReviewModel.aiAvailable) {
            message = describe[nudgeCount % describe.count]
        } else if !p.showText, !p.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = "J'ai lu le texte de la diapo. Je l'affiche ? :)"
        }
        guard let message else { return }
        lastNudge = .now
        nudgeCount += 1
        companionNudge = CompanionNudge(photo: id, message: message, token: nudgeCount)
    }

    /// Va à la diapo et la sélectionne (cadre, poignées, mini-barre).
    func revealPhoto(_ id: UUID) {
        finalizeSelection()
        guard let page = pagePhotos.first(where: { $0.value.contains { $0.id == id } })?.key,
              let photo = pagePhotos[page]?.first(where: { $0.id == id }) else { return }
        if let i = indexOfPage(page) { scrollTo(i) }
        pagePhotos[page]?.removeAll { $0.id == id }
        startSelection(Selection(pageID: page, strokes: [], boxes: [], images: [], photos: [photo], bounds: .zero))
    }

    /// Image simple sélectionnée → diapo : son texte est lu (et les notes en marge écrites), à la même place.
    func convertSelectedImageToSlide() {
        guard let sel = selection, sel.images.count == 1, sel.photos.isEmpty, sel.strokes.isEmpty, sel.boxes.isEmpty else { return }
        let img = sel.images[0]
        let url = store.pageImageURL(docID, img.id)
        guard let ui = UIImage(contentsOfFile: url.path), let data = ui.jpegData(compressionQuality: 0.9) else { return }
        let id = UUID()
        let paths = store.paths
        try? data.write(to: paths.photoOriginal(docID, id), options: .atomic)
        try? data.write(to: paths.photoCropped(docID, id), options: .atomic)
        var photo = SlidePhoto(id: id, origin: CGPoint(x: img.frame.minX, y: img.frame.minY), width: img.width,
                               aspect: img.aspect, quad: .full, detectedQuad: .full, enhance: false)
        photo.text = ""
        photo.showText = showSlideText
        selection = nil
        try? FileManager.default.removeItem(at: url)
        pagePhotos[sel.pageID, default: []].append(photo)
        pendingOCR.insert(id)
        drawingRevision += 1
        commit()
        relayout()
        Task { await recognizeText(of: id, image: ui) }
    }

    /// Mise en page des diapos : « sur la page affichée » (défaut), « sous le contenu, sinon nouvelle page » ou « une par page ».
    static let layoutKey = "slideLayout"
    /// « here » (défaut) : sur la page affichée ; « flow » : sous le contenu, sinon nouvelle page ; « perPage » : une par page.
    static var placement: String { UserDefaults.standard.string(forKey: layoutKey) ?? "here" }
    static var onePerPage: Bool { placement == "perPage" }

    /// Trouve où poser la photo selon le réglage (page affichée, sous le contenu, ou une par page).
    private func place(_ photo: inout SlidePhoto, preferring page: UUID) -> UUID {
        let m = PageMetrics.margin
        photo.origin = CGPoint(x: m, y: m)
        if Self.onePerPage { return placeOnOwnPage(&photo) }
        if Self.placement == "here", let slide = slide(page), !slide.isCover {
            // Sur la page affichée, toujours : sous le contenu s'il reste de la place, sinon en haut (par-dessus,
            // à replacer). La photo s'adapte à la page.
            let pageH = slide.pageMinHeight, pageW = slide.pageWidth
            photo.width = min(photo.width, pageW - 2 * m)
            if photo.frame.height > pageH - 2 * m {
                photo.width = max(120, photo.width * (pageH - 2 * m) / photo.frame.height)
            }
            var bottom: CGFloat = 0
            bottom = max(bottom, (pagePhotos[page] ?? []).map(\.frame.maxY).max() ?? 0)
            bottom = max(bottom, (pageImages[page] ?? []).map(\.frame.maxY).max() ?? 0)
            bottom = max(bottom, (textBoxes[page] ?? []).map { Self.frame(of: $0, pageHeight: pageH).maxY }.max() ?? 0)
            if let ink = inks[page], !ink.strokes.isEmpty { bottom = max(bottom, ink.bounds.maxY) }
            let y = bottom > 0 ? bottom + 24 : m
            photo.origin.y = y + photo.frame.height <= pageH - m ? y : m
            return page
        }
        guard let slide = slide(page), !slide.isCover else { return newPageFor(&photo, after: page) }
        let legacyContent = slide.hasPhoto || !slide.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if legacyContent { return newPageFor(&photo, after: page) }
        var bottom: CGFloat = 0
        bottom = max(bottom, (pagePhotos[page] ?? []).map(\.frame.maxY).max() ?? 0)
        bottom = max(bottom, (pageImages[page] ?? []).map(\.frame.maxY).max() ?? 0)
        bottom = max(bottom, (textBoxes[page] ?? []).map { Self.frame(of: $0).maxY }.max() ?? 0)
        if let ink = inks[page], !ink.strokes.isEmpty { bottom = max(bottom, ink.bounds.maxY) }
        let y = bottom > 0 ? bottom + 24 : m
        if y + photo.frame.height <= PageMetrics.minHeight - m {
            photo.origin.y = y
            return page
        }
        return newPageFor(&photo, after: page)
    }

    /// Une diapo par page, toujours à la suite (fin du carnet), toujours au même endroit : en haut, pleine largeur.
    /// La dernière page est réutilisée si elle est encore vierge.
    /// La photo s'adapte à la page (et pas l'inverse) : pleine largeur pour une diapo en paysage, plus étroite pour
    /// une photo en hauteur, pour que l'image ne dépasse pas la moitié de la page.
    static func fittedPhotoWidth(aspect: CGFloat, pageHeight: CGFloat = PageMetrics.minHeight) -> CGFloat {
        let maxImageHeight = (pageHeight - 2 * PageMetrics.margin) * 0.5
        return min(SlidePhoto.baseWidth, max(maxImageHeight * max(aspect, 0.25), 120))
    }

    private func placeOnOwnPage(_ photo: inout SlidePhoto) -> UUID {
        photo.origin = CGPoint(x: PageMetrics.margin, y: PageMetrics.margin)
        photo.width = Self.fittedPhotoWidth(aspect: photo.aspect)
        guard let last = pageIDs.last else { return newPageFor(&photo, after: UUID()) }
        if isBlank(last) { return last }
        return newPageFor(&photo, after: last)
    }

    /// Page vierge : pas une couverture, ni diapo, ni texte, ni encre, ni élément posé.
    private func isBlank(_ id: UUID) -> Bool {
        guard let s = slide(id), !s.isCover, !s.hasPhoto,
              s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, s.blocks.isEmpty else { return false }
        return (pagePhotos[id] ?? []).isEmpty && (pageImages[id] ?? []).isEmpty && (textBoxes[id] ?? []).isEmpty
            && (inks[id]?.strokes.isEmpty ?? true)
    }

    private func newPageFor(_ photo: inout SlidePhoto, after page: UUID) -> UUID {
        saveNow()
        guard let id = store.addPage(to: docID, like: page, after: page) else { return page }
        reload()
        photo.origin = CGPoint(x: PageMetrics.margin, y: PageMetrics.margin)
        return id
    }

    /// Recalcule la hauteur des pages (une photo agrandie peut allonger sa page).
    func relayout() {
        heights = pageIDs.map(measure)
        let old = origins, oldSize = totalSize
        computeOrigins()
        guard old != origins || oldSize != totalSize else { return }
        layoutRevision += 1                      // l'encre est par page : rien à déplacer
    }

    /// Modifie une photo, qu'elle soit posée sur la page ou dans la sélection.
    func updatePhoto(_ id: UUID, _ change: (inout SlidePhoto) -> Void) {
        if var sel = selection, let i = sel.photos.firstIndex(where: { $0.id == id }) {
            change(&sel.photos[i])
            selection = sel
            selection?.bounds = selectionBounds(of: sel)
            renderPreview()
        } else {
            for (page, list) in pagePhotos {
                if let i = list.firstIndex(where: { $0.id == id }) { change(&pagePhotos[page]![i]) }
            }
        }
        invalidateThumbnails()
        scheduleSave()
    }

    func photo(_ id: UUID) -> SlidePhoto? {
        selection?.photos.first { $0.id == id } ?? pagePhotos.values.flatMap { $0 }.first { $0.id == id }
    }

    /// Notes en marge (complément, réexplication, schéma, correction) : une seule requête IA par photo.
    func generateNotes(for id: UUID, kinds: [SideNote.Kind] = SideNotes.enabledKinds) {
        guard !pendingNotes.contains(id), !kinds.isEmpty, let p = photo(id) else { return }
        guard ReviewModel.aiAvailable else { toast = "Configure l'assistant IA dans Réglages pour les notes en marge"; return }
        pendingNotes.insert(id)
        invalidateThumbnails()
        let image = UIImage(contentsOfFile: store.paths.photoCropped(docID, id).path)
        let prompt = SideNotes.prompt(slideText: p.text, kinds: kinds)
        Task {
            defer { pendingNotes.remove(id); invalidateThumbnails() }
            do {
                let r = try await AIText.complete(system: AIPrompts.sideNotesSystem, prompt: prompt, image: image,
                                                  job: .sideNotes(slideText: p.text))
                if let note = r.modelNote, GeminiRouter.mode == .auto { toast = "Notes en marge · \(note)" }
                let notes = SideNotes.parse(r.text, kinds: kinds)
                let diagram = kinds.contains(.schema) && SideNotes.diagramMode != .explain ? SideNotes.parseDiagram(r.text) : nil
                guard !notes.isEmpty || diagram != nil else { toast = "Notes IA illisibles : réessaie depuis ✨ sur la photo"; return }
                updatePhoto(id) { $0.notes = notes; $0.diagram = diagram; $0.showNotes = true }
                if aiInPanel {
                    // Mode volet : les notes restent dans le volet IA, la page reste libre pour écrire.
                    updatePhoto(id) { $0.showNotes = false }
                } else if !notes.isEmpty {
                    // Les notes vont dans une zone de texte sous la photo (déplaçable, élargissable, police ajustée à la page).
                    placeNotesBox(for: id)
                }
                commit()
                relayout()
            } catch {
                toast = "Notes IA : \(error.localizedDescription)"
            }
        }
    }

    // MARK: Notes de l'IA en zone de texte

    /// Page qui porte cette photo (sélectionnée ou posée).
    private func pageID(ofPhoto id: UUID) -> UUID? {
        if let sel = selection, sel.photos.contains(where: { $0.id == id }) { return sel.pageID }
        return pagePhotos.first { $0.value.contains { $0.id == id } }?.key
    }

    /// Une zone de texte contient déjà les notes de cette photo ?
    func hasNotesBox(_ id: UUID) -> Bool {
        guard let page = pageID(ofPhoto: id) else { return false }
        return (textBoxes[page] ?? []).contains { $0.sourcePhoto == id && $0.ai == true }
            || (selection?.boxes ?? []).contains { $0.sourcePhoto == id && $0.ai == true }
    }

    /// Affiche ou retire la zone de notes de l'IA d'une photo (les notes restent enregistrées avec la photo).
    func toggleNotesBox(_ id: UUID) {
        guard let page = pageID(ofPhoto: id) else { return }
        if hasNotesBox(id) {
            textBoxes[page] = (textBoxes[page] ?? []).filter { !($0.sourcePhoto == id && $0.ai == true) }
            if var sel = selection { sel.boxes.removeAll { $0.sourcePhoto == id && $0.ai == true }; selection = sel }
        } else {
            placeNotesBox(for: id)
        }
        commit()
        relayout()
    }

    /// Texte de la zone de notes : un titre par note, puis ses puces (le gras de l'IA est gardé).
    static func notesText(_ notes: [SideNote]) -> String {
        notes.map { n in
            var lines = ["**✦ \(n.kind.title)**"]
            if n.showsDetailOnPage { lines.append(n.details) } else { lines += n.bullets.map { "• " + $0 } }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Notes de l'IA d'une photo → zone de texte juste sous la photo, de sa largeur.
    /// Largeur et position modifiables ; la police ne dépend que de la place restante dans la page.
    func placeNotesBox(for id: UUID) {
        guard let page = pageID(ofPhoto: id) else { return }
        updatePhoto(id) { $0.notesInBox = true; $0.showNotes = true }
        guard let p = photo(id) else { return }
        textBoxes[page] = (textBoxes[page] ?? []).filter { !($0.sourcePhoto == id && $0.ai == true) }
        let text = Self.notesText(p.notes)
        guard !text.isEmpty else { return }
        var box = TextBox(text: text, center: .zero, width: max(p.width - 12, 120),
                          fontSize: (max(SlidePhoto.captionSize * p.scale, 9) * 2).rounded() / 2, colorHex: "#2B2F3A")
        box.autoFit = true
        box.ai = true
        box.sourcePhoto = id
        let r = p.frame.rotatedBounds(p.rotation)
        box.center = CGPoint(x: r.midX, y: r.maxY + 12 + box.height(fontSize: box.fontSize) / 2)
        textBoxes[page, default: []].append(box)
        fitIntoPage(page, only: [box.id])        // photo en bas de page : la zone remonte dans la page
    }

    func togglePhotoNotes(_ id: UUID) {
        updatePhoto(id) { $0.showNotes.toggle() }
        commit()
        relayout()
    }

    func togglePhotoText(_ id: UUID) {
        updatePhoto(id) { $0.showText.toggle() }
        commit()
    }

    /// Après un nouveau rognage : nouvelle image, nouvelles proportions, texte relu si l'utilisateur ne l'avait pas modifié.
    func applyRecrop(_ id: UUID, from review: ReviewModel) {
        guard let cropped = review.cropped else { return }
        try? cropped.jpegData(compressionQuality: 0.88)?.write(to: store.paths.photoCropped(docID, id), options: .atomic)
        updatePhoto(id) { p in
            p.quad = review.quad
            p.enhance = review.enhance
            p.aspect = cropped.size.width / max(cropped.size.height, 1)
            p.version += 1
            if p.text == p.ocrText { p.text = review.text }
            p.ocrText = review.ocrText
        }
        if let page = pageID(ofPhoto: id), let slot = photo(id)?.slot {
            updatePhoto(id) { fitPhoto(&$0, slot: slot, page: page) }   // nouvelles proportions : réajustée au cadre
        }
        commit()
        relayout()
    }

    /// Réponses IA « ajoutées à la page » : posées sous la photo (zones de texte / images, déplaçables).
    func addAIBlocks(_ review: ReviewModel, below photoID: UUID) {
        guard let photo = self.photo(photoID),
              let page = pagePhotos.first(where: { $0.value.contains { $0.id == photoID } })?.key ?? selection?.pageID else { return }
        var y = photo.frame.maxY + 16
        var added: Set<UUID> = []
        for block in review.blocks {
            if block.kind == .image, let img = review.blockImages[block.id] {
                let id = UUID()
                store.writePageImage(img, id: id, in: docID)
                let w = min(photo.width, 360)
                let aspect = img.size.width / max(img.size.height, 1)
                pageImages[page, default: []].append(PageImage(id: id, center: CGPoint(x: photo.origin.x + w / 2, y: y + w / aspect / 2),
                                                               width: w, aspect: aspect))
                added.insert(id)
                y += w / aspect + 16
            } else {
                var box = TextBox(text: "**✦ \(block.title)**\n\(block.text)", center: .zero, width: photo.width - 12,
                                  fontSize: 11, colorHex: "#2B2F3A")
                box.autoFit = true                   // police ajustée pour tenir dans la page
                box.ai = true
                let h = Self.frame(of: box).height
                box.center = CGPoint(x: photo.origin.x + photo.width / 2, y: y + h / 2)
                textBoxes[page, default: []].append(box)
                added.insert(box.id)
                y += h + 12
            }
        }
        if !review.blocks.isEmpty { fitIntoPage(page, only: added); commit(); relayout() }
    }

    // MARK: Préférences d'outils

    @ObservationIgnored private var loadingToolPrefs = false

    private func savePrefs() {
        guard !loadingToolPrefs else { return }
        let d = UserDefaults.standard
        d.set(penStyle.rawValue, forKey: "tool.penStyle")
        d.set(penColors, forKey: "tool.penColors")
        d.set(penColorIndex, forKey: "tool.penColorIndex")
        d.set(penWidthIndex, forKey: "tool.penWidthIndex")
        d.set(highlighterColors, forKey: "tool.hlColors")
        d.set(highlighterColorIndex, forKey: "tool.hlColorIndex")
        d.set(highlighterWidthIndex, forKey: "tool.hlWidthIndex")
        d.set(eraserPartial, forKey: "tool.eraserPartial")
        d.set(eraserWidthIndex, forKey: "tool.eraserWidthIndex")
        d.set(shapeSnap, forKey: "tool.shapeSnap")
        d.set(penStabilization, forKey: "tool.penStab")
        d.set(penEngineOn, forKey: "tool.penEngine")
        d.set(penEngine.rawValue, forKey: "tool.penEngineChoice")
        d.set(gpenWidths.mapValues { $0.map(Double.init) }, forKey: "tool.gpenWidths")
        d.set(penStraight, forKey: "tool.penStraight")
        d.set(highlighterStabilization, forKey: "tool.hlStab")
        d.set(highlighterStraight, forKey: "tool.hlStraight")
        d.set(highlighterOpacity, forKey: "tool.hlOpacity")
        d.set(lassoShape.rawValue, forKey: "tool.lassoShape")
        d.set(true, forKey: "tool.v2")
        d.set(penPaletteID?.uuidString, forKey: "tool.penPalette")
        d.set(highlighterPaletteID?.uuidString, forKey: "tool.hlPalette")
        d.set(penWidths.map(Double.init), forKey: "tool.penWidths")
        d.set(highlighterWidths.map(Double.init), forKey: "tool.hlWidths")
        d.set(eraserWidths.map(Double.init), forKey: "tool.eraserWidths")
    }

    private func loadPrefs() {
        loadingToolPrefs = true
        defer { loadingToolPrefs = false; savePrefs() }
        let d = UserDefaults.standard
        let rawGPen = d.dictionary(forKey: "tool.gpenWidths") as? [String: [Double]] ?? [:]
        let wasFive = !d.bool(forKey: "tool.widths4")
        let oldPenIndex = max(0, min(4, d.integer(forKey: "tool.penWidthIndex") + (d.bool(forKey: "tool.widths5") ? 0 : 1)))
        let oldHLIndex = max(0, min(4, d.integer(forKey: "tool.hlWidthIndex") + (d.bool(forKey: "tool.widths5") ? 0 : 1)))
        let removePen = GPenTMath.removedPresetIndex(active: oldPenIndex)
        let removeHL = GPenTMath.removedPresetIndex(active: oldHLIndex)
        if wasFive {
            // Les anciennes préférences personnalisées restent récupérables.
            d.set(rawGPen, forKey: "tool.backup5.gpenWidths")
            if let a = d.array(forKey: "tool.penWidths") { d.set(a, forKey: "tool.backup5.penWidths") }
            if let a = d.array(forKey: "tool.hlWidths") { d.set(a, forKey: "tool.backup5.hlWidths") }
        }
        var storedGPenWidths: [String: [CGFloat]] = [:]
        for style in PenStyle.allCases {
            if let values = rawGPen[style.rawValue], (4...5).contains(values.count), values.allSatisfy({ $0.isFinite }) {
                let r = Self.gpenRange(style)
                let bounded = values.map { min(max(CGFloat($0), r.lowerBound), r.upperBound) }
                storedGPenWidths[style.rawValue] = GPenTMath.fourPresets(bounded, removing: removePen)
            }
        }
        // v2 : nouvelles valeurs par défaut (bille, gomme partielle, 8 couleurs) appliquées une fois.
        let v2 = d.bool(forKey: "tool.v2")
        if v2, let s = d.string(forKey: "tool.penStyle").flatMap(PenStyle.init(rawValue:)) { penStyle = s }
        if let l = d.string(forKey: "tool.lassoShape").flatMap(LassoShape.init(rawValue:)) { lassoShape = l }
        if d.object(forKey: "tool.penStab") != nil { penStabilization = d.double(forKey: "tool.penStab") }
        // Les anciennes préférences de moteur, y compris Natif, migrent vers GPen T.
        gpenWidths = storedGPenWidths
        penStraight = d.bool(forKey: "tool.penStraight")
        if d.object(forKey: "tool.hlStab") != nil { highlighterStabilization = d.double(forKey: "tool.hlStab") }
        highlighterStraight = d.bool(forKey: "tool.hlStraight")
        if d.object(forKey: "tool.hlOpacity") != nil {
            let opacity = d.double(forKey: "tool.hlOpacity")
            if opacity.isFinite { highlighterOpacity = min(0.85, max(0.1, opacity)) }
        }
        penPaletteID = d.string(forKey: "tool.penPalette").flatMap(UUID.init(uuidString:))
        highlighterPaletteID = d.string(forKey: "tool.hlPalette").flatMap(UUID.init(uuidString:))
        // Les anciennes couleurs par défaut sont remplacées ; les couleurs choisies sont gardées et complétées jusqu'à 8.
        if let c = d.stringArray(forKey: "tool.penColors"), !c.isEmpty, c != ["#1C1C1E", "#0A5BD7", "#D7263D"] {
            penColors = Swatches.filled(c, with: Swatches.penDefaults)
        }
        if !d.bool(forKey: "tool.hlFluo59") {
            // v1.0.59 : surligneurs fluo, une fois (les pastels restent dans la palette « Surligneurs doux »).
            d.set(true, forKey: "tool.hlFluo59")
            highlighterColors = Swatches.highlighterDefaults
            highlighterPaletteID = nil
        } else if let c = d.stringArray(forKey: "tool.hlColors"), !c.isEmpty, c != ["#FFE45C", "#8CE07A", "#7CCBFF"] {
            highlighterColors = Swatches.filled(c, with: Swatches.highlighterDefaults)
        }
        func widths(_ key: String) -> [CGFloat]? {
            guard let a = d.array(forKey: key) as? [Double], a.count >= 3 else { return nil }
            var w = a.map { CGFloat($0) }
            // Anciennes préférences à 3 épaisseurs → 5 (une plus fine, une plus épaisse ; les tiennes sont gardées).
            if w.count == 3, key != "tool.eraserWidths" { w = [max(w[0] * 0.5, 0.2)] + w + [w[2] * 1.6] }
            if key != "tool.eraserWidths" {
                w = GPenTMath.fourPresets(w, removing: key == "tool.hlWidths" ? removeHL : removePen)
            }
            let expected = key == "tool.eraserWidths" ? 3 : 4
            guard w.count == expected, w.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
            return w
        }
        // v1.0.59 : nouvelle échelle commune des épaisseurs (les anciennes valeurs n'avaient pas le même sens).
        let newScale = d.bool(forKey: "tool.widthScale59")
        if newScale, let w = widths("tool.penWidths") { penWidths = w }
        if newScale, let w = widths("tool.hlWidths") { highlighterWidths = w }
        if let w = widths("tool.eraserWidths") { eraserWidths = w }
        penColorIndex = min(d.integer(forKey: "tool.penColorIndex"), penColors.count - 1)
        highlighterColorIndex = min(d.integer(forKey: "tool.hlColorIndex"), highlighterColors.count - 1)
        if !newScale {
            penWidthIndex = 1; highlighterWidthIndex = 1
            d.set(true, forKey: "tool.widthScale59")
        } else if d.object(forKey: "tool.penWidthIndex") != nil {
            let i = d.integer(forKey: "tool.penWidthIndex")
            penWidthIndex = max(0, min(wasFive ? oldPenIndex - (oldPenIndex > removePen ? 1 : 0) : i, penWidths.count - 1))
        }
        if newScale, d.object(forKey: "tool.hlWidthIndex") != nil {
            let i = d.integer(forKey: "tool.hlWidthIndex")
            highlighterWidthIndex = max(0, min(wasFive ? oldHLIndex - (oldHLIndex > removeHL ? 1 : 0) : i, highlighterWidths.count - 1))
        }
        d.set(true, forKey: "tool.widths5")
        d.set(true, forKey: "tool.widths4")
        if v2 { eraserPartial = d.object(forKey: "tool.eraserPartial") as? Bool ?? true }
        if d.object(forKey: "tool.eraserWidthIndex") != nil { eraserWidthIndex = min(d.integer(forKey: "tool.eraserWidthIndex"), 2) }
        shapeSnap = d.object(forKey: "tool.shapeSnap") as? Bool ?? true
    }
}
