# A5 : mesures avant / après et coût de l'index

Script : `sql/09_mesures.sql`. Sorties : `A5_mesures.txt` (reconstruction complète) et `A5_mesures_passage_isole.txt` (script 09 seul, exécuté auparavant).

## Conditions de mesure

- Oracle AI Database 26ai Free 23.26.3 dans Docker, `cpu_count` 2, buffer cache 944 Mo, `pga_aggregate_target` 512 Mo.
- Données complètes (200 000 commandes, 607 582 lignes), statistiques sans histogramme, aucune politique d'audit sur les objets `COMMERCE`.
- Charge de la machine hôte avant la reconstruction : 37 %.
- Une exécution de chauffe, puis 21 exécutions « avant » et 21 « après », alternées.
- « Avant » : requête d'origine, sans `IX_COMMANDES_CLIENT_DATE`. « Après » : requête retenue, avec l'index. L'index est rendu invisible pendant l'alternance et les requêtes « après » portent `USE_INVISIBLE_INDEXES`.

Les temps varient d’une session à l’autre : le tableau avant / après du rapport utilise uniquement ceux de `09_mesures.sql` (`A5_mesures.txt`). Les temps relevés par `07` et `08` ont servi au diagnostic et au choix des essais, et ne sont pas à mélanger avec eux.

## Avant / après

Temps médians de la reconstruction complète. « Lignes lues » : lignes produites par l'accès à `COMMANDES` / à `LIGNES_COMMANDE`.

| Cas | Version | Médiane (ms) | Min – max (ms) | Lectures logiques | Lignes lues | Lignes renvoyées |
|---|---|---|---|---|---|---|
| R1, gros client | avant | 2,92 | 1,94 – 5,01 | 1 035 | 242 / 750 | 20 |
| R1, gros client | après : index et réécriture | 0,53 | 0,29 – 25,78 | 121 | 20 / 71 | 20 |
| R1, client typique | avant | 0,40 | 0,25 – 0,72 | 29 | 5 / 16 | 5 |
| R1, client typique | après : index et réécriture | 0,46 | 0,27 – 0,71 | 39 | 5 / 16 | 5 |
| R2, 1 mois | avant | 98,97 | 76,35 – 159,99 | 2 718 | 6 084 / 607 582 | 30 |
| R2, 1 mois | après : indicateur | 90,10 | 65,02 – 103,71 | 2 718 | 6 084 / 607 582 | 30 |
| R2, 12 mois | avant | 668,55 | 341,91 – 803,91 | 2 718 | 94 919 / 607 582 | 360 |
| R2, 12 mois | après : indicateur | 225,83 | 177,39 – 328,66 | 2 718 | 94 919 / 607 582 | 360 |
| R3, 3 mois | avant | 95,22 | 75,88 – 265,69 | 2 712 | 31 258 / 607 582 | 10 |
| R3, 3 mois | après : inchangée | 102,44 | 78,69 – 147,30 | 2 712 | 31 258 / 607 582 | 10 |

Pour les cinq cas, les deux `MINUS` renvoient zéro ligne et aucune position ne diffère.

### Lecture

- **R1, gros client :** gain net, en lectures et en temps.
- **R1, client typique :** légère régression (10 lectures de plus), sans effet perceptible sous la milliseconde.
- **R2, 12 mois :** le débordement en espace temporaire disparaît (14 exécutions sur 21 avant, aucune après). Passage isolé : 386,55 puis 222,47 ms, avec 6 débordements sur 21 avant.
- **R2, 1 mois :** même plan avant et après ; l'écart relève de la variabilité.
- **R3 :** même requête et même plan des deux côtés. L'écart de 7 ms donne un ordre de grandeur du bruit de mesure sur cette machine.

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
| Médiane, reconstruction (ms) | 819,16 | 968,52 | + 18 % |
| Min – max, reconstruction (ms) | 606,64 – 1 141,66 | 764,52 – 1 076,87 | |
| Médiane, passage isolé (ms) | 687,83 | 878,96 | + 28 % |
| Redo moyen par lot (octets) | 7 735 706 | 10 400 565 | + 34 % |

Le volume de redo est la mesure la plus stable : environ 266 octets de plus par commande. Les temps varient fortement et les plages se recouvrent ; le surcoût médian est de l'ordre de 15 à 19 µs par commande. Seule l'insertion est mesurée, pas la mise à jour.

L'index est conservé : R1 est une consultation fréquente, et le gain par appel pour un gros client (environ 2,4 ms) dépasse largement le surcoût d'une insertion.

Après le test, la table est compactée (`SHRINK SPACE CASCADE`) et les statistiques sont recalculées, pour ne pas laisser de blocs vides.

## Limites

- Données en cache : les temps ne reflètent pas des lectures disque.
- Le passage isolé relève 18 lectures de plus sur les parcours complets (2 736 et 2 730) : la base n’avait pas été reconstruite depuis les essais.
- Une seule session, sans concurrence.
- Temps relevés sur une seule machine. Une exécution sur un second poste (Docker également) avait retrouvé les mêmes plans ; son journal reste dans l’historique Git (commit `cd3d5b5`). Ses mesures avaient été prises avec les politiques d’audit actives et après une restauration : ses temps ne sont pas comparables à ceux de ce document.
