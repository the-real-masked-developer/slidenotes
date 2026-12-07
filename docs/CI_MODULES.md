# CI modulaire — pilote (2026-12-07)

## Objectif et référence

Base inspectée : `46ad3f55fd79b7beebd74f8ef29890ec8f828406` (main).
La refonte #61 est encore en PR ; ne pas déplacer les sources de l'éditeur ni modifier
les contrats de rendu, données, iOS 17, distribution ou signature dans cette intervention.

Mesures Actions, UTC, campagne verte du correctif d'alignement :
- [UI 47827326843](https://github.com/the-real-masked-developer/slidenotes/actions/runs/47827326843) : 40 min 52 s au total (13:08:37–13:49:29) ;
  attente entre fin du plan (13:10:11) et démarrage du build (13:20:16) : 10 min 05 s ;
  build-for-testing + empaquetage : 5 min 35 s ; groupe compagnon/couvertures, étape exécution : 20 min 08 s ;
  navigation/outils : 16 min 21 s ; encre/rendu : 6 min 06 s ; clavier/collage : 7 min 02 s.
- [IPA 47827327006](https://github.com/the-real-masked-developer/slidenotes/actions/runs/47827327006) : 11 min 12 s au total.
Les durées incluent les effets variables des runners ; aucun gain avant/après n'est encore mesuré.
CI existante : build-for-testing unique, transfert des produits et exécution sans recompiler
par quatre groupes, partition et nombres de résultats stricts ; Mac sur demande et PC filtré.

## Graphe réel des unités de compilation

```mermaid
flowchart TD
  Q[QualitySupport + QualityChecks] --> A[Sidenotes : cible Xcode unique]
  S[ShareCrypto + ShareChecks] --> A
  S --> PC[PC : protocole partagé]
  A --> IPA[IPA Release]
  R[Métadonnées de release] --> IPA
  A --> UI[XCTest iPad : UI et Ink]
  P[Partition XCTest] --> UI
  A --> M[Mac Catalyst]
```

Les flèches représentent des impacts conservateurs, non des imports entre frameworks :
les contrôles Swift compilent leurs propres sources et ne sont pas des frameworks de l'application.
L'encre, le rendu GPU, l'historique, le document, les médias, la persistance et SwiftUI
partagent encore la cible Sidenotes dans project.yml. La refonte en cours découple les fichiers
et contrats, mais ne prouve pas une séparation de cibles Xcode. Ne pas traiter des dossiers
comme des modules compilables. Les sources communes affectent toutes les cibles de l'application ; une modification inconnue entraîne
un plan intégral. Les chemins supprimés ou renommés sont traités aussi. Le diff de branche
est calculé depuis le merge-base de main ; main et exécution manuelle planifient tout.
Les scripts de planification et leurs tests sont vérifiés sur Linux à chaque exécution.

## Implémentation

- `scripts/ci_modules.py` : graphe versionné, fermeture transitive, deux unités de compilation Swift
  indépendantes (quality/share, réutilisent exactement les tests existants), clés et chronométrage.
- `scripts/test_ci_modules.py` : tests du graphe, du diff et de l'invalidation.
- `.github/workflows/ci-module.yml` : pilote en parallèle des workflows actuels. Linux lance
  les contrôles Python pertinents ; un seul runner macOS pour les contrôles Swift sélectionnés,
  sans XcodeGen, app complète ni simulateur. Aucun lancement Mac si aucun contrôle Swift concerné.
- Cache exact indépendant par exécutable, avec SHA-256 des fichiers d'entrée, script, architecture,
  OS, image runner, version Swift/Xcode et build SDK. Aucun restore-key approximatif. Chaque
  exécutable est rejoué même si le cache est chaud ; aucun résultat de test n'est mis en cache.
  Cache réservé à cette voie de retour rapide (push de branches internes, jamais release ni PR fork).
  Action cache v6.1.0 épinglée à 55cc8345863c7cc4c66a329aec7e433d2d1c52a9 (node24).
  Sources : https://github.com/actions/cache/releases/tag/v6.1.0 ;
  https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching.

## Cache de compilation XCTest (branche pilote)

Le workflow UI existant conserve ses quatre groupes et son transfert d'artefact.
Sur push d'une branche uniquement, il peut restaurer l'archive `simulator-tests.tar.gz`
issue d'une compilation antérieure strictement compatible : empreinte Git des sources,
tests, projet XcodeGen, générateur d'icônes, palette et workflow, puis versions de Xcode,
SDK simulateur, Swift, XcodeGen, système et image runner. Aucun préfixe de restauration.
Vérifier l'archive, les trois métadonnées de compatibilité et le fichier xctestrun avant
transfert ; tous les XCTest sélectionnés par le plan existant restent exécutés.
Main et lancement manuel compilent toujours à froid (pas de réutilisation de cette archive).
Ce cache évite de répéter une compilation à entrées identiques ; il ne rend pas encore
incrémentale une compilation après modification Swift. Mesurer la restauration et la
compression par rapport aux 5 min 35 s de référence. Les erreurs d'archive restent bloquantes.

## Garde-fous et limites

Le plan signale les validations IPA, simulateur, Mac et PC nécessaires ; il ne remplace pas
ni ne déclenche ces workflows, qui gardent leurs propres conditions existantes. Seul le cache
exact des produits XCTest est ajouté au workflow UI ; ses tests et conditions restent inchangés. Aucun test
supprimé, aucune réduction des tests obligatoires, aucune modification de publication.
Le pilote peut ajouter du travail en parallèle : il optimise le délai du premier retour,
pas encore la consommation totale de runners. Ne pas fusionner automatiquement.
L'isolation physique des cibles métier iOS et le cache incrémental Xcode entre révisions différentes sont
reportés à une étape suivant l'intégration #61, après audit des interfaces et mesures.
Avant généralisation : CI du pilote verte, comparaison répétée à froid/chaud et mesure du
coût du cache ; vérifier les deux cibles seules et un cas inconnu. Si le cache est plus lent,
le retirer. Pour une livraison, compilation IPA et suite XCTest intégrale restent nécessaires ;
validation iPad physique lorsqu'un comportement utilisateur est modifié.

## 07/12/2026 — Régression cache chaud
Le runner macOS a échoué avant QualityChecks (`args[@]: unbound variable`, job 146932131817). Les commandes utilisent désormais deux branches explicites sans tableau vide ; le cache chaud rejoue le test et le cache froid recompile. Huit combinaisons (deux cibles × hit, miss, valeur vide, variable absente) contrôlées avec un stub shell sur Linux, test de régression du bloc réel ajouté. Validation macOS et mesures réelles encore nécessaires.

## Consolidation main unique (07/12/2026)
La liste QualityChecks inclut désormais les sources extraites Quality/*.swift et PageLayoutIndex.swift, ainsi que leur empreinte exacte. Main déclenche la CI complète ; le cache XCTest de branche est abandonné dans le workflow actif, les produits sont compilés à froid, vérifiés et transférés. Les tests autonomes sont rejoués même sur cache chaud. La publication est conditionnée aux campagnes complètes du même SHA ; aucune validation physique ni gain CI mesuré.
