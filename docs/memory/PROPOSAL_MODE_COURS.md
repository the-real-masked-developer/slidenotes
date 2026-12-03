# Proposition : « Mode cours » (à valider par l'utilisateur)

## Le besoin
Aujourd'hui : photographier les diapos en cours, puis tout réécrire à la maison.
Objectif : pendant le cours, **automatiquement** récupérer chaque diapo et son texte, **en même temps** écrire ses notes
(stylet ou clavier), et pouvoir **corriger / compléter / réorganiser** le texte reconnu.

## Contrainte physique
On ne peut pas filmer l'écran du prof avec l'iPad **et** écrire dessus : l'iPad est à plat sur la table.
D'où trois scénarios.

| Scénario | Matériel | Pour qui |
|---|---|---|
| **A. iPhone caméra + iPad cahier** (recommandé) | iPhone sur un petit support face à l'écran, iPad pour écrire | Cours en amphi avec projection |
| B. PDF du prof | Le PDF des diapos importé avant le cours | Quand le prof partage ses diapos |
| C. iPad seul | iPad posé sur un support : photos au fil du cours, écriture entre deux diapos | Dépannage |

## Scénario A en détail
1. Sur l'iPhone : *Mode cours › Caméra* sur le carnet du cours. L'écran de l'iPhone s'assombrit (batterie), la caméra
   regarde l'écran du prof. La détection existante (diapo stable ≈ 1 s) capture **chaque nouvelle diapo** automatiquement,
   et ignore une diapo déjà prise (comparaison d'image).
2. Sur l'iPad : *Mode cours › Cahier* sur le même carnet. Chaque diapo arrive **en direct** (synchro iCloud, déjà en place)
   sous la forme d'une **fiche diapo** :
   - la photo rognée (petite, en haut, agrandissable) ;
   - le **texte reconnu**, déjà mis en forme (titre, puces) dans un bloc **modifiable au clavier** : corriger, compléter,
     **réorganiser** (glisser un paragraphe), fusionner les lignes coupées ;
   - une **zone de notes** à côté ou dessous : stylet ou clavier ;
   - les notes de l'IA en option (réglage par carnet, déjà en place).
3. Un bandeau discret « Diapo 12 reçue » ; un bouton **« Je suis sur cette diapo »** pour revenir à la dernière.
4. À la fin : export PDF ou flashcards directement.

## Ce qu'il faut construire
- Un écran *Mode cours* (choix Caméra / Cahier), capture continue économe (fréquence réduite, écran sombre,
  arrêt automatique après X minutes sans nouvelle diapo).
- Anti-doublon de diapos (empreinte d'image).
- La « fiche diapo » : texte reconnu en **page clavier** (réutilise l'éditeur de texte riche) + zone d'écriture.
- Signal « nouvelle diapo » plus rapide entre iPhone et iPad (aujourd'hui : synchro toutes les 4 s quand les deux
  appareils sont ouverts).

## Questions pour l'utilisateur
1. As-tu un iPhone à poser sur un support pendant le cours (scénario A) ?
2. Les profs partagent-ils parfois leurs diapos en PDF (scénario B) ?
3. Fiche diapo : photo **au-dessus** du texte, ou photo **à gauche** et texte/notes **à droite** (iPad en paysage) ?
4. Notes de l'IA pendant le cours : oui, non, ou seulement à la fin ?
