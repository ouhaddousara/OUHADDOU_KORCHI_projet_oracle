-- Master script: append each new numbered script here, in execution order.
--
-- Prerequisite: sql/_mots_de_passe.sql must exist, built from
-- _mots_de_passe.exemple.sql. Scripts 03 to 06 read the test account
-- passwords from it, and it is never versioned.
--
-- 06_recuperation.sql deletes a month of orders on purpose, then restores it
-- and verifies the result. Its checks are blocking: the master script stops
-- there rather than carry on with damaged data.
--
-- 10_stockage.sql runs twice, as the subject requires: once after the load,
-- once after the optimisation tests, to measure what the indexes cost.
@@00_environnement.sql
@@01_schema.sql
@@02_chargement.sql full
@@99_smoke_test.sql
@@03_acces.sql
@@04_tests_acces.sql
@@05_securite.sql
@@06_recuperation.sql
@@10_stockage.sql
@@07_requetes_reference.sql
@@08_optimisations.sql
@@09_mesures.sql
@@10_stockage.sql
