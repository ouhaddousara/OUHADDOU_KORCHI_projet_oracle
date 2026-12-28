# A3 : plans et mesures de référence

> **Mesures d'une session antérieure.** Les chiffres en vigueur sont ceux de
> `A5_synthese.md` et de `B_run_all.txt`. Les débordements de R2 en espace
> temporaire ne se sont pas reproduits au dernier passage.

Script : `sql/07_requetes_reference.sql`. Aucun index ajouté ni requête réécrite.

## Conditions de mesure

| Élément | Valeur |
|---|---|
| Base | Oracle AI Database 26ai Free 23.26.3, conteneur Docker |
| Machine | Intel Core i5-10310U, 31,8 Go de RAM |
| Instance | `cpu_count` 2, buffer cache 944 Mo, `pga_aggregate_target` 512 Mo |
| Données | jeu `full` (200 000 commandes, 607 582 lignes) |
| Statistiques | collectées par le script, sans histogramme (`SIZE 1`) |
| Client | SQL*Plus dans le conteneur, session `SYSDBA`, `CURRENT_SCHEMA = commerce` |
| Cache | chaud : une exécution de chauffe, puis 7 mesurées |
| Temps | exécution et lecture de toutes les lignes en PL/SQL, sans affichage |
| Plans | exécution séparée avec `GATHER_PLAN_STATISTICS`, format `ALLSTATS LAST` |
| Audit | aucune politique ne vise les objets `COMMERCE` |

Des politiques d'audit unifié restent actives au niveau de la base : les politiques `ORA_*` et `ORA$*`, ainsi que `AUDIT_EMPLOYES_TP`, étrangère au projet.

La charge de la machine hôte (10 % avant, 14 % après, voir `A3_conditions_machine.txt`) a été relevée lors de deux passages préliminaires, pas lors des deux passages conservés (`A3_reference_plans_mesures.txt` et `A3_reference_passage2.txt`).

## Paramètres

| Cas | Paramètres |
|---|---|
| R1 gros client | client 4895 (242 commandes en 2025), du 01/01/2025 au 01/01/2026 |
| R1 client typique | client 7 (5 commandes en 2025, proche de la médiane), même période |
| R2 1 mois | du 01/03/2025 au 01/04/2025 |
| R2 12 mois | du 01/01/2025 au 01/01/2026 |
| R3 3 mois | du 01/10/2025 au 01/01/2026 |

## Mesures

| Cas | Médiane passage 1 (ms) | Médiane passage 2 (ms) | Lectures logiques | Lignes renvoyées | Plan |
|---|---|---|---|---|---|
| R1 gros client | 2,14 | 2,19 | 1 035 à 1 038 | 20 | 799352776 |
| R1 client typique | 0,15 | 0,14 | 29 | 5 | 799352776 |
| R2 1 mois | 56,88 | 59,20 | 2 718 | 30 | 1333956094 |
| R2 12 mois | 283,53 | 286,51 | 2 718 | 360 | 4701053 |
| R3 3 mois | 66,05 | 55,70 | 2 712 | 10 | 1475789711 |

## Diagnostic

### R1 : historique client

- **Coût :** pour le gros client, 705 des 1 035 lectures servent à aller chercher les lignes (`PK_LIGNES_COMMANDE` puis la table), pour les 242 commandes de la période, alors que 20 seulement sont renvoyées.
- **Filtre de date :** `IX_COMMANDES_CLIENT` ne contient que `id_client`. Il renvoie 424 entrées, et 182 commandes sont écartées après lecture de la table (330 lectures).
- **Estimation :** 14 entrées d'index estimées contre 424 réelles. Sans histogramme, l'optimiseur suppose que tous les clients se ressemblent.
- **Client typique :** 29 lectures, aucun problème.

### R2 : tableau de bord

- **Coût :** parcours complet de `LIGNES_COMMANDE`, soit 1 829 des 2 718 lectures (67 %), que la période soit d'un mois ou de douze.
- **1 mois :** les 607 582 lignes sont lues pour n'en joindre que 18 501 (3 %).
- **12 mois :** environ la moitié des lignes est utile. La jointure de hachage demande 41 Mo en mémoire ; lorsqu'elle n'en obtient que 21, elle déborde en espace temporaire. Au passage 1, les trois exécutions avec 2 573 blocs temporaires lus durent 1 341, 597 et 632 ms, contre 256 à 284 ms sans débordement. Au passage 2, aucun débordement.
- **Estimation :** les jointures sont bien estimées. Le nombre de groupes ne l'est pas : 240 000 estimés contre 360.

La médiane de R2 sur 12 mois masque donc un comportement instable. La comparaison avant/après devra relever aussi les blocs temporaires.

### R3 : produits les plus vendus

- **Coût :** parcours complet de `LIGNES_COMMANDE` (1 829 des 2 712 lectures) pour ne retenir que 94 919 lignes (16 %).
- **Estimation :** 20 137 commandes estimées contre 31 258 réelles. L'optimiseur suppose des dates uniformes et ignore le pic de fin d'année.
- **Déjà optimisé :** l'optimiseur agrège les lignes avant de joindre `PRODUITS`.

## Pistes pour A4 (non testées)

| Requête | Piste | Attente à vérifier |
|---|---|---|
| R1 | Index composite `(id_client, date_commande, id_commande)` | Moins de lectures sur `COMMANDES`, tri évitable |
| R1 | Réécriture : choisir les 20 commandes avant de joindre les lignes | Environ 20 accès aux lignes au lieu de 242 |
| R2, R3 | Index couvrant sur `LIGNES_COMMANDE` | Gain incertain : un essai sans gain est possible |

## Limites

- Tous les segments tiennent dans le buffer cache : le coût des lectures physiques des tables n'est pas mesuré.
- Une session `SYSDBA` n'est pas représentative d'un compte applicatif.
- Des temps inférieurs à 1 ms sont trop courts pour comparer de petits écarts.
