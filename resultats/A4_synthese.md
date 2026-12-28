# A4 : optimisations

> **Mesures d'une session antérieure.** Les chiffres en vigueur sont ceux de
> `A5_synthese.md` et de `B_run_all.txt`. Les débordements de R2 en espace
> temporaire ne se sont pas reproduits au dernier passage.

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

## Essai 2 : réécriture de R1

Script : `sql/08_essai2_reecriture_r1.sql`, appelé par `sql/08_optimisations.sql`. Référence de cet essai : la requête d'origine **avec** l'index de l'essai 1. Seul le texte SQL change.

### Principe

La requête d'origine joint les lignes de toutes les commandes de la période, les additionne, puis garde 20 résultats. La réécriture choisit d'abord les 20 commandes, puis additionne les lignes de ces seules commandes.

```sql
SELECT d.id_commande, d.date_commande, d.statut,
       SUM(l.quantite * l.prix_unitaire) AS montant
FROM (SELECT c.id_commande, c.date_commande, c.statut
      FROM commandes c
      WHERE c.id_client = :id_client
        AND c.date_commande >= :date_debut
        AND c.date_commande <  :date_fin
        AND EXISTS (SELECT 1 FROM lignes_commande e
                    WHERE e.id_commande = c.id_commande)
      ORDER BY c.date_commande DESC, c.id_commande DESC
      FETCH FIRST 20 ROWS ONLY) d
JOIN lignes_commande l ON l.id_commande = d.id_commande
GROUP BY d.id_commande, d.date_commande, d.statut
ORDER BY d.date_commande DESC, d.id_commande DESC;
```

### Commande sans ligne

Le schéma autorise une commande sans ligne. La requête d'origine l'écarte (jointure interne) avant de compter les 20 résultats. `EXISTS` reproduit ce comportement. Testé en ajoutant une commande vide, la plus récente, à chaque client, puis en annulant la transaction :

| Variante | Client | Lignes (origine / variante) | `MINUS` dans les deux sens |
|---|---|---|---|
| Réécriture | gros | 20 / 20 | 0 et 0 |
| Réécriture | typique | 5 / 5 | 0 et 0 |
| Sans `EXISTS` | gros | 20 / **19** | **1** et 0 |
| Sans `EXISTS` | typique | 5 / 5 | 0 et 0 |

Sans `EXISTS`, la commande vide occupe une des 20 places puis disparaît à la jointure. Sur les données générées (aucune commande vide), les deux `MINUS` renvoient aussi zéro ligne pour les deux clients.

### Mesures alternées

Les exécutions alternent origine et réécriture (une de chaque, 21 fois), après une chauffe de chacune. Charge de la machine hôte avant les passages : 19 % puis 9 %.

| Mesure | Gros client, avant | Gros client, après | Client typique, avant | Client typique, après |
|---|---|---|---|---|
| Temps médian, passage 1 (ms) | 1,53 | 0,40 | 0,17 | 0,19 |
| Temps médian, passage 2 (ms) | 1,56 | 0,36 | 0,13 | 0,16 |
| Temps minimal, passages 1 et 2 (ms) | 1,34 et 1,31 | 0,25 et 0,26 | 0,13 et 0,11 | 0,14 et 0,13 |
| Temps maximal, passages 1 et 2 (ms) | 2,23 et 3,47 | 7,85 et 11,60 | 1,52 et 0,24 | 0,46 et 0,31 |
| Lectures logiques | 882 | 121 | 27 | 39 |
| Lignes de commande lues | 750 | 71 | 16 | 16 |
| Lignes renvoyées | 20 | 20 | 5 | 5 |
| Plan | 123741276 | 4208740991 | 123741276 | 4208740991 |

### Le nouveau plan

1. `IX_COMMANDES_CLIENT_DATE` est lu à partir de la date la plus récente.
2. Pour chaque commande, `NESTED LOOPS SEMI` vérifie qu'au moins une ligne existe.
3. `COUNT STOPKEY` arrête la lecture à la 20e commande : 20 commandes sont lues au lieu de 242.
4. Les lignes de ces 20 commandes sont jointes et additionnées.

### Conclusion

- **Gros client :** gain net, 86 % de lectures en moins et une médiane environ quatre fois plus faible. Une exécution isolée par passage est nettement plus lente (7,85 et 11,60 ms), cause non identifiée.
- **Client typique :** compromis. Avec moins de 20 commandes, rien n'est évité, et `EXISTS` ajoute un accès à `PK_LIGNES_COMMANDE` par commande : 39 lectures au lieu de 27, médiane légèrement supérieure.
- **Décision proposée :** conserver la réécriture. Elle réduit fortement le cas coûteux pour un surcoût faible dans le cas déjà rapide.

### Ordre des lignes

`MINUS` ne compare pas l'ordre. La réécriture garde un `ORDER BY` externe (date puis identifiant, décroissants), et les deux résultats sont aussi comparés position par position (`A4_essai2_ordre.txt`) :

| Cas | Lignes (origine / réécriture) | Positions différentes |
|---|---|---|
| Gros client | 20 / 20 | 0 |
| Client typique | 5 / 5 | 0 |
| Gros client, avec deux commandes ajoutées à la même seconde | 20 / 20 | 0 (identifiants `-3` puis `-4`, puis les autres) |

## Essai 3 : côté de construction de la jointure dans R2

Script : `sql/08_essai3_hint_r2.sql`, appelé par `sql/08_optimisations.sql`. Seul un indicateur est ajouté :

```sql
SELECT /*+ LEADING(c l) USE_HASH(l) NO_SWAP_JOIN_INPUTS(l) */ ...
```

### Diagnostic de départ

Sur 12 mois, la jointure commandes / lignes construit sa table de hachage sur `LIGNES_COMMANDE` (607 000 lignes), alors que `COMMANDES` filtrée n'en fournit que 95 000. La mémoire demandée est de 41 Mo ; quand elle n'est pas obtenue, la jointure déborde en espace temporaire.

### Mesures alternées

21 exécutions de chaque version par passage, en alternance. Charge de la machine hôte avant les passages : 27 % puis 15 %.

| Mesure | 1 mois, avant | 1 mois, après | 12 mois, avant | 12 mois, après |
|---|---|---|---|---|
| Temps médian, passage 1 (ms) | 56,77 | 52,38 | 271,94 | 147,12 |
| Temps médian, passage 2 (ms) | 58,64 | 52,93 | 567,23 | 147,94 |
| Temps minimal, passages 1 et 2 (ms) | 51,67 et 53,24 | 47,10 et 47,78 | 251,03 et 262,94 | 138,38 et 131,66 |
| Temps maximal, passages 1 et 2 (ms) | 88,58 et 79,55 | 67,34 et 82,43 | 1247,77 et 902,36 | 179,42 et 257,19 |
| Exécutions avec débordement, passages 1 et 2 | 0 et 0 | 0 et 0 | **3 et 12** sur 21 | **0 et 0** |
| Lectures logiques | 2 718 | 2 718 | 2 718 | 2 718 |
| Mémoire optimale de la jointure | 1 599 Ko | 1 695 Ko | **41 Mo** | **6 630 Ko** |
| Lignes renvoyées | 30 | 30 | 360 | 360 |
| Plan | 1333956094 | 1333956094 | 4701053 | 1333956094 |

### Équivalence

Pour les deux périodes : les deux `MINUS` renvoient zéro ligne, et aucune position ne diffère (30 et 360 lignes).

### Analyse

- **12 mois :** le débordement disparaît et la médiane baisse, y compris par rapport aux exécutions sans débordement (minimum 251 ms avant, 132 à 138 ms après). Le plan devient celui déjà choisi pour 1 mois.
- **Écart avec l'attente :** la proposition prévoyait peu de gain hors débordement. La mesure montre environ un facteur deux. L'explication probable est la table de hachage plus petite, mais elle n'a pas été vérifiée.
- **1 mois :** même plan avant et après. La petite baisse de la médiane (4 à 6 ms) n'est pas expliquée et n'est pas retenue comme un gain.
- **Lectures logiques :** inchangées. Ce critère seul n'aurait pas montré l'amélioration.

### Coût

Aucun espace disque et aucun effet sur les insertions. En contrepartie, l'ordre de la jointure est figé : si la répartition des données changeait fortement, l'optimiseur ne pourrait plus l'adapter.

### Décision proposée

Conserver l'indicateur.

## Essai 4 : index couvrant pour R3

Script : `sql/08_essai4_index_r3.sql`, appelé par `sql/08_optimisations.sql`.

```sql
CREATE INDEX ix_commandes_date_statut
    ON commandes (date_commande, statut, id_commande) INVISIBLE;
```

`date_commande` porte la plage, `statut` le filtre et `id_commande` la jointure : la table `COMMANDES` n'a plus besoin d'être lue.

### Méthode

L'index est invisible. Seules les requêtes portant `USE_INVISIBLE_INDEXES` le voient, ce qui permet d'alterner « sans » et « avec » (21 exécutions chacun, deux passages, charge de la machine hôte 20 % puis 26 %). Pour l'optimiseur, cet indicateur a le même effet qu'un index rendu visible ; R1 et R2 sont rejouées de cette façon, dans leur version retenue.

### R3, sur 3 mois

| Mesure | Sans | Avec |
|---|---|---|
| Temps médian, passage 1 (ms) | 59,08 | 56,96 |
| Temps médian, passage 2 (ms) | 58,62 | 55,07 |
| Temps minimal, passages 1 et 2 (ms) | 54,37 et 54,28 | 50,88 et 50,86 |
| Lectures logiques | 2 712 | 2 006 |
| Lectures sur `COMMANDES` | 853 (parcours complet) | 147 (`INDEX RANGE SCAN`) |
| Lignes renvoyées | 10 | 10 |
| Plan | 1475789711 | 1811958815 |

### Effets sur R1 et R2

| Cas | Lectures, sans / avec | Médiane passage 1 (ms) | Médiane passage 2 (ms) | Plan |
|---|---|---|---|---|
| R1 gros client | 121 / 121 | 0,38 / 0,31 | 0,27 / 0,30 | inchangé |
| R1 client typique | 39 / 39 | 0,19 / 0,20 | 0,18 / 0,21 | inchangé |
| R2 1 mois | 2 718 / 1 896 | 53,30 / 48,79 | 53,20 / 46,86 | nouveau (`INDEX RANGE SCAN`) |
| R2 12 mois | 2 718 / 2 743 | 144,21 / 146,26 | 130,13 / 142,17 | nouveau (`INDEX FAST FULL SCAN`) |

Aucun débordement en espace temporaire. Pour les cinq cas, les deux `MINUS` renvoient zéro ligne et aucune position ne diffère.

### Coût

L'index occupe 7 Mo (867 blocs feuilles), soit 2 Mo de plus que `IX_COMMANDES_CLIENT`. Il est mis à jour à chaque insertion et à chaque changement de statut, même invisible. Ce coût n'est pas mesuré.

### Décision : index supprimé

- **Temps :** R3 ne gagne que 2 à 4 ms sur environ 59, alors que les lectures baissent de 26 %. Le parcours de `LIGNES_COMMANDE` domine toujours.
- **Autres requêtes :** R2 sur 1 mois gagne 4 à 6 ms. R2 sur 12 mois ne gagne rien, avec un peu plus de lectures et une médiane égale ou moins bonne.
- **Coût :** 7 Mo et des écritures plus lentes sur la table la plus modifiée, pour un gain de quelques millisecondes.

C'est l'essai « gain en lectures, pas de gain significatif en temps » : le nombre de lectures seul aurait conduit à conserver un index peu utile. Si le volume de données augmentait fortement, la décision serait à revoir.

L'index est supprimé à la fin du script de l'essai, qui reste rejouable. Après deux exécutions de `08_optimisations.sql` sans erreur, il n'existe plus dans le schéma (`A4_essai4_suppression.txt`).

## État retenu après A4

| Requête | Changement conservé |
|---|---|
| R1 | Index `IX_COMMANDES_CLIENT_DATE` et réécriture |
| R2 | Indicateur sur l'ordre de la jointure |
| R3 | Aucun |

`sql/07_requetes_reference.sql` contient toujours les requêtes d'origine.
