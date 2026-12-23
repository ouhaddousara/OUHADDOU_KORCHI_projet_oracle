# Répartition du travail

Les délais et points d'étape du sujet sont remplacés par des jalons sans dates.

## 1. Les deux rôles

| | **A : Data & Performance** (Sara) | **B : DBA Ops & Sécurité** (Alaa) |
|---|---|---|
| Périmètre | Modélisation, génération des données, optimisation | Environnement, stockage, habilitations, récupération, sécurité |
| Parties du sujet | 1 et 3 | 2 et 4 |
| Barème direct | 9 points (3 + 6) | 9 points (3 + 3 + 3) |

Les 2 points restants (reproductibilité, rapport, soutenance) sont communs.

## 2. Phase 0 : contrat commun

Ces décisions, prises à deux, permettent ensuite de travailler de façon indépendante. Elles sont consignées dans [`docs/CONTRAT.md`](docs/CONTRAT.md).

- [ ] Même version précise d'Oracle Free (pas `latest`)
- [ ] Noms : schéma propriétaire, tablespace, comptes de test, rôles, vues
- [ ] `01_schema.sql` : tables, types, contraintes et noms des contraintes
- [ ] Montant d'une commande : calculé depuis les lignes ou stocké
- [ ] Prix historique : empêcher la saisie d'un `prix_unitaire` arbitraire par l'opérateur
- [ ] Vues de reporting : colonnes nécessaires à R1, R2 et R3
- [ ] Clients : colonne région (nécessaire seulement pour l'extension VPD)

Après cette phase, tout changement du schéma est annoncé à l'autre membre avant le commit.

## 3. Tâches A : Data & Performance

| Ordre | Tâche | Livrable | Critère de fin |
|---|---|---|---|
| A1 | Générateur paramétrable à graine fixe, mode `small` en premier | `02_chargement.sql` | Un petit jeu de données peut être chargé |
| A2 | Volumes complets et distributions (80/20, saisonnalité, gros clients, 5 % d'annulées) | `02_chargement.sql` | Les requêtes de contrôle confirment chaque distribution |
| A3 | R1, R2, R3 avec variables de liaison, statistiques, plans de référence | `07_requetes_reference.sql` | E-Rows, A-Rows et Buffers relevés |
| A4 | Au moins un index composite et une réécriture SQL, un seul changement à la fois | `08_optimisations.sql` | Deux `MINUS` croisés renvoient zéro ligne |
| A5 | Médiane d'au moins 5 exécutions, coût de l'index (espace, insertion de 10 000 lignes) | `09_mesures.sql` | Tableau avant/après, avec au moins un essai sans gain ou un compromis |
| A6 | Rapport : modèle, distributions, performances, limites | `rapport/` | Sections relues par B |

## 4. Tâches B : DBA Ops & Sécurité

| Ordre | Tâche | Livrable | Critère de fin |
|---|---|---|---|
| B1 | Environnement, version, CDB/PDB, SGA, tablespace, quota, propriétaire | `00_environnement.sql` | Une base vide est prête pour `01_schema.sql` |
| B2 | `ROLE_OPERATEUR`, `ROLE_REPORTING`, vues, comptes de test | `03_acces.sql`, `04_tests_acces.sql` | Pour chaque rôle, une opération autorisée et une refusée avec l'erreur ORA |
| B3 | Profil, verrouillage (ORA-28000), privilèges `PUBLIC`, données personnelles | `05_securite.sql` | Chaque mesure a son test |
| B4 | Injection SQL : version vulnérable puis corrigée, choix `AUTHID` | `05_securite.sql` | Seule la version corrigée est accordée à l'opérateur |
| B5 | Trois politiques d'audit unifié et mesure de leur volume | `05_securite.sql` | Les traces sont lisibles dans `UNIFIED_AUDIT_TRAIL` |
| B6 | Sauvegarde à T0, incident à T1 avec audit actif, restauration | `06_recuperation.sql` | RTO, RPO, comptages, contraintes et totaux vérifiés |
| B7 | Relevé `USER_SEGMENTS` (après chargement, puis après A4), rapport des parties 2 et 4 | `rapport/` | Sections relues par A |

## 5. Points de synchronisation

| Jalon | Condition | Suite |
|---|---|---|
| J1 | Phase 0 terminée | Travail en parallèle |
| J2 | A1 et B1 terminés | B travaille sur le jeu `small`, A sur sa base |
| J3 | A2 terminé | B rejoue la récupération et l'audit sur le volume complet |
| J4 | A5 et B6 terminés | Revue croisée, puis `run_all.sql` sur une base vide |
| J5 | Rapport assemblé | Répétition de la soutenance |

## 6. Points de vigilance

- **Audit et mesures :** les politiques d'audit peuvent fausser les temps d'insertion. Les mesures se font sans elles, ou avec le même état d'audit avant et après, et cet état est noté.
- **Script maître :** l'incident supprime des données. `run_all.sql` doit enchaîner la restauration et la vérification, et s'arrêter si elle échoue.
- **Relance :** chaque script doit pouvoir être relancé sans erreur bloquante.
- **Secrets :** aucun mot de passe ni fichier `.dmp` dans le dépôt.
- **Soutenance :** chaque membre doit pouvoir expliquer tous les choix. A rejoue les tests de B, B rejoue les mesures de A, puis chacun des deux membres présente la partie de l'autre.
- **IA :** le sujet demande de déclarer dans le rapport l'usage d'outils d'IA générative.

## 7. Organisation du dépôt

```
├── README.md
├── REPARTITION.md
├── run.ps1, run.sh
├── docs/
├── sql/        run_all.sql, 00_environnement.sql … 99_smoke_test.sql
├── resultats/  plans, mesures, preuves (à venir)
└── rapport/    (à venir)
```

Travail directement sur `main`, chaque membre sur ses fichiers :

```bash
git pull --rebase
git add sql/02_chargement.sql
git commit -m "feat(data): add seeded data generator"
git push
```

Si `git pull --rebase` refuse à cause de modifications non commitées, commiter d'abord, puis relancer.
