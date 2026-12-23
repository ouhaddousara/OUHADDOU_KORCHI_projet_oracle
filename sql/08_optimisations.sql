-- Optimization trials, one change at a time. Re-runnable.
-- Trial 1: composite index for R1 (customer order history).
@@_session.sql
ALTER SESSION SET CURRENT_SCHEMA = commerce;
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 200
SET PAGESIZE 100
SET TRIMOUT ON
SET TAB OFF

-- Back to the reference state, with the same statistics settings as 07.
DROP INDEX IF EXISTS ix_commandes_client_date;
DROP INDEX IF EXISTS ix_commandes_date_statut;
DROP TABLE IF EXISTS r1_avant PURGE;
EXEC DBMS_STATS.GATHER_SCHEMA_STATS('COMMERCE', method_opt => 'FOR ALL COLUMNS SIZE 1', cascade => TRUE, no_invalidate => FALSE)

-- Keep the results obtained without the index, to prove equivalence afterwards.
CREATE TABLE r1_avant (
    cas           VARCHAR2(10) NOT NULL,
    id_commande   NUMBER,
    date_commande DATE,
    statut        VARCHAR2(12 CHAR),
    montant       NUMBER
);

DECLARE
    PROCEDURE keep(p_case VARCHAR2, id_client_value NUMBER) IS
    BEGIN
        INSERT INTO r1_avant
        SELECT p_case, r.*
        FROM (SELECT c.id_commande, c.date_commande, c.statut,
                     SUM(l.quantite * l.prix_unitaire) AS montant
              FROM commandes c
              JOIN lignes_commande l ON l.id_commande = c.id_commande
              WHERE c.id_client = id_client_value
                AND c.date_commande >= DATE '2025-01-01'
                AND c.date_commande <  DATE '2026-01-01'
              GROUP BY c.id_commande, c.date_commande, c.statut
              ORDER BY c.date_commande DESC, c.id_commande DESC
              FETCH FIRST 20 ROWS ONLY) r;
    END;
BEGIN
    keep('GROS', 4895);
    keep('TYPIQUE', 7);
    COMMIT;
END;
/

@@08_mesure_r1.sql AVANT

-- Column order: id_client is the equality predicate; date_commande carries the
-- range predicate and the first sort key; id_commande is the second sort key.
-- IX_COMMANDES_CLIENT is kept: only one element changes.
CREATE INDEX ix_commandes_client_date
    ON commandes (id_client, date_commande, id_commande);

@@08_mesure_r1.sql APRES

PROMPT === Equivalence: rows returned, then both MINUS (expected: 0 and 0)
DECLARE
    PROCEDURE compare(p_case VARCHAR2, id_client_value NUMBER) IS
        v_before  NUMBER;
        v_after   NUMBER;
        v_missing NUMBER;
        v_extra   NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_before FROM r1_avant WHERE cas = p_case;

        WITH apres AS (
            SELECT c.id_commande, c.date_commande, c.statut,
                   SUM(l.quantite * l.prix_unitaire) AS montant
            FROM commandes c
            JOIN lignes_commande l ON l.id_commande = c.id_commande
            WHERE c.id_client = id_client_value
              AND c.date_commande >= DATE '2025-01-01'
              AND c.date_commande <  DATE '2026-01-01'
            GROUP BY c.id_commande, c.date_commande, c.statut
            ORDER BY c.date_commande DESC, c.id_commande DESC
            FETCH FIRST 20 ROWS ONLY
        ), avant AS (
            SELECT id_commande, date_commande, statut, montant
            FROM r1_avant WHERE cas = p_case
        )
        SELECT (SELECT COUNT(*) FROM apres),
               (SELECT COUNT(*) FROM (SELECT * FROM avant MINUS SELECT * FROM apres)),
               (SELECT COUNT(*) FROM (SELECT * FROM apres MINUS SELECT * FROM avant))
        INTO v_after, v_missing, v_extra
        FROM dual;

        DBMS_OUTPUT.PUT_LINE(p_case || ': rows_before=' || v_before || ' rows_after=' || v_after ||
            ' avant_minus_apres=' || v_missing || ' apres_minus_avant=' || v_extra);
    END;
BEGIN
    compare('GROS', 4895);
    compare('TYPIQUE', 7);
END;
/

PROMPT === Index size and shape
COLUMN index_name FORMAT a28
SELECT i.index_name, ROUND(s.bytes / 1024 / 1024, 2) AS mb, i.blevel, i.leaf_blocks,
       i.clustering_factor
FROM dba_indexes i
JOIN dba_segments s ON s.owner = i.owner AND s.segment_name = i.index_name
WHERE i.owner = 'COMMERCE' AND i.table_name = 'COMMANDES'
ORDER BY i.index_name;

DROP TABLE r1_avant PURGE;

-- Trial 2: SQL rewrite of R1, with the index of trial 1 in place.
@@08_essai2_reecriture_r1.sql

-- Trial 3: hash join build side of R2.
@@08_essai3_hint_r2.sql

-- Trial 4: invisible covering index for R3.
@@08_essai4_index_r3.sql
