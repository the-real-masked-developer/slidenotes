# Décisions d'architecture

> Mémoire commune Claude + ChatGPT. Une décision = date, quoi, pourquoi. Ne pas revenir dessus sans justification écrite et accord de l'utilisateur.

## Compilation et distribution
- **2026-11-30 — XcodeGen + GitHub Actions** (`project.yml`, `.github/workflows/build-ipa.yml`). Pourquoi : pas de Mac. Un runner macOS GitHub (Xcode 26) compile un `.ipa` **non signé** ; Sideloadly ou SideStore le signent avec l'identifiant Apple de l'utilisateur. Le dépôt est public pour que les compilations soient gratuites.
- **2026-11-30 — iOS 17 minimum, Swift 5 (pas le mode strict 6)**. Liquid Glass via `if #available(iOS 26, *)` (`Views/Glass.swift`).
- **En cours (ChatGPT, PR #1)** — distribution SideStore, versioning automatique, mise à jour native, protection des données pendant les mises à jour.

## Données
- **Bibliothèque dans un dossier choisi** (iCloud Drive recommandé) : `Services/StorageManager.swift`. Le signet de sécurité du dossier est gardé dans le **trousseau** (il survit à la réinstallation). Les réglages sont recopiés dans `settings.json` du dossier (`SettingsMirror`).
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
- **Schéma refait** : l'IA renvoie la **structure** (nœuds au texte exact, niveaux, liens), et l'app la **redessine en vectoriel** (`DiagramLayout`, `DiagramCard`). Pourquoi : gratuit, net dans le PDF, sans image générée.
- Langue des réponses : français par défaut (termes d'origine entre parenthèses), option langue de la diapo ou anglais ; « Ma filière » adapte le niveau.
- Les clés sont dans le trousseau, jamais dans le dépôt.

## Export
- PDF (avec sommaire), PNG, `.slidenotes` (JSON complet, réimportable). Vers GoodNotes : « nouvelles pages » seulement (`exportedAt`). Le rendu d'export utilise les mêmes vues SwiftUI que l'écran (`PageExporter`).
