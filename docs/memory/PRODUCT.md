# Produit : vision, exigences, préférences

> Mémoire commune Claude + ChatGPT. Mettre à jour dès qu'une préférence est exprimée ou une maquette validée.

## Vision
Un **cahier de prise de notes** façon GoodNotes, pensé pour les cours avec diapos projetées. On photographie la diapo, et elle arrive **sur la page**, recadrée, avec son texte retapé et des **notes en marge** écrites par l'IA. On écrit par-dessus au stylet, on révise avec des flashcards, et tout est synchronisé entre l'iPhone et l'iPad.

## L'utilisateur
- Étudiant (cours de médecine/biologie en **anglais** vus jusqu'ici : oncologie, carcinogenèse). Il veut des notes **en français** par défaut.
- iPhone + iPad, **PC Windows**, **pas de Mac**. Compte Apple gratuit (signature 7 jours) ; priorité confirmée à la distribution gratuite via SideStore, sans abonnement développeur payant.
- Utilise **GoodNotes** pour centraliser ses cours (export PDF « nouvelles pages » vers GoodNotes).
- App **personnelle**, partage avec les amis via catalogue SideStore et GitHub Releases prévu ; pas de publication App Store demandée.

## Exigences (par ordre d'importance)
1. **Aucune perte de données** : bibliothèque hors de l'app (iCloud Drive), corbeille, sauvegardes, réinstallation transparente, sessions simultanées iPhone/iPad fusionnées.
2. **Aucune perte d'information** : ne jamais ignorer du texte de la diapo (les étiquettes de schéma sont conservées, éventuellement masquées à l'affichage).
3. **Précis, performant, rapide, simple**.
4. **Ergonomie GoodNotes** : pages qui défilent, outils en haut, stylo/surligneur/gomme/lasso/texte, formes, redimensionnement au lasso **sans changer l'épaisseur des traits**.
5. **Interface moderne, plate et « verre »** (Liquid Glass), **ultra intuitive et minimaliste**, **animations légères partout**.
6. **Gratuit d'abord** : IA Gemini gratuite par défaut ; chaque option payante annonce son coût.
7. Tout doit rester **aéré et bien organisé**, même quand les notes IA sont longues.

## Préférences validées
- Photo de diapo : **pré-rognée**, posée automatiquement **à la suite** (une diapo par page, en haut, pleine largeur), texte affichable ou masquable, redimensionnable.
- Notes en marge automatiques après chaque photo : **complément d'information, réexplication pédagogique, schéma expliqué, correction**. Une seule requête IA par photo. Sur la page : l'essentiel (2 à 4 puces) ; le détail dans la fiche.
- Schéma détecté : **schéma refait à neuf avec le même texte** et/ou **explication pédagogique détaillée** (par défaut : les deux), au lieu de la liste brute des étiquettes.
- Papiers : blanc, granuleux, crème × vierge, ligné, quadrillé, pointillé ; couverture optionnelle.
- Dossiers avec **icône personnalisable au centre** (symbole ou emoji).
- Flash **désactivé par défaut**.
- Flashcards générées par l'IA, avec choix du nombre et des consignes.
- Sélecteur de modèles d'IA **à jour** (liste récupérée chez les fournisseurs).
- Couleurs **modernes et harmonieuses** (tendances 2026 : calmes, naturelles, encres profondes) ; palettes personnelles.
- Épaisseurs : 1er toucher = choisir, 2e toucher = **curseur visible en biseau**, valeur mémorisée par bouton.
- Rien ne doit « traverser » les barres d'outils : elles sont touchables à tout moment.
- Sur iPhone, pouvoir défiler au doigt sans écrire (outil ✋ Naviguer).
- README **pédagogique** et toujours à jour, avec maquettes.

## Identité visuelle
- 01/12/2026 : trois palettes exactes fournies et retenues pour les variantes de logo (fichier `docs/design/references/knowledge-flow-selected-palettes.json`), géométrie originale intacte, finition verre demandée ensuite. L'utilisateur veut pouvoir changer l'icône dans les réglages et choisir le thème clair/sombre. Mode système et indépendance de l'icône proposés. Maquette HTML/CSS à valider avant implémentation ; une version antérieure également appréciée reste à identifier précisément.
- 01/12/2026 : l'utilisateur souhaite désormais conserver l'icône telle quelle et explorer les couleurs lavande. Maquette de travail fondée sur le concept 03 original, sans déplacement ; palette finale à valider.
- 01/12/2026 : choix du logo via atelier interactif HTML/CSS, couleurs des blocs indépendantes et déplacements par curseurs ; utiliser le JSON final transmis par l'utilisateur, pas une approximation visuelle. Palette et positions encore à choisir.
- 01/12/2026 : demande d'un S plus reconnaissable tout en conservant la notion de blocs. Couleur jade questionnée, palette finale non validée. Nouvelles variantes exploratoires dans `docs/design/references/knowledge-flow-s-blocks.html` ; ne pas remplacer le logo de référence avant validation.
- 01/12/2026 : **présenter systématiquement les propositions graphiques en HTML/CSS** sous forme de maquettes consultables ; SVG autorisé pour le symbole vectoriel. Ne pas remplacer les maquettes par de simples images générées ou du code seul.
- 01/12/2026 : préférence explicite pour le concept de logo 03 — Knowledge Flow. Géométrie et palette de l'esquisse de référence conservées dans `docs/design/references/knowledge-flow-concept-03.svg`. Rendu Liquid Glass définitif non validé, aucune refonte de l'interface impliquée.

## Maquettes
- `docs/images/*.png` : maquettes HTML fidèles (bibliothèque, caméra, carnet, lasso, IA, flashcards, bannière). **Pas encore validées sur appareil**, à remplacer par de vraies captures.
