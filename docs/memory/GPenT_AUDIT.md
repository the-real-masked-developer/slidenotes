# GPen T — audit technique (03/12/2026)

## État observé
- Base main 2d901a5551f54dc08c0341f1f81e3bc25b71a7ae. PenEngineV3 utilise une toile PencilKit temporaire et réaffecte PKDrawing à chaque événement. Malgré ses points figés, la liste des morceaux augmente et le moteur de rendu peut retraiter le dessin. Aucun profil matériel accessible ; cause des lenteurs réelles non prouvée.
- Lasso : 50 % des points ou centre d'objet, donc le comportement demandé n'est pas satisfait. Gribouillage natif : le dessin transmis ne contenait pas les surligneurs séparés.
- CALayer.compositingFilter n'est pas officiellement supporté sur iOS ; Multiply change la couleur des encres. La composition des surligneurs sous l'encre manuscrite est un compromis explicite ; elle teinte encore les textes imprimés dans une image. L'export suit le même ordre de couches.

## Options
| Option | Avantage | Limite | Décision |
|---|---|---|---|
| PencilKit natif | Rendu optimisé par Apple, gestes, pression, compatibilité | Contrôle du filtre et de la géométrie limité | Conserver |
| Ancien moteur | Format de données compatible | Réassignations de PKDrawing, échec utilisateur | Conserver au choix, ne pas reprendre son traitement |
| One Euro causal | Lissage vitesse-adaptatif, faible coût | Retard lors des tracés lents, dépend des paramètres et de l'horodatage | Référence, non retenu comme filtre de position initial |
| GPen T : stabilisation locale + CAShapeLayer | Pointe brute, prédiction éphémère, coût par échantillon borné pour le lissage, aucune réassignation de PencilKit pendant le geste | Aperçu vectoriel vs rendu final Apple à calibrer ; path marqueur croît avec le geste | Implémentation initiale |
| Metal maillage / masque tuilé | Contrôle du rendu, blending et budget GPU | Nouvel exporteur/format ou adaptation complexe, gestion mémoire et synchronisation GPU, instrumentation requise | Option si mesures justifient le coût |

## Architecture
- Capture coalescée UIKit, temps monotones, prediction max 25 ms / 6 points uniquement pour aperçu.
- Lissage local non récursif : un échantillon réel suivant, limitation de correction à 1,8 pt écran au maximum, 0 % = position brute. Pression interpolée séparément ; stylo bille régulier, plume directionnelle, pinceau sensible à la pression/inclinaison.
- Aperçu Core Animation : union de disques et liens, morceaux opaques figés à 64 points, marqueur par passage avec une surface translucide. Un geste continu produit un PKStroke, sauf pointillés/gomme bitmap historiques. Pas de nouveau format ni dépendance.
- Maintien ~480 ms : ligne, ellipse/cercle ou polygone simple si reconnu ; haptique iOS une fois. Annulation du geste ne sauvegarde rien.
- Composition source-over sous l'encre ; plusieurs gestes se recouvrent, sans points sombres au sein d'un passage. La correction explicite de l'utilisateur exige aussi l'accumulation sans lever : détecteur de retour non local par grille échantillonnée selon la largeur, couches alpha par passage au sein d'un même PKStroke. Géométrie ronde partagée avec export et sélection. Détecteur heuristique : tester croisements, boucles et angles de retour courts, ainsi que l'ordre de couleurs des anciens traits masqués (fallback PencilKit).
- Lasso : intersection segment/polygone, épaisseur approximée par taille du point transformé ; rectangles orientés pour autres objets. Masque exact des traits bitmap et courbes interpolées à vérifier.
- Cinq mines propres aux types ; échelle logarithmique existante : bille 0,1–12 pt, plume 0,1–18 pt, pinceau 0,1–32 pt. Les anciens réglages sont conservés. Le choix natif garde les fonctions personnalisées qui exigeaient un fallback historique.

## Critères et mesures
Objectifs (pas des résultats) : callback d'écriture p95 < 2 ms sur iPad cible, pas de régression de latence face au natif, suivi à 120 Hz lorsque matériel le permet (8,33 ms/frame), aucun trait perdu sur 2 min, pas de saut de géométrie/épaisseur au lever, aucun retrait de l'encre au gribouillage d'une zone voisine. Mesurer avec Instruments (Time Profiler, Core Animation, Allocations, Energy), vidéo haute cadence du stylet/écran et pages denses ; comparer 0/50/100 % de stabilisation, zoom, formes et chevauchements. Une mesure logicielle ne représente pas la latence bout-en-bout. Tester export, lasso, undo, sync, pages PDF, papier sombre, longue ligne de surligneur et gestes consécutifs. Vérifier également les corrections de force estimée (non traitées par ce prototype).
CI : tests de calculs purs dans QualitySupport.swift ; compilation iOS et tests d'interface ; validation Apple Pencil réelle indispensable.

## Sources
- Apple, Getting high-fidelity input with coalesced touches : https://developer.apple.com/documentation/uikit/getting-high-fidelity-input-with-coalesced-touches
- Apple, Minimizing latency with predicted touches : https://developer.apple.com/documentation/uikit/minimizing-latency-with-predicted-touches
- Apple, PencilKit : https://developer.apple.com/documentation/pencilkit/
- Apple, CALayer.compositingFilter (non supporté iOS) : https://developer.apple.com/documentation/quartzcore/calayer/compositingfilter
- INRIA, filtre 1€ : https://radar.inria.fr/report/2012/mint/uid37.html
- Apple WWDC26, Read between the strokes with PencilKit : https://developer.apple.com/videos/play/wwdc2026/203/
