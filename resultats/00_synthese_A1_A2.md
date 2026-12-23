# Vérification du chargement des données (A1 et A2)

Environnement : conteneur Docker, Oracle AI Database 26ai Free 23.26.3.0.0. Contrôles exécutés avec `sql/02_controle.sql`.

## Durées observées (une exécution chacune, mesurées depuis PowerShell)

| Étape | Commande | Durée |
|---|---|---|
| Reconstruction complète `full` | `.\run.ps1` | 24,1 s |
| Rechargement `full` | `.\run.ps1 -Script 02_chargement.sql` | 24,2 s |
| Chargement `small` | `.\run.ps1 -Script 02_chargement_small.sql` | 3,3 s |
| Retour en `full` | `.\run.ps1 -Script 02_chargement.sql` | 25,0 s |

## Contrôles sur le jeu `full`

| Exigence | Résultat mesuré |
|---|---|
| 20 000 clients | 20 000 |
| 20 à 50 catégories | 30 |
| 5 000 produits | 5 000 |
| 200 000 commandes du 01/01/2024 au 31/12/2025 | 200 000, aucune hors période |
| Au moins 600 000 lignes | 607 582 |
| 20 % des produits font environ 80 % des quantités | 80,05 % |
| Au moins deux pics saisonniers | janvier, juillet, novembre et décembre |
| Quelques clients à plusieurs centaines de commandes | 100 clients, de 359 à 470 |
| Environ 5 % d'annulées | 4,98 % |
| Commandes sans ligne | 0 |
| Contraintes non `ENABLED VALIDATED` | 0 sur 35 |

## Reproductibilité

Les sorties de contrôle de deux chargements `full` avec la même graine sont identiques (147 lignes, 0 différence) : comptages, totaux mensuels et sommes de contrôle des cinq tables. Un troisième chargement, après un passage en `small`, donne la même sortie.

## Limites

- Vérifié sur une seule machine et une seule version d'Oracle. La machine virtuelle et `run.sh` ne sont pas testés.
- Le jeu `small` n'a été chargé qu'une fois pendant cette vérification.

## Fichiers

| Fichier | Contenu |
|---|---|
| `01_reconstruction_full.txt` | Sortie de la reconstruction complète |
| `02_controle_full_chargement1.txt` | Contrôles du premier chargement |
| `03_rechargement_full.txt` | Sortie du second chargement |
| `04_controle_full_chargement2.txt` | Contrôles du second chargement |
| `05_chargement_small.txt`, `06_controle_small.txt` | Chargement et contrôles `small` |
| `07_retour_full.txt` | Retour au jeu `full` |
