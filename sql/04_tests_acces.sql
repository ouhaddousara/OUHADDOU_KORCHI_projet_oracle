-- Proves the privilege matrix of 03_acces.sql by logging in with each test
-- account: for every role, operations that must succeed and operations that
-- must fail, with the Oracle error they raise.
--
-- Every refusal is checked: the statement runs inside a block that expects one
-- precise error code. A forbidden operation that succeeds, or fails for another
-- reason, stops the script, and with it the master script. So does an allowed
-- operation that fails.
--
-- On 23ai a missing OBJECT privilege raises ORA-41900, which names the exact
-- privilege; a missing SYSTEM privilege still raises ORA-01031.
--
-- The script writes nothing durable. The denied CREATE TABLE is run before the
-- order is created on purpose: DDL commits the pending transaction, failed or
-- not, which would make the test order permanent despite the ROLLBACK. The
-- final cleanup is the safety net for a run interrupted midway.
@@_session.sql
@@_mots_de_passe.sql
SET DEFINE ON
SET VERIFY OFF
SET FEEDBACK ON
SET TAB OFF
COLUMN connected_as FORMAT A16
COLUMN container FORMAT A14
COLUMN nom FORMAT A28
COLUMN mois FORMAT A8
COLUMN categorie FORMAT A22
COLUMN email_hash FORMAT A64
COLUMN region FORMAT A14

PROMPT
PROMPT ###########################################################
PROMPT # Orders before the tests
PROMPT ###########################################################
VARIABLE v_avant NUMBER
BEGIN
    SELECT COUNT(*) INTO :v_avant FROM commerce.commandes;
END;
/
SELECT :v_avant AS commandes_avant FROM dual;

PROMPT
PROMPT ###########################################################
PROMPT # ROLE_OPERATEUR
PROMPT ###########################################################
CONNECT app_operateur/&mdp_operateur@&connexion_pdb

-- Safety guard: if the connection did not switch accounts, stop now rather
-- than run the tests below with administrator privileges.
WHENEVER SQLERROR EXIT FAILURE
BEGIN
    IF USER <> 'APP_OPERATEUR' THEN
        RAISE_APPLICATION_ERROR(-20100, 'Connexion inattendue : ' || USER);
    END IF;
END;
/
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
SET SERVEROUTPUT ON SIZE UNLIMITED

SELECT USER AS connected_as,
       SYS_CONTEXT('USERENV', 'CON_NAME') AS container
FROM dual;

VARIABLE v_client  NUMBER
VARIABLE v_produit NUMBER
VARIABLE v_cmd     NUMBER
BEGIN
    SELECT MIN(id_client)  INTO :v_client  FROM commerce.clients;
    SELECT MIN(id_produit) INTO :v_produit FROM commerce.produits;
END;
/

PROMPT
PROMPT --- ALLOWED 1 : read the customers
SELECT COUNT(*) AS clients FROM commerce.clients;

PROMPT
PROMPT --- ALLOWED 2 : read the catalogue
SELECT p.id_produit, p.nom, p.prix_courant
FROM commerce.produits p
WHERE p.id_produit = :v_produit;

PROMPT
DECLARE
    PROCEDURE refus(p_titre IN VARCHAR2, p_code IN PLS_INTEGER,
                    p_sql IN VARCHAR2, p_nettoyage IN VARCHAR2 DEFAULT NULL) IS
    BEGIN
        DBMS_OUTPUT.PUT_LINE('--- ' || p_titre);
        DBMS_OUTPUT.PUT_LINE('    ' || p_sql);
        BEGIN
            EXECUTE IMMEDIATE p_sql;
        EXCEPTION
            WHEN OTHERS THEN
                IF SQLCODE <> p_code THEN
                    RAISE_APPLICATION_ERROR(-20101,
                        p_titre || ' : erreur inattendue ' || SQLERRM);
                END IF;
                DBMS_OUTPUT.PUT_LINE('    Refuse comme attendu : ' || SQLERRM);
                RETURN;
        END;
        -- Reached only if the statement went through: undo it, then fail.
        ROLLBACK;
        IF p_nettoyage IS NOT NULL THEN
            EXECUTE IMMEDIATE p_nettoyage;
        END IF;
        RAISE_APPLICATION_ERROR(-20102, 'Operation interdite reussie : ' || p_titre);
    END refus;
BEGIN
    refus('DENIED 1 : change a product price', -41900,
          'UPDATE commerce.produits SET prix_courant = prix_courant * 2 WHERE ROWNUM = 1');
    refus('DENIED 2 : delete an order', -41900,
          'DELETE FROM commerce.commandes WHERE id_commande = -1');
    refus('DENIED 3 : insert an order without the package', -41900,
          'INSERT INTO commerce.commandes (id_client) VALUES (1)');
    refus('DENIED 4 : write an arbitrary unit price', -41900,
          'INSERT INTO commerce.lignes_commande (id_commande, id_produit, quantite, prix_unitaire) VALUES (-1, -1, 1, 0.01)');
    refus('DENIED 5 : create an object (a system privilege)', -1031,
          'CREATE TABLE t_operateur (x NUMBER)', 'DROP TABLE t_operateur PURGE');
END;
/

PROMPT
PROMPT --- ALLOWED 3 : create an order through PKG_COMMANDE
BEGIN
    :v_cmd := commerce.pkg_commande.creer_commande(:v_client);
END;
/
PRINT v_cmd

PROMPT
PROMPT --- ALLOWED 4 : add a line; the unit price comes from the catalogue
BEGIN
    commerce.pkg_commande.ajouter_ligne(:v_cmd, :v_produit, 3);
END;
/
SELECT l.id_commande, l.id_produit, l.quantite, l.prix_unitaire
FROM commerce.lignes_commande l
WHERE l.id_commande = :v_cmd;

PROMPT
PROMPT --- ALLOWED 5 : change the status of the order
BEGIN
    commerce.pkg_commande.changer_statut(:v_cmd, 'PAYEE');
END;
/
SELECT id_commande, statut FROM commerce.commandes WHERE id_commande = :v_cmd;

PROMPT
PROMPT --- Refused by the business rules of PKG_COMMANDE
DECLARE
    v_vide NUMBER;

    PROCEDURE refus(p_titre IN VARCHAR2, p_code IN PLS_INTEGER,
                    p_id IN NUMBER, p_statut IN VARCHAR2) IS
    BEGIN
        DBMS_OUTPUT.PUT_LINE('--- ' || p_titre);
        BEGIN
            commerce.pkg_commande.changer_statut(p_id, p_statut);
        EXCEPTION
            WHEN OTHERS THEN
                IF SQLCODE <> p_code THEN
                    RAISE_APPLICATION_ERROR(-20101,
                        p_titre || ' : erreur inattendue ' || SQLERRM);
                END IF;
                DBMS_OUTPUT.PUT_LINE('    Refuse comme attendu : ' || SQLERRM);
                RETURN;
        END;
        ROLLBACK;
        RAISE_APPLICATION_ERROR(-20102, 'Operation interdite reussie : ' || p_titre);
    END refus;
BEGIN
    refus('DENIED 6 : forbidden transition, PAYEE to LIVREE', -20006,
          :v_cmd, 'LIVREE');
    refus('DENIED 7 : forbidden transition, PAYEE back to EN_ATTENTE', -20006,
          :v_cmd, 'EN_ATTENTE');
    v_vide := commerce.pkg_commande.creer_commande(:v_client);
    refus('DENIED 8 : pay an order that has no line', -20007, v_vide, 'PAYEE');
END;
/

PROMPT
PROMPT --- The order created above is not kept
ROLLBACK;

PROMPT
PROMPT ###########################################################
PROMPT # ROLE_REPORTING
PROMPT ###########################################################
CONNECT app_reporting/&mdp_reporting@&connexion_pdb

WHENEVER SQLERROR EXIT FAILURE
BEGIN
    IF USER <> 'APP_REPORTING' THEN
        RAISE_APPLICATION_ERROR(-20100, 'Connexion inattendue : ' || USER);
    END IF;
END;
/
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
SET SERVEROUTPUT ON SIZE UNLIMITED

SELECT USER AS connected_as,
       SYS_CONTEXT('USERENV', 'CON_NAME') AS container
FROM dual;

PROMPT
PROMPT --- ALLOWED 1 : read the order view
SELECT COUNT(*) AS commandes FROM commerce.v_commandes;

PROMPT
PROMPT --- ALLOWED 2 : the dashboard query (R2), on views only
SELECT TO_CHAR(TRUNC(c.date_commande, 'MM'), 'YYYY-MM') AS mois,
       cat.nom AS categorie,
       ROUND(SUM(l.quantite * l.prix_unitaire), 2) AS ventes
FROM commerce.v_commandes c
         JOIN commerce.v_lignes l     ON l.id_commande = c.id_commande
         JOIN commerce.v_produits p   ON p.id_produit = l.id_produit
         JOIN commerce.v_categories cat ON cat.id_categorie = p.id_categorie
WHERE c.date_commande >= DATE '2025-01-01'
  AND c.date_commande <  DATE '2025-02-01'
  AND c.statut <> 'ANNULEE'
GROUP BY TRUNC(c.date_commande, 'MM'), cat.nom
ORDER BY mois, categorie
FETCH FIRST 5 ROWS ONLY;

PROMPT
PROMPT --- ALLOWED 3 : customers, pseudonymised
SELECT id_client, email_hash, region
FROM commerce.v_clients_anonymes
WHERE ROWNUM <= 3;

PROMPT
DECLARE
    v_sources PLS_INTEGER;

    PROCEDURE refus(p_titre IN VARCHAR2, p_code IN PLS_INTEGER, p_sql IN VARCHAR2) IS
    BEGIN
        DBMS_OUTPUT.PUT_LINE('--- ' || p_titre);
        DBMS_OUTPUT.PUT_LINE('    ' || p_sql);
        BEGIN
            EXECUTE IMMEDIATE p_sql;
        EXCEPTION
            WHEN OTHERS THEN
                IF SQLCODE <> p_code THEN
                    RAISE_APPLICATION_ERROR(-20101,
                        p_titre || ' : erreur inattendue ' || SQLERRM);
                END IF;
                DBMS_OUTPUT.PUT_LINE('    Refuse comme attendu : ' || SQLERRM);
                RETURN;
        END;
        ROLLBACK;
        RAISE_APPLICATION_ERROR(-20102, 'Operation interdite reussie : ' || p_titre);
    END refus;
BEGIN
    -- A SELECT run without INTO is only parsed, which is where privileges and
    -- column names are checked: that is enough to prove the refusal.
    refus('DENIED 1 : read the CLIENTS table directly', -942,
          'SELECT COUNT(*) FROM commerce.clients');
    refus('DENIED 2 : read the COMMANDES table directly', -942,
          'SELECT COUNT(*) FROM commerce.commandes');
    refus('DENIED 3 : read an identifying column', -904,
          'SELECT email FROM commerce.v_clients_anonymes WHERE ROWNUM = 1');
    refus('DENIED 4 : insert through a view', -41900,
          'INSERT INTO commerce.v_commandes (id_commande, id_client, date_commande, statut) VALUES (-1, 1, SYSDATE, ''EN_ATTENTE'')');
    refus('DENIED 5 : update a price through a view', -41900,
          'UPDATE commerce.v_produits SET prix_courant = 1 WHERE id_produit = 1');
    refus('DENIED 6 : delete through a view', -41900,
          'DELETE FROM commerce.v_lignes WHERE id_commande = 1');
    refus('DENIED 7 : call the pseudonymisation function', -6550,
          'DECLARE v VARCHAR2(64); BEGIN v := commerce.pkg_pseudonyme.empreinte(''x''); END;');

    SELECT COUNT(*) INTO v_sources FROM all_source
    WHERE owner = 'COMMERCE' AND name = 'PKG_PSEUDONYME';
    IF v_sources > 0 THEN
        RAISE_APPLICATION_ERROR(-20102, 'Operation interdite reussie : lire le sel');
    END IF;
    DBMS_OUTPUT.PUT_LINE('--- DENIED 8 : read the salt, ALL_SOURCE shows 0 lines');
END;
/

PROMPT
PROMPT ###########################################################
PROMPT # Back to the administrator
PROMPT ###########################################################
CONNECT / AS SYSDBA
@@_session.sql
SET DEFINE ON
SET SERVEROUTPUT ON SIZE UNLIMITED

-- Safety net. The generated data set stops on 2025-12-31, so any order dated
-- 2026 or later was written by a test run, not by the generator. A run stopped
-- midway leaves one behind; this removes it and makes the script re-runnable.
PROMPT === Removing any order left behind by a test run
DELETE FROM commerce.lignes_commande
WHERE id_commande IN (SELECT id_commande FROM commerce.commandes
                      WHERE date_commande >= DATE '2026-01-01');
DELETE FROM commerce.commandes WHERE date_commande >= DATE '2026-01-01';
COMMIT;

PROMPT === Orders after the tests: the count must match the one above
DECLARE
    v_apres NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_apres FROM commerce.commandes;
    DBMS_OUTPUT.PUT_LINE('commandes_apres = ' || v_apres);
    IF v_apres <> :v_avant THEN
        RAISE_APPLICATION_ERROR(-20103, 'Les tests ont modifie le nombre de commandes.');
    END IF;
END;
/
