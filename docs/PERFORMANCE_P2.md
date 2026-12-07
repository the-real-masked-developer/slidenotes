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

### Mesure locale exploratoire — 07/12/2026
Swift 6.2.1 Linux x86_64, compilation optimisée `-O -static-stdlib -swift-version 5`, modèles simplifiés (Slide identité/texte, métadonnées synthétiques). Les deux fichiers de production RG-105–108 sont vérifiés par Git blob SHA df2f372d09f74192349caf03ad83dc3da33bd2cd et 6dec7051445062efa58e1d44394a570db363ba0c (commit 3eece60). Observation réelle Foundation, FolderHierarchy algorithmique identique avec import CoreGraphics retiré pour Linux. Une erreur de liaison dynamique libswiftObservation a nécessité la liaison statique. Ces chiffres ne sont pas un benchmark du moteur d'encre, de l'interface ni du matériel cible. 2 chauffes + 30 échantillons, millisecondes p50/p95 :

| N | Notifications | Refresh page | Vérification clés | Reconstruction totale | Topologie réutilisée |
|---:|---:|---:|---:|---:|---:|
| 10 | 1/10 | 0.0220 / 0.0573 | 0.0001 / 0.0001 | 0.0140 / 0.0194 | 0.0017 / 0.0020 |
| 100 | 1/100 | 0.2046 / 0.2799 | 0.0003 / 0.0004 | 0.1380 / 0.1889 | 0.0125 / 0.0134 |
| 500 | 1/500 | 1.0074 / 1.1475 | 0.0017 / 0.0021 | 0.7036 / 0.8082 | 0.0715 / 0.0821 |

Le refresh reste linéaire en nombre de cellules consultées. RG-109/110 réduisent les parcours inutiles sur sauvegarde de métadonnées et le fan-out des gestes ; leur nouvelle tête doit être validée à part. Les mesures simulées iOS et physiques restent indispensables.

## Extension P2.2 — RG-116
`testRG116DirectMutationBenchmark` compare mutation par UUID à remplacement global de la collection, puis mise à jour incrémentale de l'index à reconstruction intégrale : 10/100/500 entrées, 2 chauffes + 30 échantillons, p50/p95. Vérifications déterministes : données finales identiques, une page modifiée, tri et groupes identiques. Logs `P22-BENCH`. La comparaison est interne au candidat, pas un benchmark complet P1/P2. Mesurer aussi le nombre de configurations UIKit effectives et les body updates des hosts séparés, les copies COW, le RSS après fermeture et la cadence du Pencil sur iPad réel. Aucune mesure temporelle P2.2 acquise à l'écriture.

### Résultats simulateur P2.2 (SHA 6e63191e78db0271aee1ba4962d2ab5d02a277d8, job 147042994330)
81/81 tests encre-rendu réussis ; RG-116 p50/p95 en ms (2 chauffes + 30 échantillons) :

| N | UUID direct | Remplacement global | Index incrémental | Reconstruction |
|---:|---:|---:|---:|---:|
|10|0.0024 / 0.0065|0.0117 / 0.0265|0.0090 / 0.0211|0.0813 / 0.0972|
|100|0.0036 / 0.0064|0.0501 / 0.0595|0.0210 / 0.0299|0.8645 / 1.1689|
|500|0.0049 / 0.0249|0.2297 / 0.5028|0.0577 / 0.1101|3.0393 / 4.3208|

Microbenchmark interne au candidat, pas FPS/CPU/GPU/RAM/autonomie ni comparaison globale P1/P2.2.
