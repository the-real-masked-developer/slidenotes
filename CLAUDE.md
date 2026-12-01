# Consignes du projet SlideNotes

> **Lire d'abord [`AGENTS.md`](AGENTS.md)** : règles communes à Claude et ChatGPT (branches, mémoire partagée dans `docs/memory/`, vérifications avant livraison). Ce fichier ne fait que les compléter.

- **README.md à jour à chaque changement.** Toute modification visible pour l'utilisateur (fonction ajoutée, modifiée ou retirée, nouveau réglage, nouvelle étape d'installation, coût, limite connue) doit être reflétée dans `README.md` dans le même commit :
  - mettre à jour la section concernée (« En 30 secondes », « Toutes les fonctions », « Problèmes fréquents »…) ;
  - ajouter une ligne au **Journal des versions** (date + nouveautés en langage simple).
- Le README s'adresse à l'utilisateur final (étudiant, pas développeur) : en français, pédagogique, concret, avec des tableaux et des étapes numérotées. Les détails techniques restent dans « Pour les curieux ».
- L'utilisateur n'a pas de Mac : la compilation passe par GitHub Actions (`.github/workflows/build-ipa.yml`), l'installation par Sideloadly / AltStore depuis un PC Windows.
- Interface et textes de l'app en français.
