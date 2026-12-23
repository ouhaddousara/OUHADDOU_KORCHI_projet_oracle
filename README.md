# Oracle Commerce DBA: performance, security and recovery

Administration et optimisation de la base Oracle d'une plateforme de commandes en ligne : schéma intègre, moindre privilège, récupération après incident, sécurité et optimisation fondée sur des mesures.

Projet de fin de module, cycle ingénieur LSI (FST Tanger). Sujet : [`docs/sujet.pdf`](docs/sujet.pdf).

## État d'avancement

| Domaine | État |
|---|---|
| Environnement, tablespace, schéma propriétaire | Base en place |
| Schéma relationnel et contraintes | En place |
| Génération des données aux volumes cibles et test de fumée | En place |
| Rôles, vues et comptes de test | À faire |
| Récupération après incident | À faire |
| Comptes, audit, données personnelles, injection SQL | À faire |
| Diagnostic, optimisations et mesures | En place sous Docker ; reproduction sur la machine virtuelle à faire |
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
  - Oracle installé dans une machine virtuelle VirtualBox

## Démarrage rapide

> **Attention :** `run_all.sql` supprime puis recrée le schéma `COMMERCE` et toutes ses données.

```bash
git clone https://github.com/ouhaddousara/OUHADDOU_KORCHI_projet_oracle.git
cd OUHADDOU_KORCHI_projet_oracle
```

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
| `07_requetes_reference.sql` | Plans et mesures de référence des requêtes R1 à R3 |
| `08_optimisations.sql` | Essais d’optimisation, retenus ou rejetés |
| `09_mesures.sql` | Mesures avant / après et coût de l’index à l’insertion |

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

Sur la machine de référence (conteneur Docker), la génération `full` dure environ 22 secondes et la reconstruction complète, mesures comprises, environ 200 secondes. Le jeu `small` se charge en 3 secondes environ.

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
| R1, dernières commandes d’un client | Index composite et réécriture | Gros client : 1 035 → 121 lectures logiques, 2,92 → 0,53 ms. Client typique : 29 → 39 lectures |
| R2, chiffre d’affaires par mois et catégorie | Indicateur sur l’ordre de la jointure | 12 mois : 668,55 → 225,83 ms, plus de débordement en espace temporaire |
| R3, produits les plus vendus | Aucun : index testé puis supprimé | Inchangé |

Temps médians de `09_mesures.sql`. L’index ajouté occupe 7 Mo et ralentit les insertions. Détails : [essais](resultats/A4_synthese.md), [mesures finales](resultats/A5_synthese.md).

## Comptes

| Compte | Usage |
|---|---|
| `SYS` (authentification système) | Exécution des scripts, depuis le serveur de base de données |
| `COMMERCE` | Propriétaire des objets, sans connexion |
| `APP_OPERATEUR`, `APP_REPORTING` | Comptes de test, à créer avec les habilitations |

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
