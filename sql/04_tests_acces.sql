-- Proves the privilege matrix of 03_acces.sql by logging in with each test
-- account: for every role, operations that must succeed and operations that
-- must fail, with the Oracle error they raise.
--
-- Errors are expected here, so SQLERROR does not stop the script. It is
-- restored at the end, before the master script goes on.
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
SELECT COUNT(*) AS commandes_avant FROM commerce.commandes;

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
WHENEVER SQLERROR CONTINUE NONE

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
PROMPT --- DENIED 1 : change a product price (expected ORA-41900, UPDATE)
UPDATE commerce.produits SET prix_courant = prix_courant * 2
WHERE id_produit = :v_produit;

PROMPT
PROMPT --- DENIED 2 : delete an order (expected ORA-41900, DELETE)
-- The statement is refused while it is parsed, so the identifier it names
-- never has to exist.
DELETE FROM commerce.commandes WHERE id_commande = -1;

PROMPT
PROMPT --- DENIED 3 : insert an order without the package (expected ORA-41900)
INSERT INTO commerce.commandes (id_client) VALUES (:v_client);

PROMPT
PROMPT --- DENIED 4 : write an arbitrary unit price (expected ORA-41900)
INSERT INTO commerce.lignes_commande (id_commande, id_produit, quantite, prix_unitaire)
VALUES (-1, -1, 1, 0.01);

PROMPT
PROMPT --- DENIED 5 : create an object (expected ORA-01031, a system privilege)
CREATE TABLE t_operateur (x NUMBER);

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
WHENEVER SQLERROR CONTINUE NONE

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
PROMPT --- DENIED 1 : read the CLIENTS table directly (expected ORA-00942)
SELECT COUNT(*) FROM commerce.clients;

PROMPT
PROMPT --- DENIED 2 : read the COMMANDES table directly (expected ORA-00942)
SELECT COUNT(*) FROM commerce.commandes;

PROMPT
PROMPT --- DENIED 3 : read an identifying column (expected ORA-00904)
SELECT email FROM commerce.v_clients_anonymes WHERE ROWNUM = 1;

PROMPT
PROMPT --- DENIED 4 : insert through a view (expected ORA-41900, INSERT)
INSERT INTO commerce.v_commandes (id_commande, id_client, date_commande, statut)
VALUES (-1, 1, SYSDATE, 'EN_ATTENTE');

PROMPT
PROMPT --- DENIED 5 : update a price through a view (expected ORA-41900, UPDATE)
UPDATE commerce.v_produits SET prix_courant = 1 WHERE id_produit = 1;

PROMPT
PROMPT --- DENIED 6 : delete through a view (expected ORA-41900, DELETE)
DELETE FROM commerce.v_lignes WHERE id_commande = 1;

PROMPT
PROMPT ###########################################################
PROMPT # Back to the administrator
PROMPT ###########################################################
CONNECT / AS SYSDBA
@@_session.sql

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
SELECT COUNT(*) AS commandes_apres FROM commerce.commandes;
