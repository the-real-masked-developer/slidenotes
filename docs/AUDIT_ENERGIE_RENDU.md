# Audit énergétique du rendu : moteur Metal 4 vs rendu natif

> 09/12/2026 — Claude, branche `claude/audit-energie-collection-2026`, base `main` d206a60 (dernière tête compilée, IPA + tests UI verts).
> Audit **statique** : lecture du code, modèle de coût (pixels rasterisés, octets copiés, passes GPU, calques). Aucune mesure sur iPad
> n'était possible depuis l'environnement d'audit. Les ordres de grandeur ci-dessous sont des **estimations de travail**, pas des watts.
> Aucun code applicatif n'est modifié par cet audit. Compléments : `docs/PERFORMANCE_METAL.md` (protocole M07/M08/RG-136),
> `docs/memory/ENERGY_AUDIT.md` (EN-01 à EN-14, hors moteur graphique).

## En bref (pour l'utilisateur)

- Le **mode « Metal 4 (expérimental) »** ne dessine pas l'encre avec le GPU : l'encre est d'abord **dessinée par le processeur**
  (en tuiles d'images), puis Metal ne sert qu'à **assembler le surligneur**. Le rendu **natif** (PencilKit), lui, dessine déjà
  l'encre sur le GPU, sans recopier d'images.
- Résultat probable : **pour écrire au stylo, le mode Metal coûte plus que le mode Normal** (le processeur travaille à chaque trait
  et à chaque image de l'aperçu). Il peut être **plus économe pour les pages très surlignées**, parce qu'il ne recalcule que les
  morceaux modifiés.
- Le plus gros gain possible n'est pas « tout Metal » ni « tout natif » : c'est un **moteur hybride**. PencilKit natif garde
  l'encre, Metal reste réservé au surligneur, et l'aperçu pendant le geste ne redessine que ce qui change.
- 3 chantiers prioritaires (P0), sans perte de confort :
  1. ne plus forcer le mode composé sur toutes les pages en mode Metal ;
  2. un aperçu de trait qui ne redessine que la fin du trait ;
  3. un surligneur en cours qui ne redessine plus toute la page à chaque image.
- Ce qu'il ne faut **pas** faire : baisser la cadence du stylet, la netteté, ou le 120 Hz pendant l'écriture. Les économies
  viennent du travail inutile supprimé, pas de la qualité.

## 1. Méthode et limites

- Chemins lus : `Sidenotes/Rendering/**` (Metal 4, budgets, ordonnanceur), `Views/Canvas/PageCell.swift`,
  `Views/Canvas/EditorPageView.swift`, `Views/GPenMarkerRenderer.swift`, `Views/GPenTEngine.swift`, `Services/InkEraser.swift`
  (`MaskedInkRaster`), `Views/Glass.swift`, `Views/CompanionView.swift`, `Views/Canvas/PDFTileView.swift`.
- Hypothèses de calcul : iPad Pro 11 pouces, écran ×2, page A4 595 × 842 pt, zoom « largeur » ≈ 1,4. `setDisplayScale` donne alors une
  échelle raster `ceil(1,4 × 2) = 3`. Une page entière fait 1 785 × 2 526 px ≈ **4,5 Mpx** : **18 Mo** en 8 bits/canal, **36 Mo** en
  demi-flottants (RGBA16F).
- Le coût énergétique réel dépend de la puce, de l'iPadOS et du contenu : chaque constat indique **comment le mesurer** (§ 6).
  Ne pas annoncer de pourcentage d'autonomie avant mesure.

## 2. Cartographie : qui dessine quoi

| Contenu | Mode Normal (natif) | Mode Metal 4 actuel |
|---|---|---|
| Encre opaque, page **sans** surligneur ni masque | `PKCanvasView` natif (rendu GPU interne de PencilKit) | **Composition forcée** (`requiresComposite` contient `experimentalMetal`, `GPenMarkerRenderer.swift:202`) : encre rasterisée **sur CPU** en tuiles de 512 px (`RegionalInkRasterCache`, `PKDrawing.image`), affichée en images SwiftUI |
| Encre opaque, page **avec** surligneur ou masque | Raster CPU **pleine page** (`PageInkRaster.make`, jusqu'à 12 Mpx) | Raster CPU **en tuiles** (seules les tuiles sales sont refaites) |
| Surligneurs validés | `Canvas(opaque: true)` SwiftUI pleine page, multiply/screen, redessiné à chaque changement de la page (`GPenMarkerRenderer.swift:392`) | CPU : facteurs RGBA16F en tuiles de 256 px (CoreGraphics flottant) → GPU : produit des facteurs (compute) → **un `CAMetalLayer` à 2 drawables par tuile** → passe de recopie → groupe hors écran + fusion (`MetalMarkerOverlay.swift:35-61`) |
| Aperçu du stylo pendant le geste | Page simple : `preview.drawing = PKDrawing(strokes:[trait])` à chaque image (PencilKit, GPU). Page composée : **raster CPU du trait entier à chaque image** (`setPreviewInk`, `GPenMarkerRenderer.swift:292-294`) | **Toujours** le raster CPU par image (page toujours composée) |
| Surligneur pendant le geste | Canvas pleine page : **tous** les surlignages + le trait actif, à chaque image | Identique : les tuiles Metal sont masquées et le Canvas natif fait foi (`MetalMarkerOverlay.swift:67`) |
| PDF importé / couverture | `CATiledLayer` 512 px, 4 niveaux (`PDFTileView.swift:93-95`) | Identique |
| Au repos (rien ne bouge) | Aucun travail | Aucun travail : pas de `CADisplayLink`, pas de minuterie, admission par événements |

**Points déjà bons** : un `CADisplayLink` du stylo en pause dès qu'aucun point n'arrive (`GPenTEngine.swift:358`). Le moteur Metal ne
travaille qu'à la demande, avec permis, budgets mémoire et repli thermique/économie d'énergie (`RenderEnergyProfile`). Depuis RG-136,
il n'y a plus de recopie Metal de l'encre au défilement. Le PDF est tuilé, l'ombre des pages a un `shadowPath`, et les miniatures
attendent 700 ms.

## 3. Verdict par scénario (estimation)

| Scénario | Plus économe aujourd'hui | Pourquoi |
|---|---|---|
| Écrire au stylo sur une page sans surligneur | **Normal**, nettement | Metal force le raster CPU de toute l'encre (tuiles 512 px = 1 Mo chacune) et l'aperçu raster CPU à chaque image (jusqu'à 2 Mpx = 8 Mo/image, soit 480 Mo/s à 60 Hz et 960 Mo/s à 120 Hz de pixels produits puis téléversés), là où PencilKit reste sur le GPU |
| Lire ou faire défiler une page sans surligneur | **Normal** | Metal ajoute des dizaines de calques-images (une par tuile d'encre) que Core Animation doit composer |
| Ajouter un surlignage sur une page déjà très surlignée (au lever du stylo) | **Metal** | Seules les tuiles touchées sont recalculées ; le Normal redessine tout le Canvas pleine page et rasterise toute l'encre (12 Mpx max) |
| Pendant le geste de surlignage | Égalité (coûteux dans les deux) | Canvas pleine page redessiné à chaque image dans les deux modes |
| Zoom (après le pincement) | Égalité (coûteux) | Changement d'échelle entière → tout est rasterisé à nouveau (tuiles Metal ou raster pleine page) |
| Au repos | Égalité | Aucun travail dans les deux modes |

Conclusion : **garder le mode Normal par défaut**. Le mode Metal ne doit pas être activé par défaut dans sa forme actuelle.
Le restructurer en hybride (§ 4, ME-01 à ME-05) peut le rendre plus économe que le natif sur les pages surlignées sans le rendre
plus coûteux ailleurs.

## 4. Constats et recommandations

Priorité : **P0** = gain important probable, risque faible ; **P1** = gain notable, à prototyper ; **P2** = petit gain ou interface.
Chaque recommandation conserve la parité de rendu (traits, masques, ordre des calques, couleurs) et la latence du stylet.

### P0

**ME-01 — Le mode Metal désactive PencilKit pour toute l'encre.**
`GPenMarkerRenderer.swift:202` : `requiresComposite` vaut vrai dès que `experimentalMetal` est vrai. Toutes les pages passent par
le raster CPU (`RegionalInkRasterCache`, `InkEraser.swift:140/151` → `PKDrawing.image`), même sans surligneur ni masque. Le rendu
devient GPU (PencilKit, en interne), puis image CPU, puis texture GPU (Core Animation) : un aller-retour complet.
*À faire* : appliquer en mode Metal la même règle qu'en Normal. Composer seulement si surligneur, masque, gomme ou effacement d'objet
l'exigent ; sinon `PKCanvasView` natif. Garder les tuiles régionales pour les pages qui doivent être composées : c'est là que
Metal est meilleur.
*Risque* : nul pour la parité (c'est le chemin Normal actuel). *Mesure* : Time Profiler (`PKDrawing.image`), nombre de tuiles
rasterisées (`rasterizedTiles`), Power Profiler sur 10 min d'écriture.

**ME-02 — Aperçu du trait rasterisé en entier à chaque image dès que la page est composée.**
`GPenTEngine.swift:277` → `setPreviewInk` → `PageInkRaster.make(PKDrawing(strokes:[trait]), pixelBudget: 2 Mpx)` à chaque tick
(60 Hz en Équilibré/Autonomie, 120 Hz en Performance). Le coût grandit avec la longueur du trait. Avec ME-01 non corrigé, c'est
**tout** trait en mode Metal ; en Normal, tout trait sur une page qui contient un surlignage.
*À faire*, deux options cumulables :
- (a) **aperçu natif inséré dans la pile** : une `PKCanvasView` d'aperçu dans la `ZStack` SwiftUI (`UIViewRepresentable`), entre
  l'encre et le plan du surligneur. L'ordre des calques est conservé et le rendu reste GPU, sans image CPU.
- (b) **aperçu incrémental en tuiles** (256 px) : ne rasteriser que les tuiles touchées par les nouveaux points depuis la dernière
  image, plus une marge pour le lissage des derniers points ; garder les autres tuiles.

L'image finale au lever reste exactement celle d'aujourd'hui. *Ordre de grandeur* : pour un trait long, on passe de 1 à 2 Mpx à
65–260 kpx par image (8 à 30 fois moins). *Mesure* : signpost « preview raster » (pixels/image), Time Profiler pendant 30 traits longs.

**ME-03 — Surligneur en cours : tout le Canvas pleine page redessiné à chaque image, dans les deux modes.**
`GPenMarkerRenderer.swift:392-410` : à chaque point, le `Canvas(opaque: true)` remplit la page, puis repeint **tous** les surlignages
validés et le trait actif. Sur une page de 4 Mpx, c'est 16 Mo de tampon repeint à chaque image, plus la fusion multiply.
*À faire* : séparer le **validé** (image ou tuiles de facteurs en cache, déjà calculées par le chemin Metal, à ajouter au Normal) de
l'**actif** (seul le trait en cours est redessiné, dans un petit calque limité à ses bornes, avec la même fusion). Le produit des
facteurs est associatif : `validé × actif` donne exactement le même résultat que le Canvas complet. C'est la propriété qu'utilise déjà
le shader `sidenotes_combine_marker_factors`.
*Risque* : bords antialiasés à vérifier pixel par pixel (tests RG-91/92 existants). *Mesure* : hitches et CPU pendant 20 surlignages
sur une page qui en contient déjà 50.

### P1

**ME-04 — Un `CAMetalLayer` avec 2 drawables pour chaque tuile de 256 px.**
`MetalMarkerOverlay.swift:35-61` + `MetalPlanePresentation.swift:192-207`. Pour chaque tuile, on a :
- une passe GPU qui recopie la texture de facteur dans un drawable ;
- un calque que Core Animation compose ;
- puis un groupe hors écran (`compositingGroup` + `blendMode`).

Jusqu'à 32 calques (profil « large ») : environ 32 × (512 Ko de facteur + 512 Ko de drawables).
*À faire*, deux pistes à prototyper :
- (a) les surfaces partagées sont déjà en mémoire unifiée : les exposer **directement** comme contenu de calque (`IOSurface` /
  texture IOSurface, `makeTexture(descriptor:iosurface:plane:)`). On supprime ainsi drawables, passe de recopie et `present`.
  À valider avec l'option Xcode « Color Copied Images ».
- (b) à défaut, **un seul `CAMetalLayer` par plan de page visible** : un drawable par page, où l'on dessine les tuiles en un passage.

*Mesure* : Metal System Trace (encodeurs et drawables par changement), Core Animation (calques, hors écran).

**ME-05 — Facteurs en RGBA16F rasterisés par CoreGraphics en flottant.**
`MarkerSharedSurface.swift:34/51`, `Metal4FactorBackend.swift:56`. Il y a 8 octets par pixel. Le contexte CG 16 bits flottant est un
chemin lent du CPU, et l'alpha est toujours 1 : 2 octets inutiles par pixel.
*À faire* : un surlignage vectoriel est **une couleur et une couverture**. Il suffit de rasteriser la **couverture en R8**
(1 octet/pixel, contexte alpha seul, rapide), puis le GPU calcule `facteur = 1 − α·(1 − c)` (multiply), ou son complément (screen),
en float32. On ne garde le RGBA16F que pour l'accumulation produite (sortie du compute), voire en `.rgba16Float` limité aux tuiles très
superposées.
*Ordre de grandeur* : 8 fois moins d'octets à rasteriser et téléverser par surlignage. *Risque* : parité d'antialiasing avec le Canvas
de référence, à prouver par les tests de parité RG-91/92/117/118.

**ME-06 — Changement de zoom : toutes les tuiles visibles sont refaites d'un coup.**
`setDisplayScale` arrondit `zoom × écran` à l'entier supérieur (2 à 8). Le changement d'échelle provoque
`resetResources()` / `tiles.removeAll()` (`RegionalInkRasterCache.swift:75`), puis le raster complet de l'encre et des facteurs.
*À faire* : garder l'ancien niveau affiché (mis à l'échelle) pendant la reconstruction. Rasteriser **d'abord les tuiles du viewport**,
puis le reste à la demande du défilement. Ajouter une petite hystérésis : pas de nouveau niveau si l'on revient à l'échelle précédente
en moins de 0,5 s. Le pincement lui-même reste une simple transformation, comme aujourd'hui.
*Mesure* : 20 zooms avant/arrière sur une page dense, temps de reconstruction et pics CPU.

**ME-07 — L'aperçu du stylo reconstruit tout le `PKStroke` à chaque image** (suite de EN-02, toujours ouvert).
`GPenTEngine.swift:267-280` : `stroke(penDots())` puis `PKDrawing(strokes:[trait])`, soit un coût proportionnel à la longueur du trait
à chaque tick.
*À faire*, **pour les encres opaques uniquement** : figer les segments stabilisés dans un trait partiel déjà rendu, et ne recalculer que
la **queue vivante** (les N derniers points, qui peuvent encore être lissés). Les surligneurs translucides restent entiers : des
morceaux superposés y doubleraient l'opacité aux jointures.
*Mesure* : temps du callback p95 (cible existante ≤ 2 ms), traits de 2 000 points.

**ME-08 — Ensembles de résidence Metal recréés à chaque soumission.**
`MetalAnnotationCompositor.swift:131`, `Metal4FactorBackend.swift:134` : `makeResidencySet` est appelé à chaque commande.
*À faire* : un ensemble persistant par moteur, avec `addAllocation`/`removeAllocation` à l'insertion et à l'éviction du cache, puis
`commit()` seulement si l'ensemble a changé. Petit gain CPU par soumission, sans effet sur le rendu.

### P2 — Interface et animations (les deux modes)

**ME-09 — Fond d'application flouté en temps réel.** `Glass.swift:72/76` : deux cercles de 300–320 pt flous, rayon 90, sur l'accueil,
l'éditeur photo et les fiches. Le filtre de flou est recalculé dès que quelque chose bouge au-dessus (défilement de la bibliothèque,
verre). *À faire* : `RadialGradient` (ou `EllipticalGradient`) de même couleur et de même étendue. Le rendu est visuellement identique
et ne demande aucun filtre.

**ME-10 — Photo floutée en fond de l'éditeur de page.** `PageEditorView.swift:73` : `blur(radius: 50)` sur une image plein écran.
*À faire* : pré-flouter **une fois** une version réduite (Core Image, 1/8 de la taille), puis l'afficher agrandie.

**ME-11 — Compagnon : clignement toutes les 3,5 à 7 s, sans condition** (`CompanionView.swift:612`, EN-10 toujours ouvert). Chaque
clignement invalide la zone du canevas située sous le compagnon. *À faire* : mettre la boucle en pause hors scène active, en Mode
économie d'énergie, avec « Réduire les animations », et pendant un contact du stylet. Les figures sont déjà conditionnées.

**ME-12 — Verre (Liquid Glass) au-dessus d'un canevas qui change.** Exemple : le compteur de pages `glassCapsule(interactive: true)`
au-dessus du carnet (`EditorScreenActions.swift:23`). Le verre échantillonne ce qui est derrière lui à chaque image de défilement ou
d'écriture. *À faire* : en **Mode économie d'énergie uniquement**, remplacer par la capsule opaque `Theme.card` (le repli iOS 17 existe
déjà dans `glass(_:)`). Au repos et en mode normal, rien ne change.

**ME-13 — Animations répétées pendant une attente.** Exemple : `.symbolEffect(.pulse, options: .repeating)` pendant la rédaction IA
(`PageContentView.swift:267`). *À faire* : `options: .repeat(3)`, ou un pulse lié à l'arrivée de chaque morceau de texte.

### Nettoyage

**ME-14 — Import d'encre vers Metal sans appelant.** `MetalAnnotationResources.ink(_:)` (copie CPU du `CGImage` dans un tampon
linéaire) et l'entrée `.raster` de `MetalPlaneRequest` ne sont plus utilisées par `MetalInkOverlay` depuis RG-136. Les retirer réduit la
surface de code, ou les garder documentés comme interdits pour l'encre opaque.

**ME-15 — Le repli et le plan Metal restent montés ensemble pendant la préparation** (`MetalPlanePresentation.swift:326`). La double
composition est bornée dans le temps. Elle est acceptable, mais doit compter dans les mesures « tuiles par seconde ».

## 5. Plan d'action proposé (par lots, sans perte de confort)

| Lot | Contenu | Pourquoi d'abord | Validation |
|---|---|---|---|
| A | ME-01 + ME-14 | Simple, aucune différence visuelle, gain immédiat en mode Metal | Tests de parité existants, CI verte, Power Profiler écriture 10 min Normal vs Metal |
| B | ME-02 (option a) + ME-03 | Les deux plus gros coûts **par image**, dans les deux modes | Traits longs et surlignages, comparaison des pixels au lever, hitches p95 |
| C | ME-09 à ME-13 | Petits, sûrs, visibles en mode économie | Captures avant/après, Mode économie d'énergie |
| D | ME-05 puis ME-04 | Refonte du plan de surligneur : prototypes mesurés | Parité RG-91/92/117/118, Metal System Trace |
| E | ME-06, ME-07, ME-08 | Optimisations fines | Mesures zoom et callback stylo |

Mode adaptatif proposé, avec le profil `EnergyProfile` existant et le Mode économie d'énergie d'iOS :
- **ne jamais toucher** à la cadence du stylet, à la résolution finale, à la latence, ni à l'OCR et à la sauvegarde ;
- en Autonomie maximale ou en Mode économie d'énergie :
  - verre → matériau opaque ;
  - compagnon endormi ;
  - miniatures recalculées après 2 s d'inactivité ;
  - aperçu marqueur à 60 Hz (déjà le cas hors Performance) ;
  - moteur Metal coupé, ce que fait déjà `RenderEnergyProfile` en profil compact, en préférant le natif.

## 6. Mesurer avant d'affirmer

1. Même iPad, même SHA en Release, même carnet de test (10/100/500 pages : encre dense, 0/50/200 surlignages, PDF, photos),
   luminosité fixe, hors charge, température revenue au repos. Le protocole détaillé est dans `docs/PERFORMANCE_METAL.md` § 2.
2. Instruments sur Mac :
   - Power Profiler (énergie CPU/GPU/affichage) ;
   - Time Profiler (`PKDrawing.image`, `CGContext` flottant, `Canvas`) ;
   - Metal System Trace (soumissions, drawables) ;
   - Core Animation / Animation Hitches.
   
   Options de débogage de rendu : « Color Copied Images » et « Color Offscreen-Rendered ». HUD Metal : `MTL_HUD_ENABLED=1`.
3. Compteurs locaux proposés, sans télémétrie, en signposts `os_signpost` : pixels rasterisés par image d'aperçu, tuiles d'encre et
   de facteurs refaites par geste, soumissions Metal et drawables par minute, calques Metal montés.
4. Critères :
   - zéro travail au repos ;
   - zéro raster CPU de l'encre sur une page sans composition ;
   - pixels d'aperçu par image indépendants de la longueur du trait (ME-02) ;
   - aucune régression de parité, de latence perçue ni de hitches p95 ;
   - gain d'énergie prouvé sur au moins 2 scénarios avant d'activer quoi que ce soit par défaut.

## 7. Sources

- Apple — Reducing your app's battery use : https://developer.apple.com/documentation/xcode/reducing-your-app-s-battery-use
- Apple — Measuring your app's power use with Power Profiler : https://developer.apple.com/documentation/xcode/measuring-your-app-s-power-use-with-power-profiler
- Apple — Understanding the Metal 4 core API : https://developer.apple.com/documentation/metal/understanding-the-metal-4-core-api
- Apple — CAMetalLayer : https://developer.apple.com/documentation/quartzcore/cametallayer
- Apple — Creating a texture from an IOSurface (`makeTexture(descriptor:iosurface:plane:)`) : https://developer.apple.com/documentation/metal/mtldevice/maketexture(descriptor:iosurface:plane:)
- Apple — Understanding Metal Performance HUD metrics : https://developer.apple.com/documentation/xcode/understanding-metal-performance-hud-metrics
- Apple — CADisplayLink preferredFrameRateRange : https://developer.apple.com/documentation/quartzcore/cadisplaylink/preferredframeraterange
