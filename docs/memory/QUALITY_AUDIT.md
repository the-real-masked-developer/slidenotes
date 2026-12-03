# Audit qualité — suivi des corrections du 01/12/2026

Référence de l'audit initial : main f2d50cd. L'utilisateur demande de corriger les défauts, puis de livrer sans nouvelle confirmation. Les identifiants reprennent le rapport d'audit dans la conversation. Ce suivi distingue implémentation, compilation et validation sur appareil. Aucun ID n'est considéré définitivement clos sans preuve correspondante.

## Lot Données (PR #15)

Fusion c7eb208de172fdda3820071cc96869d23a4f0958 ; compilation + contrôle d'artefact réussis sur 4f771ef (46651994310), pipeline main 46654402380 déclenché. Validation sur appareil nécessaire. Cause des plantages de Données non confirmée. Ne pas supprimer l'application ni les carnets pour tester.

| IDs | État / limite |
|---|---|
| DAT-01,05,06,07,08,11,13 ; PDF-01,02,03,07,09,10 ; EXP-01,02 | Correctifs ciblés implémentés ; tester les scénarios réels et les erreurs injectées. |
| DAT-02,03,04,10 ; SYN-01,02,03 ; EDT-01 ; NAV-03,04 | Partiellement traités : écritures contrôlées dans certains chemins, mémoire de récupération, copies des conflits, rétention des médias et validation minimale des archives. Journal durable, fusion de texte, téléchargements incomplets, validation et restauration complète restent nécessaires. |
| DAT-09,12,14 ; SYN-04 à 12 ; EDT-02 à 12 ; NAV-01,02,05 à 11 | Ouverts. Les médias retenus peuvent accroître le stockage ; ne pas créer de collecte destructive avant un protocole de références et de récupération. |
| PDF-04,05,06,08,11 ; EXP-03 à 08 | Ouverts. PDF vectoriel conservé, pas de conversion destructive en PNG. |
| UPD-01,04 | Partiel : sauvegardes renforcées ; vérification post-installation complète à tester. |

## Lot IA/révisions (PR #17)

Branche chatgpt/quality-learning, base main après fusion #15. Correction de l'erreur Swift ReviewModel (run 46653265984) par processingError affiché. Compilation du dernier commit f1a0e68 réussie (46655028700). Intégration commune avec Claude en cours ; tests physiques non réalisés.

| IDs | État / limite |
|---|---|
| AI-01,04,08,12,14,20 ; REV-06,07,08 ; UPD-07 | Implémentation ciblée : consentement GitHub secours, temporisation 429 heuristique, catalogue par fournisseur, catégories vides, timeout, en-tête clé Gemini, export/progression/cartes, dernier manifeste connu. Pas de garantie de quota exact. |
| CAP-02,09,12 ; AI-09,15 ; REV-01,02,04,05,10,11 ; PERF-09 | Partiel : ReviewModel protège OCR/recadrage (pas tous les chemins du carnet), validation des réponses, image presse-papiers locale/expirante (texte historique à traiter), flashcards par lots sans troncature du texte disponible, nombre vérifié, annulation et déduplication exacte, cache miniatures limité. Couverture scientifique et fusion réelle à tester. |
| AI-02,03,05,06,07,10,11,13,16 à 19,21 ; REV-03,09,12 | Ouverts : routage/capacités, coût, qualité scientifique, provenance, tâches et confidentialité restantes. |
| CAP-01,03 à 08,10,11,13 à 18 | Ouverts : capture, persistance des médias, OCR dans carnet, reconnaissance et expérience caméra. |

## Coordination Claude

Dernière note lue : PR #15 commentaire 7311747533. Claude demande le sous-dossier Sauvegardes pour la racine bibliothèque ET les dossiers de carnet ; la racine est traitée dans #15, l'extension et les tests dans #17. Confirmer les sauvegardes automatiques après un crash et une restauration effective, pas seulement la présence du fichier. Branche claude/retours-v38 (706d16d, run 46654678770 réussi) intégrée dans le candidat commun : capture PencilKit native, stabilisation, sélection inter-page, accueil et glyphes vétérinaires, styles de paragraphe, papier Nuit, palettes, capture automatique par défaut. Ne pas écraser ces changements dans LibraryView et SettingsView. Le moteur d'encre doit rester sous la responsabilité de Claude durant son chantier.

## Lots restant à réaliser

- INK-01 à 16, TXT-01 à 12 : audit après intégration du dernier travail Claude, tests de régression stylet / clavier / synchronisation, pagination sans perte. Les modifications de Claude ne valent pas preuve de correction de chaque ID.
- UX-01 à 20 : accessibilité, ergonomie et cohérence. Toute évolution visuelle importante exige une maquette HTML/CSS présentée avant implémentation.
- PERF-01 à 14 : mesurer sur appareils et gros carnets. Limite de cache PDF/miniatures déjà ajoutée (PERF-09 partiel). Aucun gain CPU/RAM/latence annoncé sans profilage.
- UPD-02,03,05,06,08 à 11 : parcours Sideloadly, vérification, récupération, rétention, documentation et coordination des publications.
- ARC-01 à 10 : persistance asynchrone, transactions, tâches, erreurs, concurrence Swift, modularisation, design system, journalisation, reproductibilité et mémoire. CI déclenchée pour les branches des deux IA dans #17.
- Tests : suite Swift Foundation du lot #17 exécutée localement avec swiftc Linux (découpage sans perte, Unicode, limites, dossiers de sauvegarde et alias). CI macOS ajoutée ; ce n'est pas une suite XCTest complète ni un test iPad. À étendre aux fusions, restaurations, échecs de stockage, import/export PDF et gestes Pencil.

## Critères de validation prioritaires sur appareil

1. Créer un carnet factice avec PDF, photo, texte riche et encre ; sauvegarder ; restaurer dans un carnet distinct et comparer.
2. Tester les trois boutons Données, y compris sélectionner la bibliothèque et un dossier de carnet. Tester annulation du sélecteur, refus d'accès et stockage plein. Vérifier ancien emplacement intact et aucun faux succès.
3. Interrompre pendant un enregistrement et une sauvegarde ; vérifier les données après relancement. Les corrections actuelles ne garantissent pas la récupération de toutes les modifications non écrites.
4. Supprimer une image, attendre la sauvegarde, annuler ; déplacer une photo entre deux pages. Tester deux appareils en conflit puis reconnexion.
5. Générer des flashcards à partir d'un carnet dépassant 15 000 caractères, vérifier nombre et couverture de toutes les pages. Tester annulation, quota temporaire, fournisseur de secours désactivé.
6. Mise à jour Sideloadly par-dessus l'installation existante, même identité de signature ; vérifier accès aux carnets et clés. Tester uniquement sur données factices avant de s'appuyer sur le nouveau système.
