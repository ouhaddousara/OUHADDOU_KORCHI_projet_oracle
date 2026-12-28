-- Account policy, password complexity, PUBLIC privileges and SQL injection.
-- Each measure is followed by the test that demonstrates it.
--
-- Every measure is asserted: a forbidden operation that succeeds, or fails with
-- another error, stops the script and the master script. Statements that carry a
-- password run inside blocks, so that an error never echoes them.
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
BEGIN
    BEGIN
        EXECUTE IMMEDIATE 'ALTER USER app_operateur IDENTIFIED BY "motdepasse"';
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLCODE <> -28003 THEN
                RAISE_APPLICATION_ERROR(-20111,
                    'Test du mot de passe faible : erreur inattendue ' || SQLCODE);
            END IF;
            DBMS_OUTPUT.PUT_LINE('Refuse comme attendu :');
            DBMS_OUTPUT.PUT_LINE(DBMS_UTILITY.FORMAT_ERROR_STACK);
            RETURN;
    END;
    RAISE_APPLICATION_ERROR(-20102,
        'Operation interdite reussie : mot de passe faible accepte');
END;
/

PROMPT --- The declared password is set again
BEGIN
    EXECUTE IMMEDIATE
        'ALTER USER app_operateur IDENTIFIED BY "' || '&mdp_operateur' || '"';
    DBMS_OUTPUT.PUT_LINE('Mot de passe declare en place.');
EXCEPTION
    WHEN OTHERS THEN
        RAISE_APPLICATION_ERROR(-20110,
            'Mot de passe de app_operateur refuse (erreur ' || SQLCODE || ')');
END;
/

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

DECLARE
    v_statut dba_users.account_status%TYPE;
BEGIN
    SELECT account_status INTO v_statut FROM dba_users WHERE username = 'APP_OPERATEUR';
    IF v_statut NOT LIKE 'LOCKED%' THEN
        RAISE_APPLICATION_ERROR(-20102,
            'Operation interdite reussie : compte non verrouille apres cinq echecs');
    END IF;
END;
/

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

DECLARE
    v_count PLS_INTEGER;
BEGIN
    SELECT COUNT(*) INTO v_count FROM dba_users
    WHERE username = 'COMMERCE' AND authentication_type = 'NONE';
    IF v_count <> 1 THEN
        RAISE_APPLICATION_ERROR(-20112, 'COMMERCE peut s''authentifier.');
    END IF;

    SELECT COUNT(*) INTO v_count FROM dba_tab_privs
    WHERE grantee = 'PUBLIC' AND owner = 'COMMERCE';
    IF v_count > 0 THEN
        RAISE_APPLICATION_ERROR(-20113, 'Des objets COMMERCE sont accordes a PUBLIC.');
    END IF;
END;
/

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
PROMPT # 3. Personal data
PROMPT ###########################################################
-- Identifying columns name or reach a person directly. ID_CLIENT is a technical
-- key: it identifies nobody by itself but links every order of one customer.
-- REGION and DATE_INSCRIPTION are not sensitive on their own.
--
-- Transparent Data Encryption and Data Redaction are permitted on Oracle AI
-- Database Free (they are part of the Advanced Security option on Enterprise
-- Edition). Neither is enabled here: TDE needs a keystore to be configured and
-- protected, and would add no access control between database accounts, since it
-- protects the files and backups. Redaction masks values at query time for
-- users who do read the table, which no role of this project does.
ALTER SESSION SET CURRENT_SCHEMA = commerce;
COLUMN column_name FORMAT A20
COLUMN classement FORMAT A36

PROMPT === Classification of the columns of CLIENTS
SET FEEDBACK OFF
SELECT column_name,
       CASE
           WHEN column_name IN ('NOM', 'EMAIL', 'TELEPHONE', 'ADRESSE') THEN 'identifiante'
           WHEN column_name = 'ID_CLIENT' THEN 'identifiant technique (pseudonyme)'
           WHEN column_name IN ('REGION', 'DATE_INSCRIPTION') THEN 'non sensible'
           ELSE 'A CLASSER'
       END AS classement
FROM dba_tab_columns
WHERE owner = 'COMMERCE' AND table_name = 'CLIENTS'
ORDER BY column_id;
SET FEEDBACK ON

DECLARE
    v_count  PLS_INTEGER;
    v_total  PLS_INTEGER;
    v_uniques PLS_INTEGER;
BEGIN
    SELECT COUNT(*) INTO v_count FROM dba_tab_columns
    WHERE owner = 'COMMERCE' AND table_name = 'CLIENTS'
      AND column_name NOT IN ('ID_CLIENT', 'NOM', 'EMAIL', 'TELEPHONE', 'ADRESSE',
                              'REGION', 'DATE_INSCRIPTION');
    IF v_count > 0 THEN
        RAISE_APPLICATION_ERROR(-20114, 'Une colonne de CLIENTS n''est pas classee.');
    END IF;

    SELECT COUNT(*) INTO v_count FROM dba_tab_privs
    WHERE grantee = 'ROLE_REPORTING' AND owner = 'COMMERCE' AND table_name = 'CLIENTS';
    IF v_count > 0 THEN
        RAISE_APPLICATION_ERROR(-20102, 'Operation interdite : CLIENTS lisible par le reporting');
    END IF;

    -- Views built on CLIENTS and granted to reporting must not carry an
    -- identifying column name.
    SELECT COUNT(*) INTO v_count
    FROM dba_dependencies d
             JOIN dba_tab_privs p
                  ON p.owner = d.owner AND p.table_name = d.name
             JOIN dba_tab_columns c
                  ON c.owner = d.owner AND c.table_name = d.name
    WHERE d.owner = 'COMMERCE' AND d.type = 'VIEW'
      AND d.referenced_name = 'CLIENTS'
      AND p.grantee = 'ROLE_REPORTING'
      AND c.column_name IN ('NOM', 'EMAIL', 'TELEPHONE', 'ADRESSE');
    IF v_count > 0 THEN
        RAISE_APPLICATION_ERROR(-20102, 'Operation interdite : colonne identifiante exposee');
    END IF;
    DBMS_OUTPUT.PUT_LINE('Aucune colonne identifiante dans les vues de reporting.');

    -- The pseudonyms must be unique, and differ from an unsalted hash that
    -- anyone knowing an address could compute.
    SELECT COUNT(*), COUNT(DISTINCT v.email_hash),
           COUNT(CASE WHEN v.email_hash = RAWTOHEX(STANDARD_HASH(c.email, 'SHA256'))
                      THEN 1 END)
    INTO v_total, v_uniques, v_count
    FROM v_clients_anonymes v JOIN clients c ON c.id_client = v.id_client;
    DBMS_OUTPUT.PUT_LINE('Empreintes : ' || v_total || ', distinctes : ' || v_uniques ||
                         ', identiques a un hachage sans sel : ' || v_count);
    IF v_uniques <> v_total OR v_count > 0 THEN
        RAISE_APPLICATION_ERROR(-20115, 'Pseudonymisation incorrecte.');
    END IF;
END;
/

PROMPT
PROMPT ###########################################################
PROMPT # 4. SQL injection
PROMPT ###########################################################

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

-- Both print the number of customers found and the first five of them: the
-- injected case finds the whole table, far too long to print.
CREATE OR REPLACE PROCEDURE rechercher_clients_vulnerable(p_nom IN VARCHAR2)
    AUTHID DEFINER
AS
    v_sql    VARCHAR2(4000);
    v_cur    SYS_REFCURSOR;
    v_id     clients.id_client%TYPE;
    v_nom    clients.nom%TYPE;
    v_email  clients.email%TYPE;
    v_region clients.region%TYPE;
    v_count  PLS_INTEGER := 0;
BEGIN
    -- The value is concatenated into the statement: it is read as SQL.
    v_sql := 'SELECT id_client, nom, email, region FROM clients WHERE nom = ''' ||
             p_nom || ''' ORDER BY id_client';
    DBMS_OUTPUT.PUT_LINE('SQL execute : ' || v_sql);
    OPEN v_cur FOR v_sql;
    LOOP
        FETCH v_cur INTO v_id, v_nom, v_email, v_region;
        EXIT WHEN v_cur%NOTFOUND;
        v_count := v_count + 1;
        IF v_count <= 5 THEN
            DBMS_OUTPUT.PUT_LINE('  ' || v_id || ' | ' || v_nom || ' | ' ||
                                 v_email || ' | ' || v_region);
        END IF;
    END LOOP;
    CLOSE v_cur;
    DBMS_OUTPUT.PUT_LINE('Clients renvoyes : ' || v_count);
END rechercher_clients_vulnerable;
/

CREATE OR REPLACE PROCEDURE rechercher_clients(p_nom IN VARCHAR2)
    AUTHID DEFINER
AS
    v_sql    VARCHAR2(4000);
    v_cur    SYS_REFCURSOR;
    v_id     clients.id_client%TYPE;
    v_nom    clients.nom%TYPE;
    v_email  clients.email%TYPE;
    v_region clients.region%TYPE;
    v_count  PLS_INTEGER := 0;
BEGIN
    -- The statement is fixed; the value travels beside it as a bind variable
    -- and is only ever compared, never parsed.
    v_sql := 'SELECT id_client, nom, email, region FROM clients WHERE nom = :nom' ||
             ' ORDER BY id_client';
    DBMS_OUTPUT.PUT_LINE('SQL execute : ' || v_sql);
    OPEN v_cur FOR v_sql USING p_nom;
    LOOP
        FETCH v_cur INTO v_id, v_nom, v_email, v_region;
        EXIT WHEN v_cur%NOTFOUND;
        v_count := v_count + 1;
        IF v_count <= 5 THEN
            DBMS_OUTPUT.PUT_LINE('  ' || v_id || ' | ' || v_nom || ' | ' ||
                                 v_email || ' | ' || v_region);
        END IF;
    END LOOP;
    CLOSE v_cur;
    DBMS_OUTPUT.PUT_LINE('Clients renvoyes : ' || v_count);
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
PROMPT --- CASE 2 : the injected value. The vulnerable version returns everyone,
PROMPT ---          the corrected one reads it as a name and finds nobody
-- The output of each call is read back to check the number it reports.
DECLARE
    c_injection CONSTANT VARCHAR2(20) := 'x'' OR ''1''=''1';
    v_total PLS_INTEGER;
    v_vuln  PLS_INTEGER;
    v_sain  PLS_INTEGER;

    FUNCTION appeler(p_procedure IN VARCHAR2, p_nom IN VARCHAR2) RETURN PLS_INTEGER IS
        v_lignes DBMS_OUTPUT.CHARARR;
        v_nb     INTEGER := 100;
        v_res    PLS_INTEGER;
    BEGIN
        EXECUTE IMMEDIATE 'BEGIN ' || p_procedure || '(:1); END;' USING p_nom;
        DBMS_OUTPUT.GET_LINES(v_lignes, v_nb);
        DBMS_OUTPUT.PUT_LINE('--- ' || p_procedure);
        FOR i IN 1 .. v_nb LOOP
            DBMS_OUTPUT.PUT_LINE(v_lignes(i));
            IF v_lignes(i) LIKE 'Clients renvoyes : %' THEN
                v_res := TO_NUMBER(SUBSTR(v_lignes(i), INSTR(v_lignes(i), ':') + 2));
            END IF;
        END LOOP;
        RETURN v_res;
    END appeler;
BEGIN
    SELECT COUNT(*) INTO v_total FROM clients;

    v_vuln := appeler('rechercher_clients_vulnerable', '&nom_reel');
    v_sain := appeler('rechercher_clients', '&nom_reel');
    IF v_vuln IS NULL OR v_vuln = 0 OR v_sain <> v_vuln THEN
        RAISE_APPLICATION_ERROR(-20116, 'Les deux versions divergent sur un nom ordinaire.');
    END IF;

    v_vuln := appeler('rechercher_clients_vulnerable', c_injection);
    v_sain := appeler('rechercher_clients', c_injection);
    IF v_vuln <> v_total THEN
        RAISE_APPLICATION_ERROR(-20117, 'L''injection n''est pas demontree.');
    END IF;
    IF v_sain <> 0 THEN
        RAISE_APPLICATION_ERROR(-20102,
            'Operation interdite reussie : injection dans la version corrigee');
    END IF;
END;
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
WHENEVER SQLERROR EXIT FAILURE ROLLBACK

PROMPT --- Allowed: the corrected version
BEGIN commerce.rechercher_clients('x'' OR ''1''=''1'); END;
/

PROMPT --- Denied: the vulnerable version (expected PLS-00201 / ORA-06550)
BEGIN
    BEGIN
        EXECUTE IMMEDIATE
            'BEGIN commerce.rechercher_clients_vulnerable(:1); END;'
            USING 'x'' OR ''1''=''1';
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLCODE <> -6550 THEN
                RAISE_APPLICATION_ERROR(-20101, 'Erreur inattendue ' || SQLERRM);
            END IF;
            DBMS_OUTPUT.PUT_LINE('Refuse comme attendu : ' || SQLERRM);
            RETURN;
    END;
    RAISE_APPLICATION_ERROR(-20102,
        'Operation interdite reussie : version vulnerable executable par l''operateur');
END;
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

PROMPT === Nothing was written: customers unchanged
SELECT COUNT(*) AS clients FROM commerce.clients;

PROMPT
PROMPT ###########################################################
PROMPT # 5. Unified audit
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
COLUMN unified_audit_policies FORMAT A40
COLUMN parameter FORMAT A20
COLUMN value FORMAT A10

PROMPT === Is unified auditing in pure mode?
-- FALSE means mixed mode: the policies below still work, but the legacy
-- AUDIT_TRAIL parameter is also in force.
SET FEEDBACK OFF
SELECT parameter, value FROM v$option WHERE parameter = 'Unified Auditing';
SET FEEDBACK ON

-- Start of this run: the trail keeps the records of earlier runs, among them the
-- 10 000 inserts of the cost measurement, which must not be listed again.
VARIABLE debut_audit VARCHAR2(30)
BEGIN
    :debut_audit := TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS.FF3');
END;
/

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
-- SQL_TEXT is a CLOB: SQL*Plus cuts it at 80 characters by default.
SET LONG 4000 LONGCHUNKSIZE 4000
SELECT TO_CHAR(event_timestamp, 'YYYY-MM-DD HH24:MI:SS') AS event_time,
       dbusername, action_name, object_name, return_code,
       unified_audit_policies
FROM unified_audit_trail
-- A record lists every policy that matched it, in no guaranteed order: a failed
-- logon also carries an Oracle policy, so the name is searched anywhere.
WHERE INSTR(unified_audit_policies, 'POL_') > 0
  AND event_timestamp >= TO_TIMESTAMP(:debut_audit, 'YYYY-MM-DD HH24:MI:SS.FF3')
ORDER BY event_timestamp;

PROMPT === Who, when, from where, with which statement
-- This is what the subject asks to find after the incident of 06.
SELECT TO_CHAR(event_timestamp, 'YYYY-MM-DD HH24:MI:SS') AS event_time,
       dbusername, userhost, action_name, sql_text
FROM unified_audit_trail
WHERE INSTR(unified_audit_policies, 'POL_SUPPRESSION_COMMANDES') > 0
  AND event_timestamp >= TO_TIMESTAMP(:debut_audit, 'YYYY-MM-DD HH24:MI:SS.FF3')
ORDER BY event_timestamp;
SET FEEDBACK ON

DECLARE
    PROCEDURE exiger(p_politique IN VARCHAR2, p_minimum IN PLS_INTEGER) IS
        v_count PLS_INTEGER;
    BEGIN
        SELECT COUNT(*) INTO v_count FROM unified_audit_trail
        WHERE INSTR(unified_audit_policies, p_politique) > 0
          AND event_timestamp >= TO_TIMESTAMP(:debut_audit, 'YYYY-MM-DD HH24:MI:SS.FF3');
        DBMS_OUTPUT.PUT_LINE(p_politique || ' : ' || v_count || ' trace(s)');
        IF v_count < p_minimum THEN
            RAISE_APPLICATION_ERROR(-20118, 'Politique sans trace : ' || p_politique);
        END IF;
    END exiger;
BEGIN
    exiger('POL_SUPPRESSION_COMMANDES', 2);
    exiger('POL_MODIFICATION_PRIX', 1);
    exiger('POL_ECHECS_CONNEXION', 1);
END;
/

PROMPT
PROMPT ###########################################################
PROMPT # 6. What auditing costs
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
-- The performance measurements of part 3 run before this script, so none of
-- these policies is active while they are taken (see run_all.sql).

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
