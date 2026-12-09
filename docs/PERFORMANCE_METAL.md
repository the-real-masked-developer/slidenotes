# M07 — Validation du moteur graphique et de l'énergie

Statut : protocole à exécuter, aucun résultat physique disponible. Ne pas confondre compilation Metal arm64, simulation de politique et exécution GPU. Mode Normal par défaut et fallback conservés. Comparer les deux modes du **même build Release** (SHA exact), sur le même iPad compatible Metal 4, iPadOS 26+ ; rouvrir le carnet après chaque changement de mode. Préserver une copie intacte des fixtures. Le projet reste compatible iOS 17 par le chemin Normal.

## 1. Parité graphique avant mesure
- Carnets synthétiques 10/100/500 pages, mêmes données : encre dense, photos opaques/transparents, PDF, texte et tableaux. Inclure plume, bille, pinceau, surligneur clair Multiply et sombre Screen, pression/tilt et deux passages distincts vs un même geste. Vérifier captures avant/après, zoom, rotation, coordonnées négatives, bords de tuiles 256/512px, images de premier plan.
- Enchaîner gomme normale et partielle sur un même trait, dernier trait, annuler/rétablir, rechargement, scroll et reprise après verrouillage/pression mémoire. Comparer l'aperçu en contact et à la levée, pas seulement export ou dessin rechargé. Aucun flash, trait fantôme ou perte de pixel significative ; en cas d'écart revenir au mode Normal et documenter.
- Contrôler les exports PDF/Goodnotes et archives, mêmes données canoniques (pas nécessairement octets identiques pour un PDF généré), garde de données iCloud inchangée. Tests existants RG-91/92/117/118/126, M02–M07. La tolérance de 8/255 du nouveau test de jointure concerne le raster régional CPU, pas une acceptation automatique de toute différence GPU.

## 2. Mesure A/B physique
- Fixer appareil, OS, luminosité, fréquence d'affichage disponible, état réseau, synchronisation (hors iCloud puis avec iCloud), température, zoom et état batterie comparables. Pas de charge pendant la mesure énergétique. Fermer les autres apps et laisser revenir la température au niveau de départ. Même carnet et même durée.
- Répéter 5 fois en alternant Normal/Metal, ordre alterné. Repos carnet ouvert (10 min), écriture (10 min, même nombre de traits/longueur), surlignage/gomme (5 min), scroll/zoom/rotation (5 min). Répéter sur 10/100/500 pages. Mesurer aussi ouverture froide/chaude et changement de carnet.
- Instruments sur Mac avec iPad connecté : Power Profiler (si pris en charge), Metal System Trace, Time Profiler, Allocations, Animation Hitches. Enregistrer durée, énergie si exposée, CPU/GPU, temps de frames p50/p95/p99, latence Pencil (protocole identique), RSS pic/stable, allocations, nombre de soumissions et drawables. Contrôler zéro soumission Metal supplémentaire au repos et pas de demande hors viewport ; distinguer cache CPU, texture et allocations système. Les budgets du code ne sont pas la RAM totale.
- Sans Mac : comparaison exploratoire via Réglages > Batterie, % consommé et durée sur sessions isolées plus longues, température perceptible et captures de comportement. Indicateur grossier, non substitut à Power Profiler ou à la mesure de latence. Ne pas extrapoler une autonomie globale à partir de ces résultats.
- Critère d'activation par défaut : aucune régression de données, parité visuelle et interaction non dégradée, preuve énergétique pertinente et reproductible sur matériel cible. En cas de coût supérieur, conserver Normal et diagnostiquer. Ne pas diminuer volontairement la résolution ou la cadence pour forcer un gain.

## 3. Registre de résultats
| SHA/build | Appareil/OS | N pages | Scénario | Mode | Durée | Énergie (unité) | CPU/GPU | p95 frame/latence | RSS pic | Soumissions | Parité |
|---|---|---:|---|---|---|---|---|---|---|---|---|
| À relever | À relever | — | — | Normal / Metal | — | — | — | — | — | — | Non mesurée |

## 4. Audit résiduel
- Rasterisation PencilKit régionale et comparaison exacte des traits sur MainActor : mesurer temps/allocations et examiner l'incrémentalité avant déplacement vers un acteur (ne pas transférer des objets UIKit non Sendable arbitrairement).
- La lane drawable borne l'attente externe sans occuper le permis global ; le drawable peut rester retenu pendant la réadmission, vérifier contention et délais réels. L'encodage est encore sur MainActor ; vérifier avec Time Profiler.
- Un calque par région visible : compter surfaces, coût Core Animation, mémoire réelle et jointures. Les tuiles GPU de facteur peuvent être préparées pour toute page visible même si une portion est hors écran ; vérifier intérêt du préchargement contre un futur index strictement viewport.
- Le pool et les budgets ne mesurent pas la mémoire PencilKit, SwiftUI ou pilote. Vérifier pression thermique, libération après fermeture, absence d'alias et de révision obsolète.
- Le rendu interactif reste natif pendant le geste ; PencilKit/CoreGraphics restent les références géométriques. Ne pas présenter le candidat comme un moteur 100% GPU ou comme plus économe sans preuve.

## M08 — Mesures mémoire et CPU
Les journaux locaux de catégorie RenderingMemory (pas de télémétrie) exposent phys_footprint, marge mémoire OS, currentAllocatedSize Metal si device déjà disponible, octets CGImage régionaux, surfaces, estimation drawables et nombre de calques sur transitions de profil/avertissement. Ne pas additionner ces grandeurs sur mémoire unifiée. Comparer via Instruments, y compris allocations temporaires, mémoire du fallback, rétention SwiftUI et coût des calques. Les seuils 128/256 Mio et 12/20/32 calques sont initiaux à confirmer par mesure ; ils ne changent ni la résolution ni la géométrie. Le travail de préparation PencilKit est dédupliqué mais reste MainActor pour la présentation exacte immédiate ; l'encodage Metal est hors MainActor, soumission revalidée sur MainActor. Aucun résultat physique disponible.
Sources Apple vérifiées : https://developer.apple.com/documentation/metal/understanding-the-metal-4-core-api ; https://developer.apple.com/documentation/os/os_proc_available_memory ; https://developer.apple.com/documentation/metal/mtldevice/currentallocatedsize ; https://developer.apple.com/documentation/xcode/understanding-metal-performance-hud-metrics .

M08.3 : la catégorie RenderingMemory produit également un relevé au premier travail admissible de chaque session active et avant suspension, si le moteur a été sollicité. Elle n'initialise aucun nouveau GPU pour mesurer la mémoire. Les relevés incluent l'état avant libération au départ en arrière-plan, non un maximum de consommation sur la session. Pour les pics utiliser Instruments.

## RG-136 — Défilement
Le plan d'encre opaque réutilise directement le même PageInkRaster que le repli (présentation native compositée par Core Animation). Il ne lit plus le viewport et ne demande plus de drawable Metal pour recopier une seule image. Le plan de surlignage est monté seulement en présence de marques actives ou validées. Le coût des rasterisations PencilKit à la création d'une cellule et du surlignage en scroll reste à profiler. Mesurer scroll continu et transitions de page, hitches p95/p99, CPU/GPU, allocations, drawables, mémoire et énergie, avec la même fixture et le même zoom. Ne pas annoncer de gain sans mesure ni désactiver le moteur Normal de secours.
