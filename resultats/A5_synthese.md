# A5 : mesures avant / après et coût de l'index

Script : `sql/09_mesures.sql`. Source des chiffres en vigueur : `B_run_all.txt`, reconstruction complète du 28 décembre 2026 (début à 17:43). `A5_mesures.txt` et `A5_mesures_passage_isole.txt` sont des relevés antérieurs, conservés à titre historique.

## Conditions de mesure

- Oracle AI Database 26ai Free 23.26.3 dans Docker, `cpu_count` 2, buffer cache 688 Mo, `pga_aggregate_target` 512 Mo.
- Données complètes (200 000 commandes, 607 582 lignes), statistiques sans histogramme, aucune politique d'audit sur les objets `COMMERCE`.
- Charge de la machine hôte avant la reconstruction : 22 %.
- Une exécution de chauffe, puis 21 exécutions « avant » et 21 « après », alternées.
- « Avant » : requête d'origine, sans `IX_COMMANDES_CLIENT_DATE`. « Après » : requête retenue, avec l'index. L'index est rendu invisible pendant l'alternance et les requêtes « après » portent `USE_INVISIBLE_INDEXES`.

Les temps varient d’une session à l’autre : le tableau avant / après du rapport utilise uniquement ceux de `09_mesures.sql` dans `B_run_all.txt`. Les temps relevés par `07` et `08` ont servi au diagnostic et au choix des essais, et ne sont pas à mélanger avec eux.

## Avant / après

Temps médians de la reconstruction complète. « Lignes lues » : lignes produites par l'accès à `COMMANDES` / à `LIGNES_COMMANDE`.

| Cas | Version | Médiane (ms) | Min – max (ms) | Lectures logiques | Lignes lues | Lignes renvoyées |
|---|---|---|---|---|---|---|
| R1, gros client | avant | 1,87 | 1,68 – 3,02 | 1 035 | 242 / 750 | 20 |
| R1, gros client | après : index et réécriture | 0,35 | 0,25 – 6,53 | 121 | 20 / 71 | 20 |
| R1, client typique | avant | 0,15 | 0,12 – 0,28 | 29 | 5 / 16 | 5 |
| R1, client typique | après : index et réécriture | 0,18 | 0,14 – 0,43 | 39 | 5 / 16 | 5 |
| R2, 1 mois | avant | 52,82 | 49,17 – 56,77 | 2 718 | 6 084 / 607 582 | 30 |
| R2, 1 mois | après : indicateur | 48,15 | 44,30 – 55,55 | 2 718 | 6 084 / 607 582 | 30 |
| R2, 12 mois | avant | 251,22 | 223,63 – 383,21 | 2 718 | 94 919 / 607 582 | 360 |
| R2, 12 mois | après : indicateur | 144,12 | 115,09 – 161,80 | 2 718 | 94 919 / 607 582 | 360 |
| R3, 3 mois | avant | 53,21 | 50,22 – 67,78 | 2 712 | 31 258 / 607 582 | 10 |
| R3, 3 mois | après : inchangée | 51,93 | 50,04 – 56,95 | 2 712 | 31 258 / 607 582 | 10 |

Pour les cinq cas, les deux `MINUS` renvoient zéro ligne et aucune position ne diffère.

### Lecture

- **R1, gros client :** gain net, en lectures et en temps.
- **R1, client typique :** légère régression (10 lectures de plus), sans effet perceptible sous la milliseconde.
- **R2, 12 mois :** le temps médian baisse de 43 %. La table de hachage principale passe de 53 Mo à 6 Mo. Aucune des 21 exécutions ne déborde en espace temporaire, ni avant ni après ; le débordement observé lors de sessions antérieures ne s'est pas reproduit.
- **R2, 1 mois :** même plan avant et après ; l'écart relève de la variabilité.
- **R3 :** même requête et même plan des deux côtés. L'écart, environ 1 ms, relève du bruit de mesure.

## Espace des index

| Index | Taille (Mo) | Origine |
|---|---|---|
| `IX_COMMANDES_CLIENT_DATE` | 7 | ajouté pour R1 |
| `IX_COMMANDES_CLIENT` | 5 | schéma |
| `PK_COMMANDES` | 4 | schéma |

La table `COMMANDES` occupe 7 Mo : l'index ajouté est aussi volumineux qu'elle.

## Coût à l'insertion

10 000 commandes insérées une à une, puis `ROLLBACK`. L'index est recréé avant chaque lot qui l'utilise. Sept paires mesurées après une paire de chauffe, ordre inversé une fois sur deux. Aucune commande ne reste après le test.

| Mesure | Sans l'index | Avec l'index | Écart |
|---|---|---|---|
| Médiane (ms) | 317,07 | 407,14 | + 28 % |
| Min – max (ms) | 312,05 – 395,95 | 380,33 – 636,54 | |
| Redo moyen par lot (octets) | 7 735 148 | 10 399 586 | + 34 % |

Le volume de redo est la mesure la plus stable : environ 266 octets de plus par commande. Le surcoût médian est d'environ 9 µs par commande dans ce passage ; il varie d'une session à l'autre. Seule l'insertion est mesurée, pas la mise à jour.

L'index est conservé : R1 est une consultation fréquente, et le gain par appel pour un gros client (environ 1,5 ms) dépasse largement le surcoût d'une insertion.

Après le test, la table est compactée (`SHRINK SPACE CASCADE`) et les statistiques sont recalculées, pour ne pas laisser de blocs vides.

## Limites

- Données en cache : les temps ne reflètent pas des lectures disque.
- Une seule session, sans concurrence.
- Temps relevés sur une seule machine. Une exécution sur un second poste (Docker également) avait retrouvé les mêmes plans ; son journal reste dans l’historique Git (commit `cd3d5b5`). Ses mesures avaient été prises avec les politiques d’audit actives et après une restauration : ses temps ne sont pas comparables à ceux de ce document.

## Valeurs historiques

Relevés antérieurs, remplacés par ceux ci-dessus. Ils ne doivent pas être repris dans le rapport.

| Cas, avant → après (ms) | `A5_mesures.txt` | Passage du 28 décembre à 17:23 |
|---|---|---|
| R1, gros client | 2,92 → 0,53 | 1,78 → 0,29 |
| R2, 12 mois | 668,55 → 225,83 (débordements avant : 14 sur 21) | 235,42 → 125,31 (3 sur 21) |
| R3, 3 mois | 95,22 → 102,44 | 53,95 → 53,90 |
| Insertion sans / avec l'index | 819,16 / 968,52 (+ 18 %) | 335,71 / 438,72 (+ 31 %) |

Le passage isolé relevait + 28 % à l'insertion et 18 lectures de plus sur les parcours complets (2 736 et 2 730).
