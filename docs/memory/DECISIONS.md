# Décisions d'architecture

> Mémoire commune Claude + ChatGPT. Une décision = date, quoi, pourquoi. Ne pas revenir dessus sans justification écrite et accord de l'utilisateur.

## Compilation et distribution
- **2026-11-30 — XcodeGen + GitHub Actions** (`project.yml`, `.github/workflows/build-ipa.yml`). Pourquoi : pas de Mac. Un runner macOS GitHub (Xcode 26) compile un `.ipa` **non signé** ; Sideloadly ou SideStore le signent avec l'identifiant Apple de l'utilisateur. Le dépôt est public pour que les compilations soient gratuites.
- **2026-11-30 — iOS 17 minimum, Swift 5 (pas le mode strict 6)**. Liquid Glass via `if #available(iOS 26, *)` (`Views/Glass.swift`).
- **2026-11-30 — Distribution gratuite via SideStore (demande confirmée ; implémentation en cours, PR #1)** : GitHub Actions produit l'IPA non signé ; chaque utilisateur le signe avec son compte Apple. Le renouvellement est distinct d'une mise à jour et dépend de SideStore et des contraintes iOS ; pas de serveur ni abonnement développeur ajouté.
- **2026-11-30 — Identité stable** : conserver `com.monnom.slidescan`, le nom de service Keychain existant et le format des carnets. Une signature compatible et une installation par-dessus l'existante sont nécessaires pour maximiser la continuité ; aucune garantie de restauration du Keychain après suppression ou changement de compte.
- **2026-11-30 — Stratégie de versioning et publication (implémentée, non vérifiée)** : PR #1 utilise `1.0.<GITHUB_RUN_NUMBER>` et build = numéro du run ; contrôle du bundle, du plist, de l'archive et SHA-256 ; publication stable seulement depuis main après build, catalogue `source.json` et manifeste `update.json` associés. Tester monotonicité, relances et publication complète avant livraison.
- **2026-11-30 — Updater natif (implémenté, non vérifié)** : `AppUpdater.swift` vérifie le manifeste au lancement/retour actif et sur demande, avec intervalle de six heures en usage. Intégration dans Réglages, composants verre existants, transfert vers SideStore après sauvegarde. Liens SideStore et schéma du catalogue à valider auprès des sources officielles et sur appareil ; le catalogue utilise une image provisoire. Ne pas présenter ces fonctions comme livrées.
- **2026-11-30 — Sauvegarde avant installation (implémentée, non vérifiée)** : copie distincte et externe de la bibliothèque, contrôles des tailles et médias référencés, blocage sur erreur ou iCloud incomplet ; snapshot des identifiants de cahiers et des accès (jamais des valeurs de secrets) pour contrôle après mise à jour. Pas de garantie absolue de complétude, ni de sauvegarde préalable lorsque l'utilisateur lance directement l'installation depuis SideStore. Préserver les sauvegardes courantes et la possibilité de restauration.

- **01/12/2026 — CI de la branche distribution** : exécution à chaque push de la branche dédiée et de main ; Python 3.12 explicite ; publication strictement réservée à main après build. Catalogue SideStore v2 et liens documentés vérifiés auprès de https://docs.sidestore.io/docs/advanced/url-schema et https://sidestore.io/sidestore-source-types/interfaces/App.html. Validation réelle encore requise.

- **2026-12-01 — Versioning explicite et icône de catalogue** : XcodeGen doit générer les clés de version avec `$(MARKETING_VERSION)` et `$(CURRENT_PROJECT_VERSION)` ; le contrôle de l'IPA demeure bloquant. PR #1 inclut désormais PR #9 pour valider un paquet commun. Publication du PNG Lavande 1024 comme asset de release `AppIcon.png`, URL versionnée dans source.json, hash dans SHA256SUMS. Compilation et tests sur appareil en attente.

## Apparence
- **2026-12-01 — Choix d'icône natif et thème indépendant (validé utilisateur, implémentation à vérifier)** : Lavande = AppIcon primaire, Prune et Porcelaine = alternatives déclarées par `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`. `UIApplication.setAlternateIconName` à la demande, état lu auprès du système, erreur affichée. Thème `@AppStorage` local et `preferredColorScheme` appliqué à la fenêtre ; système par défaut. Pas de synchronisation des préférences d'apparence par iCloud. PNG 1024 × 1024 sans arrondis prédécoupés, rendus par CoreGraphics depuis les couleurs exactes et chemins vectoriels, catalogue généré avant XcodeGen, aucune dépendance externe. Le verre est précalculé dans les icônes (pas de promesse de fichier .icon multicouche) ; Liquid Glass natif conservé pour les commandes. API Apple : https://developer.apple.com/documentation/xcode/configuring-your-app-to-use-alternate-app-icons et https://developer.apple.com/documentation/SwiftUI/View/preferredColorScheme(_:). Vérification plist en CI, puis tests de signature et changement d'icône réels.

## Données
- **Bibliothèque dans un dossier choisi** (iCloud Drive recommandé) : `Services/StorageManager.swift`. Le signet de sécurité du dossier est gardé dans le **trousseau** (peut survivre à la réinstallation si l'identité de signature reste compatible ; accès à vérifier). Les réglages sont recopiés dans `settings.json` du dossier (`SettingsMirror`).
- **Une page = un fichier** : `<carnet>/document.json` (métadonnées + ordre des pages) et `<carnet>/pages/<id>.json` ; encre dans `<id>-drawing.pk`. Pourquoi : modifier des pages différentes sur deux appareils ne crée jamais de conflit.
- **Fusion à 3 voies** (`Services/SyncEngine.swift`) : base / la mienne / l'autre. Champs simples : « la mienne si je l'ai changée ». Listes identifiées (zones de texte, images, photos, blocs, paquets) : élément par élément. Encre : traits identifiés par empreinte stable. Les conflits iCloud (`NSFileVersion`) sont fusionnés. Présence dans `presence/<appareil>.json`. Vérification à distance toutes les 4 s dans le carnet ouvert.
- **Lecture tolérante obligatoire** : tout nouveau champ d'un type `Codable` déjà enregistré doit être lu avec `decodeIfPresent` (voir `SlidePhoto`, `SideNote`, `StoredNotebook`). Pourquoi : ne jamais rendre illisibles les carnets existants.
- Corbeille 30 jours ; sauvegardes `.slidenotes` automatiques (dernière + précédente) dans un dossier au choix (`BackupManager`).

## Carnet et encre
- **Une seule toile PencilKit pour tout le carnet** (`Views/NotebookCanvas.swift`), avec pages SwiftUI dessous, chargées seulement si visibles. L'encre est découpée par page à l'enregistrement.
- **Lasso maison** (`Views/SelectionViews.swift`) : celui de PencilKit ne redimensionne pas. Le redimensionnement recalcule la position des points **sans toucher à leur épaisseur**.
- **Formes** : « trace et maintiens » (`Services/ShapeSnapper.swift`).
- Les éléments posés sur la page (photos de diapo, images, zones de texte) sont en **coordonnées de page** (largeur A4 = 595 pt). La page s'allonge si un élément dépasse.

## Photos de diapo
- **La photo est un élément de page** (`SlidePhoto`), pas une page : image rognée + texte + notes + schéma refait. Fichiers `<id>-photo-original` (pour re-rogner) et `<id>-photo.jpg`.
- **Placement par défaut : une diapo par page, à la suite** (fin du carnet, en haut, pleine largeur) ; option « sous le contenu de la page affichée ».
- **Lecture du texte** (`Services/TextRecognizer.swift`, Vision `.accurate`, FR + EN) : titre d'abord, colonnes détectées par l'**alignement à gauche** (au moins 3 lignes), lignes coupées recollées. **Rien n'est jeté** : étiquettes du schéma, petit texte et numéro de diapo vont dans une section « Texte du schéma : » à la fin.

## IA
- Fournisseurs : **Google Gemini (défaut, gratuit)**, GitHub Models (gratuit), compte ChatGPT via un raccourci iOS, API OpenAI (payant). Tous passent par l'API compatible OpenAI (`Services/OpenAIClient.swift`), avec des modèles de secours en cas de modèle arrêté.
- **Catalogue de modèles à jour** (`Services/ModelCatalog.swift`) : récupéré chez chaque fournisseur avec les clés de l'utilisateur, en cache, actualisé une fois par jour.
- **Notes en marge : une seule requête par photo** (`Services/SideNotes.swift`), réponse JSON `{clé: {essentiel: [...], detail}}`. Pourquoi : quota gratuit Gemini limité (≈ 20 requêtes/jour en Flash, ≈ 500 en Flash-Lite d'après des relevés d'octobre 2026, non confirmés par Google).
- **01/12/2026 — choix automatique Gemini** (validé par la fusion demandée par l'utilisateur) (`Services/GeminiRouter.swift`) : Flash pour schéma, exercice, question de raisonnement, gros paquet de flashcards ; Flash-Lite sinon. Compteurs par jour (heure du Pacifique), 2 requêtes Flash en réserve, nouvel essai sur l'autre modèle puis GitHub Models en cas de 429. Modèles pris dans le catalogue à jour, sinon alias `gemini-flash(-lite)-latest`. Pourquoi : préserver le quota gratuit sans dégrader la qualité.
- **Schéma refait** : l'IA renvoie la **structure** (nœuds au texte exact, niveaux, liens), et l'app la **redessine en vectoriel** (`DiagramLayout`, `DiagramCard`). Pourquoi : gratuit, net dans le PDF, sans image générée.
- Langue des réponses : français par défaut (termes d'origine entre parenthèses), option langue de la diapo ou anglais ; « Ma filière » adapte le niveau.
- Les clés sont dans le trousseau, jamais dans le dépôt.

## Export
- PDF (avec sommaire), PNG, `.slidenotes` (JSON complet, réimportable). Vers GoodNotes : « nouvelles pages » seulement (`exportedAt`). Le rendu d'export utilise les mêmes vues SwiftUI que l'écran (`PageExporter`).
