-- Trial 3: build the orders/lines hash join of R2 on the filtered orders.
-- Only the hint changes. Can be run alone or from 08_optimisations.sql.
@@_session.sql
ALTER SESSION SET CURRENT_SCHEMA = commerce;
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 200
SET TRIMOUT ON
SET TAB OFF

DECLARE
    c_runs CONSTANT PLS_INTEGER := 21; -- measured pairs, after one warm-up each
    c_hint CONSTANT VARCHAR2(100) := 'LEADING(c l) USE_HASH(l) NO_SWAP_JOIN_INPUTS(l)';

    -- Same text as in 07_requetes_reference.sql.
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

    TYPE t_numbers IS TABLE OF NUMBER INDEX BY PLS_INTEGER;
    TYPE t_dates   IS TABLE OF DATE INDEX BY PLS_INTEGER;
    TYPE t_texts   IS TABLE OF VARCHAR2(80 CHAR) INDEX BY PLS_INTEGER;

    -- Only the first hint comment of a statement is honoured: merge them.
    FUNCTION variant(p_hints VARCHAR2, p_tag VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN REPLACE(c_r2, '/*TAG*/',
            CASE WHEN p_hints IS NOT NULL THEN '/*+ ' || p_hints || ' */ ' END ||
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

    FUNCTION execute_r2(p_sql VARCHAR2, p_from DATE, p_to DATE) RETURN PLS_INTEGER IS
        v_months  t_dates;
        v_ids     t_numbers;
        v_names   t_texts;
        v_amounts t_numbers;
    BEGIN
        EXECUTE IMMEDIATE p_sql BULK COLLECT INTO v_months, v_ids, v_names, v_amounts
            USING p_from, p_to;
        RETURN v_months.COUNT;
    END;

    -- One execution: elapsed milliseconds, temporary blocks and logical reads.
    PROCEDURE timed(p_sql VARCHAR2, p_from DATE, p_to DATE, p_ms OUT NUMBER,
                    p_temp OUT NUMBER, p_gets OUT NUMBER, p_rows OUT PLS_INTEGER) IS
        v_start   TIMESTAMP;
        v_elapsed INTERVAL DAY TO SECOND;
        v_temp    NUMBER;
        v_gets    NUMBER;
    BEGIN
        v_temp := stat_value('physical reads direct temporary tablespace');
        v_gets := stat_value('consistent gets');
        v_start := SYSTIMESTAMP;
        p_rows := execute_r2(p_sql, p_from, p_to);
        v_elapsed := SYSTIMESTAMP - v_start;
        p_gets := stat_value('consistent gets') - v_gets;
        p_temp := stat_value('physical reads direct temporary tablespace') - v_temp;
        p_ms := ROUND(1000 * (EXTRACT(MINUTE FROM v_elapsed) * 60 +
                              EXTRACT(SECOND FROM v_elapsed)), 2);
    END;

    PROCEDURE report(p_label VARCHAR2, p_times IN OUT NOCOPY t_numbers,
                     p_temps t_numbers, p_gets NUMBER, p_rows PLS_INTEGER) IS
        v_tmp     NUMBER;
        v_list    VARCHAR2(1000);
        v_temp    VARCHAR2(1000);
        v_spilled PLS_INTEGER := 0;
    BEGIN
        FOR i IN 1 .. c_runs LOOP
            v_list := v_list || ' ' || TO_CHAR(p_times(i), 'FM999990.00');
            v_temp := v_temp || ' ' || p_temps(i);
            IF p_temps(i) > 0 THEN
                v_spilled := v_spilled + 1;
            END IF;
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
        DBMS_OUTPUT.PUT_LINE(p_label || ' elapsed ms per run:' || v_list);
        DBMS_OUTPUT.PUT_LINE(p_label || ' temp blocks per run:' || v_temp);
        DBMS_OUTPUT.PUT_LINE(p_label || ' MEDIAN_MS=' || TO_CHAR(p_times((c_runs + 1) / 2), 'FM999990.00') ||
            ' MIN_MS=' || TO_CHAR(p_times(1), 'FM999990.00') ||
            ' MAX_MS=' || TO_CHAR(p_times(c_runs), 'FM999990.00') ||
            ' RUNS_WITH_TEMP=' || v_spilled || '/' || c_runs ||
            ' CONSISTENT_GETS=' || p_gets || ' ROWS_RETURNED=' || p_rows);
    END;

    PROCEDURE show_plan(p_hints VARCHAR2, p_tag VARCHAR2, p_from DATE, p_to DATE) IS
        v_rows   PLS_INTEGER;
        v_sql_id VARCHAR2(13);
        v_child  NUMBER;
    BEGIN
        v_rows := execute_r2(variant(TRIM('GATHER_PLAN_STATISTICS ' || p_hints), p_tag),
                             p_from, p_to);
        SELECT sql_id, child_number INTO v_sql_id, v_child
        FROM v$sql
        WHERE sql_text LIKE 'SELECT /*+ GATHER%/* ' || p_tag || ' */%'
        ORDER BY last_active_time DESC
        FETCH FIRST 1 ROW ONLY;
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '--- Plan ' || p_tag);
        FOR r IN (SELECT plan_table_output
                  FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(v_sql_id, v_child,
                             'ALLSTATS LAST +HINT_REPORT'))) LOOP
            DBMS_OUTPUT.PUT_LINE(r.plan_table_output);
        END LOOP;
    END;

    -- Alternates reference and hinted query, run after run.
    PROCEDURE measure(p_case VARCHAR2, p_from DATE, p_to DATE) IS
        v_sql_a   VARCHAR2(4000) := variant(NULL, 'A4E3_AVANT_' || p_case);
        v_sql_b   VARCHAR2(4000) := variant(c_hint, 'A4E3_APRES_' || p_case);
        v_times_a t_numbers;  v_times_b t_numbers;
        v_temps_a t_numbers;  v_temps_b t_numbers;
        v_gets_a  NUMBER := 0;
        v_gets_b  NUMBER := 0;
        v_gets    NUMBER;
        v_rows_a  PLS_INTEGER;
        v_rows_b  PLS_INTEGER;
        v_missing NUMBER;
        v_extra   NUMBER;
        v_diff    PLS_INTEGER := 0;
        v_m_a t_dates;    v_m_b t_dates;
        v_i_a t_numbers;  v_i_b t_numbers;
        v_n_a t_texts;    v_n_b t_texts;
        v_a_a t_numbers;  v_a_b t_numbers;
    BEGIN
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '################ TRIAL 3 - R2 ' || p_case ||
            ' (' || TO_CHAR(p_from, 'YYYY-MM-DD') || ' to ' || TO_CHAR(p_to, 'YYYY-MM-DD') || ')');
        v_rows_a := execute_r2(v_sql_a, p_from, p_to); -- warm-up
        v_rows_b := execute_r2(v_sql_b, p_from, p_to);
        FOR i IN 1 .. c_runs LOOP
            timed(v_sql_a, p_from, p_to, v_times_a(i), v_temps_a(i), v_gets, v_rows_a);
            v_gets_a := v_gets_a + v_gets;
            timed(v_sql_b, p_from, p_to, v_times_b(i), v_temps_b(i), v_gets, v_rows_b);
            v_gets_b := v_gets_b + v_gets;
        END LOOP;
        report('AVANT', v_times_a, v_temps_a, ROUND(v_gets_a / c_runs), v_rows_a);
        report('APRES', v_times_b, v_temps_b, ROUND(v_gets_b / c_runs), v_rows_b);
        show_plan(NULL, 'A4E3_PLAN_AVANT_' || p_case, p_from, p_to);
        show_plan(c_hint, 'A4E3_PLAN_APRES_' || p_case, p_from, p_to);

        EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM (SELECT * FROM (' || v_sql_a ||
            ') MINUS SELECT * FROM (' || v_sql_b || '))'
            INTO v_missing USING p_from, p_to, p_from, p_to;
        EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM (SELECT * FROM (' || v_sql_b ||
            ') MINUS SELECT * FROM (' || v_sql_a || '))'
            INTO v_extra USING p_from, p_to, p_from, p_to;

        -- MINUS ignores order: compare position by position too.
        EXECUTE IMMEDIATE v_sql_a BULK COLLECT INTO v_m_a, v_i_a, v_n_a, v_a_a USING p_from, p_to;
        EXECUTE IMMEDIATE v_sql_b BULK COLLECT INTO v_m_b, v_i_b, v_n_b, v_a_b USING p_from, p_to;
        FOR i IN 1 .. LEAST(v_m_a.COUNT, v_m_b.COUNT) LOOP
            IF v_m_a(i) <> v_m_b(i) OR v_i_a(i) <> v_i_b(i)
               OR v_n_a(i) <> v_n_b(i) OR v_a_a(i) <> v_a_b(i) THEN
                v_diff := v_diff + 1;
            END IF;
        END LOOP;
        DBMS_OUTPUT.PUT_LINE('Equivalence: rows=' || v_m_a.COUNT || '/' || v_m_b.COUNT ||
            ' avant_minus_apres=' || v_missing || ' apres_minus_avant=' || v_extra ||
            ' positions_differing=' || v_diff);
    END;
BEGIN
    measure('1MOIS', DATE '2025-03-01', DATE '2025-04-01');
    measure('12MOIS', DATE '2025-01-01', DATE '2026-01-01');
END;
/
