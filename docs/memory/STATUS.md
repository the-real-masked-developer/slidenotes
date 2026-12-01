# État du projet

> Mémoire commune Claude + ChatGPT. À mettre à jour à chaque début et fin de travail.
> Légende : ✅ compilé · 📱 vérifié sur appareil par l'utilisateur · ⏳ en cours · ❓ à décider

## Travaux en cours
| Qui | Sujet | Branche / PR | État |
|---|---|---|---|
| ChatGPT | Distribution SideStore, versioning automatique, updater natif (Liquid Glass), protection des données pendant les mises à jour | `feature/sidestore-distribution`, PR #1 | ⏳ Pas de conflit avec `main` au 01/12/2026 (7 commits de retard) |
| ChatGPT | Accompagnement de l'installation sur l'iPhone de l'utilisateur | — | ⏳ |
| Claude | Mise en place de la mémoire commune (`AGENTS.md`, `docs/memory/`) | `claude/memoire-commune` | ⏳ |

## Fonctionnalités : compilées, mais aucune encore vérifiée sur appareil
Toutes sont ✅ (compilation GitHub Actions verte) et **📱 à vérifier**. L'app n'a encore jamais tourné sur un appareil.
- Carnet façon GoodNotes : toile unique, outils, lasso avec redimensionnement à épaisseur constante, formes, pointillés, zones de texte, images, annuler/rétablir.
- Bibliothèque : dossiers avec icône, couvertures, corbeille, papiers et couverture.
- Caméra : détection en direct, capture auto, zoom, flash désactivé par défaut.
- Photo de diapo posée sur la page, placement automatique (une par page), rognage, texte affichable.
- Lecture du texte : colonnes, lignes recollées, « Texte du schéma » conservé.
- Notes en marge automatiques (4 types, essentiel + détail), schéma refait en vectoriel et/ou expliqué en détail.
- IA : Gemini (défaut), GitHub Models, compte ChatGPT (Raccourcis), API OpenAI ; sélecteur de modèles à jour ; coûts affichés ; flashcards.
- Stockage iCloud Drive, réinstallation transparente, synchro iPhone/iPad avec fusion, présence, sauvegardes.
- Exports GoodNotes / PDF / PNG / `.slidenotes`.
- Animations légères, design verre.

## À vérifier en priorité sur appareil
1. Premier lancement : choix d'iCloud Drive, création d'un carnet.
2. Photo d'une vraie diapo : cadrage, texte lu (colonnes), notes en marge avec Gemini, schéma refait.
3. Écriture au stylet, lasso et redimensionnement, performances du défilement.
4. Export vers GoodNotes.
5. Synchro iPhone + iPad sur le même carnet.

## Limites connues / risques
- Quota Gemini gratuit : ≈ 20 requêtes/jour en Flash (épuisé vite avec une note par photo). Recommander Flash-Lite. ❓ Faire de Flash-Lite le modèle par défaut (proposé, pas encore validé par l'utilisateur).
- Images générées : OpenAI (payant) ou Gemini (souvent payant, non vérifié). « Redessiner un schéma » en image : OpenAI seulement.
- Schéma refait : disposition simplifiée de haut en bas (pas une copie exacte des positions).
- Annuler/rétablir repart de zéro quand des changements de l'autre appareil sont intégrés.
- Notes en marge non automatiques en mode « Compte ChatGPT » (Raccourcis ferait sortir de l'app).
- Pages plus hautes qu'un A4 quand les notes sont longues (PDF GoodNotes).
- Liens iTunes / iCloud pour Windows (Sideloadly) non vérifiés.

## Idées en attente (non commencées)
- Recherche dans l'écriture manuscrite et conversion en texte.
- TestFlight avec envoi automatique (si l'utilisateur prend le programme développeur).
- Bascule automatique Gemini Flash → Flash-Lite → GitHub Models quand le quota est atteint, avec compteur de requêtes.
- Vraies captures d'écran dans le README.

## Diapos d'exemple fournies par l'utilisateur
- « Physical factors – ionizing radiation » (2 colonnes, schéma avec petites étiquettes, texte anglais).
- « Oxidative stress in carcinogenesis » (schéma dense sur la moitié gauche, étiquettes de taille proche du texte).
