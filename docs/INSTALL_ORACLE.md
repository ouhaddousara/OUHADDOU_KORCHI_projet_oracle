# Installation d'Oracle Free avec Docker (Windows)

Ce guide installe l'environnement de référence : **Oracle Free 23.26.3** (nom commercial : Oracle AI Database 26ai).

Toutes les commandes s'exécutent dans **PowerShell**.

## 1. Prérequis

- Docker Desktop installé et démarré, avec le moteur WSL 2
- Au moins 8 Go de RAM et 20 Go libres sur le disque
- Git

```powershell
wsl -l -v
docker version
git --version
```

Si WSL n'est pas installé : exécuter `wsl --install` dans PowerShell en administrateur, puis redémarrer.

## 2. Télécharger l'image

```powershell
docker pull container-registry.oracle.com/database/free:23.26.3.0
```

La version est fixée, car `latest` évolue et ne garantit pas la même base d'une machine à l'autre.

En cas d'erreur d'authentification : créer un compte sur https://container-registry.oracle.com, accepter la licence de l'image **Database > free**, exécuter `docker login container-registry.oracle.com`, puis relancer le téléchargement.

## 3. Créer le conteneur (une seule fois)

Le mot de passe SYS commence par une lettre et mélange majuscules, minuscules et chiffres, sans espaces ni symboles. Il ne doit jamais figurer dans le dépôt.

```powershell
$OraclePwd = Read-Host "Mot de passe SYS"
New-Item -ItemType Directory -Force "$HOME\oracle-share"
docker run -d --name oracle-free -p 1521:1521 -e ORACLE_PWD=$OraclePwd -v oracle-free-data:/opt/oracle/oradata -v "$HOME\oracle-share:/home/oracle/share" container-registry.oracle.com/database/free:23.26.3.0
```

Le volume `oracle-free-data` conserve la base même si le conteneur est supprimé. Le dossier `oracle-share` de la machine hôte est visible dans le conteneur sous `/home/oracle/share`, pour échanger des fichiers.

## 4. Attendre que la base soit prête

```powershell
docker logs -f oracle-free
```

Attendre le message `DATABASE IS READY TO USE!`, puis interrompre l'affichage avec `Ctrl+C` (le conteneur continue de tourner).

## 5. Vérifier

```powershell
docker exec -it oracle-free sqlplus / as sysdba
```

```sql
SELECT banner_full FROM v$version;
SHOW PDBS
EXIT
```

Résultat attendu : version 23.26.3 et PDB `FREEPDB1` en `READ WRITE`.

Le projet utilise la PDB `FREEPDB1` :

```powershell
docker exec -it oracle-free sqlplus system@localhost:1521/FREEPDB1
```

Le mot de passe est demandé à l'écran.

## 6. Usage courant

```powershell
docker start oracle-free
docker stop -t 60 oracle-free
```

Après `docker start`, attendre que la base soit prête avant de se connecter, sinon l'erreur `ORA-01034` apparaît. Arrêter le conteneur avec `docker stop` avant de fermer Docker Desktop.
