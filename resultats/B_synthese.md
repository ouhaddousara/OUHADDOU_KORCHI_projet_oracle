# Synthèse B : environnement, habilitations, sécurité, récupération, stockage

Scripts : `sql/00_environnement.sql`, `03_acces.sql`, `04_tests_acces.sql`,
`05_securite.sql`, `06_recuperation.sql`, `10_stockage.sql`.

Tous les relevés ci-dessous proviennent d'une seule exécution complète de
`sql/run_all.sql` sur une base vide, qui valide le jalon J4. La sortie intégrale
est conservée dans `B_run_all.txt`.

## Conditions

| Élément | Valeur |
|---|---|
| Base | Oracle AI Database 26ai Free 23.26.3.0.0, conteneur Docker |
| Architecture | CDB avec PDB applicative `FREEPDB1` |
| Journalisation | ARCHIVELOG |
| Audit | Unified Auditing en mode pur |
| Instance | `cpu_count` 2, `db_block_size` 8192, `pga_aggregate_target` 512 Mo, buffer cache 912 Mo |
| Données | jeu `full`, 200 000 commandes et 607 582 lignes |
| Machine | poste du rôle B, distinct de celui des mesures de performance du rôle A |

Les mesures de temps de cette synthèse ne sont pas comparables à celles des
sections A, relevées sur une autre machine.

## B1 : environnement

Le script relève la version, le conteneur courant, la plateforme, le mode de
journalisation, la mémoire et l'occupation des tablespaces avant de recréer le
tablespace `TS_COMMERCE` et le propriétaire `COMMERCE`.

Le buffer cache, 912 Mo, dépasse la taille totale des données, 56,75 Mo. Les
lectures physiques restent donc invisibles dans les mesures : tout tient en
mémoire après la première lecture. Ce point limite la portée des temps relevés
et doit être signalé dans le rapport.

## B2 : habilitations

`03_acces.sql` crée cinq vues, le package `PKG_COMMANDE`, deux rôles et deux
comptes de test. `04_tests_acces.sql` rejoue, pour chaque rôle, les opérations
autorisées et refusées en se connectant réellement avec le compte concerné.

| Rôle | Autorisées | Refusées |
|---|---|---|
| `ROLE_OPERATEUR` | 5 | 5 |
| `ROLE_REPORTING` | 3 | 6 |

Les onze refus attendus sont obtenus. Les erreurs relevées sont `ORA-00942`
pour un objet invisible, `ORA-01031` pour un privilège système manquant et
`ORA-41900` pour un privilège objet manquant. Cette dernière est propre aux
versions récentes : là où les versions antérieures renvoyaient `ORA-01031`,
`ORA-41900` nomme le privilège absent.

Le compte de reporting reçoit `ORA-00942` sur `commerce.clients` : il ne peut
pas contourner `V_CLIENTS_ANONYMES`, qui remplace l'adresse électronique par
son empreinte SHA-256. C'est la preuve demandée par la partie 4 du sujet.

Les comptes applicatifs n'ont aucun quota sur `TS_COMMERCE` : même avec le
privilège `CREATE TABLE`, ils ne pourraient créer aucun segment.

Le nombre de commandes est identique avant et après les tests, 200 000. Les
écritures de test sont annulées, et un filet de nettoyage supprime toute
commande postérieure au 31 décembre 2025, date à laquelle le générateur
s'arrête.

## B3 : profil, verrouillage, privilèges publics

`PROFIL_APPLI` refuse un mot de passe trop simple : `ORA-28003`, précédé de
`ORA-20000: password must contain 1 or more digits`.

Cinq tentatives de connexion avec un mot de passe erroné renvoient chacune
`ORA-01017`. La sixième renvoie `ORA-28000` et le compte apparaît
`LOCKED(TIMED)` dans `DBA_USERS`, avec l'horodatage du verrouillage. Le
déverrouillage administratif puis une connexion réussie complètent le test.

Le propriétaire `COMMERCE` est en `NO AUTHENTICATION` : il détient les objets
mais aucune session ne peut s'y connecter.

L'inventaire des privilèges accordés à `PUBLIC` ne retourne aucun objet
applicatif. Il signale huit paquetages Oracle dont les privilèges publics ne
sont pas révoqués ; les révoquer sort du périmètre du projet et casserait des
composants internes. Sept comptes livrés ouverts sont également relevés.

## B4 : injection SQL

Deux procédures de recherche de clients coexistent, l'une concaténant sa
requête, l'autre employant une variable de liaison.

| Valeur recherchée | Version vulnérable | Version corrigée |
|---|---|---|
| `' OR '1'='1` | 20 000 clients | 0 client |
| `Amine Alaoui` | 71 clients | 71 clients |

Le second cas montre que la correction ne change pas le résultat légitime. Il
montre aussi que le nom n'identifie pas un client : soixante et onze personnes
portent ce nom dans le jeu de données, seule l'adresse électronique est unique.

Seule la version corrigée est accordée à `ROLE_OPERATEUR`. L'opérateur reçoit
`PLS-00201` sur la version vulnérable, qu'il ne peut donc pas appeler.

Les deux procédures sont en `AUTHID DEFINER`, comme `PKG_COMMANDE` : elles
s'exécutent avec les droits du propriétaire, ce qui permet d'accorder l'appel
sans accorder l'accès aux tables. C'est précisément ce qui rend l'injection
dangereuse ici, et ce qui justifie la variable de liaison.

## B5 : audit unifié

Trois politiques sont définies et activées :

| Politique | Portée |
|---|---|
| `POL_SUPPRESSION_COMMANDES` | `DELETE` sur `COMMANDES` et `LIGNES_COMMANDE` |
| `POL_MODIFICATION_PRIX` | `UPDATE` sur `PRODUITS` |
| `POL_ECHECS_CONNEXION` | `LOGON`, `WHENEVER NOT SUCCESSFUL` |

La requête d'investigation restitue l'auteur, l'horodatage, le poste et le
texte SQL. Deux observations méritent d'être retenues : les actions de `SYS`
sont auditées, et un `UPDATE` annulé par `ROLLBACK` laisse une trace, l'audit
étant indépendant de la transaction.

Coût mesuré sur l'insertion de 10 000 lignes, une par ordre SQL comme le ferait
une application :

| Audit | Durée | Traces produites |
|---|---|---|
| Sans | 0,35 s | 0 |
| Avec une politique sur l'insertion | 3,56 s | 10 000 |

Le segment d'audit atteint 52 Mo après les deux passages. Auditer les écritures
d'une table à fort trafic multiplie la durée par dix et produit une trace par
ordre :
c'est la raison pour laquelle les trois politiques retenues visent les
suppressions, les modifications de prix et les échecs de connexion, et non les
insertions courantes. La politique de mesure est supprimée et les données de
test retirées à la fin du script.

## B6 : sauvegarde, incident, restauration

Sauvegarde du schéma par Data Pump à T0, cinq commandes d'activité normale,
puis suppression validée du mois le plus chargé.

| Mesure | Valeur |
|---|---|
| T0 | 2026-12-25 23:04:01 |
| T1 | 2026-12-25 23:05:11 |
| Durée de la sauvegarde | 69,56 s |
| RTO mesuré | 68,72 s |
| RPO mesuré | 5 commandes |
| Incident | 15 817 commandes et 48 087 lignes, décembre 2024 |

État avant et après restauration :

| Phase | Commandes | Lignes | Total de contrôle |
|---|---|---|---|
| T0 | 200 000 | 607 582 | 782 529 519 |
| Après restauration | 200 000 | 607 582 | 782 529 519 |

Aucune ligne orpheline, aucune commande sans ligne, aucune contrainte dans un
autre état que `ENABLED VALIDATED`. Les vérifications sont bloquantes : le
script maître s'arrête si l'un de ces contrôles échoue.

Deux points techniques méritent d'être expliqués en soutenance.

L'import charge `COMMANDES` puis `LIGNES_COMMANDE` par deux travaux distincts.
Un travail unique chargeant les deux tables laisse `LIGNES_COMMANDE` vide :
l'import étant limité aux données, Data Pump ignore que les lignes dépendent
des commandes, et toute ligne chargée avant sa commande est rejetée par
`FK_LIGNES_COMMANDE`. Importer la table parente d'abord supprime la question et
permet de conserver la clé étrangère active pendant toute l'opération.

Une requête `SELECT ... AS OF TIMESTAMP` antérieure à T1 renvoie 200 000
commandes après la suppression : les lignes supprimées restent lisibles dans
l'undo. Un `FLASHBACK TABLE` aurait donc ramené le mois supprimé tout en
conservant les cinq commandes postérieures à T0, soit un RPO nul. Cette voie
dépend de la rétention de l'undo et ne remplace pas une sauvegarde, mais elle
répond à la question du sujet sur une récupération plus fine.

## B7 : stockage

Deux relevés, comme le demande le sujet : après le chargement, puis après les
optimisations du rôle A.

| Segment | Après chargement | Après optimisations |
|---|---|---|
| `LIGNES_COMMANDE` | 15 Mo | 15 Mo |
| `COMMANDES` | 7 Mo | 6,56 Mo |
| `CLIENTS` | 2 Mo | 2 Mo |
| `PRODUITS` | 0,25 Mo | 0,25 Mo |
| `CATEGORIES` | 0,06 Mo | 0,06 Mo |
| **Tables** | **24,31 Mo** | **23,88 Mo** |
| `PK_LIGNES_COMMANDE` | 17 Mo | 17 Mo |
| `IX_COMMANDES_CLIENT_DATE` | absent | 6,44 Mo |
| `IX_COMMANDES_CLIENT` | 5 Mo | 3,69 Mo |
| `PK_COMMANDES` | 4 Mo | 3,06 Mo |
| `UQ_CLIENTS_EMAIL` | 2 Mo | 2 Mo |
| `PK_CLIENTS` | 0,44 Mo | 0,44 Mo |
| `PK_PRODUITS` | 0,13 Mo | 0,13 Mo |
| `UQ_CATEGORIES_NOM` | 0,06 Mo | 0,06 Mo |
| `PK_CATEGORIES` | 0,06 Mo | 0,06 Mo |
| **Index** | **28,69 Mo** | **32,88 Mo** |
| **Total** | **53 Mo** | **56,75 Mo** |

Trois observations.

Les index occupent plus d'espace que les tables, dans les deux relevés.
`PK_LIGNES_COMMANDE`, clé composée de deux colonnes sur 607 582 lignes, pèse
17 Mo, soit davantage que les 15 Mo de la table qu'elle indexe : chaque entrée
y répète les deux colonnes de la clé et le `ROWID`, alors que la table ne stocke
chaque ligne qu'une fois.

L'index composite retenu par le rôle A, `IX_COMMANDES_CLIENT_DATE`, coûte
6,44 Mo, soit presque autant que la table `COMMANDES` elle-même. C'est le prix
en espace du gain de performance mesuré en partie 3, auquel s'ajoute le
surcoût à l'écriture relevé par `09_mesures.sql`.

`COMMANDES` et ses index sont plus petits au second relevé qu'au premier :
7 Mo contre 6,56 Mo pour la table, 5 contre 3,69 Mo et 4 contre 3,06 Mo pour
ses deux index. La cause est explicite dans `09_mesures.sql`, qui exécute
`ALTER TABLE commandes SHRINK SPACE CASCADE` après son test d'insertion. Cette
compaction libère l'espace laissé par les 10 000 commandes insérées puis
supprimées, et `CASCADE` l'étend aux index de la table. L'écart ne traduit donc
pas une erreur de mesure mais une réorganisation volontaire des segments.

Le schéma occupe 56,75 Mo sur les 500 Mo alloués à `TS_COMMERCE`, dont la
limite est fixée à 4096 Mo. Le propriétaire `COMMERCE` dispose du quota
nécessaire, les comptes applicatifs n'en ont aucun.
