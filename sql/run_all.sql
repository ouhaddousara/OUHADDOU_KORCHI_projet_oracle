-- Master script: append each new numbered script here, in execution order.
--
-- Scripts 03 to 06 read the test account passwords from sql/_mots_de_passe.sql.
-- run.ps1 and run.sh generate it when missing; it is never versioned.
--
-- The performance measurements (07 to 09) run before the access, security and
-- recovery scripts: no audit policy on COMMERCE objects then writes during
-- them, and the tables have not been emptied and reloaded by the restore.
-- _controle_audit.sql stops the run if that is not the case.
--
-- 06_recuperation.sql deletes a month of orders on purpose, then restores it
-- and verifies the result. Its checks are blocking: the master script stops
-- there rather than carry on with damaged data. It runs after 05, so that the
-- incident is replayed with auditing on.
--
-- 10_stockage.sql runs twice, as the subject requires: once after the load,
-- once after the optimisation tests, to measure what the indexes cost.
@@00_environnement.sql
@@01_schema.sql
@@02_chargement.sql full
@@99_smoke_test.sql
@@10_stockage.sql
@@_controle_audit.sql
@@07_requetes_reference.sql
@@08_optimisations.sql
@@09_mesures.sql
@@10_stockage.sql
@@03_acces.sql
@@04_tests_acces.sql
@@05_securite.sql
@@06_recuperation.sql
