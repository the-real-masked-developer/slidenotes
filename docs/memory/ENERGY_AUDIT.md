# Audit énergétique statique — 04/12/2026

Base inspectée : main ec0e7833e102f48e9228cd390948feca89ca5b49 (PR #41 fusionnée). Demande utilisateur : réduire au maximum la consommation de batterie sans sacrifier la qualité GPen T, fluidité, OCR ni intégrité des carnets. Aucun profil matériel accessible ; priorités de risque, pas de watts ni économies mesurés. Pas de modification applicative ni publication autorisée par cet audit seul.

## Constats et plan
| ID | Priorité | Preuve code | Optimisation proposée |
|---|---|---|---|
| EN-01 | P0 | BackupManager.swift 13, 78–100, 236–260 ; LibraryStore.swift 331, 499–518. Sauvegarde activée par défaut, archive intégrale après 8 s, lecture de tous médias et JSONEncoder, rotation de deux versions. | Garder autosave et conflits ; sauvegarde incrémentale interne vérifiable, snapshots atomiques, conserver deux générations, archive .sidenotes à la demande ; coalescer et borner la fréquence des archives intégrales après protocole validé, sauvegarde avant mise à jour maintenue. Test de restauration et d'interruption obligatoire. |
| EN-02 | P0 | GPenTEngine.swift 232–259, 344–359, 378–414 ; NotebookCanvas.swift 614. Reconstruction du trait entier à chaque frame, aller-retour PKDrawing pour chaque aperçu marqueur et à la fin. | Profilage par taille de trait, réutiliser points figés, cache par révision, éviter sérialisation par frame seulement si largeur/alpha/géométrie canonique prouvés identiques ; final immédiat, un geste un trait, masques et opacité préservés. Garder PencilKit et ProMotion. |
| EN-03 | P1 | GPenTEngine.swift 303–340 : timer 60 ms pendant geste avec formes ; re-teste un trait invalide immobile. | One-shot après 480 ms, replanifier au mouvement significatif et réessayer si géométrie change ; annuler au lever/cancel/inactivité. Formes/haptique inchangées. |
| EN-04 | P1 | NotebookEditorModel.swift 1553–1566 : clé miniature inclut inkVersion/richVersion globaux ; rendu synchronisé ImageRenderer ; éviction images par page même visible. | Révision par page, rendu à la demande coalescé, cache borné en octets, protéger images visibles ; pas de rendu miniature pour autres pages non modifiées. |
| EN-05 | P1 | NotebookCanvas.swift 324–344, 725–761, 812–819 : parcours de toutes pages à chaque scroll ; 3 PKCanvasView par cellule, + overlay vectoriel, hôte SwiftUI ; copies/placements même si fenêtre stable. | Recherche binaire des pages visibles, diff de fenêtre, réutilisation prudente des cellules ; créer/masquer capture/marks à la demande, désactiver rendus inutiles. Garder virtualisation, PDF vectoriels, zoom et focus texte. |
| EN-06 | P1 | NotebookCanvas.swift 476–516, 530–538 ; GPenMarkerRenderer.swift 115–132 : comparaison de traits complets, sérialisation des deux listes et reconstruction de tous calques au changement. | Cache de révision/génération fiable, append du nouveau marqueur, reconstruction ciblée pour gomme/lasso/undo/sync ; ne jamais dédupliquer par empreinte approximative. |
| EN-07 | P1 | NotebookEditorModel.swift 1251–1270, 1317–1409 ; LibraryStore.swift 888–946 : snapshot 100, balayage et empreintes de toutes pages à chaque commit/save, sérialisation pour hash et écriture. | Journal dirty page + génération par page, historique par transaction/delta, serialization unique pour hash/écriture lorsque pas fusion ; réessais, conflits et atomicité intacts ; bornes mémoire et tests de restauration. |
| EN-08 | P1 | NotebookEditorView.swift 560–565 ; NotebookEditorModel.swift 1334–1344 ; LibraryStore.swift 348–365 ; SyncEngine.swift 294–361 : polling 15s seul/4s partagé/30s LPM ; scan conflits .json/.pk + placeholders + dates. | NSFilePresenter/notifications locales testées sur iCloud, coalescence par URL, fallback réconciliation adaptative avec présence 45s/expiration 120s ; pause réellement hors foreground et stockage local sans présence distante, aucune perte ni retard important en mode cours. |
| EN-09 | P0 caméra | CameraService.swift 90–140, 305–321 ; QuadDetector.swift 50–61 ; LectureMode.swift 259–298. Flux .photo, gyro 30Hz, Vision ~15/8/4 Hz, caméra continue même pause/dim, écran verrouillage interdit en cours. | Surveillance basse résolution/fréquence adaptative, empreinte légère quand diapo stable, Vision lourde seulement changement/recherche, arrêter capteurs/session quand pause explicite ou background (reprendre correctement), désactiver gyro hors auto si inutile ; photo finale qualité inchangée, pas de diapo manquée. |
| EN-10 | P2 | CompanionView.swift 166–174 : boucle clignements 3,5–7s même sans interaction. | Dormir en arrière-plan / mode économie / lecture inactive, événements utiles et animations finies seulement ; conserver compagnon et design. |
| EN-11 | P2 | GPenTEngine.swift 461–521 : atlas fin + large (≈14,5 MB de seuls buffers RGBA cumulés/type), main actor, cache mémoire par processus. | Mesurer lazy calibration fine vs large, persister courbe validée avec version OS/type/rendu, recalibrer si incompatible ; aucune approximation largeur. |
| EN-12 | P2 | TextRecognizer.swift 9–26, NotebookEditorModel.swift 2213+, 2284+, 2428+ ; OpenAIClient.swift : OCR accurate et tâches indépendantes, notes IA auto optionnelles. | File de travail bornée, annulation et cache OCR par empreinte image/options, réutiliser résultat inchangé, limiter tâches concurrentes et rafraîchissement streaming ; garder qualité et texte complet. |
| EN-13 | P2 | NotebookEditorModel.swift 2768+ savePrefs écrit tous réglages à chaque changement ; App SidenotesApp sauvegarde miroir au background. | Persister uniquement valeurs changées, coalescer curseurs, flush au départ ; ne pas perdre réglages. |
| EN-14 | P2 | Gestion cycle de vie, CameraService, LectureMode, BackupManager.flush, tâches OCR/sync. | Vérifier cancellation et expiration background task, libération capteurs lors interruption, pas de timer/worker actif au repos sauf indispensable, sauvegardes nécessaires respectées. |

## Mesures et critères (objectifs, pas résultats)
- Baseline release issue de #41, build Release sur iPad réel, même OS/modèle, luminosité fixe, température, réseau, état de batterie et carnet factice. 3 répétitions et médiane : lecture 30 min, écriture 30 min, surligneur dense/longs gestes, scroll PDF 100/500 pages, cours caméra 60 min, sync 2 appareils, export/sauvegarde, app inactive/verrouillée.
- Apple Power Profiler (iPadOS 26+ si accès Mac) + Time Profiler/Allocations ; MetricKit compatible iOS17+ pour CPU/GPU, mémoire, écritures, réseau, temps foreground/background, signposts agrégés locaux. Pas de serveur de télémétrie ni de contenu de notes enregistré. Mesure Batterie iOS et niveau avant/après hors charge sans Mac (résolution limitée, contrôle écran).
- Compteurs app proposés : frames de preview, temps p50/p95, sérialisations, cache hits/misses, pages/miniatures rendues, octets lus/écrits/archivés, cycles de polling, captures/analyses Vision. Diagnostics opt-in et locaux, sans boucle permanente. 
- Objectifs à valider : 0 aperçu recalculé sans changement ; 0 archive intégrale périodique inchangée ; 0 poll app en arrière-plan ; 0 caméra après pause explicite/fermeture ; 0 invalidation de miniature de page inchangée ; une sérialisation par encre dirty sauf fusion ; CPU frame GPen T p95 ≤ 2 ms comme cible de callback (pas latence totale), aucune régression mesurable de latence ou raster, aucun trait/texte perdu. Tester RG-20 à 28, sauvegarde/restauration, iCloud, lasso/masques/export.
- Aucun gain d'autonomie en % annoncé avant comparaison réelle. Préférer optimisation invisible ; mode adaptatif système/thermique pour tâches auxiliaires, pas de limite 60Hz forcée pour Pencil ni suppression de design/backup/OCR.
- Contrôler absence de perte des captures et délais de synchro sur deux appareils ; si changement majeur de backup ou synchro, valider architecture avant implémentation.

## Sources Apple
- https://developer.apple.com/documentation/xcode/reducing-your-app-s-battery-use
- https://developer.apple.com/documentation/Xcode/measuring-your-app-s-power-use-with-power-profiler
- https://developer.apple.com/documentation/metrickit
- https://developer.apple.com/documentation/quartzcore/cadisplaylink/preferredframeraterange
- https://developer.apple.com/library/archive/documentation/Performance/Conceptual/EnergyGuide-iOS/MinimizeTimerUse.html
- https://developer.apple.com/documentation/xcode/reducing-networking-and-bluetooth-power-usage

Statut : audit et propositions, non implémentés. Ne pas interférer avec le pipeline de livraison #41.

Suivi : issue #42.


## Décision validée et premier lot EN-01
Utilisateur valide le compromis 10 s/30 opérations/changement de scène pour la persistance, 2 min/entrée en arrière-plan pour l'archive complète dirty. Implémentation de la planification uniquement ; la refonte des archives incrémentales et de l'historique reste un chantier distinct. Gains non mesurés. RG-29.
