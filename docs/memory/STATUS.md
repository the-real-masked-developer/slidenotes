# État du projet

> Mémoire commune Claude + ChatGPT. À mettre à jour à chaque début et fin de travail.
> Légende : ✅ compilé · 📱 vérifié sur appareil par l'utilisateur · ⏳ en cours · ❓ à décider

## GPen T — 03/12/2026 (ChatGPT, `chatgpt/gpen-t`) ⏳
- L'utilisateur indique que le moteur Claude fonctionne mal et demande un troisième moteur indépendant (stylo + surligneur), sélection Natif/Claude/GPen T, cinq mines, stabilisation, maintien avec haptique, effacement gribouillé et lasso au moindre contact ; surligneur qui préserve l'encre.
- Base inspectée : main `2d901a5551f54dc08c0341f1f81e3bc25b71a7ae`. PR #32 distribution et #33 export GoodNotes séparées ; ne pas écraser les travaux concurrents. GPen T : capture UIKit dédiée, aperçu Core Animation vectoriel, lissage local borné, pression et formes, conversion d'un geste en PKStroke. Sélection des trois moteurs ; GPen T par défaut pour le tester. Cinq mines par type. Lasso géométrique commun, surlignage source-over sous l'encre. Les recouvrements s'additionnent entre gestes et lors de retours non locaux dans un même geste : détecteur par grille à pas constant, géométrie ronde et couches alpha, un PKStroke par geste. Rendu partagé aperçu/carnet/export/sélection, masque de gomme bitmap en fallback. Tests purs réussis (run 47122578238) ; compilation iOS et simulateur bloqués par le type Double? des rotations dans le lasso, converti explicitement en CGFloat dans le correctif suivant. Nouvelle CI et tests physiques nécessaires.

- 03/12/2026 : livraison demandée. Run 47135701553 en échec/annulations ; journaux de la tentative annulée indisponibles. Main a avancé avec PR #35 (`d9fcc0c`) ; intégration à deux parents, conservation des nouveautés Claude (couverture vectorielle/étiquette, galerie, compagnon, surligneur dans la barre flottante) et des tests des deux branches. Nouveau build commun requis, aucune publication GPen T confirmée.

## Retours v1.0.82 — 03/12/2026 (Claude, branche `claude/retours-1-0-82`, sur `claude/surligneur`) ⏳
- Compagnon : plus de capsule de fond (ombres légères) ; position libre retenue (`companion.posX/posY`, fractions de la zone) ; défaut à gauche, au milieu du vide entre l'écran et la page (`viewZoom` × largeur de page) s'il fait ≥ 38 pt ; interrupteur en haut de Réglages › App et dans ⋯ › Carnet.
- Couverture pixellisée : la page SwiftUI est agrandie par transformation (image). La couverture est maintenant rendue en PDF vectoriel (`CoverPDF`, `ImageRenderer` → `CGContext` PDF, mémorisé par clé) et affichée par `PDFTileView` sous un hôte transparent (`PageContent.coverDrawnBelow`), mise à jour dans `PageCell.place` quand la clé change. Les autres textes de page restent agrandis par transformation (à améliorer si besoin).
- Étiquette du titre : `ScanDocument.coverLabel` (optionnel, synchronisé, fusion `pick`), `CoverLabel` (card, capsule, tag, ribbon, outline, none), nil = « Auto » = rendu d'avant inchangé. Règles pures `CoverLayout` (QualitySupport, testées : AUTO-10). Choix avec aperçu : Nouveau carnet, Personnaliser, ⋯ › Carnet. Test d'interface `testCoverLabelChoice`.
- Vérifié : compilation + tests Swift verts (run 47122954262, 2e essai) ; tests de l'interface 15/15 (run 47123060455), dont `testCoverLabelChoice`, `testHighlighterInFloatingBar`, `testKeyboardOverflowKeepsEverything`. Capture : en simulé, la couverture s'affiche tuile par tuile la première seconde (dessin en tuiles, comme les PDF), puis complète.
- Galerie : `NSPhotoLibraryUsageDescription` ; `GalleryAccess` (état, demande, Réglages, accès limité) ; `GalleryPickerView` (grille PHAsset, vignettes à la demande, sélection numérotée ≤ 30, Aujourd'hui, diapos/images, observateur de changements) ; 🖼 l'ouvre sauf si accès refusé ou choix « sélecteur d'iOS » (`gallery.systemPicker`) ; Réglages › Photo › Galerie.

## Surligneur dans la barre flottante — 03/12/2026 (Claude, branche `claude/surligneur`) ⏳
- Demande : icône comme le modèle fourni (feutre biseauté penché, contour noir, bague grise, trait dessous), à la couleur du surligneur choisi ; surligneur dans la barre flottante.
- `Views/HighlighterIcon.swift` : `HighlighterPart` (corps, bague, pointe, trait, coordonnées du modèle 1254², recadrées), contour = chaque partie tracée en noir épais puis remplie. Rendu vérifié en image (jaune, rose, bleu).
- Barre du haut sans surligneur ; le stylo y reste allumé pendant qu'on surligne. Barre flottante : stylo / surligneur / gomme dans les modes stylo, surligneur et gomme (`penReturnButton`, `highlighterSwitch` : 1er toucher = surligner, 2e = options).

## Compagnon — 03/12/2026 (Claude, branche `claude/compagnon`, sur `claude/retours-pages`) ⏳
- Demande utilisateur : trombone animé avec des yeux, flottant, déplaçable, sur le côté par défaut ; bulles « Tu veux décrire cette diapo ? :) » pas tout le temps ; toucher = options de la diapo nouvellement créée.
- `Views/CompanionView.swift` : `PaperclipWire` (Shape, boîte 28×60), `PaperclipBuddy` (yeux, clignement, sourire), `CompanionOverlay` (bord droit/gauche + hauteur en `@AppStorage`, glisser = rangé sur le bord le plus proche, bulle `BubbleShape` 8 s, petit saut), `CompanionMenu` (popover : décrire, texte lu, corriger, rogner, IA, aller à la diapo ; bulles ; masquer). Réglages › App › Compagnon.
- Modèle : `companionPhoto` (dernière diapo), `companionNudge`, `nudgeCompanion(for:)` appelé en fin de `recognizeText` (toutes les photos) et à la réception d'une diapo (`integrateRemote`) ; au plus une bulle / 2 min ; message selon l'état (pas de notes → décrire ; texte masqué → l'afficher). `revealPhoto(_:)`.
- Batterie : aucune animation répétée ; un clignement toutes les 3,5–7 s (une tâche qui dort). Caché quand un volet (pages, IA) est ouvert.

## Retours pages — 03/12/2026 (Claude, branche `claude/retours-pages`, sur `claude/tests-auto`) ⏳
- Défauts : notes IA off (`SideNotes.autoEnabled`), retouche off (`enhanceByDefault`), texte de diapo non affiché (`photo.showText`), texte des schémas gardé (`ocr.schemaText`) ; surcharges par carnet `ScanDocument.showSlideText` / `schemaText` (synchronisées). `recognizeText` : `ocrText` = tout, `text` = sans la partie schéma si on ne la garde pas.
- Placement « here » par défaut (page affichée, sous le contenu sinon en haut ; jamais la couverture).
- **Pages de taille fixe** : `measure()` = `pageMinHeight`, sauf anciennes pages « diapo » (mesure SwiftUI), objets ou encre déjà plus bas (rien de caché). `fitIntoPage(page, only:)` à l'insertion, au dépôt de sélection, après la fin d'édition du texte d'une photo. `keepSelectionInPage()` dans `transformSelection` et `startSelection` (collage).
- `applySelectionTransform` en `sx`/`sy` : poignées au milieu des côtés (photo/image : `aspect` modifié ; zone de texte : largeur + `TextBox.boxHeight`, police inchangée ; tableau : largeur seulement). `TextBox.boxHeight` (optionnel) = hauteur minimale, jamais sous le texte ; poignée ↕ dans l'outil Texte. Nouvelles zones (outil Texte, collage) en `autoFit`.
- Mini-barre et poignées gardées dans la page (`SelectionLayer.chrome`, `inside`) : hors de la page, l'hôte SwiftUI ne reçoit pas les touchers. Mini-barre mesurée et réduite si plus large que la page. Pivoter du côté opposé à la mini-barre.
- Défiler avec un objet sélectionné : glisser de lasso seulement avec l'outil Lasso ; cadre de sélection et poignées en `DragGesture(minimumDistance: 0)` → `model.setObjectDrag(true)` coupe `panGestureRecognizer` (rétabli à la fin, à la désélection, et par sécurité dans `applyTool`).
- Détection : `SlideShape.score` (forme 16:9/16:10/4:3, taille, régularité, pas le cadre de la photo ; testé en CI), 10 candidats, taille min 0,08 (photo) / 0,1 (vidéo), rectangles + segmentation notés ensemble.
- Retouche : filtres auto sans `CIVibrance`/`CIFaceBalance`/balance des blancs, saturation 1.
- Dézoom jusqu'à 0,22 × la largeur ajustée.
- BUG trouvé par les tests de l'interface : un carnet créé en « Écriture clavier » avait sa 1re page `paper == nil` → `isKeyboard` faux → pas d'éditeur. Corrigé à la création + `repairKeyboardPages` à l'ouverture.
- Tests de l'interface (run 47106076517, avec le compagnon) : 12/13 OK, dont `testKeyboardFastTypingNoRollback` (pas de retour en arrière en simulé) et `testDrawUndoRedo`. Échec restant : le débordement tapait dans `textViews.firstMatch` = zone du clavier système → identifiant `keyboard.editor`, frappe via `app.typeText`. Prudence : `syncStyle` n'écrit plus `typingAttributes` pendant une saisie marquée (suggestion/correction) ni s'il ne change pas.
- Tests de l'interface (run 47088927697) : 8/12 OK ; échecs dus à ce bug (3 tests clavier) et au test de dessin (outil Stylo déjà choisi → menu ouvert ; couverture). Tests rendus robustes (`editor.undo`/`editor.redo`, sans couverture, trait `isSelected`). Le « rollback » à la frappe reste à confirmer par ces tests.

## Mode cours — 03/12/2026 (Claude, branche `claude/mode-cours`, sur `claude/avant-livraison`) ⏳
- Choix de l'utilisateur : iPhone sur support (scénario principal), aussi PDF du prof et iPad seul ; les deux mises en page ; notes IA dans un volet latéral par page (conversation, copier/exporter), désactivable ; sur l'iPhone aussi un mode « quand je veux » et le rognage automatique activable.
- `LectureModeSheet`, `LectureCameraView` (CameraService `continuous` : 4 analyses/s, empreinte 24×16 de la diapo, `SlideChange.differs` testé en CI ; écran assombri après 20 s en continu, verrouillage désactivé), `LectureAIPanel` (volet à droite, `Slide.aiChat` fusionné par élément).
- `addLectureSlide(data, autoCrop:)` : nouvelle page lignée à la fin (paysage si « side »), photo placée, OCR, texte en `TextBox` à droite (side), enregistrement immédiat pour une réception rapide sur l'iPad. `ScanDocument.lectureLayout` / `aiInPanel` synchronisés. Bandeau « Nouvelle diapo reçue · Voir » dans `integrateRemote`.
- À vérifier sur appareils : délai iPhone → iPad (synchro iCloud, sondage 4 s quand les deux sont ouverts), anti-doublon en salle, batterie sur 2 h.

## Avant livraison — 03/12/2026 (Claude, branche `claude/avant-livraison`, inclut `claude/traits-et-notes`) ⏳
- RÉGRESSION (depuis v1.0.58) : un toucher sur un carnet ouvrait la sélection multiple. Cause : `LongPressGesture.sequenced` → `.first(true)` arrive dès que le doigt se pose ; je l'utilisais comme « appui long réussi ». Corrigé partout (accueil, volet des pages, couleurs) : seulement `.second(true, …)`, et `@GestureState` (volet, couleurs) remis à zéro tout seul. Voir [REGRESSION_CHECKLIST.md](REGRESSION_CHECKLIST.md).
- Traits qui disparaissent : en plus du gribouillage, `applyTool`/`show` réassignaient outil, encre et types de toucher à chaque mise à jour (OCR, notes IA, enregistrement) → peut interrompre un trait. Désormais écrits seulement s'ils changent (`sameTool`, `sameInk`).
- Copier / couper / coller (`ClipPayload` JSON + fichiers, plus PNG et texte pour les autres apps). Annuler 2 doigts / rétablir 3 doigts (`gesture.tapUndo`). Notes IA par carnet (`ScanDocument.aiNotes`, synchronisé). Mini-barre, poignées, barre de tableau et poignées de texte à l'échelle 1/zoom.
- Tests automatiques ajoutés (CI) : `WidthScale`, `InkMath` (points figés), `ScribbleShape`, `ReorderMath` (dans `QualitySupport.swift`, utilisés par l'app).
- Proposition « Mode cours » envoyée à l'utilisateur (`PROPOSAL_MODE_COURS.md`), en attente de validation.

## Traits effacés, épaisseur, notes IA en zone de texte — 03/12/2026 (Claude, branche `claude/traits-et-notes`) ⏳
- Traits qui disparaissaient (les deux moteurs) : `Scribble.isScribble` trop permissif (5 inversions de ±12 % suffisaient : l'écriture liée passait). Nouveau critère : ≥ 8 balayages couvrant ≥ 55 % de l'étendue (hystérésis 25 %), longueur > 6× l'étendue, zone allongée ; effacement si ≥ 75 % du trait est sous le gribouillage ; toast ; réglage `ink.scribbleErase`.
- Épaisseur aperçu ≠ trait final : l'aperçu PenEngineV3 est désormais dessiné par PencilKit dans la toile `capture` (même géométrie que `ink`), morceaux figés de 64 points + fin vivante ; surligneur en un seul trait (transparence), toile en « produit ». Calque vectoriel supprimé.
- Notes de l'IA → `TextBox` (`ai`, `autoFit`, `sourcePhoto`) sous la photo ; `SlidePhoto.notesInBox` masque les cartes (le schéma refait reste sous la photo). `TextBox.fitted(pageHeight:)` : haut fixe, police réduite seulement si la zone dépasse le bas de la page (min 6). Sélection au toucher (mode objet), coins = largeur (police inchangée). Réponses de l'assistant ajoutées à la page : mêmes zones.

## Texte d'une photo à part — 03/12/2026 (Claude) ✅ livré en v1.0.68 (PR #27, run 47058044383)
- `SlidePhoto.textSize` / `notesSize` (pt, optionnels, décodage tolérant ; nil = automatique). `fontSize` = texte de la diapo, `notesFontSize` = notes ; `autoSize` n'ajuste que la partie automatique. Sélection d'une photo seule non pivotée : poignées verticales à droite de chaque bloc (×2 par 150 pt), panneau `PhotoTextSizePanel` (curseurs 5…48, Automatique). `updateSelectedPhoto` met à jour aperçu et cadre.

## Import PDF — 03/12/2026 (Claude) ✅ livré en v1.0.66 (PR #26, run 47054581717)
- Causes probables : copie silencieuse ratée (fichier iCloud non téléchargé, `try?`), deux `.fileImporter` imbriqués dans la bibliothèque, extraction PDFKit page par page sur le fil principal (gel / arrêt par iOS sur gros PDF), pages floues (contenu SwiftUI agrandi par transformation).
- `Services/PDFImporter.swift` : copie coordonnée (`NSFileCoordinator`), extraction hors fil principal (`Task.detached`), page copiée en vectoriel par CoreGraphics remise à l'endroit, secours en image, texte PDFKit, OCR Vision si PDF scanné, progression. `importPDF` / `insertPDF` asynchrones.
- Un seul `.fileImporter` dans la bibliothèque (`importIsPDF`). Affichage : `PDFTileView` (CATiledLayer, garde le `CGPDFDocument`) sous le contenu, hôte SwiftUI transparent (`pdfDrawnBelow`) ; exports et miniatures inchangés.

## Texte sous les photos — 03/12/2026 (Claude, même branche) ✅ livré en v1.0.64 (PR #25, run 47023932290)
- Cause : `SlidePhoto.fontSize` lisait `keyboard.size`, gonflée par l'ancien bug des styles (doublement). Nouveau réglage `photo.captionSize` (11 pt, 8…16) × `scale` de la photo ; ajustement automatique (hauteur ≈ taille², 3 itérations) pour que texte + notes tiennent dans une page à l'échelle de la photo, minimum 6 pt, jamais de texte coupé. Cache de mesures verrouillé. `keyboard.size` > 36 remise à 14.

## PenEngineV3 et surligneur — 03/12/2026 (Claude, même branche `claude/clavier-moteur`) ✅ livré en v1.0.64 (PR #25, run 47023932290)
- Coût par image constant : rééchantillonnage incrémental (`rs`, `rsCarry`), points figés (`frozen`) dès qu'ils sont à plus de `settle = radius + 20` pas de la pointe (fenêtres de lissage, pression ±15, plume ±11 couvertes : valeurs identiques d'une image à l'autre), calques vectoriels figés par tranches de 48 points + un calque « queue ». Groupe à opacité de groupe pour le surligneur.
- Plume : bec biseauté (azimut si inclinaison active, sinon −45°), attaque douce plume/pinceau. Calibration d'encre faite au démarrage.
- Surligneur en mode « produit » (demande utilisateur : colorer l'écriture sans la masquer) : la toile modifiable `ink` n'affiche que l'écriture ; les surligneurs (`InkOrder.isHighlight` : `.marker` ou `.monoline` transparent) sont affichés par `PageCell.marks` (PKCanvasView non interactive, z 12, `compositingFilter = "multiplyBlendMode"`), masquée et sans filtre s'il n'y en a pas (énergie). `PageInkView.marks` garde les surligneurs mis de côté ; `full()` les remet avant d'enregistrer. Gomme : tout réuni dans `ink` (rechargement au changement d'outil). Papier Nuit : pas de produit, `marks` sous l'encre (z 9). Aperçu du trait : groupe en « produit ». Export : image des surligneurs en `.blendMode(.multiply)`.
- `InkOrder.layered` (surligneurs puis écriture) à la fin d'un trait, au dépôt d'une sélection, en recoloriage (transparence gardée). Fusion iCloud par empreinte : réordonner ne perd rien.
- Couleurs fluo par défaut (remplacement unique `tool.hlFluo59`), palette « Surligneurs doux », opacité 0,6.
- À vérifier sur appareil : `compositingFilter` appliqué à toute la toile `marks` (rendu en groupe).

## Clavier et moteur — 03/12/2026 (Claude, branche `claude/clavier-moteur`, inclut `claude/menu-accueil`) ✅ livré en v1.0.64 (PR #25, run 47023932290)
- Bug styles : `applyRichStyle` enregistrait la taille courante comme taille de départ (`keyboard.size`), base des styles → Titre doublait à chaque fois et n'était plus reconnu. Retiré ; taille de départ bornée à 36.
- Taille du texte : curseur dans la barre (6…96) + `TextSizePanel` (tailles prêtes).
- PenEngineV2 : plus de filtre One Euro en direct (latence). Rééchantillonnage 1 pt d'écran + moyenne gaussienne centrée (σ = lissage × 10 pt d'écran), fenêtre resserrée aux extrémités (pointe fixe). Aperçu vectoriel `CAShapeLayer` (`PageCell.live`) en coordonnées d'écran ; trait final encre `.pen` avec épaisseurs par point (÷ `InkCalibration.ratio`). Bille / plume (bec biseauté) / pinceau (pression) / surligneur. Par défaut (clé `tool.engineReset59`).
- Échelle d'épaisseurs commune (`standardPenWidths` 0,5…3,5 ; surligneur 5…30), plage 0,1…60, curseur logarithmique (`WidthScale`), remise à l'échelle une fois (`tool.widthScale59`).
- À vérifier sur appareil : performances de l'aperçu sur de très longs traits, rendu de l'encre `.pen` identique à l'aperçu.

## Retours v1.0.56 — 03/12/2026 (Claude) ✅ livré en v1.0.58 (PR #23, run 47013905808)
- Fenêtres claires forcées en mode clair (`lavenderPanel`) : texte blanc invisible en mode sombre (Nouveau carnet, Couverture).
- `CoverThumb` : miniature de couverture rendue à la taille d'une page puis réduite (l'ancienne réduisait une vue déjà petite → minuscule et non touchable). `contentShape` sur les vignettes.
- Explorateur de dossiers : `FolderPicker` présente `UIDocumentPickerViewController` directement en UIKit (plus de feuille SwiftUI fermée/rouverte, plantage iPad paysage). `DataFolderAction` attend la fin d'une sauvegarde (avant : `fileWriteUnknown` si une sauvegarde tournait juste après le choix du dossier de sauvegarde) et affiche le chemin choisi. Premier lancement : Bibliothèque + Sauvegardes, bouton Terminer.
- Moteur : toile d'aperçu avec la même géométrie zoomée que la toile de la page (avant : échelle 1 + transformation → crénelage pendant le tracé). Largeur native = largeur ÷ `InkCalibration.ratio` (mêmes épaisseurs entre moteurs). Natif par défaut (réinitialisé une fois, clé `tool.engineReset57`).
- Réorganisation maison (appui long + glisser, trait d'insertion) : couleurs de la barre flottante, pages du volet ; accueil : glisser sur un dossier / zone « sortir du dossier ». Favori : cœur rose (`FavoriteBadge`).
- À vérifier sur appareil : qualité de bille/plume avec PenEngineV1, gestes dans les listes défilantes.

## Retours v1.0.53 — 03/12/2026 (Claude) ✅ livré en v1.0.56
- Renommage complet en **Sidenotes** demandé par l'utilisateur (« supprime toute notion de slidenotes… ; je n'ai encore rien enregistré ») : dossier `Sidenotes/`, cible et schéma Xcode `Sidenotes`, `Sidenotes.ipa`, bundle `com.monnom.sidenotes`, UTType `com.monnom.sidenotes.notebook`, extension `.sidenotes`, schéma d'URL `sidenotes://`, service Keychain `Sidenotes`. Le dépôt GitHub garde son nom `slidenotes` (URL de mise à jour inchangée). L'ancienne app ne se met pas à jour vers la nouvelle : nouvelle installation, clés API à ressaisir.
- Choix des dossiers corrigé : la bibliothèque vit **directement** dans le dossier choisi (plus de sous-dossier « … Library » créé à l'intérieur, cause du « mauvais dossier »). Anciens réglages avec signet parent toujours lus. Description des dossiers « parent › nom ».
- Nouveau carnet : grande fenêtre (`.presentationSizing(.page)` iOS 18), aperçus en vignettes (`Views/NotebookDesigner.swift`). Accueil : ⋯ en haut à droite, étoile en haut à gauche, `CoverCustomizer` visuel. ＋ des onglets : dossiers/sous-dossiers, recherche globale, import PDF.
- Mode Objet indépendant du lasso, rotation des objets, tableaux (glissé, en-tête/couleurs/bordures, partout), sélecteur Natif/PenEngineV1, aperçu visible, ajustement de forme sans lever, 5 épaisseurs + curseur, mine 0,1, palettes 2026, undo/redo (instantanés, grisés), saisie rapide sans retour en arrière, sauts de page/section + 3 tables des matières, photo ajustée à la page, « Comme cette page », barres flottantes grises, onglets, croix et autosave 3 s façon GoodNotes.
- PR #22 fusionnée (771473e), run 47005846794 vert (build, verify-artifact, release). Release v1.0.56 publiée avec `Sidenotes.ipa`. Tests sur iPhone/iPad à faire (supprimer l'ancienne app avant installation).

## Correctif Données — 01/12/2026 (ChatGPT)
- Audit global demandé par l'utilisateur : lot stockage sur PR #15. Écritures contrôlées et erreurs remontées, réessai des données en mémoire (pas encore de journal durable), conservation des médias retirés (pas de collecte automatique avant conception validée), copies de récupération des versions iCloud, duplication PDF/médias, validation minimale des archives, import PDF sans page silencieusement sautée, Keychain mis à jour sans suppression préalable, cache PDF limité. Sauvegardes ordinaires dans Sauvegardes si dossier choisi = bibliothèque ; snapshot complet avant mise à jour toujours distinct. Les anciennes archives avec identifiant abrégé restent intactes. Tests sur appareil et nouveau build nécessaires. Conflits de texte simultanés, écritures médias restantes, restauration des versions de conflit, stockage asynchrone et migration entièrement transactionnelle restent ouverts.
- Run 46634797352 : échec Swift dans AIPanel.swift:93, appel SettingsView() sans les nouveaux paramètres. Le panneau IA conserve tous les onglets ; opérations de données désactivées depuis un carnet, indication de revenir à la bibliothèque. Vérification également dans LibraryStore avant changement de racine. Rotation des sauvegardes par copie disque plutôt que chargement supplémentaire de l'ancienne archive en RAM. Nouveau build requis.
- Retours utilisateur : « Déplacer vers iCloud », « Choisir un dossier hors de l'app », « Sauvegarder maintenant » plantent. Issue #10 liée. Cause exacte non confirmée sans journal iOS. Branche `chatgpt/data-settings-fix` basée sur main 76d99fc (dernière livraison Claude conservée).
- Sélecteur UIKit de dossier présenté après fermeture de la feuille Réglages, puis retour dans Données ; erreurs affichées. Sauvegardes sérialisées, bouton désactivé pendant l'opération ; fichiers référencés obligatoires vérifiés dont PDF ; copie de bibliothèque avant bascule, accès de l'ancien dossier conservé pendant la copie. Si un carnet de destination diffère, refus conservateur au lieu d'écrasement ; source intacte. Aucune fusion automatique des conflits de migration ajoutée. Compilation et tests physiques à réaliser. Le traitement des archives volumineuses et les autres risques SyncEngine restent à auditer.

- Run 46640354289 : compilation et intégrité réussies sur 9c16d64. Réconciliation avec main f2d50cd sans écraser les nouveautés de Claude ; nouveau build requis. Claude travaille sur claude/retours-v38 (ab192b0), changements d'accueil et de réglages à intégrer ultérieurement avec ce correctif.

## Audit global — lot IA/révisions (ChatGPT)
- Suivi exhaustif par familles et IDs de l'audit : [QUALITY_AUDIT.md](QUALITY_AUDIT.md). Lot Données fusionné c7eb208, pipeline main 46654402380 lancé. Premier build IA 46653265984 échoué sur processingError absent (corrigé). Tests Swift Foundation ajoutés sur les fonctions réellement utilisées (découpage sans perte et destinations de sauvegarde), exécutés localement sous Linux avec succès ; macOS CI à vérifier. Aucun test sur appareil ni suite XCTest complète.
- Note Claude → ChatGPT relue dans PR #15 (commentaire 7311747533) : sous-dossier Sauvegardes aussi pour un dossier de carnet, et sauvegarde automatique à vérifier sur appareil après crash. Extension réalisée ; erreurs OCR visibles dans PageEditorView. Claude travaille sur retours-v38 (505ca4e), capture PencilKit native, accueil, palettes, papier Nuit, réglage capture auto par défaut. Ne pas écraser ces changements. Publication demandée sans nouvelle confirmation ; seuls les lots compilés peuvent être fusionnés. Aucun résultat de test physique disponible.
- Branche `chatgpt/quality-learning`, basée sur PR #15 compilée (run 46651994310), PR empilée vers cette branche. Traitement intégral par lots des flashcards, sauvegarde de progression, validation des cartes et export, OCR/recadrage ReviewModel, consentement GitHub secours, refroidissement 429 60 s au lieu de bloquer la journée, catalogue par fournisseur, clé Gemini hors URL, Raccourcis délai 180 s et presse-papiers image local expirant, cache de miniatures, manifeste connu conservé. Ne pas modifier le moteur LiveInk ni les travaux Claude retours-v38. Reste notamment la couverture OCR du carnet, annulation des tâches IA, quotas exacts et coût par modèle, protection du presse-papiers texte, qualité scientifique à mesurer. Build et tests physiques à réaliser.

## Intégration commune — 01/12/2026 (ChatGPT + Claude)
- Demande utilisateur : réunir les travaux Claude et ChatGPT, compiler ensemble puis publier sans nouvelle confirmation. Version stable 1.0.44 publiée (run 46654402380, cinq assets présents). PR #15 fusionnée c7eb208. PR #17 verte (46655028700, f1a0e68) et PR #18 verte (46654678770, 706d16d), signature #14 incluse. Base de livraison `chatgpt/integration-qualite-v38` ; les deux travaux sont conservés, la fusion des zones LibraryView/SettingsView et documentation est explicite. Nouvelle CI intégrée requise avant publication ; validation iPad/iPhone toujours nécessaire.
- Note Claude #15 (7311747533) : sous-dossier Sauvegardes pour racine ou dossier carnet ; inclus et testé dans #17. Anciennes assertions de performance non mesurées restent des objectifs.
- Identité officielle Sidenotes — « Make knowledge yours. » ; aucun changement d'icône ni bundle.

## Validation de livraison — 01/12/2026
- Feu vert utilisateur pour fusion et première publication. Run 46612246951 (commit 4be4c06ff9fc8fd2f1bbcc6e20edaec6d327b744) : build macOS et verify-artifact Linux réussis, tous les contrôles d’icônes, de versions, de métadonnées et de SHA-256 passés ; release ignorée car branche. Artefact 15468217714.
- PR #1 contient déjà #9 ; intégrer la mémoire et les références historiques de #8 sans remplacer le code ni les décisions récentes. Cette intégration est documentaire uniquement. Publication automatique après fusion main ; à confirmer via le résultat réel du job release. Tests sur appareils toujours nécessaires.
- [Veille et historique des propositions graphiques](DESIGN_TRENDS.md) conservés, avec [maquette approuvée](../design/approved/knowledge-flow-appearance.html).

## Apparence — 01/12/2026 (ChatGPT)
- Demande et maquette validées : trois palettes Knowledge Flow, finition verre, Lavande par défaut ; thème système/clair/sombre et sélection d'icône indépendants, choix local par appareil. Branche `chatgpt/appearance-icons`, basée sur main ae449b58216f1e65ae3af97ad472f1ec61b3b11a.
- Implémentation : `AppearanceSection.swift`, préférence `AppTheme`, catalogue généré par `scripts/render_app_icons.swift` avant XcodeGen, contrôle du plist après build. Aucun changement de Bundle ID, stockage, papiers, palettes de stylos ou logique Claude. PNG aplatis en finition verre ; rendu optique multicouche Icon Composer non implémenté.
- Compilation PR #9 réussie (run 46610323632) ; sélection sur iPhone/iPad signé SideStore non encore vérifiée ; vérifier aussi les variantes d'écran d'accueil iOS, le retour à Lavande et la persistance du thème, sans perte de données. Le quatrième logo évoqué antérieurement n'est pas ajouté sans référence exacte validée.

## Travaux en cours
- **02/12/2026 — Livré v1.0.53** (PR #21) : Sidenotes, moteur d'écriture maison v3, formes/gribouillage, tableaux, volet des pages, onglets, page clavier, couvertures, détection, batterie. ✅ compilé et publié (run 46995029115) ; 📱 à vérifier.
- Claude : gros lot de retours v1.0.50 (`claude/retours-v50`) : nom Sidenotes, moteur d'écriture maison v3, formes, gribouiller pour effacer, surligneur rond, sélection multiple à l'accueil, tableaux, volet des pages (paires, marque-pages, options), onglets, page clavier (thèmes, curseurs, corrections), couvertures, détection (toucher pour viser, mode Sélection), batterie. ⏳ compilation puis 📱. Note ChatGPT : le titre des releases et le nom du catalogue SideStore disent encore « Sidenotes » (domaine distribution).
- **02/12/2026 — Livré v1.0.50** (PR #20, inclut #19 = #18 + #17 + #14) : trait PencilKit natif lissé, accueil, icônes vétérinaires, styles, palettes, audit qualité ChatGPT, signature, détection des diapos stable. ✅ compilé et publié (run 46981057207) ; 📱 à vérifier. Installation : Sideloadly (l'utilisateur n'utilise plus iloader après le blocage de son compte Apple).
- Claude : détection des diapos plus stable + capture auto ≈ 1 s (`claude/detection-diapo`, basée sur la PR #19). ⏳ compilation puis 📱.
- Claude : retours sur v1.0.38 (`claude/retours-v38`) : capture native PencilKit + lissage (épaisseur identique, traits qui disparaissaient), sélection rattachée à la page d'arrivée, image sans lasso ni lecture du texte (option Lire le texte), accueil (boutons directs, icônes vétérinaires, flashcards), styles de paragraphe et aperçu des polices, papier Nuit et aperçus, palettes (groupes, balayage, réorganisation), ✋ seulement sans Pencil, capture auto par défaut. Sauvegardes (« Sauvegardes » si même dossier que la bibliothèque) : demandé à ChatGPT sur la PR #15. ✅ Compilation branche réussie (46654678770) ; intégration commune en cours ; 📱 à vérifier.
- **01/12/2026 — Livré v1.0.38** (PR #16) : retours sur v1.0.34 (barre lavande, onglets, fenêtres maison, palettes, texte de diapo sur place, corrections du trait). ✅ compilé et publié (run 46642396744) ; 📱 à vérifier.
- Claude : retours utilisateur sur v1.0.34 (`claude/retours-carnet`) : barre lavande + onglets type navigateur, fenêtres maison unies, couleurs/palettes (copie personnelle automatique), édition du texte de diapo sur place, toucher au doigt sur une diapo, texte à taille fixe, retour à la ligne des pages clavier, centrage au dézoom, plus de sortie par pincement/glissement, aperçu du trait calibré, empreinte de trait tolérante (traits qui disparaissaient). ⏳ compilation puis 📱 à vérifier. Évite `LibraryView`/`SettingsView` (PR #15 de ChatGPT en cours).
- **01/12/2026 — Livré v1.0.34** (PR #13, inclut #11) : toile par page, stabilisation en temps réel, outils, pages/onglets, écriture clavier, import PDF, accueil, réglages en onglets. ✅ compilé et publié (run 46632092769) ; 📱 tout reste à vérifier sur appareil.
- Claude : **une toile PencilKit par page** (`claude/toile-par-page`, basée sur la PR #11), pour que l'ajout d'un trait stabilisé ne dépende plus de la taille du carnet. ⏳ compilation puis 📱 à vérifier (écriture, zoom net, défilement, gomme, lasso, annuler, synchro).
- Issue #10 (sélecteur de dossier vide sur iPad, Réglages) : cause non confirmée, aucun correctif tant que le diagnostic sur appareil (Fichiers › iCloud Drive) n'est pas fait.
| Qui | Sujet | Branche / PR | État |
|---|---|---|---|
| ChatGPT | Distribution SideStore, versioning automatique, updater natif (Liquid Glass), protection des données pendant les mises à jour | `feature/sidestore-distribution`, PR #1 | ✅ Build commun précédent réussi (46610696440) ; modernisation CI validée (46612246951) ; première publication à confirmer |
| ChatGPT | Accompagnement de l'installation sur l'iPhone de l'utilisateur | — | ⏳ |
| Claude | Lots A à D (une seule branche, une seule compilation à la demande de l'utilisateur). A : outils d'écriture (barre fixe + barre flottante, bille par défaut, gomme partielle, lasso libre/rectangle, stabilisation, surligneur lignes droites, 8 couleurs, galerie, bulles d'aide) + correctif touchers des pages (poignées/mini-barre de la photo) + texte reconnu modifiable d'un toucher. B : onglets, volet des pages (multi-sélection, export, pivoter, supprimer, réordonner), paysage, défilement horizontal, tirer pour créer, type de page retenu. C : pages « écriture clavier » (texte riche, coulée de page en page), 14 polices (couverture aussi). Stabilisation en temps réel (issue #12, rapport ChatGPT) + enregistrement allégé. E : import PDF (accueil → nouveau carnet découpé page par page avec couverture en option ; carnet → pages après la page affichée). D : favoris, création dans un dossier (« sous-documents » interprétés comme sous-dossiers, réponse de l'utilisateur non reçue), réglages en onglets | `claude/outils-ecriture` | ⏳ compilation puis 📱 à vérifier |
| Claude | Choix automatique Gemini Flash / Flash-Lite | PR #4 | ✅ Fusionnée le 01/12/2026 (nouvelle version demandée par l'utilisateur) ; 📱 à vérifier |
| Claude | Mise en place de la mémoire commune (`AGENTS.md`, `docs/memory/`) | `claude/memoire-commune`, PR #2 | Fusionnée dans `main` le 01/12/2026 |

## Point de reprise distribution — 01/12/2026 (ChatGPT)
- Demande utilisateur : versioning automatique, IPA dans GitHub Releases, catalogue SideStore pour les amis, updater Liquid Glass, sauvegarde préalable et contrôle des accès après mise à jour, renouvellement de signature avec le moins d'interventions possible. Répartition acceptée : Claude gère le pédagogique, ChatGPT gère installation/distribution/mises à jour et protection associée ; architecture et mémoire communes.
- PR #1, commit inspecté `805bad1f16a88690cb550ccb0afa3c7dc8ded93f` : code écrit, pas fusionné, pas livré. Deux exécutions (46493211937 et 46493508721) affichent failure au niveau workflow et cancelled au niveau build ; release skipped ; aucun diagnostic de compilation établi, téléchargement du journal indisponible (404).
- Dernier artefact main vérifié avant fusion documentaire : run 46578614667, artifact 15453593048, Sidenotes-ipa non expiré ; aucune GitHub Release au dernier contrôle.
- Prochaines étapes : intégrer les derniers changements de main sans écraser Claude, vérifier les contrats SideStore (catalogue, URL d'installation/ajout, renouvellement), valider versioning et workflow, puis obtenir compilation verte sur la PR. Tester sur appareil avec carnets factices (installation, refresh, mise à jour sur place, lecture des fichiers, clés et autorisations, panne réseau, iCloud incomplet, restauration), avant de qualifier de vérifié. Pas de fusion de PR #1 avant contrôle de compilation et décision de livraison.
- Limites : SideStore signe et installe ; iOS ne permet pas à Sidenotes de s'auto-installer. Sauvegarde préalable intégrée uniquement si le parcours commence dans Sidenotes ; un lancement depuis SideStore la contourne. Keychain et autorisations non garantis après changement de compte/identité ou suppression. L'icône du catalogue est provisoire. Ne pas exposer les clés API ou les signets d'accès dans les fichiers publics.

## Reprise de la PR #1 — 01/12/2026
- Branche synchronisée avec main au commit `c1ac5a9f1c662fc01f2c07ad41c5e4f13e537805` sans retirer les ajouts Claude : routage Gemini, navigation, palettes, outils. PR #7 (correctif choix dossier iPad) compilée mais encore ouverte au moment de la reprise ; ne pas la fusionner à la place de Claude.
- Contrat SideStore vérifié : `sidestore://install?url=…`, `sidestore://source?url=…` (https://docs.sidestore.io/docs/advanced/url-schema). Métadonnées versions et champs historiques compatibles, Python 3.12 explicitement configuré, notes de version depuis le titre du commit.
- Déclenchement CI sur push de la branche et main ; pas de publication depuis la branche. Sauvegarde : refus si sauvegarde en cours, exclusion des liens symboliques. Tests de métadonnées existants à exécuter. Ne pas déclarer la compilation ou l'installation réussie sans résultat.
- Authentification SideStore réussie sur iPhone après correction Anisette de l'erreur -45063 rapportée par l'utilisateur. Pas d'identifiant ni secret dans le dépôt. iPhone installé selon retours Claude ; iPad à vérifier.
- Nouvelle demande : icône originale Liquid Glass pour Sidenotes, à montrer à l'utilisateur avant intégration définitive. L'icône du catalogue demeure provisoire jusqu'à validation.
- Après compilation verte et fusion coordonnée avec Claude : première release, installation par-dessus l'ancienne version, source SideStore, test de mise à jour avec un carnet factice sur chaque appareil.

## Reprise intégrée — 01/12/2026
- PR #9 (apparence) commit 0e0636b2b3b1ef0de669d00634206268f3e35224 intégrée à la branche de distribution pour un build commun ; les deux parents sont conservés. Le correctif Claude #7 (iPad) est inclus. Fusion main non effectuée.
- Échec constaté du run 46596130997 : version du plist 1.0 au lieu de 1.0.21. Correction : clés CFBundleShortVersionString et CFBundleVersion explicitement reliées aux variables Xcode, contrôles de version conservés et test de mauvais numéro ajouté. Compilation à revalider.
- Catalogue : l'icône Lavande 1024 générée est publiée avec les mêmes métadonnées et checksum que l'IPA, URL immuable par version ; validation des déclarations d'icône dans le paquet avant publication.
- PR #9 peut être fusionnée séparément avant #1, ou #1 peut livrer le tout après validation et accord de fusion. PR #8 reste documentaire ; préserver ses références et résoudre les éventuels conflits documentaires sans perte.
- Attendre résultats CI puis tester SideStore et les thèmes/icônes sur les deux appareils. Aucun résultat de test physique ni publication encore confirmé.

## Modernisation CI — 01/12/2026 (ChatGPT)
- Demande utilisateur : retirer les actions Node 20 et moderniser le pipeline. Build commun précédent vert (run 46610696440, commit 88485e87861d7a36ea077f5695d06a09fc14314f, artefact 15469110537) : versioning, icônes et métadonnées validés automatiquement ; publication ignorée sur branche. Aucun test physique ni release officielle.
- Versions stables officielles et action.yml vérifiés au 01/12/2026 : actions/checkout v7.0.1 (3d3c42e5aac5ba805825da76410c181273ba90b1); actions/setup-python v7.1.0 (6d4fd22b20465ccc0f7354476588e8df7c9ca0e0); actions/upload-artifact v7.0.2 (cf430e030ddbb5b0abf93d22962f4752f3646cd9); actions/download-artifact v8.0.2 (9000827ccba6bdab643e8b6fd33ac0654aef8333). Tous déclarent node24. Épinglage SHA complet, désactivation des identifiants persistants du checkout.
- Job de vérification Linux supplémentaire : téléchargement de l'artefact macOS, digest GitHub bloquant et SHA256SUMS strict, contrôle des quatre fichiers ; release dépend de build et verify-artifact, permissions d'écriture réservées à la release main. Le téléchargement est donc testé aussi sur branche.
- Dependabot hebdomadaire groupé pour les actions GitHub ; aucune fusion automatique. Python 3.12, Xcode 26, Swift, versioning, icônes et code iOS inchangés. Nouvelle exécution CI 46612246951 réussie sur les deux jobs build et verify-artifact. Les versions de runner et XcodeGen restent dynamiques ; l'épinglage des actions n'implique pas un build bit-à-bit reproductible.
- PR #1 est la branche de livraison commune et inclut PR #9. Le workflow plus ancien de PR #9 ne doit pas écraser la nouvelle version. Fusion autorisée par l’utilisateur lors de la reprise suivante.

## Retours sur appareil
- **01/12/2026 — 📱 installation réussie sur l'iPhone** de l'utilisateur. iPad en cours (pilotes USB Windows à installer).
- **01/12/2026 — iPhone : le doigt écrit quand on veut défiler** (dérangeant). Correctif Claude sur `claude/mode-navigation` : outil ✋ « Naviguer » (un doigt défile, deux zooment, rien ne s'écrit), actif par défaut à l'ouverture d'un carnet sur iPhone. ⏳ À vérifier sur appareil après fusion.

- **01/12/2026 — iPad : plantage au premier lancement** en choisissant le dossier de la bibliothèque (l'explorateur s'ouvre puis l'app plante). Hypothèse : explorateur ouvert depuis une feuille (`.sheet`) qui se ferme pendant que l'explorateur se ferme. Correctif fusionné (PR #7, livré le 01/12/2026, run 46608255958) : écran d'installation en surimpression (plus de feuille) et bascule de la bibliothèque 0,5 s après la fermeture de l'explorateur (idem dans Réglages). ⏳ À vérifier ; si ça plante encore, demander le journal de plantage (Réglages › Confidentialité et sécurité › Analyse et améliorations › Données d'analyse › Sidenotes-…).

- **Note Claude → ChatGPT (PR #1)** : la compilation de `feature/sidestore-distribution` (run 46596130997) échoue à la vérification de version : `CFBundleShortVersionString: '1.0' != '1.0.21'`. Le numéro calculé n'est pas reporté dans l'app compilée (Info.plist généré par XcodeGen en dur à 1.0, `MARKETING_VERSION` non transmis à xcodebuild ?). Domaine ChatGPT, non modifié par Claude.

## Note pour l'installation (Claude → ChatGPT, 01/12/2026)
- L'utilisateur envisage **iloader** (nab138, open source, sources officielles : github.com/nab138/iloader et son site) ; il s'inquiétait de l'avertissement SmartScreen sur le `.exe` non signé. Conseils donnés : télécharger uniquement les Releases de nab138, vérifier sur VirusTotal, garder la double authentification, envisager un identifiant Apple secondaire réservé à la signature.
- L'identifiant de signature **n'a pas besoin d'être connecté sur l'iPhone** (seulement dans iloader/Sideloadly/SideStore + « Faire confiance » dans Réglages).
- **Point de vigilance données** : le trousseau (clés Gemini/GitHub, signet du dossier de bibliothèque) est lié à l'équipe de signature. Changer d'identifiant de signature après coup oblige à resélectionner le dossier et à recoller les clés (les carnets, eux, restent dans iCloud Drive). Conseil donné : choisir l'identifiant avant la première installation et ne plus en changer, le même sur iPhone et iPad.

## Retours sur appareil (01/12/2026, iPhone) — suite
- **La barre d'outils du haut « écrit à travers »** (toucher un bouton ou un espace dessine sur la page). Correctif sur `claude/outils-couleurs` : bouclier invisible sous toute la zone des barres + chaque surface verre capte les touchers sur toute sa forme. ⏳ À vérifier.
- Demandes : palettes de couleurs personnelles, couleurs par défaut plus modernes (tendances 2026 : calmes, naturelles), épaisseur ajustable par curseur au 2e toucher et mémorisée. ⏳ Implémenté sur `claude/outils-couleurs`.
- Capture automatique : existait déjà (Réglages › Appareil photo, bouton « Auto ») ; propositions faites (activée par défaut, intitulé plus clair, délai plus court) en attente de réponse.

## Fonctionnalités : compilées, mais aucune encore vérifiée sur appareil
Toutes sont ✅ (compilation GitHub Actions verte) et **📱 à vérifier**. L'app n'a encore jamais tourné sur un appareil.
- Carnet façon GoodNotes : une toile d'encre par page (depuis le 01/12/2026, branche `claude/toile-par-page`), outils, lasso avec redimensionnement à épaisseur constante, formes, pointillés, zones de texte, images, annuler/rétablir.
- Bibliothèque : dossiers avec icône, couvertures, corbeille, papiers et couverture.
- Caméra : détection en direct, capture auto, zoom, flash désactivé par défaut.
- Photo de diapo posée sur la page, placement automatique (une par page), rognage, texte affichable.
- Lecture du texte : colonnes, lignes recollées, « Texte du schéma » conservé.
- Notes en marge automatiques (4 types, essentiel + détail), schéma refait en vectoriel et/ou expliqué en détail.
- IA : Gemini (défaut), GitHub Models, compte ChatGPT (Raccourcis), API OpenAI ; sélecteur de modèles à jour ; coûts affichés ; flashcards.
- Stockage iCloud Drive, réinstallation transparente, synchro iPhone/iPad avec fusion, présence, sauvegardes.
- Exports GoodNotes / PDF / PNG / `.sidenotes`.
- Animations légères, design verre.

## À vérifier en priorité sur appareil
1. Premier lancement : choix d'iCloud Drive, création d'un carnet.
2. Photo d'une vraie diapo : cadrage, texte lu (colonnes), notes en marge avec Gemini, schéma refait.
3. Écriture au stylet, lasso et redimensionnement, performances du défilement.
4. Export vers GoodNotes.
5. Synchro iPhone + iPad sur le même carnet.

## Limites connues / risques
- Quota Gemini gratuit : ≈ 20 requêtes/jour en Flash (épuisé vite avec une note par photo). Recommander Flash-Lite. ❓ Remplacé par la proposition de choix automatique Flash / Flash-Lite (branche `claude/gemini-routage`), à valider.
- Images générées : OpenAI (payant) ou Gemini (souvent payant, non vérifié). « Redessiner un schéma » en image : OpenAI seulement.
- Schéma refait : disposition simplifiée de haut en bas (pas une copie exacte des positions).
- Annuler/rétablir repart de zéro quand des changements de l'autre appareil sont intégrés.
- Notes en marge non automatiques en mode « Compte ChatGPT » (Raccourcis ferait sortir de l'app).
- Pages plus hautes qu'un A4 quand les notes sont longues (PDF GoodNotes).
- Liens iTunes / iCloud pour Windows (Sideloadly) non vérifiés.

## Idées en attente (non commencées)
- Recherche dans l'écriture manuscrite et conversion en texte.
- TestFlight avec envoi automatique (si l'utilisateur prend le programme développeur).
- Bascule automatique Gemini Flash → Flash-Lite → GitHub Models quand le quota est atteint, avec compteur de requêtes.
- Vraies captures d'écran dans le README.

## Diapos d'exemple fournies par l'utilisateur
- « Physical factors – ionizing radiation » (2 colonnes, schéma avec petites étiquettes, texte anglais).
- « Oxidative stress in carcinogenesis » (schéma dense sur la moitié gauche, étiquettes de taille proche du texte).
