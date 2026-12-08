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

## RG-87 : six propriétaires d'état supplémentaires

| Domaine | Composant | Responsabilité |
|---|---|---|
| Encre | EditorInkController | Dessins par UUID, révisions, empreinte et snapshot avec sélection |
| Sélection | EditorSelectionController | Sélection transitoire, état du geste, rotation indépendante |
| Texte enrichi | EditorRichTextController | Cache, pages sales, style, focus et tâches existantes |
| Persistance | EditorPersistenceController | Préparation des notes, lot et empreintes confirmées après écriture |
| Sync | EditorSyncController | Présence, cadence et décision de lire les changements selon l'interaction |
| Capture et IA | EditorCaptureController | Réservations, traitements en cours, pipeline commun de rognage et déduplication du chat |

Chaque contrôleur ne possède aucune référence permanente à NotebookEditorModel. Les façades et commandes inter-domaines conservent les bindings et l'interface. L'éditeur reste l'orchestrateur des transactions, de la pagination, du placement et des appels réseau. Les services LibraryStore, BackupManager, SyncIO, OCR et AIText restent les autorités existantes ; ce lot ne rend pas les transactions iCloud atomiques. Pas de nouvelle tâche périodique ni de nouveau cache miroir. Le pipeline de capture remplace quatre blocs identiques et ne retourne plus un CGImage intermédiaire inutilisé. Les pages sales du texte sont indexées seulement si nécessaire ; le rythme de synchronisation reste 2/4/15/30 s selon le contexte et la présence à 45 s. Les empreintes d'encre restent calculées sur toutes les pages avant sauvegarde, à optimiser avec mesures et preuves. Certains setters de façade restent ouverts pour la compatibilité ; les changements incrémentaux futurs devront passer par les API de domaine. Les gains CPU/RAM/énergie ne sont pas mesurés sur appareil.

## RG-88 : frontières de comportement

Les dix propriétaires d'état n'importent ni un autre propriétaire ni la façade. Les types de données communs restent dans la même cible Swift ; `EditorInkFingerprint` est une fonction partagée sans état, et `EditorHistorySnapshot` une valeur d'échange. Aucun bus d'événements ni conteneur DI générique.

| Domaine | Contrat déplacé vers le propriétaire |
|---|---|
| Layout | Mesurer via deux fonctions non échappantes ; géométrie et consultation par UUID |
| History | Décider si un snapshot doit être construit ; comparaison d'état dans une valeur commune |
| Media | Clé et cycle complet de cache hit/miss, rendu injecté et libération des ressources |
| Preferences | Mode doigt/stylet, calcul des largeurs et de l'encre d'outil, clés existantes |
| Ink | Recharger les pages depuis un lecteur injecté, conserver les pages présentes |
| Selection | Géométrie, transformation, déplacement et redimensionnement sans lecture du carnet |
| RichText | Pagination et tâches de frappe/sauvegarde, ports de lecture/création ; recharger une seule fois après le lot, jamais au milieu de l'algorithme |
| Persistence | Valeur Overlay indépendante, écriture/confirmation par ports synchrones |
| Sync | Boucle asynchrone existante, cadence et annulation avant tout poll supplémentaire |
| Capture/IA | Transitions des demandes distantes, cooldown compagnon, exclusion des notes/chat et appel de question/OCR |

La façade conserve les commandes inter-domaines et l'adaptation aux vues, en particulier la finalisation d'une sélection avant écriture, la persistance réelle, la création de page dans LibraryStore et le placement de médias. Aucun contrôleur ne possède une référence à la façade ou à un autre contrôleur. `scripts/test_editor_boundaries.py` garde cette règle dans les deux CI. Ce contrôle source ne constitue pas un système de modules Swift séparés ; les accès publics internes de compatibilité et le type de données commun restent accessibles. Les transactions iCloud, le suivi différentiel exact de toutes les pages et l'historique différentiel restent des travaux distincts. Aucune mesure énergétique revendiquée.

## RG-89 : travail proportionnel aux modifications

- **Historique** : `UndoHistory` stocke une seule valeur courante et des étapes inverses. Le carnet utilise sept `DictionaryDelta` par UUID (encre, texte, zones, images, photos, tableaux, marges). Les étapes ne capturent pas les snapshots complets ; la présence/absence d'une clé est réversible. Les 100 pas et la branche redo sont conservés. Comparaison exacte des PKDrawing au lieu de l'empreinte approximative. La capture et la comparaison initiales parcourent encore les collections ; l'application d'undo conserve les invalidations globales de sécurité.
- **Persistance** : dernier état confirmé par page, comparaison de valeurs (dessin PencilKit et métadonnées). Seules les pages différentes sont préparées pour LibraryStore ; lot vide sain sans appel saveNotes. En cas d'écriture en attente, encre indisponible signalée par le stockage ou changement de structure/rechargement distant, chemin complet conservateur. L'état confirmé ne change pas sur échec. Le stockage, la fusion, les formats et les sauvegardes historiques restent inchangés. La comparaison passe encore sur les pages ; ce n'est pas un journal exact des mutations ni une transaction multi-fichiers.
- **Observation** : un objet observable de révision par UUID plus époque globale, table de cellules ignorée par Observation ; invalider A ne notifie pas B. Révisions des miniatures et du texte, UIKit clavier compris. L'annulation/rétablissement conserve le rechargement forcé et les interactions complexes peuvent invalider globalement. Les dictionnaires d'objets, le store et les autres dépendances SwiftUI ne sont pas encore entièrement granulaires.
- **Rendu** : partition des traits en un passage, aucun encodage PKDrawing uniquement pour décider de réutiliser un raster ; égalité PencilKit et conservation des ressources identiques. Géométrie du marqueur avec un seul tableau de points, Canvas unique pour les marques validées et actives sans concaténation, pas de placement double à la création d'une cellule et pas de réassignation de centre identique. Aucun changement de moteur, mode de fusion, résolution, ordre, masque ni budget de pixels. Pas de shader Metal ajouté sans profilage.

Les deltas et comparaisons réduisent les allocations/logique répétées, sans mesure physique de CPU/GPU/RSS/énergie. La campagne de profilage doit comparer les mêmes carnets de 10/100/500 pages, 100 traits, undo/redo, sauvegarde locale et iCloud, défilement/zoom et marqueurs superposés. Les gains sont à mesurer sur le même iPad et la même version iOS, avec Instruments Time Profiler, Allocations, Core Animation et Energy Log.

- Correctif RG-89 : `EditorInkEquality` normalise les dessins vides et conserve une comparaison complète de secours pour les dessins non vides. Partagé par persistance, historique et rendu. Le chemin de rendu peut donc encore sérialiser si les comparaisons rapides ne suffisent pas ; priorité à la fidélité des données.

## RG-90 : intégration des protections de stockage
Les gardes de lecture d’encre et les opérations médias RG-76/78–82 sont portées dans les modules RG-84–89 ; conserver les contrôleurs, les révisions locales et la confirmation de persistance. Le flux de sauvegarde est bloqué si l’encre est indisponible. Aucun changement de format ni de signature. Les écritures sont atomiques par fichier, non transactionnelles à travers iCloud. Validation conjointe et physique requise.

## RG-94 : journal des mutations de sauvegarde
Le journal retient les UUID modifiés, pas les états complets. Le geste d’encre marque directement sa page, les dictionnaires d’objets signalent les différences à leur frontière de mutation, la sélection signale ses anciennes/nouvelles pages. Une sauvegarde saine sans sélection ne compare que les UUID marqués, avec ticket de génération ; changement structurel, chargement, encre globale ou reprise imposent une vérification complète. Le calcul historique, les comparaisons des objets lors de leur mutation et la boucle de stockage restent distincts ; aucune mesure de gain physique revendiquée.

## RG-95 : transaction récupérable d’une page d’encre
`CoordinatedPairJournal` prépare un journal local des deux anciennes/nouvelles valeurs avant écriture coordonnée de la paire. La publication mémoire attend la confirmation des deux fichiers. Au chargement et avant réessai, `PageWriteJournal` rejoue seulement des octets reconnus (ancienne/nouvelle valeur) ; une divergence inconnue conserve le journal et bloque la reprise. Le journal local est isolé par chemin du carnet ; pas de trafic iCloud supplémentaire pour le journal, ni de garantie transactionnelle entre appareils, après désinstallation ou déplacement de bibliothèque. Les écritures synchrones restent en place à ce stade.

## RG-96 : I/O série hors acteur principal
`StorageIOWorker` utilise une seule file utilitaire à la demande ; aucune minuterie ni nouvelle dépendance. Les captures déjà asynchrones transmettent seulement Data/URL à la file et revalident la destination après suspension. Le sondage de présence, dates et conflits est en lecture seule, sans transport du modèle ; une incertitude ou un changement de référence impose la réconciliation existante. Les commandes de persistance et fusions synchrones restent sur l'acteur principal ; il serait dangereux de les détacher sans protocole d'ordonnancement global et de confirmation des mutations concurrentes. Aucune mesure énergétique revendiquée.

## RG-97 : persistance ciblée jusqu'au store
Le store utilise un index UUID borné à un carnet et vérifié par identité pour les commandes notes, texte enrichi et tableaux. La persistance n'examine que les pages concernées dans le cas sain ; base inconnue, doublon, suppression ou échec antérieur imposent le parcours complet. La réconciliation de l'ordre remplace les recherches répétées par un ensemble d'UUID ; les métadonnées globales restent sérialisées. Les dates ciblées sont revalidées lors du prochain sondage et les pages distantes non lues ne sont pas déclarées vues.

- Consolidation RG-95 : journal binaire sans Base64, lecture du candidat JSON historique ; conflit de reprise en lecture seule, sans cacher le carnet. Une reprise réussie redemande une archive.

- Consolidation RG-97 : les dates de modification proviennent du même accès coordonné que l'écriture ; les dates distantes non vérifiées ne sont pas acquittées. Une date manquante force la vérification suivante. Les autres écritures n'effectuent pas de lecture de date supplémentaire.

- Consolidation RG-95 : une résolution de conflit iCloud de dessin doit recalculer l'empreinte et passer par le même journal de paire ; si le dessin courant ne correspond pas à la métadonnée, le conflit demeure. Sans base commune, l'union conservatrice ne prouve pas l'intention de suppression ; conserver les copies des versions. Aucun conflit de format futur résolu par ce client.

## RG-98 — publication d’encre par SHA-256 complet : un dessin immuable est écrit avant le pointeur optionnel dans StoredPage, miroir .pk conservé. Les lecteurs et exports vérifient la révision exacte même si iCloud livre les fichiers dans le désordre, y compris le dessin vide. Une écriture exige toujours un miroir cohérent. Conflit de métadonnées avec encre distincte : fusion uniquement si les deux dessins sont disponibles et vérifiables, sinon conflit conservé. Format .sidenotes et ancienne lecture inchangés. Pas d’atomicité distribuée stricte, pas de collecte automatique des anciennes révisions (croissance disque/iCloud à mesurer), pas de transaction multi-pages.

## RG-99 — autosave et enregistrement manuel d’une modification d’encre mono-page : plan immuable Data/URL, file série, vérifications de révisions et compare-and-publish sous coordination, reçu indépendant de l’annulation, acquittement MainActor par ticket. Barrière synchrone pour commandes structurelles, fermeture, refresh, copie, suppression et reprise. Si une nouvelle mutation intervient, ne pas acquitter le ticket. Les opérations multi-pages, modifications d’objets, texte enrichi, fusions et reprises conservent le chemin synchrone ; la sérialisation PencilKit reste sur MainActor. Pas de nouveau timer.

## RG-100 — lot asynchrone de pages existantes : encre, objets, texte enrichi, marges et tableaux. Prévalidation des révisions, journal binaire complet avant première écriture, reçus par page et publication des métadonnées en dernier. Reprise locale idempotente et refus des divergences ; les mutations clavier/tableaux plus récentes restent en mémoire. Le chemin de fusion distante, la création/suppression et les barrières de fermeture restent synchrones. Pas de transaction distribuée atomique.

## RG-101 — maintenance opportuniste hebdomadaire après lot confirmé, aucune minuterie. Scan des pages et références orphelines, blocage sur journal, conflit, format inconnu, fichier illisible ou page manquante. Bibliothèque privée locale uniquement : suppression d’un blob généré vérifié après au moins 30 jours d’âge et 30 jours depuis première observation sans référence, réutilisation locale renouvelle l’âge. Maximum 128 actions par passage. iCloud : uniquement éviction réversible du cache d’une révision ancienne, non référencée localement, upload confirmé, aucun conflit ; aucun removeItem sur stockage externe. Le quota cloud n’est pas réduit par l’éviction et les révisions d’appareils hors ligne restent disponibles.

- RG-100/101 consolidation : comparaison de la base complète du lot, refus des autres journaux et conflits de métadonnées ; après récupération, intégrer les bases par UUID sans remplacer les mutations plus récentes. Bloquer changement d’emplacement si reprise en lecture seule. Collecte : contrôle des liens symboliques, UUID du carnet, versions de fichiers et validation PencilKit ; réutilisation d’une révision évincée déclenche son téléchargement. XCTest de collecte locale, page orpheline référencée, racine externe et métadonnée inconnue.

- RG-102 : la reprise compare l'identité de chemin normalisé et l'hôte plutôt que la représentation URL ; un slash de répertoire différent n'est pas un déplacement de carnet. Aucun relâchement des préconditions de révision.

## RG-103 — index de bibliothèque dérivé en mémoire : regroupement par dossier, tris et corbeille calculés une seule fois par invalidation, accès UUID du carnet avec validation de l'indice ; aucun index sur disque. Le cache est invalidé après toute mutation des collections. P2 inclut le correctif RG-102 de reprise issu de #82 ; nouvelle validation requise.

## RG-104 — collections d'objets à lecture locale par UUID (texte libre, photos, images, tableaux), lectures globales historiques conservées ; les pages voisines ne dépendent plus du dictionnaire pour ces lectures. La source est unique, les mutations inchangées n'invalident rien. Observation du modèle de carnet et autres lectures globales restent à profiler.

- **RG-105–108 (07/12/2026, P2)** : lectures du carnet et des pages persistées par UUID, contexte de rendu réduit aux champs consommés, couverture distincte ; capture OCR/IA par appartenance photo, binding de texte libre local ; index de dossier réutilisé et signatures exactes des clés de tri. Les lectures historiques globales restent disponibles. Les tests couvrent modification, réordre, suppression/recréation, corbeille et dates ; microbenchmark 10/100/500 avec 2 tours de chauffe, 30 mesures p50/p95 et fan-out déterministe. Aucun changement de format, de moteur d'encre, de sauvegarde ni d'interface. CI et profilage iPad requis ; comparaisons des cellules consultées et des clés du catalogue encore linéaires, pas de gain physique revendiqué.

- **RG-109/110 — P2** : sélection et lasso observés par page (ancienne et nouvelle page notifiées au transfert), texte de diapo en édition local, indice de lecture sans abonnement à l'ordre, aperçu d'insertion global uniquement lorsqu'un déplacement direct est actif. Les réglages réellement communs restent globaux. Les dates d'autosave qui ne changent pas le classement (y compris les égalités stables et la corbeille) ne reconstruisent pas les index ; un UUID absent ne reconstruit plus répétitivement la table. Le refresh ne parcourt pas les cellules de page lorsque le tableau persisté est inchangé. Tests dédiés ; aucun changement de geste, format ou rendu intentionnel. La granularité de focus/poignées et les chemins globaux de coordination restent à profiler sur appareil.

## 07/12 — P2.2 : mutations et rendu incrémentaux (RG-111 à RG-116, candidat)
Demande explicite : neuf axes de granularité, sans modifier les gestes, l'interface, le format ou les garanties de persistance P1. L'index d'objets est dérivé, par page et UUID, avec repli des collections historiques pour undo/reload ; les mutations directes marquent les pages changées, aucune comparaison des autres collections. Les lectures individuelles utilisées par légendes, zones de texte et cellules de tableaux n'observent pas les autres objets (la liste/structure de page reste observée par son conteneur). Les index d'objets tolèrent les UUID répétés en conservant la première occurrence dans une page et les propriétaires multiples. Les révisions d'encre par page pilotent la mise à jour des toiles UIKit ; le chemin natif de gomme et le handoff PencilKit restent explicites. Le canvas ne réassigne plus les configurations identiques, les opérations structurelles/undo/lecture distante gardent leurs replis conservateurs. Focus riche par page, focus de zone/table par UUID, consommation du focus différé uniquement par le destinataire. Une session éditeur possède ses observateurs de carnet/page ; jeton de propriété protège les transitions, réouverture relie les lectures, suppression libère cellules et caches de médias ; données non confirmées conservées, observations historiques de bibliothèque maintenues. Métadonnées de commande distinctes des pages et dates de sauvegarde. Les réceptions de persistance et modifications locales connues publient une page ; autosave, déplacement et corbeille ajustent les index de classement et groupes concernés sans reconstruction de la topologie. Les clés des chemins historiques sont resynchronisées avant l'usage incrémental. Composition réutilisée dans un même body, pas de cache inter-passes qui masquerait un média iCloud indisponible. RG-111–116 couvrent isolation, repli, durée de vie, ordre stable, suppression de caches et benchmarks. Limites : les tableaux ordonnés peuvent encore être copiés par COW ; certaines commandes structurelles et historiques comparent toutes les pages ; les conteneurs SwiftUI observent encore leur liste, les hôtes séparés peuvent composer indépendamment, la géométrie et les contrôles réellement globaux le restent. Insertion/déplacement d'indices de tableau O(n) au pire. Pas de mesure physique acquise, CI de cette tête à exécuter. Ne pas fusionner prématurément.


## RG-117/118 — rendu sobre, étape 2 (08/12/2026)
La présentation composée expose un booléen observable stable, actualisé exclusivement lors des transitions ; les plans d'encre et de surligneur lisent chacun leurs aperçus et masques dans une sous-vue distincte. Le contenu de page ne lit plus les points de l'aperçu. Le bitmap d'encre opaque conserve sa résolution effective ; un zoom nominal différent qui atteint le même plafond ne recrée pas l'image. Une résolution réelle différente ou un dessin différent invalide toujours le bitmap. Une page sans trait opaque ne lance pas de rasterisation ; les assignations nil redondantes sont évitées. Aucun nouveau cache global, timer, moteur, réglage, modification des dimensions/masques, mélange Multiply/Screen, ordre des calques, qualité de trait ou fréquence de rafraîchissement. Les marqueurs validés restent parcourus pendant l'aperçu ; la composition complète n'est pas encore régionalisée. Tests d'observation et de réutilisation/invalidation ajoutés ; gains énergétiques et fluidité à vérifier sur appareil.


## 08/12/2026 — Migration Swift/Metal, lot M01 (candidat)
- Demande explicite : branche temporaire de migration, composants actuels, Metal 4, architecture saine/modulaire/efficiente, composition incrémentale, ressources GPU et planification énergétique. Cette décision annule le refus Metal précédent (issue #61, commentaires 7503457437 puis 7503633701).
- Branche `chatgpt/migration-swift-metal`, base `06378083f6ad53d77a0cc99149aa0dd9cf1ba3c6`. Main non modifié. Candidat : Xcode 27.2 stable si présent, 27.1 stable documenté sur runner xcode-27, Swift 6.4 toolchain et mode langage 6, concurrence complète, XcodeGen 2.49.0 vérifié SHA256, .NET 10 LTS / C# 14 (SDK à vérifier en CI). Minimum iOS 17 et Mac Catalyst maintenus. Les diagnostics Swift 6 doivent être résolus au lieu d'être masqués ; aucun succès de compilation présumé. Aucune publication depuis branche. Les composants Apple embarqués suivent le SDK ; aucune dépendance nouvelle.


## M02 — Candidat de rendu incrémental Metal 4 (08/12/2026)
- La toolchain M01 a effectivement sélectionné Xcode 27.2, Apple Swift 6.4.2, XcodeGen 2.49.0 (job 147252292146). PC 47999897124 vert ; CI modulaire 47999897163 verte ; IPA et build XCTest rouges sur diagnostics de concurrence existants. Restaurer les métadonnées xctestrun dans le workflow de migration (correction incluse) ; ne pas masquer les erreurs. Aucune publication.
- Sidenotes/Rendering sépare planification pure (TileRenderPlan), shader précompilé (MarkerFactor), backend Metal 4 (ressources et soumission par lots) et propriétaire de cache Metal4TileRenderer. Le facteur Multiply, ou complément de Screen, est multiplié dans des textures rgba16Float, pas de réencodage de carnet, géométrie canonique inchangée. Un append utilise seulement la base de version exacte et le delta ; une suppression ou éviction exige la reconstruction canonique. Les résultats anciens sont rejetés ; pas de texture affichable si sale, hors écran ou suspendue. La source actuelle réutilise la géométrie des marques strictement ajoutées ; repli complet sur modification.
- Le moteur GPU est un **candidat hors écran**, testé via API et non branché au rendu visible : il manque la génération des facteurs de couverture depuis Paint, l'aperçu transitoire et la présentation sans readback, l'intégration de la visibilité/phase/mémoire dans le canvas, la parité visuelle (notamment gamma et arrondis), le repli en production et mesures iPad. Ne pas activer avant validation. Pas de nouvelle boucle de rendu. Limites initiales choisies pour expérimentation : tuiles de 256 px, 32 Mio cache, 4 tuiles par lot (max 8) ; réglables par API, à profiler, comptabilité des textures possédées et du lot, pas de garantie de RAM totale. Metal 4 disponible iOS 26+ et capacité GPU ; natif iOS 17 maintenu. Aucun gain énergétique mesuré.
- Tests M02 : géométrie régionale, in-flight, versions, arrière-plan et visibilité ; test Metal 4 produit + cache, et préparation incrémentale. Workflow isolé compile Swift 6 et MSL / API indépendamment des erreurs globales de migration. La disponibilité du GPU réel n'est pas présumée. Tests physiques RG-91/92/126, masques, thème, exports, zoom, auto-recouvrement indispensables.


## M03.2 — Débloquer la compilation Swift 6 / Metal (08/12/2026, candidat)
- M03.1 fb44bae69796abdf32b361fb107a93e899265def : défauts PreferenceKey immuables, cache miniature et PDF UI MainActor, verrou typé du cache de mesures, export indépendant @concurrent avec résultat sending, adaptateur UIKit @preconcurrency limité à UIEditMenuInteractionDelegate. Aucun passage à Swift 5 ni @unchecked Sendable ajouté. Vérification à poursuivre. La lecture PDF par défaut de LibraryPaths.content est indépendante ; l'éditeur conserve son cache via injection.
- M03.2 : import explicite CoreGraphics pour les contrôles régionaux ; libellé dispatchThreads(threadsPerGrid:threadsPerThreadgroup:) réel du SDK ; Metal 4 conditionné à la compilation hors simulateur. Le test GPU garde ses assertions sur appareil ; sur simulateur seule l'absence de travail au repos est testée et la limitation est journalisée. Le backend reste hors écran ; le workflow de rendu typecheck toujours la cible arm64 iOS.
- Deux nouveaux XCTest : PDF indépendant transféré vers MainActor, géométrie et octets inchangés, cache d'affichage, lecture manquante ; 32 mesures de légende concurrentes, égalité des résultats. Campagne IPA, XCTest, CI modulaire et contrôles Metal à vérifier sur nouvelle tête. Aucune fusion/publication, aucune mesure physique. Ne pas supprimer les assertions GPU pour rendre le simulateur vert. Référence : https://developer.apple.com/forums/thread/802172.
