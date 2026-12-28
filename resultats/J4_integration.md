# J4 : intégration des parties A et B

> **Document historique.** Compte rendu de l'intégration du 27 décembre 2026.
> Ses temps et ses constats décrivent les scripts de cette date et ne sont plus
> les chiffres du projet : ceux en vigueur sont dans `B_run_all.txt`,
> `A5_synthese.md` et `B_synthese.md`. Depuis, les scripts `00` et `03` à `06`
> ont été corrigés et les statistiques sont recalculées sans histogramme après la
> restauration.

Deux reconstructions complètes consécutives avec `.\run.ps1`, le 27 décembre 2026, sur le poste des mesures de performance (conteneur Docker). Temps non comparables à ceux d'un autre poste.

## Exécution

| | Passage 1 | Passage 2 |
|---|---|---|
| Durée (s) | 309,8 | 288,5 |
| Charge de la machine hôte avant | 36 % | 8 % |
| Fin du script | sans échec | sans échec |

Les erreurs `ORA-`, `PLS-` et `SP2-` de la sortie sont celles que les tests de `04` et `05` provoquent volontairement ; leur nombre est le même aux deux passages.

## Audit pendant les mesures

`_controle_audit.sql` passe aux deux passages, et `07` puis `09` relèvent 0 option d'audit sur les objets `COMMERCE`. Au second passage, les trois politiques du passage précédent restent activées, sans objet `COMMERCE` rattaché pendant les mesures. `POL_ECHECS_CONNEXION` ne trace que les connexions refusées.

## R1, R2 et R3

Comparaison avec un relevé pris avant les reconstructions : lignes de résultat identiques, ordre compris, et mêmes plans, pour les neuf versions de requêtes aux deux passages. `IX_COMMANDES_CLIENT_DATE` est utilisé par R1. Les lectures logiques de `09` sont les mêmes aux deux passages.

| Cas | Lectures avant / après | Médiane passage 1 (ms) | Médiane passage 2 (ms) |
|---|---|---|---|
| R1, gros client | 1 035 / 121 | 2,12 / 0,41 | 2,87 / 0,54 |
| R1, client typique | 29 / 39 | 0,21 / 0,24 | 0,31 / 0,32 |
| R2, 1 mois | 2 718 / 2 718 | 61,49 / 56,10 | 64,81 / 58,93 |
| R2, 12 mois | 2 718 / 2 718 | 431,35 / 164,32 | 431,26 / 150,72 |
| R3, 3 mois | 2 712 / 2 712 | 65,12 / 64,73 | 71,92 / 72,29 |

Insertion de 10 000 commandes, sans / avec l'index : 393,79 / 471,72 ms puis 440,55 / 525,40 ms (+ 20 % et + 19 %).

En fin de reconstruction, après la restauration de `06`, trois colonnes portent un histogramme. Les lignes et les plans de R1 à R3 ne changent pas.

## Sécurité

Résultats identiques aux deux passages :

- mot de passe faible refusé (`ORA-28003`), mot de passe généré accepté ;
- cinq échecs puis `ORA-28000`, compte `LOCKED(TIMED)`, connexion rétablie après déverrouillage ;
- injection : 20 000 clients par la version vulnérable, 0 par la version corrigée ;
- 200 000 commandes avant et après les tests d'accès.

Coût de l'audit sur 10 000 insertions : 0,28 puis 0,26 s sans, 3,70 puis 4,76 s avec, 10 000 traces.

## Récupération

| | Passage 1 | Passage 2 |
|---|---|---|
| Sauvegarde (s) | 77,25 | 73,39 |
| RTO (s) | 66,20 | 48,84 |
| RPO (commandes) | 5 | 5 |
| Commandes / lignes supprimées | 15 817 / 48 087 | 15 817 / 48 087 |

Aux deux passages : suppression retrouvée dans la trace d'audit, état T0 reproduit (200 000 commandes, 607 582 lignes, total 782 529 519), aucune ligne orpheline, aucune contrainte non validée.

La requête `AS OF TIMESTAMP` à T1 renvoie 200 000 commandes aux deux passages : elle ne voit pas les cinq commandes écrites juste avant T1. Le journal d’un second poste, conservé dans l’historique Git (`resultats/B_run_all.txt` au commit `cd3d5b5`), en montre 200 005. Un retour à T1 par Flashback ne garantit donc pas un RPO nul avec un T1 aussi proche des dernières écritures.
