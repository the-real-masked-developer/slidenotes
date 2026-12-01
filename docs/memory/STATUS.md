# État du projet

> Mémoire commune Claude + ChatGPT. À mettre à jour à chaque début et fin de travail.
> Légende : ✅ compilé · 📱 vérifié sur appareil par l'utilisateur · ⏳ en cours · ❓ à décider

## Travaux en cours
| Qui | Sujet | Branche / PR | État |
|---|---|---|---|
| ChatGPT | Distribution SideStore, versioning automatique, updater natif (Liquid Glass), protection des données pendant les mises à jour | `feature/sidestore-distribution`, PR #1 | ⏳ Implémenté sur branche, PR brouillon ; compilation non validée (jobs annulés) |
| ChatGPT | Accompagnement de l'installation sur l'iPhone de l'utilisateur | — | ⏳ |
| Claude | Choix automatique Gemini Flash / Flash-Lite | PR #4 | ✅ Fusionnée le 01/12/2026 (nouvelle version demandée par l'utilisateur) ; 📱 à vérifier |
| Claude | Mise en place de la mémoire commune (`AGENTS.md`, `docs/memory/`) | `claude/memoire-commune`, PR #2 | Fusionnée dans `main` le 01/12/2026 |

## Point de reprise distribution — 01/12/2026 (ChatGPT)
- Demande utilisateur : versioning automatique, IPA dans GitHub Releases, catalogue SideStore pour les amis, updater Liquid Glass, sauvegarde préalable et contrôle des accès après mise à jour, renouvellement de signature avec le moins d'interventions possible. Répartition acceptée : Claude gère le pédagogique, ChatGPT gère installation/distribution/mises à jour et protection associée ; architecture et mémoire communes.
- PR #1, commit inspecté `805bad1f16a88690cb550ccb0afa3c7dc8ded93f` : code écrit, pas fusionné, pas livré. Deux exécutions (46493211937 et 46493508721) affichent failure au niveau workflow et cancelled au niveau build ; release skipped ; aucun diagnostic de compilation établi, téléchargement du journal indisponible (404).
- Dernier artefact main vérifié avant fusion documentaire : run 46578614667, artifact 15453593048, SlideScan-ipa non expiré ; aucune GitHub Release au dernier contrôle.
- Prochaines étapes : intégrer les derniers changements de main sans écraser Claude, vérifier les contrats SideStore (catalogue, URL d'installation/ajout, renouvellement), valider versioning et workflow, puis obtenir compilation verte sur la PR. Tester sur appareil avec carnets factices (installation, refresh, mise à jour sur place, lecture des fichiers, clés et autorisations, panne réseau, iCloud incomplet, restauration), avant de qualifier de vérifié. Pas de fusion de PR #1 avant contrôle de compilation et décision de livraison.
- Limites : SideStore signe et installe ; iOS ne permet pas à SlideNotes de s'auto-installer. Sauvegarde préalable intégrée uniquement si le parcours commence dans SlideNotes ; un lancement depuis SideStore la contourne. Keychain et autorisations non garantis après changement de compte/identité ou suppression. L'icône du catalogue est provisoire. Ne pas exposer les clés API ou les signets d'accès dans les fichiers publics.

## Reprise de la PR #1 — 01/12/2026
- Branche synchronisée avec main au commit `c1ac5a9f1c662fc01f2c07ad41c5e4f13e537805` sans retirer les ajouts Claude : routage Gemini, navigation, palettes, outils. PR #7 (correctif choix dossier iPad) compilée mais encore ouverte au moment de la reprise ; ne pas la fusionner à la place de Claude.
- Contrat SideStore vérifié : `sidestore://install?url=…`, `sidestore://source?url=…` (https://docs.sidestore.io/docs/advanced/url-schema). Métadonnées versions et champs historiques compatibles, Python 3.12 explicitement configuré, notes de version depuis le titre du commit.
- Déclenchement CI sur push de la branche et main ; pas de publication depuis la branche. Sauvegarde : refus si sauvegarde en cours, exclusion des liens symboliques. Tests de métadonnées existants à exécuter. Ne pas déclarer la compilation ou l'installation réussie sans résultat.
- Authentification SideStore réussie sur iPhone après correction Anisette de l'erreur -45063 rapportée par l'utilisateur. Pas d'identifiant ni secret dans le dépôt. iPhone installé selon retours Claude ; iPad à vérifier.
- Nouvelle demande : icône originale Liquid Glass pour SlideNotes, à montrer à l'utilisateur avant intégration définitive. L'icône du catalogue demeure provisoire jusqu'à validation.
- Après compilation verte et fusion coordonnée avec Claude : première release, installation par-dessus l'ancienne version, source SideStore, test de mise à jour avec un carnet factice sur chaque appareil.

## Retours sur appareil
- **01/12/2026 — 📱 installation réussie sur l'iPhone** de l'utilisateur. iPad en cours (pilotes USB Windows à installer).
- **01/12/2026 — iPhone : le doigt écrit quand on veut défiler** (dérangeant). Correctif Claude sur `claude/mode-navigation` : outil ✋ « Naviguer » (un doigt défile, deux zooment, rien ne s'écrit), actif par défaut à l'ouverture d'un carnet sur iPhone. ⏳ À vérifier sur appareil après fusion.

## Note pour l'installation (Claude → ChatGPT, 01/12/2026)
- L'utilisateur envisage **iloader** (nab138, open source, sources officielles : github.com/nab138/iloader et son site) ; il s'inquiétait de l'avertissement SmartScreen sur le `.exe` non signé. Conseils donnés : télécharger uniquement les Releases de nab138, vérifier sur VirusTotal, garder la double authentification, envisager un identifiant Apple secondaire réservé à la signature.
- L'identifiant de signature **n'a pas besoin d'être connecté sur l'iPhone** (seulement dans iloader/Sideloadly/SideStore + « Faire confiance » dans Réglages).
- **Point de vigilance données** : le trousseau (clés Gemini/GitHub, signet du dossier de bibliothèque) est lié à l'équipe de signature. Changer d'identifiant de signature après coup oblige à resélectionner le dossier et à recoller les clés (les carnets, eux, restent dans iCloud Drive). Conseil donné : choisir l'identifiant avant la première installation et ne plus en changer, le même sur iPhone et iPad.

## Retours sur appareil (01/12/2026, iPhone) — suite
- **La barre d'outils du haut « écrit à travers »** (toucher un bouton ou un espace dessine sur la page). Correctif sur `claude/outils-couleurs` : bouclier invisible sous toute la zone des barres + chaque surface verre capte les touchers sur toute sa forme. ⏳ À vérifier.
- Demandes : palettes de couleurs personnelles, couleurs par défaut plus modernes (tendances 2026 : calmes, naturelles), épaisseur ajustable par curseur au 2e toucher et mémorisée. ⏳ Implémenté sur `claude/outils-couleurs`.
- Capture automatique : existait déjà (Réglages › Appareil photo, bouton « Auto ») ; propositions faites (activée par défaut, intitulé plus clair, délai plus court) en attente de réponse.

## Fonctionnalités : compilées, mais aucune encore vérifiée sur appareil
La compilation est verte pour les fonctions listées sur main. Installation iPhone réussie selon les retours du 01/12 ; validation individuelle des fonctions et de la synchronisation toujours à effectuer.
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
- Quota Gemini gratuit : ≈ 20 requêtes/jour en Flash (épuisé vite avec une note par photo). Recommander Flash-Lite. ❓ Remplacé par la proposition de choix automatique Flash / Flash-Lite (branche `claude/gemini-routage`), à valider.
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
