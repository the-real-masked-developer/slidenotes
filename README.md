# SlideScan

Cahier de prise de notes pour iPhone et iPad. Tu photographies les diapos projetées en cours. L'app les recadre automatiquement, reconnaît le texte, puis tu prends tes notes directement sur la page : au stylet, au clavier ou avec ChatGPT.

## Fonctionnement

**Bibliothèque**
- Les **dossiers** et sous-dossiers ont une couleur et une icône au centre, au choix parmi des symboles ou un emoji.
- Les carnets s'affichent en couvertures colorées.
- Une **corbeille** garde les carnets supprimés 30 jours.
- Pour créer un carnet : titre, page de couverture **avec ou sans**, et papier par défaut (teinte et motif).

**Carnet**
- Les pages défilent à la suite, verticalement, avec zoom.
- On écrit directement dessus : avec l'Apple Pencil sur iPad, avec le doigt sur iPhone (réglable).

**Barre d'outils**
- **Stylo** :
  - quatre types : plume, bille, pinceau ou crayon ;
  - 3 couleurs et 3 épaisseurs favorites ; touche à nouveau une couleur pour la changer dans la palette ;
  - option pointillés ;
  - option formes : trace un trait, un cercle, un rectangle ou un triangle, garde le stylet immobile, et la forme se redresse.
- **Surligneur** : 3 couleurs et 3 épaisseurs.
- **Gomme** : trait entier ou partielle, avec 3 tailles. Le double-tap de l'Apple Pencil bascule vers la gomme.
- **Lasso** :
  - entoure des traits, des textes ou des images, ou touche une image ou une zone de texte pour la sélectionner ;
  - **déplace** la sélection, et **redimensionne-la par les coins : l'épaisseur des traits ne change pas** ;
  - les textes et les images suivent ;
  - tu peux aussi recolorer, dupliquer ou supprimer la sélection.
- **Images** : *+ › Insérer une image*, à déplacer et redimensionner au lasso.
- **Papiers** :
  - teintes : blanc, granuleux ou crème ;
  - motifs : vierge, ligné, quadrillé ou pointillé ;
  - réglables par carnet et par page ;
  - page de couverture activable ou désactivable (menu ⋯).
- **Flashcards** (menu ⋯) :
  - l'IA génère un paquet à partir de la page, du carnet entier ou d'une plage de pages ;
  - tu choisis le nombre de cartes et peux ajouter des consignes ;
  - le coût est annoncé avant de générer ;
  - mode révision (retourner la carte, « Je sais » / « À revoir »), cartes modifiables, export Anki / Quizlet.
- **Texte** : touche la page pour poser une zone de texte. Tu peux la déplacer, l'élargir, changer sa couleur et sa taille.
- **Annuler / Rétablir**.

**En haut de l'écran**
- **Pages** : miniatures, à réordonner en les glissant, avec duplication, choix du papier et suppression.
- **Recherche** : dans le texte des diapos et dans tes zones de texte.
- **+** pour ajouter une page après la page courante : vierge, lignée, quadrillée, pointillée, scan d'une diapo ou photo importée.
- **⋯** pour la page courante : texte et rognage de la diapo, papier, duplication, suppression. On y trouve aussi les exports.

**Photo d'une diapo, directement sur la page** (bouton 📷 en haut)
- La photo apparaît sur la page que tu regardes, déjà rognée, avec son texte reconnu dessous. S'il ne reste plus de place, une page suivante est créée.
- Elle est sélectionnée avec une mini-barre : afficher ou masquer le texte · rogner · modifier le texte · ✨ IA · supprimer.
- Tu la déplaces et la redimensionnes par les coins ; le texte suit.
- Les réponses IA ajoutées se placent sous la photo.

**Scanner une diapo**
- Détection en direct, avec capture automatique si tu l'actives.
- Pince pour zoomer, touche pour faire la mise au point. Le flash est désactivé par défaut.
- Le texte de la diapo est reconnu automatiquement.

**✨ Assistant IA** (pour la page courante) :
- décrire les images et les schémas ;
- compléments d'information ;
- substituts ;
- idées d'illustrations ;
- question libre.

Chaque réponse peut être ajoutée à la page.

Trois modes de connexion au choix (*Réglages*), avec le coût affiché partout :
- **GitHub Models : gratuit (par défaut).** Modèles OpenAI avec un nombre de requêtes limité par jour. Il suffit d'un jeton GitHub gratuit, et le guide est dans les Réglages.
- **Compte ChatGPT : inclus dans l'abonnement.** Passe par un raccourci iOS.
- **API OpenAI : payant, tout inclus.** Avant chaque action, l'app affiche le coût estimé ; après, le coût réel, puis le total du mois. Tu peux fixer un plafond mensuel.

La génération d'images n'est disponible que via l'API (environ 0,055 € par image).

**Vers GoodNotes**
- *⋯ › Vers GoodNotes › Nouvelles pages*, puis GoodNotes › *Importer dans un carnet existant*.
- Le PDF contient un sommaire.

**Autres exports** : carnet SlideScan (`.slidenotes`, modifiable), PDF, PNG.

## Tes données : synchronisées et protégées

1. **Bibliothèque dans iCloud Drive** (proposé au premier lancement, modifiable dans *Réglages › Bibliothèque*) :
   - les carnets vivent dans le dossier « SlideScan Library » d'iCloud Drive, **hors de l'app** ;
   - synchronisation automatique entre l'iPhone et l'iPad : sur le second appareil, choisis le même dossier ;
   - rien n'est perdu si l'app est supprimée.
2. **Réinstallation transparente** :
   - le dossier est mémorisé dans le **trousseau** de l'appareil, qui survit à la suppression de l'app ;
   - à la réouverture, la bibliothèque et les réglages reviennent tout seuls ;
   - si iOS refuse de rouvrir le dossier automatiquement, l'app demande **une seule fois** de le resélectionner.
3. **Corbeille** de 30 jours pour les carnets.
4. **Sauvegardes `.slidenotes`** automatiques, avec la version précédente (voir ci-dessous).
5. **Conseil** : installe avec **AltStore** ou **SideStore**, qui renouvellent l'app tout seuls. Ainsi, elle n'expire jamais et n'a pas besoin d'être réinstallée.

## iPhone et iPad en même temps

- **Une page = un fichier** : modifier des pages différentes sur les deux appareils ne crée jamais de conflit.
- **Même page modifiée des deux côtés** : fusion automatique. Les traits, zones de texte, images et photos des deux appareils sont conservés ; une suppression n'efface pas ce que l'autre vient de modifier.
- **En direct** : les changements de l'autre appareil apparaissent en quelques secondes, avec un petit message.
- **Présence** : sous le titre, l'indication « Aussi ouvert sur l'iPad » s'affiche.
- **Conflits iCloud** (deux appareils hors ligne) : détectés et fusionnés automatiquement.
- **Une page supprimée** d'un côté pendant que l'autre la modifiait est **conservée**.

## Sauvegardes automatiques

Chaque cahier est sauvegardé en `.slidenotes` quelques secondes après chaque modification et quand l'app passe en arrière-plan. La version précédente est conservée. Tout se règle dans *Réglages › Sauvegardes* :
- **Par défaut** : *Fichiers › Sur mon iPhone › SlideScan › Sauvegardes*. Ce dossier est supprimé si l'app est supprimée.
- **Recommandé** : choisis un dossier **hors de l'app**, dans iCloud Drive ou ailleurs dans « Sur mon iPhone ». Tes sauvegardes survivent alors à tout.
- **Pour restaurer** : *Mes cahiers › Importer* (ou « Restaurer une sauvegarde » si la liste est vide).

À propos de GoodNotes : son format `.goodnotes` est fermé, donc l'échange se fait en **PDF**, que GoodNotes convertit en pages de carnet.

## Installation gratuite (sans Mac, depuis un PC Windows)

### 1. Compilation automatique sur GitHub
Le dépôt contient un workflow (`.github/workflows/build-ipa.yml`) qui compile l'app sur un Mac de GitHub à chaque envoi sur `main`.
- Dans le dépôt, va dans l'onglet **Actions**, ouvre le dernier « Compiler l'app (IPA) », puis télécharge l'artefact **SlideScan-ipa**. C'est un `.zip` qui contient `SlideScan.ipa`.
- C'est gratuit : illimité pour un dépôt public, et environ 200 minutes de Mac par mois pour un dépôt privé (une compilation prend environ 5 à 10 minutes).

### 2. Installation sur l'iPhone et l'iPad avec Sideloadly (Windows)
1. Installe **iTunes** et **iCloud** dans leur version téléchargée sur le site d'Apple, **pas celle du Microsoft Store**, puis installe **Sideloadly** (sideloadly.io).
2. Branche l'iPhone en USB, puis touche « Faire confiance à cet ordinateur ».
3. Dans Sideloadly, glisse `SlideScan.ipa`, entre ton **identifiant Apple** (gratuit), puis clique sur **Start**.
4. Sur l'iPhone, ouvre *Réglages › Général › VPN et gestion de l'appareil*, puis fais confiance à ton identifiant Apple.
5. Active *Réglages › Confidentialité et sécurité › **Mode développeur*** (l'iPhone redémarre).
6. Recommence pour l'iPad.

**Limites du compte Apple gratuit :**
- L'app expire **au bout de 7 jours**. Il suffit de la réinstaller avec Sideloadly : tes cahiers sont conservés.
- 3 apps installées de cette façon au maximum par appareil.

Pour ne plus y penser, utilise **AltStore** (AltServer sur le PC) : il renouvelle l'app automatiquement quand le PC et l'iPhone sont sur le même Wi-Fi. Autre option, **SideStore** : il renouvelle l'app directement depuis l'iPhone après une première configuration sur le PC.

Configuration requise : iOS 17 minimum. Le design Liquid Glass natif s'active sur iOS 26.

## Architecture

| Fichier | Rôle |
|---|---|
| `Services/CameraService.swift` | AVFoundation, détection live, capture auto, zoom, exposition |
| `Services/QuadDetector.swift` | Détection des contours de la diapo (Vision) |
| `Services/ImageProcessor.swift` | Correction de perspective et amélioration (Core Image) |
| `Services/TextRecognizer.swift` | OCR précis FR/EN et reconstruction des lignes et paragraphes |
| `Services/PageExporter.swift` | Export PDF / PNG (même rendu qu'à l'écran) |
| `Services/Pricing.swift` | Tarifs, estimations, suivi des dépenses et plafond |
| `Services/OpenAIClient.swift` | ChatGPT : texte en streaming, génération et retouche d'images |
| `Views/AnnotationCanvas.swift` | Encre PencilKit, zones de texte, pointillés |
| `Models/LibraryStore.swift` | Stockage local (photo originale conservée pour pouvoir recadrer) |
| `Views/*` | Interface SwiftUI |
