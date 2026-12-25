-- Account policy, password complexity, PUBLIC privileges and SQL injection.
-- Each measure is followed by the test that demonstrates it.
--
-- Several statements below are expected to fail, so SQLERROR does not stop the
-- script; it is restored at the end, before the master script goes on.
@@_session.sql
@@_mots_de_passe.sql
-- ALTER SESSION SET CONTAINER, in _session.sql, resets the DBMS_OUTPUT buffer:
-- it has to be switched on again here, as every script that prints does.
SET SERVEROUTPUT ON SIZE UNLIMITED
SET DEFINE ON
SET VERIFY OFF
SET FEEDBACK ON
SET TAB OFF
COLUMN username FORMAT A16
COLUMN account_status FORMAT A16
COLUMN profile FORMAT A14
COLUMN authentication_type FORMAT A8
COLUMN resource_name FORMAT A28
COLUMN limit FORMAT A20
COLUMN grantee FORMAT A12
COLUMN owner FORMAT A10
COLUMN table_name FORMAT A26
COLUMN privilege FORMAT A12
COLUMN lock_date FORMAT A20
COLUMN nom_reel FORMAT A40
COLUMN reconnecte FORMAT A16

PROMPT
PROMPT ###########################################################
PROMPT # 1. Password and account policy
PROMPT ###########################################################

DECLARE
    v_count PLS_INTEGER;
BEGIN
    SELECT COUNT(*) INTO v_count FROM dba_profiles
    WHERE profile = 'PROFIL_APPLI' AND ROWNUM = 1;

    IF v_count > 0 THEN
        -- Accounts must leave the profile before it can be dropped.
        FOR u IN (SELECT username FROM dba_users WHERE profile = 'PROFIL_APPLI') LOOP
            EXECUTE IMMEDIATE 'ALTER USER ' || u.username || ' PROFILE DEFAULT';
        END LOOP;
        EXECUTE IMMEDIATE 'DROP PROFILE profil_appli';
    END IF;
END;
/

-- FAILED_LOGIN_ATTEMPTS 5 is the measure the subject asks to demonstrate.
-- PASSWORD_LOCK_TIME is one hour: long enough to stop a brute force attempt,
-- short enough that an operator locked out by mistake is not blocked all day.
-- PASSWORD_REUSE_* are both UNLIMITED on purpose. Oracle only ignores reuse
-- when both are UNLIMITED; any other combination would forbid reuse outright
-- and this script, which resets the same password from the password file,
-- could not be replayed. A production profile would set both to integers.
CREATE PROFILE profil_appli LIMIT
    FAILED_LOGIN_ATTEMPTS  5
    PASSWORD_LOCK_TIME     1/24
    PASSWORD_LIFE_TIME     90
    PASSWORD_GRACE_TIME    7
    PASSWORD_REUSE_TIME    UNLIMITED
    PASSWORD_REUSE_MAX     UNLIMITED
    SESSIONS_PER_USER      10
    IDLE_TIME              30;

-- The complexity function belongs to SYS and is not present on every
-- installation, so it is added separately and only if it exists.
DECLARE
    v_count PLS_INTEGER;
BEGIN
    SELECT COUNT(*) INTO v_count
    FROM dba_objects
    WHERE owner = 'SYS'
      AND object_name = 'ORA12C_VERIFY_FUNCTION'
      AND object_type = 'FUNCTION';

    IF v_count > 0 THEN
        EXECUTE IMMEDIATE
            'ALTER PROFILE profil_appli LIMIT PASSWORD_VERIFY_FUNCTION ora12c_verify_function';
        DBMS_OUTPUT.PUT_LINE('PASSWORD_VERIFY_FUNCTION = ORA12C_VERIFY_FUNCTION');
    ELSE
        DBMS_OUTPUT.PUT_LINE('ORA12C_VERIFY_FUNCTION absent: complexity not enforced.');
        DBMS_OUTPUT.PUT_LINE('It is created by utlpwdmg.sql, under the RDBMS admin directory.');
    END IF;
END;
/

ALTER USER app_operateur PROFILE profil_appli;
ALTER USER app_reporting PROFILE profil_appli;

PROMPT === Profile in force
SET FEEDBACK OFF
SELECT resource_name, limit
FROM dba_profiles
WHERE profile = 'PROFIL_APPLI' AND resource_type = 'PASSWORD'
ORDER BY resource_name;

PROMPT === Accounts bound to the profile
SELECT username, account_status, profile FROM dba_users
WHERE username IN ('APP_OPERATEUR', 'APP_REPORTING') ORDER BY username;
SET FEEDBACK ON

PROMPT
PROMPT --- TEST 1 : a weak password is refused (expected ORA-28003)
WHENEVER SQLERROR CONTINUE NONE
ALTER USER app_operateur IDENTIFIED BY "motdepasse";

PROMPT
PROMPT --- The declared password is set back, whatever the test did
ALTER USER app_operateur IDENTIFIED BY "&mdp_operateur";

PROMPT
PROMPT --- TEST 2 : five failed logins lock the account, the sixth is refused
-- Run outside the session on purpose: a failed CONNECT inside SQL*Plus would
-- make it ask for another user name and swallow the rest of the script.
-- -L stops after one attempt instead of prompting, and each child is given its
-- own input so that none of them reads the master script's.
--
-- A refused login makes SQL*Plus exit with a non-zero status, which _session.sql
-- turns into a fatal OSERROR. These failures are the point of the test, so the
-- rule is lifted here and restored right after; "|| true" keeps the shell from
-- reporting a failure in the first place.
--
-- The password does appear on a command line here, which a process listing
-- could show. Acceptable for a test account on a lab database, and noted.
-- Start from a known state: unlocking also resets the failed login counter,
-- so attempts left over by an interrupted run cannot shift the demonstration.
ALTER USER app_operateur ACCOUNT UNLOCK;

WHENEVER OSERROR CONTINUE
HOST echo exit | sqlplus -L -S app_operateur/MauvaisMotDePasse1@&connexion_pdb || true
HOST echo exit | sqlplus -L -S app_operateur/MauvaisMotDePasse1@&connexion_pdb || true
HOST echo exit | sqlplus -L -S app_operateur/MauvaisMotDePasse1@&connexion_pdb || true
HOST echo exit | sqlplus -L -S app_operateur/MauvaisMotDePasse1@&connexion_pdb || true
HOST echo exit | sqlplus -L -S app_operateur/MauvaisMotDePasse1@&connexion_pdb || true

PROMPT --- Sixth attempt, with the RIGHT password: expected ORA-28000
HOST echo exit | sqlplus -L -S app_operateur/&mdp_operateur@&connexion_pdb || true

PROMPT === Account state after the failed logins
SET FEEDBACK OFF
SELECT username, account_status,
       TO_CHAR(lock_date, 'YYYY-MM-DD HH24:MI:SS') AS lock_date
FROM dba_users WHERE username = 'APP_OPERATEUR';
SET FEEDBACK ON

PROMPT --- Unlocking, so the account tests can run again
ALTER USER app_operateur ACCOUNT UNLOCK;

PROMPT --- Proof that the account works again
HOST echo "SELECT USER AS reconnecte FROM dual;" | sqlplus -L -S app_operateur/&mdp_operateur@&connexion_pdb || true
WHENEVER OSERROR EXIT FAILURE

PROMPT
PROMPT ###########################################################
PROMPT # 2. Schema owner and PUBLIC privileges
PROMPT ###########################################################
SET FEEDBACK OFF

PROMPT === The owner cannot be used to log in
-- NO AUTHENTICATION rather than a locked account: there is no password to
-- steal, guess or leak, and no lock for an administrator to lift by mistake.
-- The objects still belong to COMMERCE and the definer-rights package still
-- runs with its privileges, which does not require it to log in.
SELECT username, account_status, authentication_type
FROM dba_users WHERE username = 'COMMERCE';

PROMPT === Privileges granted to PUBLIC on the application objects
-- Expected: no rows. Nothing in 01_schema.sql or 03_acces.sql grants to PUBLIC.
SELECT grantee, owner, table_name, privilege
FROM dba_tab_privs
WHERE grantee = 'PUBLIC' AND owner = 'COMMERCE'
ORDER BY table_name, privilege;

PROMPT === Packages granted to PUBLIC that widen the attack surface
-- Out of our scope: these are Oracle defaults, in the SYS schema. Reported,
-- not corrected, as the subject asks. Revoking them is a database-wide
-- decision that can break other applications.
SELECT table_name, privilege, COUNT(*) AS grants
FROM dba_tab_privs
WHERE grantee = 'PUBLIC'
  AND table_name IN ('UTL_FILE', 'UTL_HTTP', 'UTL_TCP', 'UTL_SMTP',
                     'DBMS_LOB', 'DBMS_SQL', 'DBMS_JAVA', 'DBMS_SCHEDULER')
GROUP BY table_name, privilege
ORDER BY table_name;

PROMPT === Accounts open in the PDB
-- Every open account is a way in. Expected: the two test accounts, plus the
-- Oracle maintenance accounts, which are outside our scope.
SELECT username, account_status, authentication_type, profile
FROM dba_users
WHERE account_status = 'OPEN'
ORDER BY oracle_maintained, username;
SET FEEDBACK ON

PROMPT
PROMPT ###########################################################
PROMPT # 3. SQL injection
PROMPT ###########################################################
ALTER SESSION SET CURRENT_SCHEMA = commerce;

-- Two procedures with the same job and the same signature. The only difference
-- is how the search value reaches the query.
--
-- Both are AUTHID DEFINER, which is what makes the vulnerable one dangerous:
-- injected text would run with the privileges of COMMERCE, the table owner.
-- AUTHID CURRENT_USER would limit the damage to what the caller may already
-- read, but it would also force every caller to hold SELECT on CLIENTS, which
-- defeats the point of hiding the table behind an API. The right answer is to
-- remove the flaw, not to lower the privileges around it: the corrected
-- version keeps DEFINER, and the operator reads nothing directly.

CREATE OR REPLACE PROCEDURE rechercher_clients_vulnerable(p_nom IN VARCHAR2)
    AUTHID DEFINER
AS
    v_sql   VARCHAR2(4000);
    v_count PLS_INTEGER;
BEGIN
    -- The value is concatenated into the statement: it is read as SQL.
    v_sql := 'SELECT COUNT(*) FROM clients WHERE nom = ''' || p_nom || '''';
    DBMS_OUTPUT.PUT_LINE('SQL execute : ' || v_sql);
    EXECUTE IMMEDIATE v_sql INTO v_count;
    DBMS_OUTPUT.PUT_LINE('Lignes renvoyees : ' || v_count);
END rechercher_clients_vulnerable;
/

CREATE OR REPLACE PROCEDURE rechercher_clients(p_nom IN VARCHAR2)
    AUTHID DEFINER
AS
    v_sql   VARCHAR2(4000);
    v_count PLS_INTEGER;
BEGIN
    -- The statement is fixed; the value travels beside it as a bind variable
    -- and is only ever compared, never parsed.
    v_sql := 'SELECT COUNT(*) FROM clients WHERE nom = :nom';
    DBMS_OUTPUT.PUT_LINE('SQL execute : ' || v_sql);
    EXECUTE IMMEDIATE v_sql INTO v_count USING p_nom;
    DBMS_OUTPUT.PUT_LINE('Lignes renvoyees : ' || v_count);
END rechercher_clients;
/

SHOW ERRORS

-- Only the corrected version is reachable by the operator. The revoke is
-- explicit, and silent when there was nothing to revoke (ORA-01927).
BEGIN
    EXECUTE IMMEDIATE
        'REVOKE EXECUTE ON commerce.rechercher_clients_vulnerable FROM role_operateur';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -1927 THEN RAISE; END IF;
END;
/
GRANT EXECUTE ON commerce.rechercher_clients TO role_operateur;

PROMPT === Total number of customers, for comparison
SET FEEDBACK OFF
SELECT COUNT(*) AS clients FROM commerce.clients;

PROMPT === A customer name that really exists, used as the honest case
COLUMN nom_reel NEW_VALUE nom_reel
SELECT MIN(nom) AS nom_reel FROM commerce.clients;
SET FEEDBACK ON

PROMPT
PROMPT --- CASE 1 : an ordinary name, both versions agree
BEGIN rechercher_clients_vulnerable('&nom_reel'); END;
/
BEGIN rechercher_clients('&nom_reel'); END;
/

PROMPT
PROMPT --- CASE 2 : the injected value. The vulnerable version returns everyone
BEGIN rechercher_clients_vulnerable('x'' OR ''1''=''1'); END;
/

PROMPT --- The corrected version reads it as a name, and finds nobody
BEGIN rechercher_clients('x'' OR ''1''=''1'); END;
/

PROMPT
PROMPT --- CASE 3 : the operator cannot reach the vulnerable version
CONNECT app_operateur/&mdp_operateur@&connexion_pdb
SET SERVEROUTPUT ON

-- Safety guard: never run the calls below with administrator privileges.
WHENEVER SQLERROR EXIT FAILURE
BEGIN
    IF USER <> 'APP_OPERATEUR' THEN
        RAISE_APPLICATION_ERROR(-20100, 'Connexion inattendue : ' || USER);
    END IF;
END;
/
WHENEVER SQLERROR CONTINUE NONE

PROMPT --- Allowed: the corrected version
BEGIN commerce.rechercher_clients('x'' OR ''1''=''1'); END;
/

PROMPT --- Denied: the vulnerable version (expected PLS-00201 / ORA-06550)
BEGIN commerce.rechercher_clients_vulnerable('x'' OR ''1''=''1'); END;
/

PROMPT
PROMPT ###########################################################
PROMPT # Back to the administrator
PROMPT ###########################################################
CONNECT / AS SYSDBA
@@_session.sql
SET SERVEROUTPUT ON SIZE UNLIMITED
SET DEFINE ON
SET VERIFY OFF
WHENEVER SQLERROR CONTINUE NONE

PROMPT === Nothing was written: customers unchanged
SELECT COUNT(*) AS clients FROM commerce.clients;

PROMPT
PROMPT ###########################################################
PROMPT # 4. Unified audit
PROMPT ###########################################################
COLUMN policy_name FORMAT A30
COLUMN audit_option FORMAT A14
COLUMN object_schema FORMAT A10
COLUMN object_name FORMAT A18
COLUMN success FORMAT A8
COLUMN failure FORMAT A8
COLUMN event_time FORMAT A20
COLUMN dbusername FORMAT A14
COLUMN action_name FORMAT A10
COLUMN userhost FORMAT A14
COLUMN sql_text FORMAT A56 WORD_WRAPPED
COLUMN unified_audit_policies FORMAT A30
COLUMN parameter FORMAT A20
COLUMN value FORMAT A10

PROMPT === Is unified auditing in pure mode?
-- FALSE means mixed mode: the policies below still work, but the legacy
-- AUDIT_TRAIL parameter is also in force.
SET FEEDBACK OFF
SELECT parameter, value FROM v$option WHERE parameter = 'Unified Auditing';
SET FEEDBACK ON

-- Re-runnable: a policy must be disabled before it can be dropped.
DECLARE
    TYPE t_names IS TABLE OF VARCHAR2(128);
    v_names t_names := t_names('POL_SUPPRESSION_COMMANDES',
                               'POL_MODIFICATION_PRIX',
                               'POL_ECHECS_CONNEXION',
                               'POL_INSERTION_LIGNES');
    v_count PLS_INTEGER;
BEGIN
    FOR i IN 1 .. v_names.COUNT LOOP
        SELECT COUNT(*) INTO v_count
        FROM audit_unified_enabled_policies WHERE policy_name = v_names(i);
        IF v_count > 0 THEN
            EXECUTE IMMEDIATE 'NOAUDIT POLICY ' || v_names(i);
        END IF;

        SELECT COUNT(DISTINCT policy_name) INTO v_count
        FROM audit_unified_policies WHERE policy_name = v_names(i);
        IF v_count > 0 THEN
            EXECUTE IMMEDIATE 'DROP AUDIT POLICY ' || v_names(i);
        END IF;
    END LOOP;
END;
/

-- Policy 1: deletions in the two tables the incident of 06 will empty.
CREATE AUDIT POLICY pol_suppression_commandes
    ACTIONS DELETE ON commerce.commandes,
            DELETE ON commerce.lignes_commande;

-- Policy 2: price changes. The operator cannot do this, so any record here
-- is either an administrator or a privilege that escaped the matrix.
CREATE AUDIT POLICY pol_modification_prix
    ACTIONS UPDATE ON commerce.produits;

-- Policy 3: failed logins, the trace of a password being guessed.
CREATE AUDIT POLICY pol_echecs_connexion
    ACTIONS LOGON;

AUDIT POLICY pol_suppression_commandes;
AUDIT POLICY pol_modification_prix;
-- Successful logons are far too many to keep; only the failures are audited.
AUDIT POLICY pol_echecs_connexion WHENEVER NOT SUCCESSFUL;

PROMPT === Policies defined
SET FEEDBACK OFF
SELECT policy_name, audit_option, object_schema, object_name
FROM audit_unified_policies
WHERE policy_name LIKE 'POL\_%' ESCAPE '\'
ORDER BY policy_name, object_name, audit_option;

PROMPT === Policies enabled
SELECT DISTINCT policy_name, success, failure
FROM audit_unified_enabled_policies
WHERE policy_name LIKE 'POL\_%' ESCAPE '\'
ORDER BY policy_name;
SET FEEDBACK ON

PROMPT
PROMPT --- Three audited actions, to prove each policy fires
ALTER SESSION SET CURRENT_SCHEMA = commerce;

-- A marker order: dated 2026, which the generated data set never reaches.
VARIABLE v_cmd NUMBER
DECLARE
    v_client clients.id_client%TYPE;
    v_prod   produits.id_produit%TYPE;
BEGIN
    SELECT MIN(id_client) INTO v_client FROM clients;
    SELECT MIN(id_produit) INTO v_prod  FROM produits;

    INSERT INTO commandes (id_client, date_commande, statut)
    VALUES (v_client, DATE '2026-01-01', 'EN_ATTENTE')
    RETURNING id_commande INTO :v_cmd;

    INSERT INTO lignes_commande (id_commande, id_produit, quantite, prix_unitaire)
    SELECT :v_cmd, id_produit, 1, prix_courant FROM produits WHERE id_produit = v_prod;
    COMMIT;
END;
/

PROMPT --- Action 1 and 2 : deleting the marker order and its line
DELETE FROM lignes_commande WHERE id_commande = :v_cmd;
DELETE FROM commandes WHERE id_commande = :v_cmd;
COMMIT;

PROMPT --- Action 3 : a price change, rolled back. The audit keeps it anyway,
PROMPT ---            because auditing records the attempt, not the outcome.
UPDATE produits SET prix_courant = prix_courant WHERE id_produit =
    (SELECT MIN(id_produit) FROM produits);
ROLLBACK;

PROMPT --- Action 4 : one failed login
WHENEVER OSERROR CONTINUE
HOST echo exit | sqlplus -L -S app_operateur/MotDePasseFaux9@&connexion_pdb || true
WHENEVER OSERROR EXIT FAILURE

-- Some releases queue audit records before writing them, and the trail would
-- look empty until they are flushed. FLUSH_UNIFIED_AUDIT_TRAIL does not exist
-- everywhere, so it is called through dynamic SQL, which resolves at run time
-- instead of refusing to compile: where the procedure is missing, records are
-- already written and there is nothing to flush.
BEGIN
    EXECUTE IMMEDIATE 'BEGIN DBMS_AUDIT_MGMT.FLUSH_UNIFIED_AUDIT_TRAIL; END;';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE = -6550 THEN
            DBMS_OUTPUT.PUT_LINE('FLUSH_UNIFIED_AUDIT_TRAIL absent: audit records are written immediately.');
        ELSE
            RAISE;
        END IF;
END;
/

PROMPT === What the trail recorded
SET FEEDBACK OFF
SELECT TO_CHAR(event_timestamp, 'YYYY-MM-DD HH24:MI:SS') AS event_time,
       dbusername, action_name, object_name, return_code,
       unified_audit_policies
FROM unified_audit_trail
WHERE unified_audit_policies LIKE 'POL\_%' ESCAPE '\'
  AND event_timestamp > SYSTIMESTAMP - INTERVAL '10' MINUTE
ORDER BY event_timestamp;

PROMPT === Who, when, from where, with which statement
-- This is what the subject asks to find after the incident of 06.
SELECT TO_CHAR(event_timestamp, 'YYYY-MM-DD HH24:MI:SS') AS event_time,
       dbusername, userhost, action_name, sql_text
FROM unified_audit_trail
WHERE unified_audit_policies LIKE 'POL\_SUPPRESSION%' ESCAPE '\'
  AND event_timestamp > SYSTIMESTAMP - INTERVAL '10' MINUTE
ORDER BY event_timestamp;
SET FEEDBACK ON

PROMPT
PROMPT ###########################################################
PROMPT # 5. What auditing costs
PROMPT ###########################################################
-- An insert into LIGNES_COMMANDE is NOT audited by the three policies above.
-- A fourth policy is added here on purpose, to measure what auditing a
-- high-frequency write costs, and it is removed straight after.
--
-- The lines are inserted one statement at a time, the way an application does
-- it. That is what makes the measurement meaningful: unified auditing writes
-- one record per statement, so a single bulk INSERT of 10 000 rows would leave
-- one trace and measure nothing.
--
-- The same 10 000 lines are inserted twice, over the same orders, without and
-- then with the policy.
--
-- Note for the performance measurements of part 3: when this script ends, the
-- three policies still enabled audit DELETE and UPDATE only. No INSERT and no
-- SELECT is audited, so the reference timings are not affected.

VARIABLE v_lignes      NUMBER
VARIABLE v_sans_audit  NUMBER
VARIABLE v_avec_audit  NUMBER
VARIABLE v_traces      NUMBER

PROMPT --- Preparing the orders that will carry the batch
DECLARE
    c_cible  CONSTANT PLS_INTEGER := 10000;
    v_prods  PLS_INTEGER;
    v_par    PLS_INTEGER;
    v_client clients.id_client%TYPE;
    v_cmd    commandes.id_commande%TYPE;
BEGIN
    SELECT COUNT(*) INTO v_prods FROM produits;
    SELECT MIN(id_client) INTO v_client FROM clients;

    -- One line per product and per order at most: the batch is spread over as
    -- many orders as the catalogue requires.
    v_par := LEAST(1000, v_prods);

    FOR i IN 1 .. CEIL(c_cible / v_par) LOOP
        INSERT INTO commandes (id_client, date_commande, statut)
        VALUES (v_client, DATE '2026-01-02', 'EN_ATTENTE')
        RETURNING id_commande INTO v_cmd;
    END LOOP;
    COMMIT;
    DBMS_OUTPUT.PUT_LINE('Commandes porteuses : ' || CEIL(c_cible / v_par) ||
                         ', ' || v_par || ' lignes chacune');
END;
/

PROMPT --- Pass 1 : without the insert policy
DECLARE
    v_debut NUMBER;
    v_pose  PLS_INTEGER := 0;
    v_par   PLS_INTEGER;
    v_prods PLS_INTEGER;
BEGIN
    SELECT COUNT(*) INTO v_prods FROM produits;
    v_par := LEAST(1000, v_prods);

    v_debut := DBMS_UTILITY.GET_TIME;
    FOR c IN (SELECT id_commande FROM commandes
              WHERE date_commande = DATE '2026-01-02' ORDER BY id_commande) LOOP
        FOR p IN (SELECT id_produit, prix_courant FROM produits
                  ORDER BY id_produit FETCH FIRST v_par ROWS ONLY) LOOP
            INSERT INTO lignes_commande (id_commande, id_produit, quantite, prix_unitaire)
            VALUES (c.id_commande, p.id_produit, 1, p.prix_courant);
            v_pose := v_pose + 1;
        END LOOP;
    END LOOP;
    COMMIT;
    :v_sans_audit := DBMS_UTILITY.GET_TIME - v_debut;
    :v_lignes := v_pose;
    DBMS_OUTPUT.PUT_LINE('Sans audit : ' || v_pose || ' lignes en ' ||
                         (:v_sans_audit / 100) || ' s');
END;
/

PROMPT --- Clearing the lines, keeping the orders, so both passes are identical
DELETE FROM lignes_commande
WHERE id_commande IN (SELECT id_commande FROM commandes
                      WHERE date_commande = DATE '2026-01-02');
COMMIT;

PROMPT --- Adding a policy on every insert into LIGNES_COMMANDE
CREATE AUDIT POLICY pol_insertion_lignes
    ACTIONS INSERT ON commerce.lignes_commande;
AUDIT POLICY pol_insertion_lignes;

PROMPT --- Pass 2 : with the insert policy
DECLARE
    v_debut NUMBER;
    v_pose  PLS_INTEGER := 0;
    v_par   PLS_INTEGER;
    v_prods PLS_INTEGER;
    v_avant PLS_INTEGER;
    v_apres PLS_INTEGER;

    -- Same guard as above: dynamic, so a missing procedure is a run-time
    -- condition to report, not a compilation failure that loses the block.
    PROCEDURE vider_la_file IS
    BEGIN
        EXECUTE IMMEDIATE 'BEGIN DBMS_AUDIT_MGMT.FLUSH_UNIFIED_AUDIT_TRAIL; END;';
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLCODE <> -6550 THEN RAISE; END IF;
    END vider_la_file;
BEGIN
    vider_la_file;
    SELECT COUNT(*) INTO v_avant FROM unified_audit_trail
    WHERE unified_audit_policies LIKE '%POL_INSERTION_LIGNES%';

    SELECT COUNT(*) INTO v_prods FROM produits;
    v_par := LEAST(1000, v_prods);

    v_debut := DBMS_UTILITY.GET_TIME;
    FOR c IN (SELECT id_commande FROM commandes
              WHERE date_commande = DATE '2026-01-02' ORDER BY id_commande) LOOP
        FOR p IN (SELECT id_produit, prix_courant FROM produits
                  ORDER BY id_produit FETCH FIRST v_par ROWS ONLY) LOOP
            INSERT INTO lignes_commande (id_commande, id_produit, quantite, prix_unitaire)
            VALUES (c.id_commande, p.id_produit, 1, p.prix_courant);
            v_pose := v_pose + 1;
        END LOOP;
    END LOOP;
    COMMIT;
    :v_avec_audit := DBMS_UTILITY.GET_TIME - v_debut;

    vider_la_file;
    SELECT COUNT(*) INTO v_apres FROM unified_audit_trail
    WHERE unified_audit_policies LIKE '%POL_INSERTION_LIGNES%';
    :v_traces := v_apres - v_avant;

    DBMS_OUTPUT.PUT_LINE('Avec audit : ' || v_pose || ' lignes en ' ||
                         (:v_avec_audit / 100) || ' s, ' ||
                         :v_traces || ' traces');
END;
/

PROMPT === Cost of auditing a high-frequency write
SET FEEDBACK OFF
SELECT :v_lignes AS lignes_inserees,
       ROUND(:v_sans_audit / 100, 2) AS sans_audit_s,
       ROUND(:v_avec_audit / 100, 2) AS avec_audit_s,
       :v_traces AS traces_produites
FROM dual;

PROMPT === Space used by the audit trail
SELECT ROUND(SUM(bytes) / 1024 / 1024, 2) AS aud_unified_mb
FROM dba_segments
WHERE segment_name LIKE 'AUD$UNIFIED%';
SET FEEDBACK ON

PROMPT --- Removing the insert policy: a write-heavy table is not worth auditing
NOAUDIT POLICY pol_insertion_lignes;
DROP AUDIT POLICY pol_insertion_lignes;

PROMPT --- Removing the two test batches, so the data set keeps its volumes
DELETE FROM commerce.lignes_commande
WHERE id_commande IN (SELECT id_commande FROM commerce.commandes
                      WHERE date_commande >= DATE '2026-01-01');
DELETE FROM commerce.commandes WHERE date_commande >= DATE '2026-01-01';
COMMIT;

PROMPT === Volumes restored
SET FEEDBACK OFF
SELECT (SELECT COUNT(*) FROM commerce.commandes) AS commandes,
       (SELECT COUNT(*) FROM commerce.lignes_commande) AS lignes
FROM dual;

PROMPT === Audit policies left enabled at the end of this script
SELECT DISTINCT policy_name, success, failure
FROM audit_unified_enabled_policies
WHERE policy_name LIKE 'POL\_%' ESCAPE '\'
ORDER BY policy_name;
SET FEEDBACK ON
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
