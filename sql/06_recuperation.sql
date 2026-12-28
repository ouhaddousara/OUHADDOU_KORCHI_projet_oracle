-- Backup at T0, normal activity, accidental deletion at T1, restore, and the
-- checks that say whether the restore worked. Follows the scenario imposed by
-- part 2.3 of the subject, so that the data actually lost can be measured.
--
-- The backup is a Data Pump export of the COMMERCE schema, driven from PL/SQL
-- through DBMS_DATAPUMP rather than the expdp command line: one script does
-- the whole scenario, the dump stays in the DATA_PUMP_DIR directory object so
-- no path is written anywhere, and the restore is timed from inside, which is
-- what the RTO figure has to be.
--
-- Re-runnable: the dump is rebuilt on every run and the scenario restores the
-- state it started from.
--
-- WARNING: the restore empties COMMANDES and LIGNES_COMMANDE before reloading
-- them, and that deletion is committed. If the import then fails, the two
-- tables stay empty and the way back is a full rebuild with run_all.sql. That
-- window is the outage the RTO measures.
@@_session.sql
@@_mots_de_passe.sql
SET SERVEROUTPUT ON SIZE UNLIMITED
SET DEFINE ON
SET VERIFY OFF
SET FEEDBACK ON
SET TAB OFF
ALTER SESSION SET CURRENT_SCHEMA = commerce;

COLUMN directory_name FORMAT A18
COLUMN directory_path FORMAT A46
COLUMN phase FORMAT A26
COLUMN mois FORMAT A8
COLUMN constraint_name FORMAT A26
COLUMN status FORMAT A10
COLUMN validated FORMAT A14
COLUMN event_time FORMAT A20
COLUMN dbusername FORMAT A12
COLUMN userhost FORMAT A14
COLUMN action_name FORMAT A8
COLUMN sql_text FORMAT A54 WORD_WRAPPED
COLUMN t0 FORMAT A24
COLUMN t1 FORMAT A24
COLUMN mois_de_l_incident FORMAT A18

VARIABLE t0            VARCHAR2(30)
VARIABLE t1            VARCHAR2(30)
VARIABLE nb_cmd_t0     NUMBER
VARIABLE nb_lig_t0     NUMBER
VARIABLE total_t0      NUMBER
VARIABLE nb_cmd_apres  NUMBER
VARIABLE nb_lig_apres  NUMBER
VARIABLE total_apres   NUMBER
VARIABLE nb_nouvelles  NUMBER
VARIABLE nb_cmd_sup    NUMBER
VARIABLE nb_lig_sup    NUMBER
VARIABLE rto_cs        NUMBER
VARIABLE export_cs     NUMBER
VARIABLE mois_perdu    VARCHAR2(10)
VARIABLE scn_t1        NUMBER
-- Snapshots as JSON: row counts of the five tables and totals per month, at T0,
-- after the incident and after the restore. No table is added to the schema.
VARIABLE tab_t0        VARCHAR2(1000)
VARIABLE tab_inc       VARCHAR2(1000)
VARIABLE tab_apres     VARCHAR2(1000)
VARIABLE mois_t0       VARCHAR2(4000)
VARIABLE mois_inc      VARCHAR2(4000)
VARIABLE mois_apres    VARCHAR2(4000)

PROMPT
PROMPT ###########################################################
PROMPT # 0. Where the backup is written
PROMPT ###########################################################
SET FEEDBACK OFF
SELECT directory_name, directory_path
FROM dba_directories
WHERE directory_name = 'DATA_PUMP_DIR';
SET FEEDBACK ON

PROMPT
PROMPT ###########################################################
PROMPT # 1. State at T0, then the backup
PROMPT ###########################################################
-- The fingerprint is taken before the export, so it describes exactly what the
-- dump contains. The restore has to reproduce it.
DECLARE
    v_dummy VARCHAR2(100);
BEGIN
    SELECT COUNT(*) INTO :nb_cmd_t0 FROM commandes;
    SELECT COUNT(*) INTO :nb_lig_t0 FROM lignes_commande;
    SELECT NVL(ROUND(SUM(quantite * prix_unitaire), 2), 0) INTO :total_t0
    FROM lignes_commande;
    SELECT JSON_ARRAYAGG(JSON_OBJECT('t' VALUE t, 'n' VALUE n) RETURNING VARCHAR2(1000))
    INTO :tab_t0
    FROM (SELECT 'CLIENTS' AS t, COUNT(*) AS n FROM clients
          UNION ALL SELECT 'CATEGORIES', COUNT(*) FROM categories
          UNION ALL SELECT 'PRODUITS', COUNT(*) FROM produits
          UNION ALL SELECT 'COMMANDES', COUNT(*) FROM commandes
          UNION ALL SELECT 'LIGNES_COMMANDE', COUNT(*) FROM lignes_commande);

    SELECT JSON_ARRAYAGG(JSON_OBJECT('m' VALUE m, 'c' VALUE c, 's' VALUE s)
                         ORDER BY m RETURNING VARCHAR2(4000))
    INTO :mois_t0
    FROM (SELECT TO_CHAR(TRUNC(c.date_commande, 'MM'), 'YYYY-MM') AS m,
                 COUNT(DISTINCT c.id_commande) AS c,
                 ROUND(SUM(l.quantite * l.prix_unitaire), 2) AS s
          FROM commandes c JOIN lignes_commande l ON l.id_commande = c.id_commande
          GROUP BY TRUNC(c.date_commande, 'MM'));

    -- A dump left by an earlier run would make ADD_FILE fail.
    BEGIN
        UTL_FILE.FREMOVE('DATA_PUMP_DIR', 'commerce_t0.dmp');
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    BEGIN
        UTL_FILE.FREMOVE('DATA_PUMP_DIR', 'commerce_t0_export.log');
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    BEGIN
        UTL_FILE.FREMOVE('DATA_PUMP_DIR', 'commerce_t0_import_cmd.log');
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    BEGIN
        UTL_FILE.FREMOVE('DATA_PUMP_DIR', 'commerce_t0_import_lig.log');
    EXCEPTION WHEN OTHERS THEN NULL;
    END;

    -- A Data Pump job that did not finish leaves its master table behind, and
    -- OPEN then refuses the job name with ORA-31634.
    FOR j IN (SELECT owner_name, job_name FROM dba_datapump_jobs
              WHERE job_name IN ('EXP_COMMERCE_T0', 'IMP_CMD_T0', 'IMP_LIG_T0')
                AND state = 'NOT RUNNING') LOOP
        BEGIN
            EXECUTE IMMEDIATE 'DROP TABLE ' || j.owner_name || '.' ||
                              j.job_name || ' PURGE';
        EXCEPTION WHEN OTHERS THEN NULL;
        END;
    END LOOP;
END;
/

PROMPT === State at T0
SET FEEDBACK OFF
SELECT :nb_cmd_t0 AS commandes, :nb_lig_t0 AS lignes, :total_t0 AS montant_total FROM dual;
SET FEEDBACK ON

PROMPT --- Data Pump export of the COMMERCE schema
DECLARE
    v_handle NUMBER;
    v_state  VARCHAR2(30);
    v_debut  NUMBER;
    -- Data Pump reports a failure as ORA-31627, "more information is
    -- available", and keeps the real message in the job status. Declared here
    -- rather than as a schema procedure: an anonymous block runs with the
    -- privileges of the administrator executing it, while a procedure owned by
    -- COMMERCE would hold none on DBMS_DATAPUMP or on the directory.
    PROCEDURE detailler_erreur(p_handle IN NUMBER) IS
        v_status ku$_Status;
        v_erreur ku$_LogEntry;
        v_etat   VARCHAR2(30);
    BEGIN
        DBMS_DATAPUMP.GET_STATUS(handle    => p_handle,
                                 mask      => DBMS_DATAPUMP.KU$_STATUS_JOB_ERROR,
                                 timeout   => 0,
                                 job_state => v_etat,
                                 status    => v_status);
        v_erreur := v_status.error;
        IF v_erreur IS NOT NULL THEN
            DBMS_OUTPUT.PUT_LINE('--- Erreurs rapportees par Data Pump ---');
            FOR i IN 1 .. v_erreur.COUNT LOOP
                DBMS_OUTPUT.PUT_LINE(v_erreur(i).LogText);
            END LOOP;
        END IF;
    EXCEPTION
        WHEN OTHERS THEN
            DBMS_OUTPUT.PUT_LINE('Statut Data Pump illisible : ' || SQLERRM);
    END detailler_erreur;
BEGIN
    :t0 := TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS.FF3');
    v_debut := DBMS_UTILITY.GET_TIME;

    v_handle := DBMS_DATAPUMP.OPEN(operation => 'EXPORT',
                                   job_mode  => 'SCHEMA',
                                   job_name  => 'EXP_COMMERCE_T0',
                                   version   => 'LATEST');

    DBMS_DATAPUMP.ADD_FILE(handle    => v_handle,
                           filename  => 'commerce_t0.dmp',
                           directory => 'DATA_PUMP_DIR',
                           filetype  => DBMS_DATAPUMP.KU$_FILE_TYPE_DUMP_FILE);

    DBMS_DATAPUMP.ADD_FILE(handle    => v_handle,
                           filename  => 'commerce_t0_export.log',
                           directory => 'DATA_PUMP_DIR',
                           filetype  => DBMS_DATAPUMP.KU$_FILE_TYPE_LOG_FILE);

    DBMS_DATAPUMP.METADATA_FILTER(handle => v_handle,
                                  name   => 'SCHEMA_EXPR',
                                  value  => '= ''COMMERCE''');

    DBMS_DATAPUMP.START_JOB(v_handle);
    DBMS_DATAPUMP.WAIT_FOR_JOB(handle => v_handle, job_state => v_state);
    :export_cs := DBMS_UTILITY.GET_TIME - v_debut;

    DBMS_OUTPUT.PUT_LINE('T0 = ' || :t0);
    DBMS_OUTPUT.PUT_LINE('Export : etat ' || v_state ||
                         ', duree ' || (:export_cs / 100) || ' s');
EXCEPTION
    WHEN OTHERS THEN
        detailler_erreur(v_handle);
        RAISE;
END;
/

PROMPT
PROMPT ###########################################################
PROMPT # 2. Normal activity after T0
PROMPT ###########################################################
-- These orders exist only after the backup. Nothing in the dump knows about
-- them: they are what a restore to T0 loses, and they are the RPO.
DECLARE
    v_client clients.id_client%TYPE;
    v_prod   produits.id_produit%TYPE;
    v_cmd    commandes.id_commande%TYPE;
BEGIN
    SELECT MIN(id_client)  INTO v_client FROM clients;
    SELECT MIN(id_produit) INTO v_prod   FROM produits;

    FOR i IN 1 .. 5 LOOP
        v_cmd := pkg_commande.creer_commande(v_client);
        pkg_commande.ajouter_ligne(v_cmd, v_prod, i);
        pkg_commande.changer_statut(v_cmd, 'PAYEE');
    END LOOP;
    COMMIT;

    SELECT COUNT(*) INTO :nb_nouvelles FROM commandes
    WHERE date_commande >= DATE '2026-01-01';

    DBMS_OUTPUT.PUT_LINE('Commandes enregistrees apres T0 : ' || :nb_nouvelles);
END;
/

PROMPT
PROMPT ###########################################################
PROMPT # 3. T1, then the accidental deletion
PROMPT ###########################################################
DECLARE
    v_mois DATE;
BEGIN
    :t1 := TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS.FF3');
    -- The exact point of the database at T1, for the flashback queries below.
    :scn_t1 := DBMS_FLASHBACK.GET_SYSTEM_CHANGE_NUMBER;

    -- The busiest month of the data set, so the incident is worth restoring.
    SELECT mois INTO v_mois FROM (
        SELECT TRUNC(date_commande, 'MM') AS mois, COUNT(*) AS n
        FROM commandes
        WHERE date_commande < DATE '2026-01-01'
        GROUP BY TRUNC(date_commande, 'MM')
        ORDER BY n DESC, mois
    ) WHERE ROWNUM = 1;

    :mois_perdu := TO_CHAR(v_mois, 'YYYY-MM');
    DBMS_OUTPUT.PUT_LINE('T1 = ' || :t1);
    DBMS_OUTPUT.PUT_LINE('Mois supprime : ' || :mois_perdu);

    -- Lines first: no ON DELETE CASCADE, every deletion is explicit.
    DELETE FROM lignes_commande
    WHERE id_commande IN (SELECT id_commande FROM commandes
                          WHERE date_commande >= v_mois
                            AND date_commande < ADD_MONTHS(v_mois, 1));
    :nb_lig_sup := SQL%ROWCOUNT;

    DELETE FROM commandes
    WHERE date_commande >= v_mois AND date_commande < ADD_MONTHS(v_mois, 1);
    :nb_cmd_sup := SQL%ROWCOUNT;

    COMMIT;
    DBMS_OUTPUT.PUT_LINE('Supprime et valide : ' || :nb_cmd_sup ||
                         ' commandes, ' || :nb_lig_sup || ' lignes');
END;
/

PROMPT === State after the incident
SET FEEDBACK OFF
SELECT (SELECT COUNT(*) FROM commandes) AS commandes,
       (SELECT COUNT(*) FROM lignes_commande) AS lignes,
       (SELECT NVL(ROUND(SUM(quantite * prix_unitaire), 2), 0) FROM lignes_commande)
           AS montant_total
FROM dual;
SET FEEDBACK ON

BEGIN
    SELECT JSON_ARRAYAGG(JSON_OBJECT('t' VALUE t, 'n' VALUE n) RETURNING VARCHAR2(1000))
    INTO :tab_inc
    FROM (SELECT 'CLIENTS' AS t, COUNT(*) AS n FROM clients
          UNION ALL SELECT 'CATEGORIES', COUNT(*) FROM categories
          UNION ALL SELECT 'PRODUITS', COUNT(*) FROM produits
          UNION ALL SELECT 'COMMANDES', COUNT(*) FROM commandes
          UNION ALL SELECT 'LIGNES_COMMANDE', COUNT(*) FROM lignes_commande);

    SELECT JSON_ARRAYAGG(JSON_OBJECT('m' VALUE m, 'c' VALUE c, 's' VALUE s)
                         ORDER BY m RETURNING VARCHAR2(4000))
    INTO :mois_inc
    FROM (SELECT TO_CHAR(TRUNC(c.date_commande, 'MM'), 'YYYY-MM') AS m,
                 COUNT(DISTINCT c.id_commande) AS c,
                 ROUND(SUM(l.quantite * l.prix_unitaire), 2) AS s
          FROM commandes c JOIN lignes_commande l ON l.id_commande = c.id_commande
          GROUP BY TRUNC(c.date_commande, 'MM'));
END;
/

PROMPT
PROMPT ###########################################################
PROMPT # 4. The audit trail finds the incident
PROMPT ###########################################################
-- POL_SUPPRESSION_COMMANDES was enabled by 05_securite.sql. Without it, this
-- query returns nothing and the deletion cannot be attributed to anyone.
SET FEEDBACK OFF
-- SQL_TEXT is a CLOB: SQL*Plus cuts it at 80 characters by default.
SET LONG 4000 LONGCHUNKSIZE 4000
SELECT TO_CHAR(event_timestamp, 'YYYY-MM-DD HH24:MI:SS') AS event_time,
       dbusername, userhost, action_name, sql_text
FROM unified_audit_trail
WHERE unified_audit_policies LIKE '%POL\_SUPPRESSION\_COMMANDES%' ESCAPE '\'
  AND event_timestamp >= TO_TIMESTAMP(:t1, 'YYYY-MM-DD HH24:MI:SS.FF3')
ORDER BY event_timestamp;
SET FEEDBACK ON

PROMPT
PROMPT ###########################################################
PROMPT # 5. What a finer recovery would have reached
PROMPT ###########################################################
-- Read-only: the rows deleted at T1 are still in the undo, so a flashback query
-- can still see them. The same question is asked twice:
--   AS OF SCN, with the number read at T1, sees every order committed before T1,
--   the five written after T0 included;
--   AS OF TIMESTAMP first converts the time into an SCN, and that mapping is
--   only updated about every three seconds. The five orders are committed just
--   before T1, so the converted SCN may fall before them: 200 000 or 200 005.
-- A FLASHBACK TABLE to scn_t1 could therefore have brought the month back while
-- keeping those five orders. It is not run here, and it is not a guarantee: the
-- undo is kept for UNDO_RETENTION seconds only as long as space allows (the undo
-- tablespace is NOGUARANTEE), and it is lost with the storage.
-- ORA-01555 or ORA-08180 mean the undo or the mapping no longer reaches T1:
-- reported, not fatal, since the tables still have to be restored.
DECLARE
    v_par_scn   NUMBER;
    v_par_heure NUMBER;
    v_scn_heure NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_par_scn FROM commandes AS OF SCN :scn_t1;
    SELECT COUNT(*) INTO v_par_heure
    FROM commandes AS OF TIMESTAMP TO_TIMESTAMP(:t1, 'YYYY-MM-DD HH24:MI:SS.FF3');
    v_scn_heure := TIMESTAMP_TO_SCN(TO_TIMESTAMP(:t1, 'YYYY-MM-DD HH24:MI:SS.FF3'));

    DBMS_OUTPUT.PUT_LINE('Commandes avant la suppression        : ' ||
                         (:nb_cmd_t0 + :nb_nouvelles));
    DBMS_OUTPUT.PUT_LINE('AS OF SCN       (SCN releve a T1)     : ' || v_par_scn ||
                         '  (SCN ' || :scn_t1 || ')');
    DBMS_OUTPUT.PUT_LINE('AS OF TIMESTAMP (heure T1)            : ' || v_par_heure ||
                         '  (SCN deduit ' || v_scn_heure || ')');
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE NOT IN (-1555, -8180) THEN RAISE; END IF;
        DBMS_OUTPUT.PUT_LINE('Flashback hors de portee : ' || SQLERRM);
END;
/

PROMPT
PROMPT ###########################################################
PROMPT # 6. Restore from the T0 backup
PROMPT ###########################################################
-- Timed from the first action to the last, because that is the RTO.
--
-- The two damaged tables are emptied and refilled from the dump, data only.
-- Nothing is dropped and no constraint is touched, so they stay ENABLED
-- VALIDATED throughout and the restore never has to rebuild them. The rows
-- written after T0 disappear here: that loss is the RPO, and it is counted.
--
-- One job per table, parent before child. A single job loading both left
-- LIGNES_COMMANDE empty: with the metadata excluded, Data Pump does not know
-- that the lines depend on the orders, and every line loaded before its order
-- is rejected by FK_LIGNES_COMMANDE. Importing COMMANDES first removes the
-- question, and keeps the foreign key enabled the whole time.
DECLARE
    v_debut NUMBER;

    -- Data Pump reports a failure as ORA-31627, "more information is
    -- available", and keeps the real message in the job status. Declared here
    -- rather than as a schema procedure: an anonymous block runs with the
    -- privileges of the administrator executing it, while a procedure owned by
    -- COMMERCE would hold none on DBMS_DATAPUMP or on the directory.
    PROCEDURE detailler_erreur(p_handle IN NUMBER) IS
        v_status ku$_Status;
        v_erreur ku$_LogEntry;
        v_etat   VARCHAR2(30);
    BEGIN
        DBMS_DATAPUMP.GET_STATUS(handle    => p_handle,
                                 mask      => DBMS_DATAPUMP.KU$_STATUS_JOB_ERROR,
                                 timeout   => 0,
                                 job_state => v_etat,
                                 status    => v_status);
        v_erreur := v_status.error;
        IF v_erreur IS NOT NULL THEN
            DBMS_OUTPUT.PUT_LINE('--- Erreurs rapportees par Data Pump ---');
            FOR i IN 1 .. v_erreur.COUNT LOOP
                DBMS_OUTPUT.PUT_LINE(v_erreur(i).LogText);
            END LOOP;
        END IF;
    EXCEPTION
        WHEN OTHERS THEN
            DBMS_OUTPUT.PUT_LINE('Statut Data Pump illisible : ' || SQLERRM);
    END detailler_erreur;

    PROCEDURE importer(p_table IN VARCHAR2,
                       p_job   IN VARCHAR2,
                       p_log   IN VARCHAR2) IS
        v_handle NUMBER;
        v_state  VARCHAR2(30);
    BEGIN
        v_handle := DBMS_DATAPUMP.OPEN(operation => 'IMPORT',
                                       job_mode  => 'TABLE',
                                       job_name  => p_job);

        DBMS_DATAPUMP.ADD_FILE(handle    => v_handle,
                               filename  => 'commerce_t0.dmp',
                               directory => 'DATA_PUMP_DIR',
                               filetype  => DBMS_DATAPUMP.KU$_FILE_TYPE_DUMP_FILE);

        DBMS_DATAPUMP.ADD_FILE(handle    => v_handle,
                               filename  => p_log,
                               directory => 'DATA_PUMP_DIR',
                               filetype  => DBMS_DATAPUMP.KU$_FILE_TYPE_LOG_FILE);

        DBMS_DATAPUMP.METADATA_FILTER(handle => v_handle,
                                      name   => 'SCHEMA_EXPR',
                                      value  => '= ''COMMERCE''');

        DBMS_DATAPUMP.METADATA_FILTER(handle => v_handle,
                                      name   => 'NAME_EXPR',
                                      value  => '= ''' || p_table || '''');

        -- Data only, appended into the table that is already there.
        DBMS_DATAPUMP.SET_PARAMETER(v_handle, 'INCLUDE_METADATA', 0);
        DBMS_DATAPUMP.SET_PARAMETER(v_handle, 'TABLE_EXISTS_ACTION', 'APPEND');

        DBMS_DATAPUMP.START_JOB(v_handle);
        DBMS_DATAPUMP.WAIT_FOR_JOB(handle => v_handle, job_state => v_state);
        DBMS_OUTPUT.PUT_LINE('Import ' || p_table || ' : etat ' || v_state);
    EXCEPTION
        WHEN OTHERS THEN
            detailler_erreur(v_handle);
            RAISE;
    END importer;
BEGIN
    v_debut := DBMS_UTILITY.GET_TIME;

    DELETE FROM lignes_commande;
    DELETE FROM commandes;
    COMMIT;

    importer('COMMANDES',       'IMP_CMD_T0', 'commerce_t0_import_cmd.log');
    importer('LIGNES_COMMANDE', 'IMP_LIG_T0', 'commerce_t0_import_lig.log');

    :rto_cs := DBMS_UTILITY.GET_TIME - v_debut;
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('*** RESTAURATION INTERROMPUE ***');
        DBMS_OUTPUT.PUT_LINE('Les deux tables ont ete videes avant l''import :');
        DBMS_OUTPUT.PUT_LINE('reconstruire la base avec run_all.sql.');
        RAISE;
END;
/

PROMPT === Data Pump import logs
-- The row counts Data Pump reports are the primary evidence that the restore
-- loaded what it was meant to load.
DECLARE
    TYPE t_noms IS TABLE OF VARCHAR2(100);
    v_noms  t_noms := t_noms('commerce_t0_import_cmd.log',
                             'commerce_t0_import_lig.log');
    v_file  UTL_FILE.FILE_TYPE;
    v_ligne VARCHAR2(32767);
BEGIN
    FOR i IN 1 .. v_noms.COUNT LOOP
        DBMS_OUTPUT.PUT_LINE('--- ' || v_noms(i) || ' ---');
        BEGIN
            v_file := UTL_FILE.FOPEN('DATA_PUMP_DIR', v_noms(i), 'R', 32767);
            LOOP
                BEGIN
                    UTL_FILE.GET_LINE(v_file, v_ligne);
                    DBMS_OUTPUT.PUT_LINE(SUBSTR(v_ligne, 1, 200));
                EXCEPTION
                    WHEN NO_DATA_FOUND THEN EXIT;
                END;
            END LOOP;
            UTL_FILE.FCLOSE(v_file);
        EXCEPTION
            WHEN OTHERS THEN
                IF UTL_FILE.IS_OPEN(v_file) THEN UTL_FILE.FCLOSE(v_file); END IF;
                DBMS_OUTPUT.PUT_LINE('Journal illisible : ' || SQLERRM);
        END;
    END LOOP;
END;
/

-- The identity has to be moved past the restored ids, exactly as the data
-- generator does after loading explicit values.
ALTER TABLE commandes MODIFY
    (id_commande GENERATED BY DEFAULT ON NULL AS IDENTITY (START WITH LIMIT VALUE));

-- Same statistics options as the performance measurements: no histogram.
EXEC DBMS_STATS.GATHER_SCHEMA_STATS('COMMERCE', method_opt => 'FOR ALL COLUMNS SIZE 1')

PROMPT === Histograms left on the schema (expected: 0)
SET FEEDBACK OFF
SELECT COUNT(*) AS histogrammes FROM dba_tab_col_statistics
WHERE owner = 'COMMERCE' AND histogram <> 'NONE';
SET FEEDBACK ON

PROMPT
PROMPT ###########################################################
PROMPT # 7. Checking the restored data
PROMPT ###########################################################
DECLARE
    v_orphelines  PLS_INTEGER;
    v_sans_ligne  PLS_INTEGER;
    v_contraintes PLS_INTEGER;
    v_ecarts_tab  PLS_INTEGER;
    v_ecarts_mois PLS_INTEGER;
BEGIN
    SELECT COUNT(*) INTO :nb_cmd_apres FROM commandes;
    SELECT COUNT(*) INTO :nb_lig_apres FROM lignes_commande;
    SELECT NVL(ROUND(SUM(quantite * prix_unitaire), 2), 0) INTO :total_apres
    FROM lignes_commande;
    SELECT JSON_ARRAYAGG(JSON_OBJECT('t' VALUE t, 'n' VALUE n) RETURNING VARCHAR2(1000))
    INTO :tab_apres
    FROM (SELECT 'CLIENTS' AS t, COUNT(*) AS n FROM clients
          UNION ALL SELECT 'CATEGORIES', COUNT(*) FROM categories
          UNION ALL SELECT 'PRODUITS', COUNT(*) FROM produits
          UNION ALL SELECT 'COMMANDES', COUNT(*) FROM commandes
          UNION ALL SELECT 'LIGNES_COMMANDE', COUNT(*) FROM lignes_commande);

    SELECT JSON_ARRAYAGG(JSON_OBJECT('m' VALUE m, 'c' VALUE c, 's' VALUE s)
                         ORDER BY m RETURNING VARCHAR2(4000))
    INTO :mois_apres
    FROM (SELECT TO_CHAR(TRUNC(c.date_commande, 'MM'), 'YYYY-MM') AS m,
                 COUNT(DISTINCT c.id_commande) AS c,
                 ROUND(SUM(l.quantite * l.prix_unitaire), 2) AS s
          FROM commandes c JOIN lignes_commande l ON l.id_commande = c.id_commande
          GROUP BY TRUNC(c.date_commande, 'MM'));

    SELECT COUNT(*) INTO v_orphelines
    FROM lignes_commande l
    WHERE NOT EXISTS (SELECT 1 FROM commandes c WHERE c.id_commande = l.id_commande);

    SELECT COUNT(*) INTO v_sans_ligne
    FROM commandes c
    WHERE NOT EXISTS (SELECT 1 FROM lignes_commande l WHERE l.id_commande = c.id_commande);

    SELECT COUNT(*) INTO v_contraintes
    FROM dba_constraints
    WHERE owner = 'COMMERCE' AND (status <> 'ENABLED' OR validated <> 'VALIDATED');

    SELECT COUNT(*) INTO v_ecarts_tab
    FROM JSON_TABLE(:tab_t0, '$[*]' COLUMNS (t VARCHAR2(20), n NUMBER)) a
         FULL OUTER JOIN
         JSON_TABLE(:tab_apres, '$[*]' COLUMNS (t VARCHAR2(20), n NUMBER)) b ON a.t = b.t
    WHERE a.n IS NULL OR b.n IS NULL OR a.n <> b.n;

    SELECT COUNT(*) INTO v_ecarts_mois
    FROM JSON_TABLE(:mois_t0, '$[*]' COLUMNS (m VARCHAR2(7), c NUMBER, s NUMBER)) a
         FULL OUTER JOIN
         JSON_TABLE(:mois_apres, '$[*]' COLUMNS (m VARCHAR2(7), c NUMBER, s NUMBER)) b
         ON a.m = b.m
    WHERE a.c IS NULL OR b.c IS NULL OR a.c <> b.c OR a.s <> b.s;

    DBMS_OUTPUT.PUT_LINE('Lignes orphelines         : ' || v_orphelines || ' (attendu 0)');
    DBMS_OUTPUT.PUT_LINE('Commandes sans ligne      : ' || v_sans_ligne || ' (attendu 0)');
    DBMS_OUTPUT.PUT_LINE('Contraintes non validees  : ' || v_contraintes || ' (attendu 0)');
    DBMS_OUTPUT.PUT_LINE('Tables differentes de T0  : ' || v_ecarts_tab || ' (attendu 0)');
    DBMS_OUTPUT.PUT_LINE('Mois differents de T0     : ' || v_ecarts_mois || ' (attendu 0)');
END;
/

-- The three states are printed before the verdict, so that a failure shows
-- where the difference is.
PROMPT === Row counts of every table
SET FEEDBACK OFF
COLUMN nom_table FORMAT A18
SELECT a.t AS nom_table, a.n AS a_t0, i.n AS apres_incident, b.n AS apres_restauration
FROM JSON_TABLE(:tab_t0, '$[*]' COLUMNS (t VARCHAR2(20), n NUMBER)) a
     JOIN JSON_TABLE(:tab_inc, '$[*]' COLUMNS (t VARCHAR2(20), n NUMBER)) i ON i.t = a.t
     JOIN JSON_TABLE(:tab_apres, '$[*]' COLUMNS (t VARCHAR2(20), n NUMBER)) b ON b.t = a.t;

PROMPT === Orders and amount per month: T0, after the incident, after the restore
COLUMN montant_t0 FORMAT 999999999990.99
COLUMN montant_incident FORMAT 999999999990.99
COLUMN montant_restaure FORMAT 999999999990.99
SELECT a.m AS mois,
       a.c AS cmd_t0, a.s AS montant_t0,
       NVL(i.c, 0) AS cmd_incident, NVL(i.s, 0) AS montant_incident,
       NVL(b.c, 0) AS cmd_restaure, NVL(b.s, 0) AS montant_restaure
FROM JSON_TABLE(:mois_t0, '$[*]' COLUMNS (m VARCHAR2(7), c NUMBER, s NUMBER)) a
     LEFT JOIN JSON_TABLE(:mois_inc, '$[*]' COLUMNS (m VARCHAR2(7), c NUMBER, s NUMBER)) i
               ON i.m = a.m
     LEFT JOIN JSON_TABLE(:mois_apres, '$[*]' COLUMNS (m VARCHAR2(7), c NUMBER, s NUMBER)) b
               ON b.m = a.m
ORDER BY a.m;

PROMPT === Control total, T0 against restored
SELECT 'T0 (sauvegarde)' AS phase, :nb_cmd_t0 AS commandes,
       :nb_lig_t0 AS lignes, :total_t0 AS montant_total FROM dual
UNION ALL
SELECT 'Apres restauration', :nb_cmd_apres, :nb_lig_apres, :total_apres FROM dual;

PROMPT === Constraints not ENABLED VALIDATED (expected: no rows)
SELECT constraint_name, status, validated
FROM dba_constraints
WHERE owner = 'COMMERCE' AND (status <> 'ENABLED' OR validated <> 'VALIDATED');
SET FEEDBACK ON

DECLARE
    v_problemes PLS_INTEGER;
BEGIN
    SELECT (SELECT COUNT(*) FROM lignes_commande l
            WHERE NOT EXISTS (SELECT 1 FROM commandes c WHERE c.id_commande = l.id_commande))
         + (SELECT COUNT(*) FROM commandes c
            WHERE NOT EXISTS (SELECT 1 FROM lignes_commande l WHERE l.id_commande = c.id_commande))
         + (SELECT COUNT(*) FROM dba_constraints
            WHERE owner = 'COMMERCE' AND (status <> 'ENABLED' OR validated <> 'VALIDATED'))
    INTO v_problemes FROM dual;

    IF v_problemes > 0 THEN
        RAISE_APPLICATION_ERROR(-20200,
            'Restauration incorrecte : integrite non verifiee.');
    END IF;

    SELECT COUNT(*) INTO v_problemes
    FROM JSON_TABLE(:tab_t0, '$[*]' COLUMNS (t VARCHAR2(20), n NUMBER)) a
         FULL OUTER JOIN
         JSON_TABLE(:tab_apres, '$[*]' COLUMNS (t VARCHAR2(20), n NUMBER)) b ON a.t = b.t
    WHERE a.n IS NULL OR b.n IS NULL OR a.n <> b.n;

    IF v_problemes > 0 OR :total_apres <> :total_t0 THEN
        RAISE_APPLICATION_ERROR(-20201,
            'Restauration incorrecte : l''etat T0 n''est pas reproduit.');
    END IF;

    SELECT COUNT(*) INTO v_problemes
    FROM JSON_TABLE(:mois_t0, '$[*]' COLUMNS (m VARCHAR2(7), c NUMBER, s NUMBER)) a
         FULL OUTER JOIN
         JSON_TABLE(:mois_apres, '$[*]' COLUMNS (m VARCHAR2(7), c NUMBER, s NUMBER)) b
         ON a.m = b.m
    WHERE a.c IS NULL OR b.c IS NULL OR a.c <> b.c OR a.s <> b.s;

    IF v_problemes > 0 THEN
        RAISE_APPLICATION_ERROR(-20202,
            'Restauration incorrecte : totaux par mois differents de T0.');
    END IF;

    DBMS_OUTPUT.PUT_LINE('Etat T0 reproduit a l''identique.');
END;
/

PROMPT
PROMPT ###########################################################
PROMPT # 8. RTO and RPO, as measured
PROMPT ###########################################################
SET FEEDBACK OFF
SELECT :t0 AS t0, :t1 AS t1 FROM dual;

SELECT ROUND(:export_cs / 100, 2) AS sauvegarde_s,
       ROUND(:rto_cs / 100, 2)    AS rto_s,
       :nb_cmd_sup                AS commandes_supprimees,
       :nb_lig_sup                AS lignes_supprimees,
       :nb_nouvelles              AS commandes_perdues_rpo,
       :mois_perdu                AS mois_de_l_incident
FROM dual;
SET FEEDBACK ON

PROMPT === Orders written after T0 that the restore did not bring back
-- Expected: 0. They existed between T0 and T1, and the dump predates them.
SET FEEDBACK OFF
SELECT COUNT(*) AS commandes_posterieures_a_t0
FROM commandes WHERE date_commande >= DATE '2026-01-01';
SET FEEDBACK ON

