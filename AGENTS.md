# AGENTS.md — Gouvernance et continuité de Sidenotes

Sidenotes a été développé par Claude et ChatGPT pour un seul utilisateur, étudiant, sans Mac. **GitHub est la source de vérité et la mémoire du projet.**

## Gouvernance — 07/12/2026
- Décision explicite : ChatGPT pilote et maintient Sidenotes ; les contributions historiques sont préservées.
- Une seule branche durable, `main`, sans pull request active ni nouvelle branche de travail. Préparer les modifications en commits cohérents et mettre à jour main avec vérification de sa tête (pas de force-push).
- Les anciennes variantes remplacées restent accessibles par leurs commits intégrés à l'historique, sans réintroduire leurs anciens fichiers. Suppression seulement des têtes exactes vérifiées comme ancêtres de main, jamais des tags ni releases.
- Toute publication stable est conditionnée à la compilation IPA, l'intégrité de l'artefact, la campagne XCTest intégrale et la CI modulaire vertes pour le SHA exact de main. Une nouvelle tête ou un échec bloque la publication ; validation physique reste nécessaire.
- Les campagnes QA approfondies et benchmarks supplémentaires à la demande restent séparées.

## Exception temporaire — 08/12/2026
- L'utilisateur demande explicitement une branche de migration Swift/Metal : `chatgpt/migration-swift-metal` est autorisée pour ce chantier seulement. `main` reste la branche durable et ne doit pas recevoir ces modifications avant validation et autorisation. Aucune publication depuis la branche.
- Architecture maintenable et moderne, priorité énergie sous contrainte de fluidité et de fidélité ; Metal 4 lorsque disponible, repli natif conservé. Composition incrémentale, gestion bornée des ressources GPU, planification événementielle sans boucle au repos.

## Avant d'intervenir
1. Lire **ce fichier**, `CLAUDE.md` et la mémoire du projet dans `docs/memory/` :
   - [`PRODUCT.md`](docs/memory/PRODUCT.md) : vision, exigences et préférences de l'utilisateur ;
   - [`DECISIONS.md`](docs/memory/DECISIONS.md) : décisions d'architecture et leur raison ;
   - [`STATUS.md`](docs/memory/STATUS.md) : travaux en cours (qui, quoi, quelle branche), ce qui est vérifié, bugs et limites connus.
2. Vérifier l'état réel : `git log origin/main`, branches distantes, pull requests ouvertes (API REST GitHub).

## Pendant
- **Main uniquement**, sauf l'exception temporaire de migration Swift/Metal documentée ci-dessus. Ne jamais écraser une tête concurrente.
- **Annoncer et documenter le travail en cours** dans `STATUS.md`.
- **Ne jamais écraser, annuler ou réécrire** le travail de l'autre IA sans justification écrite (dans `DECISIONS.md`) et validation de l'utilisateur. En cas de désaccord technique : le noter dans `DECISIONS.md` et laisser l'utilisateur trancher.
- Garder la même architecture et le même style (voir `DECISIONS.md`) : SwiftUI natif, interface et textes **en français**, design « verre » (Liquid Glass iOS 26, repli matériau sur iOS 17/18), animations légères.

## Avant de livrer
- **Compilation verte** sur GitHub Actions (`.github/workflows/build-ipa.yml`) pour la branche ou la PR. Aucune IA ne dispose d'un Mac ni d'un iPhone : la compilation est la seule vérification automatique possible.
- **Une fonctionnalité n'est « terminée » que vérifiée** : compilée ET testée par l'utilisateur sur son appareil. Tant que ce n'est pas le cas, elle est notée « à vérifier sur appareil » dans `STATUS.md`.
- **README.md à jour dans le même commit** (section concernée + ligne au **Journal des versions**), écrit pour l'utilisateur final.
- **Batterie de tests à jour dans le même commit** : [`docs/TESTS.md`](docs/TESTS.md). Nouvelle fonction → nouveaux tests ; comportement changé → tests modifiés ; régression corrigée → test « RG » ; calcul pur → test automatique dans `tests/QualityChecks` (code dans `QualitySupport.swift`). Avant de livrer, relire les tests de la section touchée et les règles de [`REGRESSION_CHECKLIST.md`](docs/memory/REGRESSION_CHECKLIST.md).
- **Mémoire à jour** : nouvelle décision → `DECISIONS.md` ; travail commencé, fini, bug, préférence, maquette validée → `STATUS.md` / `PRODUCT.md`.
- Documenter le résumé, les vérifications et les limites dans le commit et la mémoire ; aucune nouvelle PR.

## Ne jamais
- Mettre une clé ou un jeton (Gemini, OpenAI, GitHub) dans le dépôt : ils vivent uniquement dans le trousseau de l'appareil.
- Supprimer des données utilisateur ou changer un format de fichier sans lecture tolérante de l'ancien format (voir `DECISIONS.md`, « Données »).
- Ignorer du texte de la diapo : l'utilisateur ne veut **aucune perte d'information**.
