# Oracle Commerce DBA: performance, security and recovery

Administration et optimisation de la base Oracle d'une plateforme de commandes en ligne : schéma intègre, moindre privilège, récupération après incident, sécurité et optimisation fondée sur des mesures.

Projet de fin de module, cycle ingénieur LSI (FST Tanger). Sujet : [`docs/sujet.pdf`](docs/sujet.pdf).

## État d'avancement

| Domaine | État |
|---|---|
| Environnement, tablespace, schéma propriétaire | Base en place |
| Schéma relationnel et contraintes | En place |
| Jeu de données de développement et test de fumée | En place |
| Génération des données aux volumes cibles | À faire |
| Rôles, vues et comptes de test | À faire |
| Récupération après incident | À faire |
| Comptes, audit, données personnelles, injection SQL | À faire |
| Diagnostic, optimisations et mesures | À faire |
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
| `90_dev_seed.sql` | Petit jeu de données déterministe, pour le développement |
| `99_smoke_test.sql` | Comptages, état des contraintes, commandes sans ligne |

## Résultat attendu

| Table | Lignes (jeu de développement) |
|---|---|
| `CLIENTS` | 200 |
| `CATEGORIES` | 20 |
| `PRODUITS` | 100 |
| `COMMANDES` | 2 000 |
| `LIGNES_COMMANDE` | 6 000 |

Le test de fumée ne doit signaler aucune contrainte désactivée ou non validée, ni aucune commande sans ligne.

La durée du chargement aux volumes cibles sera indiquée après sa mesure.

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
