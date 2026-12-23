# Oracle Commerce DBA: performance, security and recovery

Projet de fin de module (LSI, FST Tanger). Binôme : Sara (Data & Performance), Alaa (DBA Ops & Sécurité).

## Prérequis

- Oracle Free 23.26 (26ai), PDB `FREEPDB1`
  - Sara : conteneur Docker `oracle-free` (voir `docs/INSTALL_ORACLE.md`)
  - Alaa : machine virtuelle VirtualBox
- Git

## Exécution

```powershell
docker start oracle-free          # wait until the database is ready
.\run.ps1                         # rebuild everything
.\run.ps1 -Script 99_smoke_test.sql
```

Dans la machine virtuelle (utilisateur `oracle`), à la racine du dépôt :

```bash
bash run.sh                       # rebuild everything
bash run.sh 99_smoke_test.sql
```

Si PowerShell bloque le script téléchargé : `Unblock-File .\run.ps1`.

**Attention :** `run_all.sql` supprime puis recrée le schéma `COMMERCE`.

## Documents

- `REPARTITION.md` : rôles et tâches
- `docs/CONTRAT.md` : décisions communes
- `docs/sujet.pdf` : sujet (les délais sont ignorés)
