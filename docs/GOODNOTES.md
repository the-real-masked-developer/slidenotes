# Export natif Goodnotes (expérimental)

Prototype schéma 24 validé par l'utilisateur le 03/12/2026 (sept manipulations d'import et d'édition). Le portage Swift utilise les structures documentées par gnnote : https://github.com/jakubfabrici/notability-goodnotes (docs/goodnotes-container.md, docs/goodnotes-stroke.md, docs/goodnotes-elements.md). Le format est propriétaire, non garanti par Goodnotes. Aucun fichier privé de l'utilisateur n'est versionné. Le module Foundation est isolé ; le fond PDF et l'adaptateur PencilKit utilisent uniquement les API publiques d'Apple. Les images PNG sont écrites dans le format documenté, différent du JPEG du prototype validé. LZ4 utilise des blocs littéraux valides, ZIP sans compression supplémentaire. L’utilisateur a confirmé l’ouverture du second fichier produit par l’encodeur Swift sur sa tablette. L’adaptateur complet de Sidenotes reste à valider.

## Limites du premier portage

- Encre plate à largeur médiane par segment visible, transparence de surligneur 50 %, grain/crayon et pression variable non reproduits exactement ; masques de gomme respectés par plages visibles.
- Objets non pivotés : images/photos indépendantes et zones de texte RTF. Le texte des légendes, les tableaux, schémas, pages clavier et autres composants sont dans le fond PDF. Pages avec rotations : objets de page fixés au fond, encre séparée. Le décor des zones IA n'est pas natif ; ordre des couches et métriques typographiques peuvent différer.
- Fond PDF exact des vues existantes, sans marge artificielle ; dimensions et cadrage à confirmer sur iPad. Métadonnées invisibles, conversations IA, historique, favoris/flashcards non exportés.
- Export d'un nouveau fichier, aucune modification du carnet ni du marqueur d'envoi. Pas de synchronisation ou mise à jour d'un carnet Goodnotes existant. Format PDF classique disponible en secours.
- ZIP32, limites de taille ; les médias sont chargés en mémoire par le rendu existant, performance des très gros carnets à mesurer.
- Pas de bibliothèque additionnelle ni serveur. Le contrôle profond reste facultatif.

## Attribution

Format research and reference implementation: gnnote, Copyright (c) 2026 Jakub Fabrici, MIT.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Interface validée

Goodnotes (bêta) et PDF avec aperçu. L’envoi différentiel a été supprimé à la demande de l’utilisateur ; export complet ou sélection explicite. Aucun changement de format persistant.
