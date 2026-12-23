# Installer Oracle Free avec Docker (Windows)

Objectif : avoir la même base que Sara, **Oracle Free 23.26.3** (nom commercial : Oracle AI Database 26ai).

Toutes les commandes se lancent dans **PowerShell**.

## 1. Prérequis

- Docker Desktop installé, démarré, avec le moteur WSL 2
- Au moins 8 Go de RAM et 20 Go libres sur le disque
- Git

```powershell
wsl -l -v
docker version
git --version
```

Si WSL n'est pas installé : `wsl --install` dans PowerShell en administrateur, puis redémarrer.

## 2. Télécharger l'image

```powershell
docker pull container-registry.oracle.com/database/free:23.26.3.0
```

On fixe la version : `latest` change avec le temps et on n'aurait plus la même base.

Si Docker refuse avec une erreur d'authentification : créer un compte sur https://container-registry.oracle.com, accepter la licence de l'image **Database > free**, puis lancer `docker login container-registry.oracle.com` et recommencer.

## 3. Créer le conteneur (une seule fois)

Choisis ton propre mot de passe : commence par une lettre, mélange majuscules, minuscules et chiffres, sans espaces ni symboles. Ne le mets jamais dans le repo.

```powershell
$OraclePwd = Read-Host "Mot de passe SYS"
New-Item -ItemType Directory -Force "$HOME\oracle-share"
docker run -d --name oracle-free -p 1521:1521 -e ORACLE_PWD=$OraclePwd -v oracle-free-data:/opt/oracle/oradata -v "$HOME\oracle-share:/home/oracle/share" container-registry.oracle.com/database/free:23.26.3.0
```

Le volume `oracle-free-data` conserve la base même si le conteneur est supprimé. Le dossier `oracle-share` de ton PC est visible dans le conteneur sous `/home/oracle/share`, pour échanger des fichiers.

## 4. Attendre que la base soit prête

```powershell
docker logs -f oracle-free
```

Attendre le message `DATABASE IS READY TO USE!`, puis `Ctrl+C` (le conteneur continue de tourner).

## 5. Vérifier

```powershell
docker exec -it oracle-free sqlplus / as sysdba
```

```sql
SELECT banner_full FROM v$version;
SHOW PDBS
EXIT
```

Résultat attendu : version 23.26.3 et la PDB `FREEPDB1` en `READ WRITE`.

On travaille dans `FREEPDB1` :

```powershell
docker exec -it oracle-free sqlplus system@localhost:1521/FREEPDB1
```

Le mot de passe est demandé à l'écran.

## 6. Au quotidien

```powershell
docker start oracle-free
docker stop -t 60 oracle-free
```

Après `docker start`, attendre que la base soit prête avant de se connecter, sinon on obtient `ORA-01034`. Arrêter avec `docker stop` avant de fermer Docker Desktop.
