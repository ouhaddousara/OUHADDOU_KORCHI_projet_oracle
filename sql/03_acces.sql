-- Roles, reporting views, order API and test accounts.
-- Least privilege: no ANY system privilege, no direct write on the tables, and
-- no quota for the test accounts, which therefore cannot create any segment.
-- Re-runnable: roles, accounts and objects are dropped before being recreated.
@@_session.sql
@@_mots_de_passe.sql
SET DEFINE ON
SET VERIFY OFF
ALTER SESSION SET CURRENT_SCHEMA = commerce;

-- ---------------------------------------------------------------------------
-- 1. Reporting views
-- ---------------------------------------------------------------------------
-- The reporting role never reaches a table: it reads these views only. They
-- expose exactly the columns the three reference queries need, which keeps the
-- identifying columns of CLIENTS (nom, email, telephone, adresse) out of reach.

CREATE OR REPLACE VIEW v_commandes AS
SELECT id_commande, id_client, date_commande, statut
FROM commandes;

CREATE OR REPLACE VIEW v_lignes AS
SELECT id_commande, id_produit, quantite, prix_unitaire
FROM lignes_commande;

CREATE OR REPLACE VIEW v_produits AS
SELECT id_produit, id_categorie, nom, prix_courant
FROM produits;

CREATE OR REPLACE VIEW v_categories AS
SELECT id_categorie, nom
FROM categories;

-- Pseudonymised: the hash identifies a customer across queries without
-- disclosing the address. A plain hash of an e-mail can be reversed by hashing
-- candidate addresses, so a random salt is mixed in. The salt lives in a package
-- body, which a grantee of the view cannot read; written in the view itself it
-- would show in ALL_VIEWS. It is drawn again at every run of this script, so the
-- pseudonyms are stable until then only. Region is kept for the VPD extension.
CREATE OR REPLACE PACKAGE pkg_pseudonyme AUTHID DEFINER AS
    FUNCTION empreinte(p_valeur IN VARCHAR2) RETURN VARCHAR2;
END pkg_pseudonyme;
/

DECLARE
    v_sel VARCHAR2(64) := RAWTOHEX(DBMS_CRYPTO.RANDOMBYTES(32));
BEGIN
    EXECUTE IMMEDIATE
        'CREATE OR REPLACE PACKAGE BODY commerce.pkg_pseudonyme AS
             FUNCTION empreinte(p_valeur IN VARCHAR2) RETURN VARCHAR2 IS
                 v_empreinte VARCHAR2(64);
             BEGIN
                 SELECT RAWTOHEX(STANDARD_HASH(''' || v_sel || ''' || p_valeur, ''SHA256''))
                 INTO v_empreinte FROM dual;
                 RETURN v_empreinte;
             END empreinte;
         END pkg_pseudonyme;';
END;
/

SHOW ERRORS PACKAGE BODY pkg_pseudonyme

-- The function runs with the rights of the view owner: the reporting role needs
-- no privilege on the package.
CREATE OR REPLACE VIEW v_clients_anonymes AS
SELECT id_client,
       CAST(pkg_pseudonyme.empreinte(email) AS VARCHAR2(64)) AS email_hash,
       region
FROM clients;

-- ---------------------------------------------------------------------------
-- 2. Order API
-- ---------------------------------------------------------------------------
-- The operator never writes to the tables directly. This package is the only
-- way in, which is what guarantees the historical price: the unit price is read
-- from PRODUITS, never supplied by the caller.
-- AUTHID DEFINER: the package runs with the privileges of COMMERCE, its owner,
-- so the caller needs EXECUTE on the package and nothing at all on the tables.
-- The package never commits; the caller owns its transaction.

CREATE OR REPLACE PACKAGE pkg_commande AUTHID DEFINER AS
    FUNCTION creer_commande(p_id_client IN NUMBER) RETURN NUMBER;

    PROCEDURE ajouter_ligne(p_id_commande IN NUMBER,
                            p_id_produit  IN NUMBER,
                            p_quantite    IN NUMBER);

    PROCEDURE changer_statut(p_id_commande IN NUMBER,
                             p_statut      IN VARCHAR2);
END pkg_commande;
/

CREATE OR REPLACE PACKAGE BODY pkg_commande AS

    FUNCTION creer_commande(p_id_client IN NUMBER) RETURN NUMBER IS
        v_id_commande commandes.id_commande%TYPE;
        v_exists      PLS_INTEGER;
    BEGIN
        SELECT COUNT(*) INTO v_exists
        FROM clients WHERE id_client = p_id_client;

        IF v_exists = 0 THEN
            RAISE_APPLICATION_ERROR(-20001, 'Client inconnu : ' || p_id_client);
        END IF;

        INSERT INTO commandes (id_client, date_commande, statut)
        VALUES (p_id_client, SYSDATE, 'EN_ATTENTE')
        RETURNING id_commande INTO v_id_commande;

        RETURN v_id_commande;
    END creer_commande;

    PROCEDURE ajouter_ligne(p_id_commande IN NUMBER,
                            p_id_produit  IN NUMBER,
                            p_quantite    IN NUMBER) IS
        v_prix   produits.prix_courant%TYPE;
        v_statut commandes.statut%TYPE;
    BEGIN
        BEGIN
            -- Locked so that the status cannot change before the line is written.
            SELECT statut INTO v_statut
            FROM commandes WHERE id_commande = p_id_commande
            FOR UPDATE;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20002, 'Commande inconnue : ' || p_id_commande);
        END;

        -- Lines are only added while the order is still open.
        IF v_statut <> 'EN_ATTENTE' THEN
            RAISE_APPLICATION_ERROR(-20003,
                'Commande ' || p_id_commande || ' au statut ' || v_statut ||
                ' : ajout de ligne refuse');
        END IF;

        -- The applied price comes from the catalogue, not from the caller.
        BEGIN
            SELECT prix_courant INTO v_prix
            FROM produits WHERE id_produit = p_id_produit;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20004, 'Produit inconnu : ' || p_id_produit);
        END;

        INSERT INTO lignes_commande (id_commande, id_produit, quantite, prix_unitaire)
        VALUES (p_id_commande, p_id_produit, p_quantite, v_prix);
    END ajouter_ligne;

    -- Allowed transitions:
    --   EN_ATTENTE -> PAYEE -> EXPEDIEE -> LIVREE
    --   EN_ATTENTE or PAYEE -> ANNULEE
    -- LIVREE and ANNULEE are final. An order without lines can only be cancelled.
    PROCEDURE changer_statut(p_id_commande IN NUMBER,
                             p_statut      IN VARCHAR2) IS
        v_actuel commandes.statut%TYPE;
        v_lignes PLS_INTEGER;
    BEGIN
        -- Checked here as well as by CK_COMMANDES_STATUT, to return a message
        -- the application can show instead of ORA-02290.
        IF p_statut IS NULL OR p_statut NOT IN
           ('EN_ATTENTE', 'PAYEE', 'EXPEDIEE', 'LIVREE', 'ANNULEE') THEN
            RAISE_APPLICATION_ERROR(-20005, 'Statut invalide : ' || p_statut);
        END IF;

        BEGIN
            SELECT statut INTO v_actuel
            FROM commandes WHERE id_commande = p_id_commande
            FOR UPDATE;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20002, 'Commande inconnue : ' || p_id_commande);
        END;

        IF NOT (   (v_actuel = 'EN_ATTENTE' AND p_statut IN ('PAYEE', 'ANNULEE'))
                OR (v_actuel = 'PAYEE'      AND p_statut IN ('EXPEDIEE', 'ANNULEE'))
                OR (v_actuel = 'EXPEDIEE'   AND p_statut = 'LIVREE')) THEN
            RAISE_APPLICATION_ERROR(-20006,
                'Transition refusee : ' || v_actuel || ' -> ' || p_statut);
        END IF;

        IF p_statut <> 'ANNULEE' THEN
            SELECT COUNT(*) INTO v_lignes
            FROM lignes_commande WHERE id_commande = p_id_commande AND ROWNUM = 1;

            IF v_lignes = 0 THEN
                RAISE_APPLICATION_ERROR(-20007,
                    'Commande ' || p_id_commande || ' sans ligne : statut ' ||
                    p_statut || ' refuse');
            END IF;
        END IF;

        UPDATE commandes SET statut = p_statut
        WHERE id_commande = p_id_commande;
    END changer_statut;

END pkg_commande;
/

SHOW ERRORS

-- ---------------------------------------------------------------------------
-- 3. Roles
-- ---------------------------------------------------------------------------

DECLARE
    PROCEDURE drop_role(p_name IN VARCHAR2) IS
        v_count PLS_INTEGER;
    BEGIN
        SELECT COUNT(*) INTO v_count FROM dba_roles WHERE role = p_name;
        IF v_count > 0 THEN
            EXECUTE IMMEDIATE 'DROP ROLE ' || p_name;
        END IF;
    END drop_role;
BEGIN
    -- Dropping a role revokes it from every account that held it.
    drop_role('ROLE_OPERATEUR');
    drop_role('ROLE_REPORTING');
END;
/

CREATE ROLE role_operateur;
CREATE ROLE role_reporting;

-- Operator: reads the catalogue and the customers it serves, and writes only
-- through the package. No UPDATE on PRODUITS, so prices cannot be changed; no
-- DELETE on COMMANDES; no system privilege, so no object can be created.
GRANT SELECT ON commerce.clients    TO role_operateur;
GRANT SELECT ON commerce.produits   TO role_operateur;
GRANT SELECT ON commerce.categories TO role_operateur;
GRANT SELECT ON commerce.commandes  TO role_operateur;
GRANT SELECT ON commerce.lignes_commande TO role_operateur;
GRANT EXECUTE ON commerce.pkg_commande   TO role_operateur;

-- Reporting: the five views, read only. Nothing else, not one table.
GRANT SELECT ON commerce.v_commandes        TO role_reporting;
GRANT SELECT ON commerce.v_lignes           TO role_reporting;
GRANT SELECT ON commerce.v_produits         TO role_reporting;
GRANT SELECT ON commerce.v_categories       TO role_reporting;
GRANT SELECT ON commerce.v_clients_anonymes TO role_reporting;

-- ---------------------------------------------------------------------------
-- 4. Test accounts
-- ---------------------------------------------------------------------------
-- No quota anywhere: neither account can create a segment, even if it somehow
-- obtained CREATE TABLE. CREATE SESSION is granted directly, not through the
-- CONNECT role, so the whole privilege set stays visible in one place.

DECLARE
    PROCEDURE drop_user(p_name IN VARCHAR2) IS
        v_count PLS_INTEGER;
    BEGIN
        SELECT COUNT(*) INTO v_count FROM dba_users WHERE username = p_name;
        IF v_count > 0 THEN
            EXECUTE IMMEDIATE 'DROP USER ' || p_name || ' CASCADE';
        END IF;
    END drop_user;
BEGIN
    drop_user('APP_OPERATEUR');
    drop_user('APP_REPORTING');
END;
/

-- Each account is created inside a block: if CREATE USER fails, SQL*Plus would
-- otherwise echo the statement, password included. Only the error code is kept.
DECLARE
    PROCEDURE creer(p_nom IN VARCHAR2, p_mot_de_passe IN VARCHAR2) IS
    BEGIN
        EXECUTE IMMEDIATE
            'CREATE USER ' || p_nom || ' IDENTIFIED BY "' || p_mot_de_passe || '"' ||
            ' DEFAULT TABLESPACE users TEMPORARY TABLESPACE temp';
    EXCEPTION
        WHEN OTHERS THEN
            RAISE_APPLICATION_ERROR(-20110,
                'Creation de ' || p_nom || ' refusee (erreur ' || SQLCODE || ')');
    END creer;
BEGIN
    creer('app_operateur', '&mdp_operateur');
    creer('app_reporting', '&mdp_reporting');
END;
/

GRANT CREATE SESSION TO app_operateur;
GRANT role_operateur TO app_operateur;
GRANT CREATE SESSION TO app_reporting;
GRANT role_reporting TO app_reporting;

-- ---------------------------------------------------------------------------
-- 5. Privilege matrix as actually stored
-- ---------------------------------------------------------------------------
SET FEEDBACK OFF
COLUMN grantee    FORMAT A14
COLUMN role       FORMAT A16
COLUMN owner      FORMAT A10
COLUMN table_name FORMAT A20
COLUMN privilege  FORMAT A10
COLUMN granted_role FORMAT A16
COLUMN username   FORMAT A14
COLUMN account_status FORMAT A16
COLUMN profile    FORMAT A14

PROMPT === Object privileges held by each role
SELECT grantee, owner, table_name, privilege
FROM dba_tab_privs
WHERE grantee IN ('ROLE_OPERATEUR', 'ROLE_REPORTING')
ORDER BY grantee, table_name, privilege;

PROMPT === System privileges held by the roles and the test accounts
-- Expected: CREATE SESSION only, and no privilege whose name contains ANY.
SELECT grantee, privilege, admin_option
FROM dba_sys_privs
WHERE grantee IN ('ROLE_OPERATEUR', 'ROLE_REPORTING', 'APP_OPERATEUR', 'APP_REPORTING')
ORDER BY grantee, privilege;

PROMPT === Roles granted to the test accounts
SELECT grantee, granted_role, default_role
FROM dba_role_privs
WHERE grantee IN ('APP_OPERATEUR', 'APP_REPORTING')
ORDER BY grantee;

PROMPT === Test accounts
SELECT username, account_status, profile, default_tablespace
FROM dba_users
WHERE username IN ('APP_OPERATEUR', 'APP_REPORTING')
ORDER BY username;

PROMPT === Quotas held by the test accounts (expected: no rows)
SELECT username, tablespace_name, max_bytes
FROM dba_ts_quotas
WHERE username IN ('APP_OPERATEUR', 'APP_REPORTING');
SET FEEDBACK 6
