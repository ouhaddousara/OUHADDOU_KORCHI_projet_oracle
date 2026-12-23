# PFM Oracle : répartition du travail en binôme

Les délais et points d'étape du sujet sont remplacés par des jalons sans dates : on avance selon nos disponibilités.

## 1. Les deux rôles

| | **A : Data & Performance** (proposé : Sara) | **B : DBA Ops & Sécurité** (proposé : Alaa) |
|---|---|---|
| Périmètre | Modélisation, génération des données, optimisation | Environnement, stockage, habilitations, récupération, sécurité |
| Parties du sujet | 1 et 3 | 2 et 4 |
| Barème direct | 9 points (3 + 6) | 9 points (3 + 3 + 3) |

Les 2 points restants (reproductibilité, rapport, soutenance) sont communs.

## 2. Phase 0 : le contrat commun (à deux, avant de se séparer)

C'est ce qui rend le travail indépendant ensuite.

- [ ] Même image Docker Oracle Free, avec une version précise (pas `latest`)
- [ ] Noms : schéma propriétaire, tablespace, comptes de test, rôles, vues
- [ ] `01_schema.sql` écrit ensemble : tables, types, contraintes, noms des contraintes
- [ ] Montant d'une commande : calculé depuis les lignes (recommandé) ou stocké
- [ ] Prix historique : comment empêcher l'opérateur de saisir un `prix_unitaire` arbitraire (procédure ou trigger)
- [ ] Vues de reporting : colonnes dont R1, R2 et R3 ont besoin
- [ ] Clients : présence d'une colonne région (nécessaire seulement pour l'extension VPD)

Après cette phase, tout changement du schéma est annoncé à l'autre avant le commit.

## 3. Tâches de A : Data & Performance

| Ordre | Tâche | Livrable | Terminé quand |
|---|---|---|---|
| A1 | Générateur paramétrable avec graine fixe, mode `small` en premier | `02_chargement.sql` | B peut charger un petit jeu de données |
| A2 | Volumes complets et distributions (80/20, saisonnalité, gros clients, 5 % d'annulées) | `02_chargement.sql` | Les requêtes de contrôle confirment chaque distribution |
| A3 | R1, R2, R3 avec variables de liaison, statistiques, plans de référence | `07_requetes_reference.sql` | E-Rows, A-Rows et Buffers relevés |
| A4 | Au moins un index composite et une réécriture SQL, un seul changement à la fois | `08_optimisations.sql` | Deux `MINUS` croisés renvoient zéro ligne |
| A5 | Médiane d'au moins 5 exécutions, coût de l'index (espace, insertion de 10 000 lignes) | `09_mesures.sql` | Tableau avant/après, avec au moins un essai sans gain ou un compromis |
| A6 | Rapport : modèle, distributions, performances, limites | `rapport/` | Sections relues par B |

## 4. Tâches de B : DBA Ops & Sécurité

| Ordre | Tâche | Livrable | Terminé quand |
|---|---|---|---|
| B1 | Docker, version, CDB/PDB, SGA, tablespace, quota, propriétaire | `00_environnement.sql` | Une base vide est prête pour `01_schema.sql` |
| B2 | `ROLE_OPERATEUR`, `ROLE_REPORTING`, vues, comptes de test | `03_acces.sql`, `04_tests_acces.sql` | Pour chaque rôle, une opération autorisée et une refusée avec l'erreur ORA |
| B3 | Profil, verrouillage (ORA-28000), privilèges `PUBLIC`, données personnelles | `05_securite.sql` | Chaque mesure a son test |
| B4 | Injection SQL : version vulnérable puis corrigée, choix `AUTHID` | `05_securite.sql` | Seule la version corrigée est accordée à l'opérateur |
| B5 | Trois politiques d'audit unifié et mesure de leur volume | `05_securite.sql` | Les traces sont lisibles dans `UNIFIED_AUDIT_TRAIL` |
| B6 | Sauvegarde à T0, incident à T1 avec audit actif, restauration | `06_recuperation.sql` | RTO, RPO, comptages, contraintes et totaux vérifiés |
| B7 | Relevé `USER_SEGMENTS` (après chargement, puis après A4), rapport des parties 2 et 4 | `rapport/` | Sections relues par A |

## 5. Points de synchronisation

| Jalon | Condition | Ce qui se passe |
|---|---|---|
| J1 | Phase 0 finie | Chacune part de son côté |
| J2 | A1 et B1 finis | B travaille sur le jeu `small`, A sur sa base |
| J3 | A2 fini | B rejoue récupération et audit sur le volume complet |
| J4 | A5 et B6 finis | Revue croisée, puis `run_all.sql` sur une base vide |
| J5 | Rapport assemblé | Répétition de la soutenance |

## 6. Pièges à surveiller

- **Audit et mesures :** les politiques d'audit peuvent fausser les temps d'insertion. A mesure sans elles, ou avec le même état d'audit avant et après, et le note.
- **Script maître :** l'incident supprime des données. `run_all.sql` doit enchaîner la restauration et la vérification, et s'arrêter si elle échoue.
- **Relance :** chaque script doit pouvoir être relancé sans erreur bloquante.
- **Secrets :** aucun mot de passe ni fichier `.dmp` dans le dépôt.
- **Soutenance :** chacune doit expliquer tous les choix, et la note peut varier de 2 points. A rejoue les tests de B, B rejoue les mesures de A, puis chacune présente la partie de l'autre.
- **IA :** le sujet demande de déclarer son usage dans le rapport (cette répartition comprise).

## 7. Dépôt GitHub

Nom imposé : `NOM1_NOM2_projet_oracle`

```
├── README.md, run.ps1
├── REPARTITION.md
├── .gitignore
├── docs/
├── sql/        run_all.sql, 00_environnement.sql … 99_smoke_test.sql
├── resultats/  plans, mesures, preuves
└── rapport/
```

Création (une seule fois, par l'une des deux), puis ajout de l'autre dans *Settings > Collaborators* :

```bash
gh repo create NOM1_NOM2_projet_oracle --private --clone
cd NOM1_NOM2_projet_oracle
printf '%s\n' '*.dmp' '*.log' '.env' > .gitignore
# Copier REPARTITION.md dans ce dossier avant la suite
git add .gitignore REPARTITION.md
git commit -m "docs: add team task split"
git branch -M main
git push -u origin main
```

Au quotidien, directement sur `main`, chacune sur ses fichiers :

```bash
git pull --rebase
git add sql/02_chargement.sql
git commit -m "feat(data): add seeded data generator"
git push
```

Si `git pull --rebase` refuse à cause de modifications non commitées, commiter d'abord, puis relancer.
