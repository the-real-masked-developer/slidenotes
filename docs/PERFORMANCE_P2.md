# P2 — Protocole de profilage et critères

Statut : candidat, aucune mesure physique disponible. Baseline P1 d50b9e5 (fusion main 998007b), P2 précédent da7ba1d. Comparer les builds Release issus des SHA exacts sur le même appareil et la même version iPadOS.

## Microbenchmark automatique
`EditorPerformanceTests.testRG108ObservationAndCatalogBenchmark` : 10, 100, 500 pages/carnets/dossiers synthétiques ; 2 itérations de chauffe puis 30 mesures. Logs P2-BENCH : p50/p95 (ms) du refresh de la cellule persistée, validation de signature, reconstruction complète et reconstruction avec topologie réutilisée. Le fan-out est une assertion (1 page modifiée, 1 observateur notifié) ; pas de seuil de temps dépendant du runner. Ce benchmark ne mesure ni les vues réellement redessinées ni l'énergie. Les deux reconstructions sont exécutées sur la même version P2 ; elles ne constituent pas une mesure P1/P2 complète.

## Profilage sur iPad réel
1. Dupliquer un carnet de référence de 10/100/500 pages : pages blanches, encre dense, photos, texte clavier, tableaux, PDF. Conserver une copie intacte. Tester hors synchronisation puis avec iCloud sur deux appareils.
2. Sur appareil identique, batterie et température comparables, même zoom, orientation et luminosité, builds Release : Instruments SwiftUI (body updates, causes), Time Profiler, Allocations, Core Animation / Animation Hitches, Energy Log ou Power Profiler selon Xcode. Enregistrer traces et versions. Pas d'instrumentation permanente ou télémétrie.
3. Scénarios : ouverture froide/chaude, scroll 20 pages, 30 traits et gommes, 20 undo/redo, modifier objet/texte/photo, OCR/IA, sauvegarde asynchrone, réorganisation et suppression/restauration, reload distant, bibliothèque 10/100/500 carnets. Répéter 5 fois, alterner P1/P2 et laisser refroidir.
4. Reporter p50/p95 des durées, FPS/hitches, nombre de body updates par page, CPU, RSS pic/stable, allocations, GPU et énergie lorsque l'outil les expose. Comparer contenu, rendu, historique, export et fichiers avant/après. Ne pas accepter de régression de données, rendu ou latence perceptible.
5. Les invalidations réellement globales (outil actif, géométrie, réglage global du papier) restent légitimes ; les pages voisines ne doivent pas être notifiées par la seule mutation locale d'un objet ou d'une page persistée.

## Résultats
- P1 : campagne 47904063567 verte et fusion 998007b. Pas de mesure physique.
- P2 : résultats du nouveau SHA à collecter après CI. Les gains sont à mesurer ; aucun pourcentage extrapolé.
