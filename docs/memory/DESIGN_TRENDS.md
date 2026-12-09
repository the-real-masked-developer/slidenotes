# Veille design numérique et identité visuelle — 01/12/2026

Statut : recherche et propositions, pas une refonte approuvée. Périmètre : web, applications natives, UI/UX, identité et logo. Conserver les fonctionnalités, le parcours et les maquettes validées. Référence main inspectée : c1ac5a9f1c662fc01f2c07ad41c5e4f13e537805.

## Méthode et niveau de preuve
- Sources normatives et techniques : Apple HIG/WWDC, W3C WCAG, DTCG, MDN, web.dev.
- Recherche UX : étude CHI 2026 de Google sur 48 participants et 10 applications ; critique experte NN/g de Liquid Glass iOS 26 (2025). Les résultats de Google ne sont pas un benchmark Sidenotes ; la critique porte sur la version étudiée.
- Rapports professionnels : Figma, Envato, Adobe, LogoLounge (plus de 30 000 identités examinées selon l'auteur), WGSN/Coloro et Pantone. Signaux de marché et prévisions, pas preuves universelles d'ergonomie ou de succès commercial.

## Tendances et recommandations
| Direction | Maturité et pérennité estimée | Application |
|---|---|---|
| Calm design, densité maîtrisée, progressive disclosure | Durable | Concentration sur la page, détails à la demande sans perte de texte. |
| Expressive design | Durable si fonctionnel | Hiérarchie par formes, contrastes et mouvement signifiant. Google CHI rapporte fixation pertinente 33 % plus rapide et tâches 20 % plus rapides dans son étude. |
| Liquid Glass adaptatif | Standard Apple, évolutif | Verre réservé à la navigation et aux commandes ; contenu opaque lisible ; respecter les préférences système. |
| Design éditorial, typographie et grilles | Durable | Hiérarchie des notes et fiches, rythme et marges, pas de décoration répétée. |
| Matières douces, gradients atmosphériques | Signal artistique | Identité et états ponctuels, pas un fond permanent sous le texte. |
| IA contextuelle et contrôlable | Durable | Actions liées à la diapo, provenance/modèle, contrôle de l'utilisateur, erreur explicite et possibilité de corriger. |
| Logos flexibles, espace négatif, monogrammes, formes simples | Durable | Symbole autonome vectoriel et variantes monochromes, petites tailles, clair/sombre. |
| Logos animés, réfraction et 3D | Opportunité ciblée | Mouvement avec une raison ; aucun rendu néon permanent ni dépendance 3D sans bénéfice mesuré. |

## Technologies
- Apple WWDC26 : SwiftUI et Liquid Glass raffinés, nouveaux réglages d'apparence et API Document. Auditer Xcode 27 séparément avec matrice de compatibilité et tests ; la toolchain de production actuelle reste inchangée. SwiftUI natif, PencilKit et repli matériaux iOS 17/18 conservés.
- Icon Composer : fichier .icon multicouche, canevas 1024 x 1024 pour iOS/iPadOS, variantes clair/sombre/teinté/transparent selon OS, export aplati pour SideStore et communication. Ne pas promettre un rendu système à partir d'une simple image ; tester la compilation Xcode, le paquet signé et l'affichage sur appareils. Prévoir AppIcon compatible avec les anciens OS si nécessaire.
- Web : CSS container queries pour composants adaptatifs, OKLCH pour palettes perceptuelles, View Transition API pour transitions d'état, anchor positioning pour menus et popovers avec repli si nécessaire. SVG pour symbole et pictogrammes. Pas de migration vers une WebView pour Sidenotes.
- Design tokens : DTCG 2025.10 stable ; format ouvert pour échange et thèmes. Pour Sidenotes, centraliser d'abord les styles dans SwiftUI existant ; introduire un pipeline de tokens seulement si plusieurs cibles le justifient.
- Qualité : WCAG 2.2 AA comme référence web, contraste texte normal 4,5:1 et composants pertinents 3:1 ; cibles tactiles Apple idéalement 44 x 44 pt ; Dynamic Type, VoiceOver, Reduce Motion, Reduce Transparency. Sur web, LCP <= 2,5 s, INP <= 200 ms, CLS <= 0,1 au 75e percentile comme objectifs Core Web Vitals. Pas de mesure Sidenotes effectuée.

## Direction Sidenotes proposée — calme, expressive, matérielle
- ADN : outil de savoir, capture → compréhension → mémorisation. Priorité au contenu, pas au spectacle.
- Bibliothèque : surfaces claires chaudes ou sombres teintées, couvertures personnalisées, accents contrôlés. Carnet : papier opaque et outils verre natif ; ne pas modifier la palette d'encre utilisateur validée.
- Palette candidate originale (pas des équivalences officielles Pantone/Coloro) : papier #F4F2EB, encre #202C32, teal #235C60, jade #8FC5B5, accent cobalt #3D63D8, accent argile #D69B80. Variantes et contrastes à mesurer avant adoption.
- Signaux couleur : Transformative Teal (WGSN/Coloro 2026), Cloud Dancer (Pantone 2026), Luminous Blue (WGSN/Coloro 2027), Radiant Earth (prévision 2028). Préférer une base durable + accent, pas un cumul de tendances.
- Logo : privilégier un signe simple évoquant une diapo et sa note transformée, par exemple deux surfaces décalées dont l'espace négatif forme un S, ou une feuille pliée devenant un trait manuscrit. Éviter montagne + liste + crayon + néon simultanément. Logo vectoriel monochrome d'abord, puis matière verre multicouche. Tester 24/32/60 px, silhouette, contraste, fonds, variantes système et ressemblance avec les concurrents. Aucun logo définitif validé.
- Retours utilisateur : première icône jugée « un peu too much » ; deuxième jugée meilleure mais couleurs demandées plus modernes ; troisième proposition colorée non explicitement validée. Ne pas intégrer les images précédentes comme icône officielle sans validation.
- Prochaines étapes proposées : présenter 2–3 concepts distincts, sélectionner une direction, produire les couches et variantes, tester sur iPhone/iPad. La veille ne modifie pas le code, la distribution ou les fonctionnalités de Claude.

## Sources consultées le 01/12/2026
- Apple, [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/liquid-glass), [App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons/), [Icon Composer](https://developer.apple.com/icon-composer/), [Xcode icon guide](https://developer.apple.com/documentation/Xcode/creating-your-app-icon-using-icon-composer), [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility), [WWDC26 SwiftUI](https://developer.apple.com/videos/play/wwdc2026/269/).
- Google, [Usability Hasn't Peaked, CHI 2026](https://research.google/pubs/usability-hasnt-peaked-exploring-how-expressive-design-overcomes-the-usability-plateau/).
- Nielsen Norman Group, [Liquid Glass Is Cracked](https://www.nngroup.com/articles/liquid-glass/), 10/10/2025.
- Figma, [Web Design Trends for 2026](https://www.figma.com/resource-library/web-design-trends/); Envato, [UX/UI design trends for 2026](https://elements.envato.com/learn/ux-ui-design-trends); Adobe, [2026 Creative Trends Forecast](https://business.adobe.com/resources/creative-trends-report.html).
- LogoLounge, [2026 Logo Trend Report](https://www.logolounge.com/trend/2026-logo-trend-report); Adobe, [Logo design trends](https://www.adobe.com/express/learn/blog/logo-design-tips-trends).
- WGSN/Coloro, [2026 Teal](https://www.wgsn.com/fr/blogs/colour-year-2026-transformative-teal), [2027 Blue](https://www.wgsn.com/en/wgsn/press/press-releases/wgsn-and-coloro-reveal-colour-year-2027-luminous-blue-and-s-s-27-key), [2028 Earth](https://www.wgsn.com/en/wgsn/press/press-releases/wgsn-and-coloro-announce-colour-year-2028); Pantone, [2026 palettes](https://www.pantone.com/articles/color-of-the-year/color-of-the-year-2026-color-palettes).
- W3C, [WCAG 2.2](https://www.w3.org/TR/WCAG22/); DTCG, [2025.10](https://www.designtokens.org/tr/2025.10/format/).
- MDN, [Container queries](https://developer.mozilla.org/en-US/docs/Web/CSS/Guides/Containment/Container_queries), [OKLCH](https://developer.mozilla.org/en-US/docs/Web/CSS/Reference/Values/color_value/oklch), [Anchor positioning](https://developer.mozilla.org/en-US/docs/Web/CSS/Guides/Anchor_positioning), [View Transition API](https://developer.mozilla.org/en-US/docs/Web/API/View_Transition_API).
- web.dev, [Designing view transitions](https://web.dev/articles/designing-view-transitions) (19/11/2026), [Web Vitals](https://web.dev/articles/vitals).

## Retour utilisateur — 01/12/2026
- Parmi les trois esquisses, préférence exprimée explicitement pour **03 — Knowledge Flow** (« le 03 j'aime bien »). Retenir sa géométrie comme direction de travail ; référence exacte du symbole et de la palette : [knowledge-flow-concept-03.svg](../design/references/knowledge-flow-concept-03.svg).
- Les concepts 01 et 02 restent des explorations non retenues à ce stade ; ils ne sont pas déclarés définitivement refusés. Les anciennes icônes illustratives ne sont pas validées.
- Proposition ChatGPT, non encore validée : déclinaison Liquid Glass sobre, jade et nacre sur graphite, sans crayon ni néon. Le rendu final multicouche, les variantes et l'intégration iOS/SideStore restent à valider. Aucune refonte de l'interface autorisée par cette préférence.

## Planche de finitions — 01/12/2026
- Demande explicite : toujours présenter les propositions graphiques en HTML/CSS. Fournir une maquette visuelle consultable, pas seulement du code ou une image générée.
- [Planche Knowledge Flow](../design/references/knowledge-flow-variants.html) : six finitions sur la géométrie exacte du concept 03 (01 Référence, 02 Jade Glass, 03 Porcelain, 04 Graphite Glass, 05 Luminous Blue, 06 Mono/Teinté), échelles 24/32/60/120 px, aperçu d'écran d'accueil et logotypes clair/sombre.
- Jade Glass est la proposition recommandée par ChatGPT ; aucune finition ni modification globale de la palette n'est validée. Simulation CSS/SVG seulement. Contrôle Chromium effectué à 1120 et 390 px : six cartes, pas de débordement horizontal. Pas de validation sur iOS.

## Étude du S modulaire — 01/12/2026
- L'utilisateur demande une silhouette plus proche de la lettre S tout en conservant les blocs de Knowledge Flow. Il a aussi questionné le choix du jade : ne pas considérer la palette validée.
- [Planche HTML/CSS du S modulaire](../design/references/knowledge-flow-s-blocks.html) : 00 référence, 01 Flow (deux blocs, joint diagonal), 02 Modular (deux blocs, joint droit), 03 Stack (trois blocs). La géométrie d'origine est conservée comme référence, pas écrasée. Proposition 01 préférée par ChatGPT, aucune des nouvelles géométries validée par l'utilisateur.
- Rendu vérifié sous Chromium à 1120 et 390 px sans débordement horizontal. Effets de verre simulés, tailles de comparaison 24/40/60 px. Pas d'intégration iOS ni de refonte.

## Atelier interactif — 01/12/2026
- Demande utilisateur : modifier indépendamment la couleur et le décalage des deux blocs, puis transmettre les valeurs exactes pour reconstruire le logo. [Éditeur HTML/CSS](../design/references/knowledge-flow-editor.html), autonome, SVG + JS sans dépendance. Palette et sélecteur libre pour chaque bloc et le fond ; déplacements X/Y indépendants de -24 à +24 par 0,5 unité dans le viewBox 100 × 100 ; références original/flow/modular/offset ; simulation verre optionnelle ; export JSON sidenotes-logo-v1. Valeurs initiales non validées.
- Contrôles Chromium : palettes, valeur hex, translations SVG, géométrie, toggle verre, JSON et réinitialisation vérifiés ; pas de débordement à 1120 et 390 px. Presse-papiers et export de fichier non testés sur appareil. Aucun changement de code iOS ; attendre la configuration choisie par l'utilisateur.

## Collection lavande — 01/12/2026
- L'utilisateur souhaite conserver l'icône telle qu'elle est et explorer des tons lavande. Interprétation de travail : géométrie originale 03 de l'éditeur, translations nulles ; aucune configuration personnalisée n'a été transmise. La couleur jade n'est pas retenue comme choix imposé.
- [Planche HTML/CSS Lavender collection](../design/references/knowledge-flow-lavender.html) : huit palettes, commutateur plat/verre simulé, miniatures 24/40/60 px, choix et export des valeurs au format sidenotes-logo-v1. Lavender Ink recommandée par ChatGPT ; choix final non validé.
- Vérification Chromium par chargement du contenu HTML : huit cartes et 64 tracés, bascule verre, choix Moonstone et JSON correct, absence d'erreur JS et de débordement à 390 px. Presse-papiers non testé sur appareil. Aucun changement de code iOS.

## Choix utilisateur : trois palettes lavande et apparence — 01/12/2026
- Exigences confirmées : pouvoir changer l'icône depuis les réglages, choisir un thème clair ou sombre. Les trois configurations exactes transmises sont conservées dans [knowledge-flow-selected-palettes.json](../design/references/knowledge-flow-selected-palettes.json), géométrie original, translations nulles. L'utilisateur précise ensuite vouloir la finition verre, malgré glass:false dans les JSON d'origine : conserver les couleurs de base et appliquer le verre, sans modifier la géométrie. Il apprécie aussi une version précédemment proposée ; le référent exact n'est pas identifiable dans son dernier texte, ne pas inventer une quatrième palette validée.
- Proposition à valider : [maquette HTML/CSS Apparence](../design/references/knowledge-flow-appearance.html), thème Système/Clair/Sombre et choix indépendant de l'icône parmi Lavande, Prune et Porcelaine (noms proposés), aperçu en direct et comparaison verre/plat pour la maquette uniquement. Finition verre activée par défaut. Lavande est le choix initial de la maquette, non une décision de défaut de production.
- Implémentation future proposée : API publique UIApplication.setAlternateIconName, vérification supportsAlternateIcons, lecture alternateIconName, traitement des erreurs et sélection confirmée après succès ; icônes incluses dans le paquet Xcode, variantes iOS/iPadOS à vérifier. SwiftUI preferredColorScheme(nil/.light/.dark), réglage persistant local par appareil. Pas de changement de papier, palette d'encre, de données ni de bundle ID. L'apparence des icônes peut être affectée par les réglages iOS de l'écran d'accueil. Test après signature SideStore indispensable. Sources : https://developer.apple.com/documentation/xcode/configuring-your-app-to-use-alternate-app-icons et https://developer.apple.com/documentation/SwiftUI/View/preferredColorScheme(_:).
- Maquette vérifiée dans Chromium par injection du HTML : trois choix, thèmes indépendants, bascule verre, miniature et valeurs mises à jour, pas d'erreur JS ni de débordement à 390 px. Navigation file:// bloquée dans l'environnement de test ; aucune validation Safari/iOS ou IPA. Pas de modification du code natif avant validation de la maquette.

## Décision finale et intégration — 01/12/2026
- Utilisateur : géométrie Knowledge Flow originale, les trois palettes exactes, finition verre, Lavande par défaut. Réglages du thème et de l’icône indépendants, validés. [Référence approuvée](../design/approved/knowledge-flow-appearance.html) et [palettes](../design/approved/knowledge-flow-palettes.json).
- Implémentation iOS compilée (PR #9, run 46610323632) ; build commun distribution et CI Node 24 verts (46610696440 et 46612246951). PNG verre précalculés, pas de fichier Icon Composer multicouche. Tests physiques à faire. Les sections antérieures conservent l’historique des propositions, et ne remplacent pas cette décision.

## Collection Horizons 2026 — 09/12/2026 (Claude, validée par l'utilisateur)
- Demande : couvertures, étiquettes, icônes de dossiers et palettes modernes, harmonieuses, variées, tendances 2026 et futur. Signaux utilisés : sarcelle (WGSN × Coloro 2026), bleu lumineux (2027), terre radiante (2028), blancs cassés type Cloud Dancer (Pantone 2026), géométrie Bauhaus, courbes organiques, grain risographie, arches éditoriales.
- Planche HTML/CSS : [collection-2026.html](../design/proposals/collection-2026.html) — aperçu en direct (couleur, étiquette, titre), contrastes affichés. Vérifiée sous Chromium à 1280 et 390 px, sans débordement ni erreur. Implémentation candidate sur la branche `claude/audit-energie-collection-2026` ; validée par l'utilisateur le 09/12/2026 (« C'est parfait ! »), avec les 50 icônes de sciences ; intégrée à main.

