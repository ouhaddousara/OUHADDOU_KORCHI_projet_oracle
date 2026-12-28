# Contrat d'équipe

Décisions communes aux deux membres. Tout changement est annoncé à l'autre membre.

## Noms

| Objet | Nom |
|---|---|
| PDB | `FREEPDB1` |
| Propriétaire (sans authentification) | `COMMERCE` |
| Tablespace | `TS_COMMERCE` |
| Rôles | `ROLE_OPERATEUR`, `ROLE_REPORTING` |
| Comptes de test | `APP_OPERATEUR`, `APP_REPORTING` |
| Profil | `PROFIL_APPLI` |
| Package de commande | `PKG_COMMANDE` |
| Politiques d'audit | `POL_SUPPRESSION_COMMANDES`, `POL_MODIFICATION_PRIX`, `POL_ECHECS_CONNEXION` |
| Contraintes et index | préfixes `PK_`, `FK_`, `UQ_`, `CK_`, `IX_` |

## Environnements

| Membre | Environnement |
|---|---|
| Sara | Conteneur Docker |
| Alaa | Plus d'environnement Oracle |

L'image Oracle Free est utilisée en version figée. Les corrections et les
exécutions finales, y compris celles de la partie B écrite par Alaa, sont faites
sur le poste de Sara. La répartition des fichiers ci-dessous reste celle de la
rédaction.

Aucun chemin de fichier n'est écrit en dur dans les scripts. Les chiffres du rapport proviennent d'une seule machine (celle de Sara), précisée dans le rapport.

## Décisions

| Sujet | Décision | Raison |
|---|---|---|
| Montant d'une commande | Calculé depuis les lignes, jamais stocké | Aucune incohérence possible |
| Prix historique | L'opérateur n'insère pas directement : il passe par un package `PKG_COMMANDE` qui lit le prix dans `PRODUITS` | Aucun prix arbitraire ne peut être saisi |
| E-mail | Stocké en minuscules, unique | Unicité insensible à la casse |
| Quantité | `NUMBER` avec contrôle d'entier | `NUMBER(6)` arrondirait 1,5 sans erreur |
| Suppressions | Pas de `ON DELETE CASCADE` | Chaque suppression est explicite et auditable |
| Index de clés étrangères | Référence : `COMMANDES(id_client)` seulement | Utilisé par R1. `id_commande` est couvert par la PK des lignes. Produits et catégories ne sont pas supprimés |
| Identifiants | Identité `BY DEFAULT ON NULL` | Le générateur fixe les identifiants, puis recale la séquence |
| Reporting | Vues créées dans `03_acces.sql` | Pas d'accès aux tables |

## Vues de reporting

Créées par le rôle B, utilisables par le rôle A.

| Vue | Colonnes |
|---|---|
| `V_COMMANDES` | id_commande, id_client, date_commande, statut |
| `V_LIGNES` | id_commande, id_produit, quantite, prix_unitaire |
| `V_PRODUITS` | id_produit, id_categorie, nom, prix_courant |
| `V_CATEGORIES` | id_categorie, nom |
| `V_CLIENTS_ANONYMES` | id_client, email_hash, region |

## Propriété des fichiers

| Fichiers | Responsable |
|---|---|
| `01_schema.sql`, `_session.sql`, `run_all.sql`, `run.ps1`, `run.sh` | Commun (accord des deux) |
| `02_chargement.sql`, `07` à `09` | Sara |
| `00_environnement.sql`, `03` à `06`, `10_stockage.sql` | Alaa |
| `_mots_de_passe.exemple.sql` | Alaa |
| `90_dev_seed.sql`, `99_smoke_test.sql` | Commun |

`00_environnement.sql` est fourni comme point de départ, sous la responsabilité d'Alaa.
`90_dev_seed.sql` sert uniquement au démarrage : `02_chargement.sql` le remplacera dans `run_all.sql`.

## Mots de passe

Les mots de passe des comptes de test ne sont jamais versionnés. Chaque poste
crée son propre `sql/_mots_de_passe.sql` à partir de
`sql/_mots_de_passe.exemple.sql` ; `.gitignore` l'exclut du dépôt. Les scripts
`03` à `06` l'incluent et y lisent aussi l'identifiant de connexion à la PDB,
ce qui évite d'écrire un nom d'hôte en dur.
