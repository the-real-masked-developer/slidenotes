# Partage avec le PC — protocole v1

Le PC Windows (app **Sidenotes pour PC**) découvre les iPad, iPhone et Mac qui ont Sidenotes **ouvert** et l'option
**Réglages › Partage avec ton PC** activée, sur le **même Wi-Fi**. Après un jumelage unique, il copie automatiquement
chaque carnet en **PDF** (lisible partout) et en **`.sidenotes`** (sauvegarde complète, réimportable sur iPad).

Principes : rien n'est visible tant que l'option est coupée (défaut) ; l'appareil Apple n'écoute que pendant que
l'app est ouverte (économie d'énergie, iOS l'impose de toute façon) ; seuls les PC jumelés reçoivent quelque chose ;
tout est chiffré après le jumelage ; le PC ne supprime jamais rien (archive, sans perte).

## 1. Découverte

- Bonjour / mDNS, service **`_sidenotes._tcp.local.`**, port TCP choisi par le système.
- Nom de l'instance : nom de l'appareil choisi dans les réglages (par défaut « iPad », « iPhone », « Mac »).
- TXT : `id=<identifiant de l'appareil>` (celui de la synchro), `v=1`, `kind=iPad|iPhone|Mac`.

## 2. Trames

Connexion TCP. Chaque trame : **longueur sur 4 octets (gros-boutiste)** puis le contenu. Taille maximale 8 Mio
(au-delà : connexion fermée). Avant la session chiffrée, le contenu est un objet **JSON UTF-8** avec un champ `t`.
Les données binaires sont en Base64 standard.

## 3. Jumelage (comparaison de code, comme le Bluetooth)

Clés **P-256** (ECDH), éphémères pour le jumelage. `Z` = secret partagé brut (coordonnée X, 32 octets).
`pcPub` / `devPub` = clés publiques au format X9.63 non compressé (65 octets, `04‖X‖Y`).

| # | Sens | Message |
|---|---|---|
| 1 | PC → appareil | `{"t":"hello","v":1,"mode":"pair","pc":pcId,"name":nomDuPC,"pub":pcPub}` |
| 2 | appareil → PC | `{"t":"commit","dev":devId,"name":nomAppareil,"pub":devPub,"c":C}` avec `C = SHA256("SNv1-commit"‖devPub‖pcPub‖devNonce)` |
| 3 | PC → appareil | `{"t":"nonce","n":pcNonce}` (32 octets aléatoires) |
| 4 | appareil → PC | `{"t":"reveal","n":devNonce}` ; le PC vérifie `C` (sinon : abandon) |
| — | les deux | **Code** = 4 premiers octets (gros-boutiste) de `SHA256("SNv1-sas"‖pcPub‖devPub‖pcNonce‖devNonce)` modulo 1 000 000, affiché « 123 456 ». L'appareil demande : « *Nom du PC* veut copier tes carnets. Le PC affiche-t-il **123 456** ? » |
| 5 | appareil → PC | refus : `{"t":"refused"}` ; accord : `{"t":"paired","proof":HMAC(K,"SNv1-device-ok")}` |
| 6 | PC → appareil | le PC vérifie la preuve, enregistre `K`, puis `{"t":"ack","proof":HMAC(K,"SNv1-pc-ok")}` ; l'appareil vérifie et enregistre `K` |

`K = SHA256("SNv1-key"‖Z‖pcNonce‖devNonce)` (32 octets) — en .NET : `DeriveKeyFromHash(SHA256, prepend, append)`.
L'engagement (étape 2) empêche un intrus de choisir ses clés pour obtenir le même code : il a 1 chance sur un million.

Rangement de `K` : trousseau de l'appareil (iPhone / iPad) ; sur Mac sans compte développeur, en mémoire jusqu'à
la fermeture de l'app (voir DECISIONS) ; sur le PC, fichier protégé par Windows (DPAPI, utilisateur courant).

## 4. Session chiffrée

| # | Sens | Message |
|---|---|---|
| 1 | PC → appareil | `{"t":"hello","v":1,"mode":"session","pc":pcId,"name":nomDuPC,"n":nPC}` |
| 2 | appareil → PC | PC inconnu : `{"t":"unknown"}` puis fermeture ; sinon `{"t":"welcome","dev":devId,"n":nDev}` |

`SK = HMAC-SHA256(K, "SNv1-session"‖nPC‖nDev)` → clé **AES-256-GCM** de la session. Toutes les trames suivantes sont
`nonce (12) ‖ chiffré ‖ étiquette (16)`. Nonce = sens (`01` PC→appareil, `02` appareil→PC) ‖ `00 00 00` ‖ compteur
sur 8 octets gros-boutiste, qui part de 0 et augmente de 1 par trame dans chaque sens. Le destinataire exige le
nonce attendu (pas de rejeu, pas de désordre). Une trame qui ne se déchiffre pas ferme la connexion : la première
requête du PC prouve donc qu'il connaît `K`.

Contenu déchiffré : 1 octet de type (`00` JSON, `01` morceau de fichier) puis la charge.

| Requête du PC | Réponse de l'appareil |
|---|---|
| `{"t":"list"}` | `{"t":"list","notebooks":[{"id","title","updated","pages"}]}` — `updated` en secondes depuis 1970 ; carnets de la corbeille exclus |
| `{"t":"get","id":…,"format":"pdf"\|"sidenotes"}` | `{"t":"file","name":"Titre.pdf","size":N}`, puis des morceaux binaires (≤ 512 Kio) jusqu'à `N` octets, puis `{"t":"end","sha256":hex}` ; ou `{"t":"error","message":…}` |
| `{"t":"bye"}` | fermeture |

## 5. Côté PC

- Recherche toutes les 10 s (requête mDNS), copie automatique toutes les 60 s pour chaque appareil jumelé en ligne.
- Dossier : `Documents\Sidenotes\<Appareil>\<Titre>.pdf` et `.sidenotes`. Un carnet déjà copié n'est recopié que
  si `updated` a changé. L'ancienne version va dans `.versions\` (5 dernières gardées). Un carnet supprimé sur
  l'appareil reste sur le PC.

## 6. Vecteurs de test

`tests/vectors/share-v1.json`, produits par `scripts/share/make_vectors.py` (bibliothèque Python `cryptography`),
vérifiés côté Swift (`tests/ShareChecks`) et côté C# (`pc/Sidenotes.Core.Tests`) : clés publiques, engagement,
code, `K`, preuves, `SK`, trame chiffrée.
