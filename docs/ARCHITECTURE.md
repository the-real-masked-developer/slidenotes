# Architecture Sidenotes — modules de domaine (RG-84)

Ce découpage conserve les façades et leurs identités observables. Les fichiers d'extensions regroupent des comportements, pas des services autonomes ni des acteurs supplémentaires. Les dépendances restent dans la même cible XcodeGen ; aucun changement de format, signature ou interface voulu.

| Façade initiale | Organisation |
|---|---|
| NotebookEditorModel | Models/Editor : géométrie, encre, texte, historique, persistance, sélection, clips, cours, IA, préférences |
| LibraryStore | Models/Library : chemins, persistance, migration, archives, carnets, dossiers, pages, réglages, import/export |
| NotebookEditorView | Views/Editor : écran, présentations, chrome, outils et actions |
| LibraryView | Views/Library : grille, sélection, glisser-déposer, tuiles, formulaires, import et corbeille |
| NotebookCanvas | Views/Canvas : cellules, rendu PDF, coordinateur, gestes, encre, gomme, layout et zoom |
| QualitySupport | Services/Quality : calculs purs par domaine, compilés avec QualityChecks |

## Invariants

- Une seule source de vérité pour le carnet, sans nouveau modèle miroir ni copie d'état.
- Aucun nouveau Timer, Task, acteur, cache ou observateur introduit par ce lot.
- Les types et les méthodes restent dans la cible applicative ; les extensions ne sont pas des frontières d'isolation Swift.
- Les membres précédemment privés nécessaires aux extensions restent internes au module ; ne pas les utiliser comme API de mutation depuis une vue. Les prochaines extractions d'état rétabliront des frontières plus strictes.
- Conserver les frontières AnyView déjà validées, l'ordre des modificateurs, les chemins PencilKit de lecture/rendu/export et les préférences historiques.
- Toute modification des performances doit être accompagnée de mesures comparables (10/100/500 pages, appareil identique, CPU, RSS, frames, énergie). Ce lot est structurel.

## Vérification

Compiler l'IPA et tous les groupes UI/XCTest. QualityChecks compile `QualitySupport.swift`, `Services/Quality/*.swift` et `PageLayoutIndex.swift`. Aucun test historique supprimé. Voir docs/TESTS.md RG-84. Intégration avec les PR de stockage et essais physiques Pencil/iCloud restent requis.

## RG-85 : autonomie réelle de quatre domaines

- `EditorLayoutController` possède l'ordre, les index, la géométrie et la navigation. `NotebookLayoutGeometry` est une valeur cohérente, calculée hors de toute vue ; une géométrie inchangée n'est pas reconstruite. La mesure du contenu reste une responsabilité de l'éditeur.
- `EditorHistoryController<State>` possède le journal borné (100 pas) via `UndoHistory<State>`. L'éditeur capture et applique les snapshots ; il ne manipule plus les piles. Pas de changement volontaire de comparaison ni de format d'historique.
- `EditorMediaCache` possède les caches et révisions. `PageResourceCache` regroupe les images par page et génération, libère directement le compartiment et ne conserve pas les anciens médias de la page après changement de génération. Le cache de miniatures reste borné à 48. Les erreurs de lecture ne sont pas mémorisées.
- `EditorToolPreferences` possède l'état, les migrations et les clés de UserDefaults. Les propriétés de façade restent compatibles avec les Binding existants ; une modification d'outil écrit seulement sa clé, si différente. Au chargement, les migrations et la sauvegarde de compatibilité restent en place, avec suppression des écritures identiques.

Ces composants n'ont pas de référence inverse vers NotebookEditorModel. Les opérations sensibles de persistance, sélection, capture et IA restent dans la façade ; pas de nouvelle couche I/O, timer ou acteur de fond. Les composants sont isolés logiquement dans la même cible, pas dans des frameworks séparés.
