# Synthèse B : environnement, habilitations, sécurité, récupération, stockage

Scripts : `sql/00_environnement.sql`, `03_acces.sql`, `04_tests_acces.sql`,
`05_securite.sql`, `06_recuperation.sql`, `10_stockage.sql`.

Les relevés ci-dessous proviennent d'une reconstruction complète de
`sql/run_all.sql` avec `.\run.ps1`, le 28 décembre 2026 à 17:43, sur le poste du
rôle A. Sa sortie intégrale est conservée dans `B_run_all.txt`. Durée : 222,5 s.
Les valeurs de passages antérieurs figurent à la fin, à titre historique.

## Conditions

| Élément | Valeur |
|---|---|
| Base | Oracle AI Database 26ai Free 23.26.3.0.0, conteneur Docker |
| Architecture | CDB avec PDB applicative `FREEPDB1` |
| Journalisation | ARCHIVELOG |
| Instance | `cpu_count` 2, `pga_aggregate_target` 512 Mo, cache de blocs par défaut 608 Mo au début du passage |
| Données | jeu `full`, 200 000 commandes et 607 582 lignes |
| Machine | poste du rôle A, Intel Core i5-10310U, 31,8 Go, Windows 11 |

## B1 : environnement

Le script relève la version, le conteneur courant, la plateforme, le mode de
journalisation, la mémoire et l'occupation des tablespaces avant de recréer le
tablespace `TS_COMMERCE` et le propriétaire `COMMERCE`.

Le cache de blocs, 608 Mo, dépasse la taille totale des données, 56,81 Mo. Les
lectures physiques restent donc invisibles dans les mesures : tout tient en
mémoire après la première lecture. Ce point limite la portée des temps relevés
et doit être signalé dans le rapport.

## B2 : habilitations

`03_acces.sql` crée cinq vues, les packages `PKG_COMMANDE` et `PKG_PSEUDONYME`,
deux rôles et deux comptes de test. `04_tests_acces.sql` rejoue, pour chaque
rôle, les opérations autorisées et refusées en se connectant avec le compte
concerné.

| Rôle | Autorisées | Refus de privilège | Refus par les règles de commande |
|---|---|---|---|
| `ROLE_OPERATEUR` | 5 | 5 | 3 |
| `ROLE_REPORTING` | 3 | 7, plus un contrôle de non-visibilité | sans objet |

Chaque refus est vérifié : le script n'accepte que le code d'erreur attendu et
s'arrête si l'opération réussit. Les codes obtenus sont `ORA-00942` (objet
invisible), `ORA-00904` (colonne absente de la vue), `ORA-01031` (privilège
système manquant), `ORA-41900` (privilège objet manquant) et `ORA-06550` avec
`PLS-00201` (programme non accordé).

`PKG_COMMANDE` impose les transitions `EN_ATTENTE` → `PAYEE` → `EXPEDIEE` →
`LIVREE`, et `ANNULEE` depuis `EN_ATTENTE` ou `PAYEE`. `LIVREE` et `ANNULEE` sont
définitifs. Une commande sans ligne ne peut qu'être annulée. Les tests obtiennent
`ORA-20006` sur les transitions interdites et `ORA-20007` sur le paiement d'une
commande vide.

Les comptes applicatifs n'ont aucun quota : ils ne peuvent créer aucun segment.
Le nombre de commandes est identique avant et après les tests, 200 000.

## B3 : profil, verrouillage, privilèges publics

`PROFIL_APPLI` refuse un mot de passe trop simple : `ORA-28003`, avec
`ORA-20000: password must contain 1 or more digits`.

Cinq tentatives avec un mot de passe erroné renvoient `ORA-01017`. La sixième,
avec le bon mot de passe, renvoie `ORA-28000` et le compte apparaît verrouillé
dans `DBA_USERS`. Le script vérifie cet état, puis déverrouille le compte.

Le propriétaire `COMMERCE` est en `NO AUTHENTICATION` : il détient les objets
mais aucune session ne peut s'y connecter.

Aucun objet applicatif n'est accordé à `PUBLIC`. Huit paquetages Oracle restent
exécutables par `PUBLIC` ; leur révocation sort du périmètre du projet. Sept
comptes sont ouverts dans la PDB : les deux comptes de test, `COMMERCE` (sans
authentification), `PDBADMIN`, `SYS`, `SYSRAC` et `SYSTEM`.

Aucune erreur sur `CREATE USER` ou `ALTER USER` n'affiche de mot de passe : ces
ordres passent par des blocs qui ne conservent que le code d'erreur. Le test de
verrouillage passe toutefois le mot de passe en argument de `sqlplus`, visible
dans la liste des processus du serveur ; cela reste limité à un compte de test.

## Données personnelles

| Colonne de `CLIENTS` | Classement |
|---|---|
| `NOM`, `EMAIL`, `TELEPHONE`, `ADRESSE` | identifiante |
| `ID_CLIENT` | identifiant technique (pseudonyme) |
| `REGION`, `DATE_INSCRIPTION` | non sensible |

`REGION` et `DATE_INSCRIPTION` ne sont pas sensibles isolément ; combinées, elles
restent des quasi-identifiants.

Le rôle reporting ne lit que des vues sans colonne identifiante et reçoit
`ORA-00942` sur `CLIENTS`. L'adresse électronique est remplacée par une empreinte
SHA-256 salée : un hachage sans sel se retrouve en hachant des adresses
candidates. Le sel est aléatoire, écrit dans le corps d'un package que le rôle
reporting ne peut pas lire. Relevé : 20 000 empreintes distinctes, aucune égale
au hachage sans sel. Il s'agit d'une pseudonymisation et non d'une
anonymisation ; les empreintes changent à chaque exécution de `03_acces.sql`.

Transparent Data Encryption et Data Redaction sont permis sur Oracle AI Database
Free (option Advanced Security sur Enterprise Edition). Ils ne sont pas activés.
TDE chiffrerait les fichiers de données et les sauvegardes, au prix d'un keystore
à configurer et à protéger, sans modifier les droits entre comptes. Data
Redaction masquerait des valeurs à la lecture pour des utilisateurs qui lisent la
table, ce qu'aucun rôle du projet ne fait. Le fichier d'export de la sauvegarde
n'est pas chiffré.

## B4 : injection SQL

| Valeur recherchée | Version vulnérable | Version corrigée |
|---|---|---|
| `x' OR '1'='1` | 20 000 clients | 0 client |
| `Amine Alaoui` | 71 clients | 71 clients |

Les deux versions affichent le nombre de clients trouvés et les cinq premiers. Le
second cas montre que la correction ne change pas le résultat légitime.

Seule la version corrigée est accordée à `ROLE_OPERATEUR`, qui reçoit
`PLS-00201` sur la version vulnérable. Les deux procédures sont en
`AUTHID DEFINER` : l'appel s'accorde sans accès aux tables. C'est ce qui rend
l'injection dangereuse et justifie la variable de liaison.

## B5 : audit unifié

| Politique | Portée |
|---|---|
| `POL_SUPPRESSION_COMMANDES` | `DELETE` sur `COMMANDES` et `LIGNES_COMMANDE` |
| `POL_MODIFICATION_PRIX` | `UPDATE` sur `PRODUITS` |
| `POL_ECHECS_CONNEXION` | `LOGON`, `WHENEVER NOT SUCCESSFUL` |

La requête d'investigation donne l'auteur (`SYS`), l'heure, le poste et le texte
SQL des suppressions. Un `UPDATE` annulé par `ROLLBACK` laisse aussi une trace.
La liste ne porte que sur les traces de l'exécution en cours.

Coût sur l'insertion de 10 000 lignes, une par ordre SQL :

| Audit | Durée | Traces |
|---|---|---|
| Sans | 0,23 s | 0 |
| Avec une politique sur l'insertion | 2,82 s | 10 000 |

La durée est multipliée par plus de dix et chaque ordre produit une trace : les
insertions courantes ne sont donc pas auditées. Le segment d'audit atteint
93,88 Mo après ce passage ; il cumule les traces de toutes les exécutions
précédentes de l'instance.

## B6 : sauvegarde, incident, restauration

Sauvegarde du schéma par Data Pump à T0, cinq commandes d'activité normale, puis
suppression validée du mois le plus chargé.

| Mesure | Valeur |
|---|---|
| T0 | 17:45:02 |
| T1 | 17:45:58 |
| Durée de la sauvegarde | 56,02 s |
| RTO | 36,64 s |
| RPO | 5 commandes |
| Incident (décembre 2024) | 15 817 commandes, 48 087 lignes |

| Table | T0 | Après incident | Après restauration |
|---|---|---|---|
| `CLIENTS` | 20 000 | 20 000 | 20 000 |
| `CATEGORIES` | 30 | 30 | 30 |
| `PRODUITS` | 5 000 | 5 000 | 5 000 |
| `COMMANDES` | 200 000 | 184 188 | 200 000 |
| `LIGNES_COMMANDE` | 607 582 | 559 500 | 607 582 |

Total de contrôle à T0 et après restauration : 782 529 519. Les commandes et
montants de chaque mois sont comparés à T0, sans écart. Aucune ligne orpheline,
aucune commande sans ligne, aucune contrainte hors `ENABLED VALIDATED`. Un écart
arrête le script maître.

L'import charge `COMMANDES` puis `LIGNES_COMMANDE` par deux travaux distincts :
limité aux données, un travail unique ne tient pas compte de la dépendance, et
les lignes chargées avant leur commande sont rejetées par
`FK_LIGNES_COMMANDE`. Les statistiques sont ensuite recalculées sans histogramme,
comme pour les mesures de performance.

### Récupération plus fine

| Requête sur `COMMANDES` après la suppression | Résultat |
|---|---|
| `AS OF SCN`, SCN relevé à T1 | 200 005 |
| `AS OF TIMESTAMP`, heure T1 | 200 005 |

`AS OF TIMESTAMP` convertit l'heure en SCN avec une précision d'environ trois
secondes. Les cinq commandes étant validées juste avant T1, le SCN déduit peut
les précéder : le résultat vaut 200 000 ou 200 005 selon l'instant.

Un `FLASHBACK TABLE ... TO SCN` aurait pu ramener le mois supprimé en conservant
les cinq commandes. Il n'a pas été exécuté, et ce RPO nul n'est pas garanti :
`UNDO_RETENTION` vaut 900 s, le tablespace d'undo est `NOGUARANTEE`, et l'undo
disparaît avec le stockage. Le Flashback ne remplace pas la sauvegarde.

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
| `IX_COMMANDES_CLIENT` | 5 Mo | 3,75 Mo |
| `PK_COMMANDES` | 4 Mo | 3,06 Mo |
| `UQ_CLIENTS_EMAIL` | 2 Mo | 2 Mo |
| `PK_CLIENTS` | 0,44 Mo | 0,44 Mo |
| `PK_PRODUITS` | 0,13 Mo | 0,13 Mo |
| `UQ_CATEGORIES_NOM` | 0,06 Mo | 0,06 Mo |
| `PK_CATEGORIES` | 0,06 Mo | 0,06 Mo |
| **Index** | **28,69 Mo** | **32,94 Mo** |
| **Total** | **53 Mo** | **56,81 Mo** |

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
7 Mo contre 6,56 Mo pour la table, 5 contre 3,75 Mo et 4 contre 3,06 Mo pour
ses deux index. La cause est explicite dans `09_mesures.sql`, qui exécute
`ALTER TABLE commandes SHRINK SPACE CASCADE` après son test d'insertion. Cette
compaction libère l'espace laissé par les 10 000 commandes insérées puis
supprimées, et `CASCADE` l'étend aux index de la table. L'écart ne traduit donc
pas une erreur de mesure mais une réorganisation volontaire des segments.

Le schéma occupe 56,81 Mo sur les 500 Mo alloués à `TS_COMMERCE`, dont la
limite est fixée à 4096 Mo. Le propriétaire `COMMERCE` dispose du quota
nécessaire, les comptes applicatifs n'en ont aucun.

## Valeurs historiques

Passages antérieurs, conservés pour mémoire et à ne pas reprendre dans le rapport.

| Mesure | 27 décembre, deux passages | 28 décembre, 17:21 et 17:25 |
|---|---|---|
| Sauvegarde (s) | 77,25 et 73,39 | 53,30 et 52,93 |
| RTO (s) | 66,20 et 48,84 | 54,07 et 47,10 |
| RPO (commandes) | 5 et 5 | 5 et 5 |
| Audit sans / avec (s) | 0,28 / 3,70 et 0,26 / 4,76 | 0,22 / 2,71 et 0,23 / 2,56 |
| `AS OF TIMESTAMP` à T1 | 200 000 | 200 000 |
