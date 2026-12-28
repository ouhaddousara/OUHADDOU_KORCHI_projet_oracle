# Oracle Commerce DBA: performance, security and recovery

Administration et optimisation de la base Oracle d'une plateforme de commandes en ligne : schéma intègre, moindre privilège, récupération après incident, sécurité et optimisation fondée sur des mesures.

Projet de fin de module, cycle ingénieur LSI (FST Tanger). Sujet : [`docs/sujet.pdf`](docs/sujet.pdf).

## État d'avancement

| Domaine | État |
|---|---|
| Environnement, tablespace, schéma propriétaire | Base en place |
| Schéma relationnel et contraintes | En place |
| Génération des données aux volumes cibles et test de fumée | En place |
| Rôles, vues et comptes de test | En place |
| Récupération après incident | En place |
| Comptes, audit, données personnelles, injection SQL | En place |
| Diagnostic, optimisations et mesures | En place sous Docker ; `run.sh` (machine virtuelle) non testé |
| Rapport technique | À faire |

## Modèle de données

```mermaid
erDiagram
    CLIENTS ||--o{ COMMANDES : passe
    COMMANDES ||--o{ LIGNES_COMMANDE : contient
    PRODUITS ||--o{ LIGNES_COMMANDE : "est commandé"
    CATEGORIES ||--o{ PRODUITS : classe
```

Choix de conception (détaillés dans [`docs/CONTRAT.md`](docs/CONTRAT.md)) :

- Le montant d'une commande est calculé depuis ses lignes, jamais stocké.
- Chaque ligne conserve le prix unitaire appliqué, distinct du prix courant du produit.
- Le schéma `COMMERCE` est créé sans authentification : aucune connexion directe possible.
- Aucune suppression en cascade : chaque suppression est explicite.

## Prérequis

- Oracle Database Free 23.26 (26ai), PDB `FREEPDB1`
- Git
- L'un des deux environnements :
  - Docker sous Windows, conteneur `oracle-free` ([guide d'installation](docs/INSTALL_ORACLE.md))
  - Oracle installé dans une machine virtuelle

## Démarrage rapide

> **Attention :** `run_all.sql` supprime puis recrée le schéma `COMMERCE` et toutes ses données.

```bash
git clone https://github.com/ouhaddousara/OUHADDOU_KORCHI_projet_oracle.git
cd OUHADDOU_KORCHI_projet_oracle
```

Les scripts `03` à `06` lisent les mots de passe des comptes de test dans
`sql/_mots_de_passe.sql`. S'il n'existe pas, `run.ps1` et `run.sh` le créent à
partir de `sql/_mots_de_passe.exemple.sql`, avec des mots de passe aléatoires
conformes à `PROFIL_APPLI`. Ils ne sont jamais affichés et le fichier est exclu
de Git. Pour choisir ses propres valeurs (au moins huit caractères avec lettres,
chiffres et un caractère spécial), créer le fichier à la main avant le premier lancement.

**Docker (PowerShell)**

```powershell
docker start oracle-free          # wait until the database is ready
.\run.ps1                         # rebuild everything
.\run.ps1 -Script 99_smoke_test.sql
```

Si PowerShell bloque le script téléchargé : `Unblock-File .\run.ps1`.

**Machine virtuelle (utilisateur `oracle`)**

```bash
bash run.sh                       # rebuild everything
bash run.sh 99_smoke_test.sql
```

## Ordre d'exécution

`sql/run_all.sql` enchaîne les scripts suivants et s'arrête à la première erreur.

| Script | Rôle |
|---|---|
| `00_environnement.sql` | Tablespace `TS_COMMERCE` et schéma `COMMERCE` |
| `01_schema.sql` | Tables, contraintes et index de référence |
| `02_chargement.sql` | Génération des données (graine fixe) et contrôle des distributions |
| `99_smoke_test.sql` | Comptages, état des contraintes, commandes sans ligne |
| `10_stockage.sql` | Espace occupé par chaque table et chaque index |
| `_controle_audit.sql` | Arrêt si un audit sur les objets `COMMERCE` fausserait les mesures |
| `07_requetes_reference.sql` | Plans et mesures de référence des requêtes R1 à R3 |
| `08_optimisations.sql` | Essais d’optimisation, retenus ou rejetés |
| `09_mesures.sql` | Mesures avant / après et coût de l’index à l’insertion |
| `10_stockage.sql` | Second relevé, après les optimisations |
| `03_acces.sql` | Rôles, vues de reporting, `PKG_COMMANDE` et comptes de test |
| `04_tests_acces.sql` | Opérations autorisées et refusées, pour chaque rôle |
| `05_securite.sql` | Profil, verrouillage, privilèges `PUBLIC`, audit unifié, injection SQL |
| `06_recuperation.sql` | Sauvegarde à T0, incident à T1, restauration et vérifications |

Le relevé de stockage est exécuté deux fois, après le chargement puis après les
optimisations, afin de mesurer l'espace que coûtent les index ajoutés.

`06_recuperation.sql` supprime volontairement un mois de commandes, puis le
restaure. Ses contrôles sont bloquants : le script maître s'arrête si la
restauration n'est pas conforme, plutôt que de poursuivre sur des données
abîmées. La sauvegarde et la restauration ajoutent environ deux minutes à la
reconstruction complète.

## Données

| Table | `full` (par défaut) | `small` |
|---|---|---|
| `CLIENTS` | 20 000 | 1 000 |
| `CATEGORIES` | 30 | 30 |
| `PRODUITS` | 5 000 | 500 |
| `COMMANDES` (2024 et 2025) | 200 000 | 10 000 |
| `LIGNES_COMMANDE` | 607 582 | 30 499 |

Le mode `small` sert au développement, jamais aux mesures de performance. Il se charge après une première construction :

```powershell
.\run.ps1 -Script 02_chargement_small.sql
```

```bash
bash run.sh 02_chargement_small.sql
```

`.\run.ps1 -Script 02_chargement.sql` (ou `bash run.sh 02_chargement.sql`) recharge le volume `full`.

Distributions du jeu `full`, telles que mesurées par les requêtes de contrôle du script :

| Aspect | Mesure |
|---|---|
| Popularité | 20 % des produits représentent 80 % des quantités vendues |
| Saisonnalité | 506 commandes par jour en fin d'année, 405 et 363 pendant les soldes, 204 hors période |
| Gros clients | 100 clients ont entre 359 et 470 commandes chacun |
| Clients occasionnels | 11 169 clients ont 5 commandes ou moins, dont 5 588 aucune |
| Statuts | 4,98 % de commandes annulées |

Sur la machine de référence (conteneur Docker), la génération `full` dure environ 18 secondes et la reconstruction complète, mesures comprises, environ 4 minutes (222,5 secondes au dernier passage). Le jeu `small` se charge en 3 secondes environ.

Les volumes, les distributions, l'intégrité et les sommes de contrôle se vérifient à tout moment, sans rien modifier :

```powershell
.\run.ps1 -Script 02_controle.sql
```

```bash
bash run.sh 02_controle.sql
```

Les sorties d'exécution sont conservées dans [`resultats/`](resultats/00_synthese_A1_A2.md).

Le test de fumée ne doit signaler aucune contrainte désactivée ou non validée, ni aucune commande sans ligne.

## Optimisations

| Requête | Changement retenu | Effet mesuré |
|---|---|---|
| R1, dernières commandes d’un client | Index composite et réécriture | Gros client : 1 035 → 121 lectures logiques, 1,87 → 0,35 ms. Client typique : 29 → 39 lectures |
| R2, chiffre d’affaires par mois et catégorie | Indicateur sur l’ordre de la jointure | 12 mois : 251,22 → 144,12 ms ; table de hachage de 6 Mo au lieu de 53 Mo |
| R3, produits les plus vendus | Aucun : index testé puis supprimé | Inchangé |

Temps médians de `09_mesures.sql`. L’index ajouté occupe 7 Mo et ralentit les insertions. Détails : [essais](resultats/A4_synthese.md), [mesures finales](resultats/A5_synthese.md), [journal complet](resultats/B_run_all.txt), source des chiffres de cette page.

## Habilitations

| Rôle | Peut | Ne peut pas |
|---|---|---|
| `ROLE_OPERATEUR` | Lire clients, catalogue et commandes ; créer une commande et ses lignes et changer son statut, par `PKG_COMMANDE` | Modifier un prix, supprimer une commande, écrire sans le package, créer un objet |
| `ROLE_REPORTING` | Lire les cinq vues nécessaires à R1, R2 et R3 | Écrire, lire une table, lire une colonne identifiante |

L'opérateur n'écrit jamais directement : `PKG_COMMANDE` lit le prix unitaire
dans `PRODUITS`, de sorte qu'aucun prix arbitraire ne peut être saisi. Le
reporting ne voit `CLIENTS` qu'à travers `V_CLIENTS_ANONYMES`, où l'adresse
électronique est remplacée par une empreinte SHA-256 salée. Le sel, aléatoire,
est écrit dans le corps d'un package que le reporting ne peut pas lire : il
s'agit d'une pseudonymisation, et les empreintes changent à chaque exécution de
`03_acces.sql`.

## Stockage

Relevés de `10_stockage.sql`, jeu `full`.

| | Après chargement | Après optimisations |
|---|---|---|
| Tables | 24,31 Mo | 23,88 Mo |
| Index | 28,69 Mo | 32,94 Mo |
| **Total** | **53 Mo** | **56,81 Mo** |

Les index occupent plus d'espace que les tables. `PK_LIGNES_COMMANDE`, clé
composée de deux colonnes sur 607 582 lignes, pèse 17 Mo à elle seule, soit
davantage que les 15 Mo de la table qu'elle indexe. L'index composite retenu en
partie 3 coûte 6,44 Mo.

Le schéma occupe 56,81 Mo sur les 500 Mo alloués au tablespace. Détails :
[synthèse B](resultats/B_synthese.md).

## Sécurité

`PROFIL_APPLI` verrouille un compte après cinq échecs de connexion et refuse
les mots de passe trop simples. Trois politiques d'audit unifié suivent les
suppressions de commandes, les modifications de prix et les échecs de
connexion ; elles permettent de retrouver l'auteur, l'heure, le poste et la
requête d'une suppression.

Auditer les écritures d'une table à fort trafic a été mesuré, puis écarté :
l'insertion de 10 000 lignes passe de 0,23 à 2,82 secondes et produit 10 000
traces, soit une par ordre SQL.

Une procédure `RECHERCHER_CLIENTS` existe en deux versions. Celle qui
concatène sa requête renvoie les 20 000 clients pour une valeur bien choisie ;
celle qui emploie une variable de liaison en renvoie zéro. Seule la seconde
est accordée à l'opérateur.

## Récupération après incident

Scénario imposé par le sujet, rejoué par `06_recuperation.sql` : sauvegarde du
schéma par Data Pump, activité normale, puis suppression validée du mois le
plus chargé.

| Mesure | Valeur |
|---|---|
| Sauvegarde | 56,02 s |
| Restauration (RTO) | 36,64 s |
| Données perdues (RPO) | 5 commandes, écrites entre T0 et T1 |
| Incident | 15 817 commandes et 48 087 lignes, décembre 2024 |

Après restauration, les comptages de toutes les tables, les totaux par mois,
l'absence de lignes orphelines et l'état des contraintes sont identiques à T0.
Une requête `AS OF SCN` montre que les lignes supprimées restaient accessibles
dans l'undo : un `FLASHBACK TABLE` aurait pu éviter la perte, sans garantie, car
il dépend de la rétention de l'undo et ne remplace pas une sauvegarde.

## Comptes

| Compte | Usage |
|---|---|
| `SYS` (authentification système) | Exécution des scripts, depuis le serveur de base de données |
| `COMMERCE` | Propriétaire des objets, sans connexion |
| `APP_OPERATEUR`, `APP_REPORTING` | Comptes de test, créés par `03_acces.sql` |

Aucun mot de passe n'est stocké dans le dépôt.

## Organisation du dépôt

```
├── docs/            sujet, contrat d'équipe, guide d'installation
├── resultats/       sorties d'exécution et synthèses
├── sql/             scripts numérotés et script maître
├── run.ps1          exécution dans le conteneur Docker
├── run.sh           exécution dans la machine virtuelle
└── REPARTITION.md   rôles, tâches et jalons
```

## Équipe

| Membre | Responsabilité |
|---|---|
| Sara | Modélisation, données et performance |
| Alaa | Administration, récupération et sécurité |

## Contribution

Travail sur `main`, `git pull --rebase` avant chaque push, messages au format [Conventional Commits](https://www.conventionalcommits.org/). Les mots de passe et les fichiers d'export (`.dmp`) ne sont jamais versionnés.
