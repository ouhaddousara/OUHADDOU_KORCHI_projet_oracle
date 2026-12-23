-- Reference plans and measurements for R1, R2 and R3, before any optimization.
-- Run after 02_chargement.sql (full mode). Changes optimizer statistics only.
@@_session.sql
ALTER SESSION SET CURRENT_SCHEMA = commerce;
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 200
SET PAGESIZE 100
SET TRIMOUT ON
SET TAB OFF
SET FEEDBACK OFF

-- No histograms (SIZE 1): with the default SIZE AUTO, they would appear on a
-- second run, once column usage is recorded, and the baseline would move.
EXEC DBMS_STATS.GATHER_SCHEMA_STATS('COMMERCE', method_opt => 'FOR ALL COLUMNS SIZE 1', cascade => TRUE, no_invalidate => FALSE)

PROMPT === Measurement conditions
SELECT TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS TZH:TZM') AS measured_at FROM dual;
SELECT banner_full FROM v$version;
COLUMN name FORMAT a32
COLUMN value FORMAT a20
SELECT name, display_value AS value
FROM v$parameter
WHERE name IN ('cpu_count', 'sga_target', 'pga_aggregate_target', 'db_block_size',
               'optimizer_mode', 'optimizer_adaptive_plans', 'optimizer_adaptive_statistics')
ORDER BY name;
SELECT name, ROUND(bytes / 1024 / 1024) AS mb FROM v$sgainfo WHERE name = 'Buffer Cache Size';

PROMPT === Enabled unified audit policies
COLUMN policy_name FORMAT a32
COLUMN entity_name FORMAT a20
SELECT policy_name, entity_name FROM audit_unified_enabled_policies ORDER BY policy_name;
PROMPT === Audit policies targeting COMMERCE objects (expected: 0)
SELECT COUNT(*) AS commerce_audit_options
FROM audit_unified_policies p
JOIN audit_unified_enabled_policies e ON e.policy_name = p.policy_name
WHERE p.object_schema = 'COMMERCE';

PROMPT === Segments and statistics
COLUMN segment_name FORMAT a28
SELECT segment_name, segment_type, ROUND(bytes / 1024 / 1024, 2) AS mb
FROM dba_segments WHERE owner = 'COMMERCE' ORDER BY segment_type, segment_name;
COLUMN table_name FORMAT a20
SELECT table_name, num_rows, blocks FROM dba_tab_statistics
WHERE owner = 'COMMERCE' AND object_type = 'TABLE' ORDER BY table_name;
SELECT COUNT(*) AS histograms FROM dba_tab_col_statistics
WHERE owner = 'COMMERCE' AND histogram <> 'NONE';

DECLARE
    c_runs CONSTANT PLS_INTEGER := 7; -- measured runs, after one warm-up

    -- The /*TAG*/ comment gives each case its own cursor, hence its own bind peek.
    c_r1 CONSTANT VARCHAR2(4000) := q'[SELECT /*TAG*/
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

    v_big     NUMBER;
    v_typical NUMBER;

    FUNCTION stat_value(p_name VARCHAR2) RETURN NUMBER IS
        v_value NUMBER;
    BEGIN
        SELECT m.value INTO v_value
        FROM v$mystat m JOIN v$statname n ON n.statistic# = m.statistic#
        WHERE n.name = p_name;
        RETURN v_value;
    END;

    -- Runs a query and fetches every row. Returns the number of rows.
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

    PROCEDURE measure(p_case VARCHAR2, p_query VARCHAR2, p_sql VARCHAR2,
                      p_client NUMBER, p_from DATE, p_to DATE) IS
        v_sql       VARCHAR2(4000) := REPLACE(p_sql, '/*TAG*/', '/* ' || p_case || ' */');
        v_plan_sql  VARCHAR2(4000) := REPLACE(p_sql, '/*TAG*/',
                        '/*+ GATHER_PLAN_STATISTICS */ /* ' || p_case || '_PLAN */');
        v_times     t_numbers;
        v_rows      PLS_INTEGER;
        v_start     TIMESTAMP;
        v_elapsed   INTERVAL DAY TO SECOND;
        v_gets      NUMBER;
        v_current   NUMBER;
        v_physical  NUMBER;
        v_tmp       NUMBER;
        v_list      VARCHAR2(400);
        v_temp      NUMBER;
        v_temp_list VARCHAR2(400);
        v_sql_id    VARCHAR2(13);
        v_child     NUMBER;
    BEGIN
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '################ ' || p_case);
        DBMS_OUTPUT.PUT_LINE('Parameters: id_client=' || NVL(TO_CHAR(p_client), 'n/a') ||
            ', date_debut=' || TO_CHAR(p_from, 'YYYY-MM-DD') ||
            ', date_fin=' || TO_CHAR(p_to, 'YYYY-MM-DD'));

        v_rows := execute_query(p_query, v_sql, p_client, p_from, p_to); -- warm-up

        v_gets := stat_value('consistent gets');
        v_current := stat_value('db block gets');
        v_physical := stat_value('physical reads');
        FOR i IN 1 .. c_runs LOOP
            v_temp := stat_value('physical reads direct temporary tablespace');
            v_start := SYSTIMESTAMP;
            v_rows := execute_query(p_query, v_sql, p_client, p_from, p_to);
            v_elapsed := SYSTIMESTAMP - v_start;
            v_temp_list := v_temp_list || ' ' ||
                (stat_value('physical reads direct temporary tablespace') - v_temp);
            v_times(i) := ROUND(1000 * (EXTRACT(MINUTE FROM v_elapsed) * 60 +
                                        EXTRACT(SECOND FROM v_elapsed)), 2);
            v_list := v_list || ' ' || TO_CHAR(v_times(i), 'FM999990.00');
        END LOOP;
        v_gets := stat_value('consistent gets') - v_gets;
        v_current := stat_value('db block gets') - v_current;
        v_physical := stat_value('physical reads') - v_physical;

        -- Sort the timings to take the median.
        FOR i IN 1 .. c_runs - 1 LOOP
            FOR j IN i + 1 .. c_runs LOOP
                IF v_times(j) < v_times(i) THEN
                    v_tmp := v_times(i);
                    v_times(i) := v_times(j);
                    v_times(j) := v_tmp;
                END IF;
            END LOOP;
        END LOOP;

        DBMS_OUTPUT.PUT_LINE('Elapsed ms per run:' || v_list);
        DBMS_OUTPUT.PUT_LINE('Temp blocks read per run:' || v_temp_list);
        DBMS_OUTPUT.PUT_LINE('MEDIAN_MS=' || TO_CHAR(v_times((c_runs + 1) / 2), 'FM999990.00') ||
            ' CONSISTENT_GETS=' || ROUND(v_gets / c_runs) ||
            ' DB_BLOCK_GETS=' || ROUND(v_current / c_runs) ||
            ' PHYSICAL_READS_TOTAL=' || v_physical ||
            ' ROWS_RETURNED=' || v_rows);

        -- Separate instrumented execution: its overhead stays out of the timings.
        v_rows := execute_query(p_query, v_plan_sql, p_client, p_from, p_to);
        SELECT sql_id, child_number INTO v_sql_id, v_child
        FROM v$sql
        WHERE sql_text LIKE 'SELECT /*+ GATHER_PLAN_STATISTICS */ /* ' || p_case || '_PLAN */%'
        ORDER BY last_active_time DESC
        FETCH FIRST 1 ROW ONLY;
        FOR r IN (SELECT plan_table_output
                  FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(v_sql_id, v_child,
                             'ALLSTATS LAST +PEEKED_BINDS'))) LOOP
            DBMS_OUTPUT.PUT_LINE(r.plan_table_output);
        END LOOP;
    END;
BEGIN
    -- Big client: most orders in 2025. Typical client: closest to the median
    -- number of orders among clients who ordered in 2025.
    SELECT id_client INTO v_big
    FROM commandes
    WHERE date_commande >= DATE '2025-01-01' AND date_commande < DATE '2026-01-01'
    GROUP BY id_client
    ORDER BY COUNT(*) DESC, id_client
    FETCH FIRST 1 ROW ONLY;

    SELECT id_client INTO v_typical
    FROM (SELECT id_client, n, MEDIAN(n) OVER () AS median_n
          FROM (SELECT id_client, COUNT(*) AS n
                FROM commandes
                WHERE date_commande >= DATE '2025-01-01'
                  AND date_commande < DATE '2026-01-01'
                GROUP BY id_client))
    ORDER BY ABS(n - median_n), id_client
    FETCH FIRST 1 ROW ONLY;

    FOR r IN (SELECT id_client, COUNT(*) AS n FROM commandes
              WHERE id_client IN (v_big, v_typical)
                AND date_commande >= DATE '2025-01-01' AND date_commande < DATE '2026-01-01'
              GROUP BY id_client ORDER BY n DESC) LOOP
        DBMS_OUTPUT.PUT_LINE('Client ' || r.id_client || ': ' || r.n || ' orders in 2025');
    END LOOP;

    measure('R1_GROS', 'R1', c_r1, v_big, DATE '2025-01-01', DATE '2026-01-01');
    measure('R1_TYPIQUE', 'R1', c_r1, v_typical, DATE '2025-01-01', DATE '2026-01-01');
    measure('R2_1MOIS', 'R2', c_r2, NULL, DATE '2025-03-01', DATE '2025-04-01');
    measure('R2_12MOIS', 'R2', c_r2, NULL, DATE '2025-01-01', DATE '2026-01-01');
    measure('R3_3MOIS', 'R3', c_r3, NULL, DATE '2025-10-01', DATE '2026-01-01');
END;
/
