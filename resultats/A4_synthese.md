# A4 : optimisations

Script : `sql/08_optimisations.sql` (mesure commune : `sql/08_mesure_r1.sql`).

## Essai 1 : index composite pour R1

```sql
CREATE INDEX ix_commandes_client_date ON commandes (id_client, date_commande, id_commande);
```

### Ordre des colonnes

| Position | Colonne | Rôle dans R1 |
|---|---|---|
| 1 | `id_client` | Prédicat d'égalité : réduit la recherche à un client |
| 2 | `date_commande` | Prédicat de plage et première clé de tri |
| 3 | `id_commande` | Seconde clé de tri |

Une colonne de plage placée en tête obligerait à parcourir les commandes de tous les clients de la période. `statut` n'est pas ajouté, et `IX_COMMANDES_CLIENT` est conservé : un seul élément change.

### Conditions

Mêmes données, paramètres et réglages de statistiques qu'en A3 (sans histogramme). Cache chaud, une exécution de chauffe puis 21 mesurées, session `SYSDBA`, conteneur Docker. Deux passages, avec une charge de la machine hôte de 23 % puis 13 % relevée avant chacun.

### Avant et après

| Mesure | Gros client, avant | Gros client, après | Client typique, avant | Client typique, après |
|---|---|---|---|---|
| Temps médian, passage 1 (ms) | 1,94 | 1,23 | 0,08 | 0,08 |
| Temps médian, passage 2 (ms) | 2,15 | 1,56 | 0,08 | 0,07 |
| Temps minimal, passages 1 et 2 (ms) | 1,40 et 1,39 | 1,13 et 1,28 | 0,08 et 0,08 | 0,08 et 0,07 |
| Lectures logiques | 1 035 | 882 | 29 | 27 |
| Lectures sur `COMMANDES` (index et table) | 330 | 179 | 10 | 8 |
| Entrées d'index parcourues | 424 | 242 | 8 | 5 |
| Lignes renvoyées | 20 | 20 | 5 | 5 |
| Plan | 799352776 | 123741276 | 799352776 | 123741276 |

### Équivalence

Les résultats obtenus sans l'index sont conservés dans une table temporaire, puis comparés à ceux obtenus avec l'index.

| Client | Lignes avant | Lignes après | avant `MINUS` après | après `MINUS` avant |
|---|---|---|---|---|
| Gros | 20 | 20 | 0 | 0 |
| Typique | 5 | 5 | 0 | 0 |

### Analyse

- **Lectures :** 153 de moins pour le gros client (15 %). L'index filtre la date : les 182 commandes hors période ne sont plus lues dans la table.
- **Temps :** la médiane baisse, mais l'écart est à interpréter avec prudence. Les temps varient de 1,4 à 2,9 ms avant l'index et diminuent au fil des exécutions ; la mesure « après » est toujours faite en second. Le gain en lectures est fiable, le pourcentage de gain en temps ne l'est pas.
- **Client typique :** aucun gain visible.
- **Tri :** l'opération `SORT GROUP BY STOPKEY` reste dans le plan.
- **Coût restant :** la lecture des lignes (environ 700 des 882 lectures) est inchangée, pour 242 commandes dont 20 sont renvoyées. C'est l'objet de l'essai suivant (réécriture).

### Coût de l'index

| Index | Taille (Mo) | Blocs feuilles |
|---|---|---|
| `IX_COMMANDES_CLIENT` | 5 | 536 |
| `IX_COMMANDES_CLIENT_DATE` | 7 | 794 |

Le coût à l'insertion reste à mesurer (A5). `IX_COMMANDES_CLIENT` est un préfixe du nouvel index : sa suppression est à évaluer séparément.
