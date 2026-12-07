# AGENTS.md — Gouvernance et continuité de Sidenotes

Sidenotes a été développé par Claude et ChatGPT pour un seul utilisateur, étudiant, sans Mac. **GitHub est la source de vérité et la mémoire du projet.**

## Relais de maintenance — 07/12/2026
- Décision explicite de l'utilisateur : ChatGPT reprend le pilotage et la maintenance ; les contributions historiques de Claude sont préservées. Les règles de collaboration ci-dessous restent applicables en cas de reprise d'un travail à plusieurs.
- Une seule PR active par chantier cohérent ; les étapes intermédiaires sont des commits. Fermer une PR remplacée uniquement après vérification de son historique ou de l'équivalence de son correctif, documenter la PR de référence et conserver ses branches tant que le candidat n'est pas intégré à `main`.
- Suppression des anciennes branches Claude autorisée seulement lorsque leur tête courante est un ancêtre de `main`, après vérification de l'absence de PR active et de modification concurrente ; ne pas effacer de commit unique, de tag ni de release. Préserver les branches non intégrées.
- Intégrer le candidat complet après compilation et tests pertinents réussis ; conserver l'historique Git (merge sans squash pour une chaîne de PR déjà consolidée). Pas de publication intermédiaire non demandée, ni de contournement de la CI.

## Avant d'intervenir
1. Lire **ce fichier**, `CLAUDE.md` et la mémoire du projet dans `docs/memory/` :
   - [`PRODUCT.md`](docs/memory/PRODUCT.md) : vision, exigences et préférences de l'utilisateur ;
   - [`DECISIONS.md`](docs/memory/DECISIONS.md) : décisions d'architecture et leur raison ;
   - [`STATUS.md`](docs/memory/STATUS.md) : travaux en cours (qui, quoi, quelle branche), ce qui est vérifié, bugs et limites connus.
2. Vérifier l'état réel : `git log origin/main`, branches distantes, pull requests ouvertes (API REST GitHub).

## Pendant
- **Une branche par sujet**, préfixée par l'IA : `claude/<sujet>` ou `chatgpt/<sujet>` (les branches existantes gardent leur nom). Pas de commit direct sur `main`, sauf correctif trivial et urgent.
- **Annoncer le travail en cours** dans `STATUS.md` (sur sa branche) pour éviter que les deux IA touchent au même endroit.
- **Ne jamais écraser, annuler ou réécrire** le travail de l'autre IA sans justification écrite (dans la PR ou `DECISIONS.md`) et validation de l'utilisateur. En cas de désaccord technique : le noter dans la PR et laisser l'utilisateur trancher.
- Garder la même architecture et le même style (voir `DECISIONS.md`) : SwiftUI natif, interface et textes **en français**, design « verre » (Liquid Glass iOS 26, repli matériau sur iOS 17/18), animations légères.

## Avant de livrer
- **Compilation verte** sur GitHub Actions (`.github/workflows/build-ipa.yml`) pour la branche ou la PR. Aucune IA ne dispose d'un Mac ni d'un iPhone : la compilation est la seule vérification automatique possible.
- **Une fonctionnalité n'est « terminée » que vérifiée** : compilée ET testée par l'utilisateur sur son appareil. Tant que ce n'est pas le cas, elle est notée « à vérifier sur appareil » dans `STATUS.md`.
- **README.md à jour dans le même commit** (section concernée + ligne au **Journal des versions**), écrit pour l'utilisateur final.
- **Batterie de tests à jour dans le même commit** : [`docs/TESTS.md`](docs/TESTS.md). Nouvelle fonction → nouveaux tests ; comportement changé → tests modifiés ; régression corrigée → test « RG » ; calcul pur → test automatique dans `tests/QualityChecks` (code dans `QualitySupport.swift`). Avant de livrer, relire les tests de la section touchée et les règles de [`REGRESSION_CHECKLIST.md`](docs/memory/REGRESSION_CHECKLIST.md).
- **Mémoire à jour** : nouvelle décision → `DECISIONS.md` ; travail commencé, fini, bug, préférence, maquette validée → `STATUS.md` / `PRODUCT.md`.
- Pull request vers `main`, avec le résumé, ce qui a été vérifié et ce qui reste à vérifier.

## Ne jamais
- Mettre une clé ou un jeton (Gemini, OpenAI, GitHub) dans le dépôt : ils vivent uniquement dans le trousseau de l'appareil.
- Supprimer des données utilisateur ou changer un format de fichier sans lecture tolérante de l'ancien format (voir `DECISIONS.md`, « Données »).
- Ignorer du texte de la diapo : l'utilisateur ne veut **aucune perte d'information**.
