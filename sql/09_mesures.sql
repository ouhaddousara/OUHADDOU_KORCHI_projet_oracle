-- Final before/after measurements of R1, R2 and R3, then the write cost of the
-- composite index of R1. Re-runnable. Run after 02_chargement.sql (full).
--   AVANT: original query, without ix_commandes_client_date
--   APRES: retained query (rewrite or hint), with the index
@@_session.sql
ALTER SESSION SET CURRENT_SCHEMA = commerce;
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 200
SET PAGESIZE 100
SET TRIMOUT ON
SET TAB OFF
SET FEEDBACK OFF

CREATE INDEX IF NOT EXISTS ix_commandes_client_date
    ON commandes (id_client, date_commande, id_commande);
DROP TABLE IF EXISTS e9_resultats PURGE;
EXEC DBMS_STATS.GATHER_SCHEMA_STATS('COMMERCE', method_opt => 'FOR ALL COLUMNS SIZE 1', cascade => TRUE, no_invalidate => FALSE)

-- While invisible, the index exists for APRES (USE_INVISIBLE_INDEXES) and not
-- for AVANT, so the two sides can alternate run after run.
ALTER INDEX ix_commandes_client_date INVISIBLE;

CREATE TABLE e9_resultats (
    cas     VARCHAR2(20) NOT NULL,
    version VARCHAR2(10) NOT NULL,
    rang    NUMBER NOT NULL,
    ligne   VARCHAR2(400)
);

PROMPT === Measurement conditions
SELECT TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS TZH:TZM') AS measured_at FROM dual;
SELECT banner_full FROM v$version;
COLUMN name FORMAT a32
COLUMN value FORMAT a20
SELECT name, display_value AS value FROM v$parameter
WHERE name IN ('cpu_count', 'pga_aggregate_target', 'db_block_size') ORDER BY name;
SELECT name, ROUND(bytes / 1024 / 1024) AS mb FROM v$sgainfo WHERE name = 'Buffer Cache Size';
SELECT COUNT(*) AS histograms FROM dba_tab_col_statistics
WHERE owner = 'COMMERCE' AND histogram <> 'NONE';
SELECT COUNT(*) AS commerce_audit_options
FROM audit_unified_policies p
JOIN audit_unified_enabled_policies e ON e.policy_name = p.policy_name
WHERE p.object_schema = 'COMMERCE';

PROMPT === Part 1: before / after
DECLARE
    c_runs      CONSTANT PLS_INTEGER := 21; -- measured pairs, after one warm-up each
    c_invisible CONSTANT VARCHAR2(30) := 'USE_INVISIBLE_INDEXES';
    c_r2_hint   CONSTANT VARCHAR2(100) := 'LEADING(c l) USE_HASH(l) NO_SWAP_JOIN_INPUTS(l)';

    c_r1_avant CONSTANT VARCHAR2(4000) := q'[SELECT /*TAG*/
       c.id_commande, c.date_commande, c.statut,
       SUM(l.quantite * l.prix_unitaire) AS montant
FROM commandes c
JOIN lignes_commande l ON l.id_commande = c.id_commande
WHERE c.id_client = :id_client
  AND c.date_commande >= :date_debut
  AND c.date_commande <  :date_fin
GROUP BY c.id_commande, c.date_commande, c.statut
ORDER BY c.date_commande DESC, c.id_commande DESC
FETCH FIRST 20 ROWS ONLY]';

    c_r1_apres CONSTANT VARCHAR2(4000) := q'[SELECT /*TAG*/
       d.id_commande, d.date_commande, d.statut,
       SUM(l.quantite * l.prix_unitaire) AS montant
FROM (SELECT c.id_commande, c.date_commande, c.statut
      FROM commandes c
      WHERE c.id_client = :id_client
        AND c.date_commande >= :date_debut
        AND c.date_commande <  :date_fin
        AND EXISTS (SELECT 1 FROM lignes_commande e
                    WHERE e.id_commande = c.id_commande)
      ORDER BY c.date_commande DESC, c.id_commande DESC
      FETCH FIRST 20 ROWS ONLY) d
JOIN lignes_commande l ON l.id_commande = d.id_commande
GROUP BY d.id_commande, d.date_commande, d.statut
ORDER BY d.date_commande DESC, d.id_commande DESC]';

    c_r2 CONSTANT VARCHAR2(4000) := q'[SELECT /*TAG*/
       TRUNC(c.date_commande, 'MM') AS mois, cat.id_categorie, cat.nom,
       SUM(l.quantite * l.prix_unitaire) AS montant
FROM commandes c
JOIN lignes_commande l ON l.id_commande = c.id_commande
JOIN produits p ON p.id_produit = l.id_produit
JOIN categories cat ON cat.id_categorie = p.id_categorie
WHERE c.date_commande >= :date_debut
  AND c.date_commande <  :date_fin
  AND c.statut <> 'ANNULEE'
GROUP BY TRUNC(c.date_commande, 'MM'), cat.id_categorie, cat.nom
ORDER BY mois, cat.nom]';

    c_r3 CONSTANT VARCHAR2(4000) := q'[SELECT /*TAG*/
       p.id_produit, p.nom, SUM(l.quantite) AS quantite_totale
FROM commandes c
JOIN lignes_commande l ON l.id_commande = c.id_commande
JOIN produits p ON p.id_produit = l.id_produit
WHERE c.date_commande >= :date_debut
  AND c.date_commande <  :date_fin
  AND c.statut <> 'ANNULEE'
GROUP BY p.id_produit, p.nom
ORDER BY quantite_totale DESC, p.id_produit
FETCH FIRST 10 ROWS ONLY]';

    TYPE t_numbers IS TABLE OF NUMBER INDEX BY PLS_INTEGER;
    TYPE t_dates   IS TABLE OF DATE INDEX BY PLS_INTEGER;
    TYPE t_texts   IS TABLE OF VARCHAR2(200 CHAR) INDEX BY PLS_INTEGER;

    -- Only the first hint comment of a statement is honoured: merge them.
    FUNCTION variant(p_query VARCHAR2, p_version VARCHAR2, p_extra VARCHAR2,
                     p_tag VARCHAR2) RETURN VARCHAR2 IS
        v_hints VARCHAR2(300);
        v_sql   VARCHAR2(4000);
    BEGIN
        v_sql := CASE
                     WHEN p_query = 'R1' AND p_version = 'AVANT' THEN c_r1_avant
                     WHEN p_query = 'R1' THEN c_r1_apres
                     WHEN p_query = 'R2' THEN c_r2
                     ELSE c_r3
                 END;
        v_hints := p_extra;
        IF p_version = 'APRES' THEN
            v_hints := TRIM(v_hints || ' ' || c_invisible || ' ' ||
                            CASE WHEN p_query = 'R2' THEN c_r2_hint END);
        END IF;
        RETURN REPLACE(v_sql, '/*TAG*/',
            CASE WHEN v_hints IS NOT NULL THEN '/*+ ' || v_hints || ' */ ' END ||
            '/* ' || p_tag || ' */');
    END;

    FUNCTION stat_value(p_name VARCHAR2) RETURN NUMBER IS
        v_value NUMBER;
    BEGIN
        SELECT m.value INTO v_value
        FROM v$mystat m JOIN v$statname n ON n.statistic# = m.statistic#
        WHERE n.name = p_name;
        RETURN v_value;
    END;

    FUNCTION execute_query(p_query VARCHAR2, p_sql VARCHAR2, p_client NUMBER,
                           p_from DATE, p_to DATE) RETURN PLS_INTEGER IS
        v_n1 t_numbers;
        v_n2 t_numbers;
        v_d  t_dates;
        v_t  t_texts;
    BEGIN
        IF p_query = 'R1' THEN
            EXECUTE IMMEDIATE p_sql BULK COLLECT INTO v_n1, v_d, v_t, v_n2
                USING p_client, p_from, p_to;
            RETURN v_n1.COUNT;
        ELSIF p_query = 'R2' THEN
            EXECUTE IMMEDIATE p_sql BULK COLLECT INTO v_d, v_n1, v_t, v_n2
                USING p_from, p_to;
            RETURN v_d.COUNT;
        END IF;
        EXECUTE IMMEDIATE p_sql BULK COLLECT INTO v_n1, v_t, v_n2 USING p_from, p_to;
        RETURN v_n1.COUNT;
    END;

    PROCEDURE keep(p_case VARCHAR2, p_version VARCHAR2, p_query VARCHAR2, p_sql VARCHAR2,
                   p_client NUMBER, p_from DATE, p_to DATE) IS
        v_insert VARCHAR2(8000) :=
            'INSERT INTO e9_resultats SELECT :cas, :version, ROWNUM, ' ||
            CASE p_query
                WHEN 'R1' THEN q'[id_commande || '|' || TO_CHAR(date_commande, 'YYYYMMDDHH24MISS') || '|' || statut || '|' || montant]'
                WHEN 'R2' THEN q'[TO_CHAR(mois, 'YYYY-MM') || '|' || id_categorie || '|' || nom || '|' || montant]'
                ELSE q'[id_produit || '|' || nom || '|' || quantite_totale]'
            END || ' FROM (' || p_sql || ')';
    BEGIN
        IF p_query = 'R1' THEN
            EXECUTE IMMEDIATE v_insert USING p_case, p_version, p_client, p_from, p_to;
        ELSE
            EXECUTE IMMEDIATE v_insert USING p_case, p_version, p_from, p_to;
        END IF;
    END;

    -- One execution: elapsed milliseconds, temporary blocks and logical reads.
    PROCEDURE timed(p_query VARCHAR2, p_sql VARCHAR2, p_client NUMBER, p_from DATE,
                    p_to DATE, p_ms OUT NUMBER, p_temp OUT NUMBER, p_gets OUT NUMBER,
                    p_rows OUT PLS_INTEGER) IS
        v_start   TIMESTAMP;
        v_elapsed INTERVAL DAY TO SECOND;
        v_temp    NUMBER;
        v_gets    NUMBER;
    BEGIN
        v_temp := stat_value('physical reads direct temporary tablespace');
        v_gets := stat_value('consistent gets');
        v_start := SYSTIMESTAMP;
        p_rows := execute_query(p_query, p_sql, p_client, p_from, p_to);
        v_elapsed := SYSTIMESTAMP - v_start;
        p_gets := stat_value('consistent gets') - v_gets;
        p_temp := stat_value('physical reads direct temporary tablespace') - v_temp;
        p_ms := ROUND(1000 * (EXTRACT(MINUTE FROM v_elapsed) * 60 +
                              EXTRACT(SECOND FROM v_elapsed)), 2);
    END;

    -- Instrumented execution: plan, and rows read from the two large tables.
    PROCEDURE show_plan(p_case VARCHAR2, p_version VARCHAR2, p_query VARCHAR2,
                        p_client NUMBER, p_from DATE, p_to DATE) IS
        v_tag    VARCHAR2(60) := 'A5_PLAN_' || p_case || '_' || p_version;
        v_rows   PLS_INTEGER;
        v_sql_id VARCHAR2(13);
        v_child  NUMBER;
        v_plan   NUMBER;
        v_orders NUMBER;
        v_lines  NUMBER;
    BEGIN
        v_rows := execute_query(p_query,
            variant(p_query, p_version, 'GATHER_PLAN_STATISTICS', v_tag),
            p_client, p_from, p_to);
        SELECT sql_id, child_number, plan_hash_value INTO v_sql_id, v_child, v_plan
        FROM v$sql
        WHERE sql_text LIKE 'SELECT /*+ GATHER_PLAN_STATISTICS%/* ' || v_tag || ' */%'
        ORDER BY last_active_time DESC
        FETCH FIRST 1 ROW ONLY;
        -- Table accesses, or index-only accesses when the table is not visited.
        SELECT MAX(CASE WHEN object_name = 'COMMANDES' THEN last_output_rows END),
               MAX(CASE WHEN object_name = 'LIGNES_COMMANDE' THEN last_output_rows END)
        INTO v_orders, v_lines
        FROM v$sql_plan_statistics_all
        WHERE sql_id = v_sql_id AND child_number = v_child AND operation = 'TABLE ACCESS';
        DBMS_OUTPUT.PUT_LINE(p_version || ' PLAN_HASH=' || v_plan ||
            ' ORDERS_ROWS_READ=' || v_orders || ' LINES_ROWS_READ=' || v_lines);
        FOR r IN (SELECT plan_table_output
                  FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(v_sql_id, v_child, 'ALLSTATS LAST'))) LOOP
            DBMS_OUTPUT.PUT_LINE(r.plan_table_output);
        END LOOP;
    END;

    PROCEDURE report(p_version VARCHAR2, p_times IN OUT NOCOPY t_numbers,
                     p_spilled PLS_INTEGER, p_gets NUMBER, p_rows PLS_INTEGER) IS
        v_tmp  NUMBER;
        v_list VARCHAR2(1000);
    BEGIN
        FOR i IN 1 .. c_runs LOOP
            v_list := v_list || ' ' || TO_CHAR(p_times(i), 'FM999990.00');
        END LOOP;
        FOR i IN 1 .. c_runs - 1 LOOP
            FOR j IN i + 1 .. c_runs LOOP
                IF p_times(j) < p_times(i) THEN
                    v_tmp := p_times(i);
                    p_times(i) := p_times(j);
                    p_times(j) := v_tmp;
                END IF;
            END LOOP;
        END LOOP;
        DBMS_OUTPUT.PUT_LINE(p_version || ' elapsed ms per run:' || v_list);
        DBMS_OUTPUT.PUT_LINE(p_version || ' MEDIAN_MS=' || TO_CHAR(p_times((c_runs + 1) / 2), 'FM999990.00') ||
            ' MIN_MS=' || TO_CHAR(p_times(1), 'FM999990.00') ||
            ' MAX_MS=' || TO_CHAR(p_times(c_runs), 'FM999990.00') ||
            ' RUNS_WITH_TEMP=' || p_spilled || '/' || c_runs ||
            ' CONSISTENT_GETS=' || p_gets || ' ROWS_RETURNED=' || p_rows);
    END;

    PROCEDURE measure(p_case VARCHAR2, p_query VARCHAR2, p_client NUMBER,
                      p_from DATE, p_to DATE) IS
        v_sql_a   VARCHAR2(4000) := variant(p_query, 'AVANT', NULL, 'A5_AVANT_' || p_case);
        v_sql_b   VARCHAR2(4000) := variant(p_query, 'APRES', NULL, 'A5_APRES_' || p_case);
        v_times_a t_numbers;
        v_times_b t_numbers;
        v_ms      NUMBER;
        v_temp    NUMBER;
        v_gets    NUMBER;
        v_gets_a  NUMBER := 0;
        v_gets_b  NUMBER := 0;
        v_spill_a PLS_INTEGER := 0;
        v_spill_b PLS_INTEGER := 0;
        v_rows_a  PLS_INTEGER;
        v_rows_b  PLS_INTEGER;
        v_missing NUMBER;
        v_extra   NUMBER;
        v_order   NUMBER;
    BEGIN
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '################ ' || p_case);
        v_rows_a := execute_query(p_query, v_sql_a, p_client, p_from, p_to); -- warm-up
        v_rows_b := execute_query(p_query, v_sql_b, p_client, p_from, p_to);
        FOR i IN 1 .. c_runs LOOP
            timed(p_query, v_sql_a, p_client, p_from, p_to, v_ms, v_temp, v_gets, v_rows_a);
            v_times_a(i) := v_ms;
            v_gets_a := v_gets_a + v_gets;
            v_spill_a := v_spill_a + CASE WHEN v_temp > 0 THEN 1 ELSE 0 END;
            timed(p_query, v_sql_b, p_client, p_from, p_to, v_ms, v_temp, v_gets, v_rows_b);
            v_times_b(i) := v_ms;
            v_gets_b := v_gets_b + v_gets;
            v_spill_b := v_spill_b + CASE WHEN v_temp > 0 THEN 1 ELSE 0 END;
        END LOOP;
        report('AVANT', v_times_a, v_spill_a, ROUND(v_gets_a / c_runs), v_rows_a);
        report('APRES', v_times_b, v_spill_b, ROUND(v_gets_b / c_runs), v_rows_b);

        keep(p_case, 'AVANT', p_query, v_sql_a, p_client, p_from, p_to);
        keep(p_case, 'APRES', p_query, v_sql_b, p_client, p_from, p_to);
        SELECT COUNT(*) INTO v_missing FROM (
            SELECT ligne FROM e9_resultats WHERE cas = p_case AND version = 'AVANT'
            MINUS
            SELECT ligne FROM e9_resultats WHERE cas = p_case AND version = 'APRES');
        SELECT COUNT(*) INTO v_extra FROM (
            SELECT ligne FROM e9_resultats WHERE cas = p_case AND version = 'APRES'
            MINUS
            SELECT ligne FROM e9_resultats WHERE cas = p_case AND version = 'AVANT');
        SELECT COUNT(*) INTO v_order FROM (
            SELECT rang, ligne FROM e9_resultats WHERE cas = p_case AND version = 'AVANT'
            MINUS
            SELECT rang, ligne FROM e9_resultats WHERE cas = p_case AND version = 'APRES');
        DBMS_OUTPUT.PUT_LINE('Equivalence ' || p_case || ': rows=' || v_rows_a || '/' || v_rows_b ||
            ' avant_minus_apres=' || v_missing || ' apres_minus_avant=' || v_extra ||
            ' positions_differing=' || v_order);

        show_plan(p_case, 'AVANT', p_query, p_client, p_from, p_to);
        show_plan(p_case, 'APRES', p_query, p_client, p_from, p_to);
    END;
BEGIN
    measure('R1_GROS', 'R1', 4895, DATE '2025-01-01', DATE '2026-01-01');
    measure('R1_TYPIQUE', 'R1', 7, DATE '2025-01-01', DATE '2026-01-01');
    measure('R2_1MOIS', 'R2', NULL, DATE '2025-03-01', DATE '2025-04-01');
    measure('R2_12MOIS', 'R2', NULL, DATE '2025-01-01', DATE '2026-01-01');
    measure('R3_3MOIS', 'R3', NULL, DATE '2025-10-01', DATE '2026-01-01');
    COMMIT;
END;
/

ALTER INDEX ix_commandes_client_date VISIBLE;
DROP TABLE e9_resultats PURGE;

PROMPT === Index space in the retained state (before the insert test)
COLUMN segment_name FORMAT a28
SELECT s.segment_name, ROUND(s.bytes / 1024 / 1024, 2) AS mb, i.visibility
FROM dba_segments s
JOIN dba_indexes i ON i.owner = s.owner AND i.index_name = s.segment_name
WHERE s.owner = 'COMMERCE'
ORDER BY s.segment_name;
SELECT table_name, num_rows, blocks FROM dba_tab_statistics
WHERE owner = 'COMMERCE' AND table_name = 'COMMANDES' AND object_type = 'TABLE';
PROMPT
PROMPT === Part 2: insert 10 000 orders, with and without ix_commandes_client_date
DECLARE
    c_rows CONSTANT PLS_INTEGER := 10000;
    c_reps CONSTANT PLS_INTEGER := 7; -- measured pairs, after one warm-up pair

    TYPE t_numbers IS TABLE OF NUMBER INDEX BY PLS_INTEGER;

    v_clients NUMBER;
    v_base    NUMBER;
    v_orders  NUMBER;
    v_with    t_numbers;
    v_without t_numbers;
    v_redo_with    NUMBER := 0;
    v_redo_without NUMBER := 0;
    v_ms      NUMBER;
    v_redo    NUMBER;

    FUNCTION stat_value(p_name VARCHAR2) RETURN NUMBER IS
        v_value NUMBER;
    BEGIN
        SELECT m.value INTO v_value
        FROM v$mystat m JOIN v$statname n ON n.statistic# = m.statistic#
        WHERE n.name = p_name;
        RETURN v_value;
    END;

    -- One order at a time, as an order entry application would do. Explicit
    -- identifiers leave the identity sequence untouched. Always rolled back.
    PROCEDURE run_batch(p_with_index BOOLEAN, p_ms OUT NUMBER, p_redo OUT NUMBER) IS
        v_start   TIMESTAMP;
        v_elapsed INTERVAL DAY TO SECOND;
        v_redo    NUMBER;
    BEGIN
        -- A freshly built index each time, so no repetition inherits block splits.
        EXECUTE IMMEDIATE 'DROP INDEX IF EXISTS commerce.ix_commandes_client_date';
        IF p_with_index THEN
            EXECUTE IMMEDIATE 'CREATE INDEX commerce.ix_commandes_client_date ' ||
                'ON commerce.commandes (id_client, date_commande, id_commande)';
        END IF;
        v_redo := stat_value('redo size');
        v_start := SYSTIMESTAMP;
        FOR i IN 1 .. c_rows LOOP
            INSERT INTO commandes (id_commande, id_client, date_commande, statut)
            VALUES (v_base + i, 1 + MOD(i * 7919, v_clients),
                    DATE '2026-01-01' + i / 1440, 'EN_ATTENTE');
        END LOOP;
        v_elapsed := SYSTIMESTAMP - v_start;
        p_redo := stat_value('redo size') - v_redo;
        p_ms := ROUND(1000 * (EXTRACT(MINUTE FROM v_elapsed) * 60 +
                              EXTRACT(SECOND FROM v_elapsed)), 2);
        ROLLBACK;
    END;

    PROCEDURE report(p_label VARCHAR2, p_times IN OUT NOCOPY t_numbers, p_redo NUMBER) IS
        v_tmp  NUMBER;
        v_list VARCHAR2(500);
    BEGIN
        FOR i IN 1 .. c_reps LOOP
            v_list := v_list || ' ' || TO_CHAR(p_times(i), 'FM999990.00');
        END LOOP;
        FOR i IN 1 .. c_reps - 1 LOOP
            FOR j IN i + 1 .. c_reps LOOP
                IF p_times(j) < p_times(i) THEN
                    v_tmp := p_times(i);
                    p_times(i) := p_times(j);
                    p_times(j) := v_tmp;
                END IF;
            END LOOP;
        END LOOP;
        DBMS_OUTPUT.PUT_LINE(p_label || ' elapsed ms per batch:' || v_list);
        DBMS_OUTPUT.PUT_LINE(p_label || ' MEDIAN_MS=' || TO_CHAR(p_times((c_reps + 1) / 2), 'FM999990.00') ||
            ' MIN_MS=' || TO_CHAR(p_times(1), 'FM999990.00') ||
            ' MAX_MS=' || TO_CHAR(p_times(c_reps), 'FM999990.00') ||
            ' AVG_REDO_BYTES=' || ROUND(p_redo / c_reps));
    END;
BEGIN
    SELECT COUNT(*) INTO v_clients FROM clients;
    SELECT MAX(id_commande), COUNT(*) INTO v_base, v_orders FROM commandes;

    run_batch(TRUE, v_ms, v_redo);  -- warm-up, also allocates the table space
    run_batch(FALSE, v_ms, v_redo);
    FOR i IN 1 .. c_reps LOOP
        -- Swap the order every other pair so that neither side always goes first.
        IF MOD(i, 2) = 1 THEN
            run_batch(TRUE, v_with(i), v_redo);
            v_redo_with := v_redo_with + v_redo;
            run_batch(FALSE, v_without(i), v_redo);
            v_redo_without := v_redo_without + v_redo;
        ELSE
            run_batch(FALSE, v_without(i), v_redo);
            v_redo_without := v_redo_without + v_redo;
            run_batch(TRUE, v_with(i), v_redo);
            v_redo_with := v_redo_with + v_redo;
        END IF;
    END LOOP;
    report('WITH_INDEX   ', v_with, v_redo_with);
    report('WITHOUT_INDEX', v_without, v_redo_without);

    -- Back to the retained state.
    EXECUTE IMMEDIATE 'CREATE INDEX IF NOT EXISTS commerce.ix_commandes_client_date ' ||
        'ON commerce.commandes (id_client, date_commande, id_commande)';
    SELECT COUNT(*) - v_orders INTO v_orders FROM commandes;
    DBMS_OUTPUT.PUT_LINE('Orders left by the test (expected: 0): ' || v_orders);
END;
/

-- Rolled back inserts leave empty blocks that full scans would still read.
ALTER TABLE commandes ENABLE ROW MOVEMENT;
ALTER TABLE commandes SHRINK SPACE CASCADE;
ALTER TABLE commandes DISABLE ROW MOVEMENT;
EXEC DBMS_STATS.GATHER_SCHEMA_STATS('COMMERCE', method_opt => 'FOR ALL COLUMNS SIZE 1', cascade => TRUE, no_invalidate => FALSE)

SET FEEDBACK 6
