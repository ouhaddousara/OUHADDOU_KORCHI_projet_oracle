-- Trial 2: rewrite R1 so that the 20 orders are chosen before their amounts are
-- computed. Called by 08_optimisations.sql: the composite index of trial 1 is
-- in place on both sides, only the SQL text changes.
DECLARE
    c_runs CONSTANT PLS_INTEGER := 21; -- measured pairs, after one warm-up each
    c_from CONSTANT DATE := DATE '2025-01-01';
    c_to   CONSTANT DATE := DATE '2026-01-01';

    -- Reference: same text as in 07_requetes_reference.sql.
    c_avant CONSTANT VARCHAR2(4000) := q'[SELECT /*TAG*/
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

    -- Rewrite. EXISTS keeps the meaning of the inner join of the reference: an
    -- order without lines is discarded BEFORE the 20 rows are counted.
    c_apres CONSTANT VARCHAR2(4000) := q'[SELECT /*TAG*/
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

    TYPE t_numbers IS TABLE OF NUMBER INDEX BY PLS_INTEGER;
    TYPE t_dates   IS TABLE OF DATE INDEX BY PLS_INTEGER;
    TYPE t_texts   IS TABLE OF VARCHAR2(20 CHAR) INDEX BY PLS_INTEGER;

    FUNCTION tagged(p_sql VARCHAR2, p_tag VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN REPLACE(p_sql, '/*TAG*/', p_tag);
    END;

    FUNCTION stat_value(p_name VARCHAR2) RETURN NUMBER IS
        v_value NUMBER;
    BEGIN
        SELECT m.value INTO v_value
        FROM v$mystat m JOIN v$statname n ON n.statistic# = m.statistic#
        WHERE n.name = p_name;
        RETURN v_value;
    END;

    FUNCTION execute_r1(p_sql VARCHAR2, p_client NUMBER) RETURN PLS_INTEGER IS
        v_ids     t_numbers;
        v_dates   t_dates;
        v_status  t_texts;
        v_amounts t_numbers;
    BEGIN
        EXECUTE IMMEDIATE p_sql BULK COLLECT INTO v_ids, v_dates, v_status, v_amounts
            USING p_client, c_from, c_to;
        RETURN v_ids.COUNT;
    END;

    -- One execution: elapsed milliseconds and logical reads.
    PROCEDURE timed(p_sql VARCHAR2, p_client NUMBER, p_ms OUT NUMBER,
                    p_gets OUT NUMBER, p_rows OUT PLS_INTEGER) IS
        v_start   TIMESTAMP;
        v_elapsed INTERVAL DAY TO SECOND;
        v_gets    NUMBER;
    BEGIN
        v_gets := stat_value('consistent gets');
        v_start := SYSTIMESTAMP;
        p_rows := execute_r1(p_sql, p_client);
        v_elapsed := SYSTIMESTAMP - v_start;
        p_gets := stat_value('consistent gets') - v_gets;
        p_ms := ROUND(1000 * (EXTRACT(MINUTE FROM v_elapsed) * 60 +
                              EXTRACT(SECOND FROM v_elapsed)), 2);
    END;

    PROCEDURE report(p_label VARCHAR2, p_times IN OUT NOCOPY t_numbers,
                     p_gets NUMBER, p_rows PLS_INTEGER) IS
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
        DBMS_OUTPUT.PUT_LINE(p_label || ' elapsed ms per run:' || v_list);
        DBMS_OUTPUT.PUT_LINE(p_label || ' MEDIAN_MS=' || TO_CHAR(p_times((c_runs + 1) / 2), 'FM999990.00') ||
            ' MIN_MS=' || TO_CHAR(p_times(1), 'FM999990.00') ||
            ' MAX_MS=' || TO_CHAR(p_times(c_runs), 'FM999990.00') ||
            ' CONSISTENT_GETS=' || p_gets || ' ROWS_RETURNED=' || p_rows);
    END;

    PROCEDURE show_plan(p_sql VARCHAR2, p_tag VARCHAR2, p_client NUMBER) IS
        v_rows   PLS_INTEGER;
        v_sql_id VARCHAR2(13);
        v_child  NUMBER;
    BEGIN
        v_rows := execute_r1(tagged(p_sql, '/*+ GATHER_PLAN_STATISTICS */ /* ' || p_tag || ' */'),
                             p_client);
        SELECT sql_id, child_number INTO v_sql_id, v_child
        FROM v$sql
        WHERE sql_text LIKE 'SELECT /*+ GATHER_PLAN_STATISTICS */ /* ' || p_tag || ' */%'
        ORDER BY last_active_time DESC
        FETCH FIRST 1 ROW ONLY;
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '--- Plan ' || p_tag);
        FOR r IN (SELECT plan_table_output
                  FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(v_sql_id, v_child, 'ALLSTATS LAST'))) LOOP
            DBMS_OUTPUT.PUT_LINE(r.plan_table_output);
        END LOOP;
    END;

    -- Alternates reference and rewrite, run after run, so that drift over time
    -- affects both sides equally.
    PROCEDURE measure(p_case VARCHAR2, p_client NUMBER) IS
        v_sql_a   VARCHAR2(4000) := tagged(c_avant, '/* A4E2_AVANT_' || p_case || ' */');
        v_sql_b   VARCHAR2(4000) := tagged(c_apres, '/* A4E2_APRES_' || p_case || ' */');
        v_times_a t_numbers;
        v_times_b t_numbers;
        v_gets_a  NUMBER := 0;
        v_gets_b  NUMBER := 0;
        v_gets    NUMBER;
        v_rows_a  PLS_INTEGER;
        v_rows_b  PLS_INTEGER;
    BEGIN
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '################ TRIAL 2 - R1 ' || p_case ||
            ' (id_client=' || p_client || ')');
        v_rows_a := execute_r1(v_sql_a, p_client); -- warm-up
        v_rows_b := execute_r1(v_sql_b, p_client);
        FOR i IN 1 .. c_runs LOOP
            timed(v_sql_a, p_client, v_times_a(i), v_gets, v_rows_a);
            v_gets_a := v_gets_a + v_gets;
            timed(v_sql_b, p_client, v_times_b(i), v_gets, v_rows_b);
            v_gets_b := v_gets_b + v_gets;
        END LOOP;
        report('AVANT', v_times_a, ROUND(v_gets_a / c_runs), v_rows_a);
        report('APRES', v_times_b, ROUND(v_gets_b / c_runs), v_rows_b);
        show_plan(c_avant, 'A4E2_PLAN_AVANT_' || p_case, p_client);
        show_plan(c_apres, 'A4E2_PLAN_APRES_' || p_case, p_client);
    END;

    FUNCTION minus_count(p_left VARCHAR2, p_right VARCHAR2, p_client NUMBER) RETURN NUMBER IS
        v_count NUMBER;
    BEGIN
        EXECUTE IMMEDIATE
            'SELECT COUNT(*) FROM (SELECT * FROM (' || p_left || ') MINUS SELECT * FROM (' ||
            p_right || '))'
            INTO v_count USING p_client, c_from, c_to, p_client, c_from, c_to;
        RETURN v_count;
    END;

    PROCEDURE compare(p_case VARCHAR2, p_client NUMBER, p_other VARCHAR2, p_name VARCHAR2) IS
    BEGIN
        DBMS_OUTPUT.PUT_LINE(p_case || ' ' || p_name ||
            ': rows_reference=' || execute_r1(c_avant, p_client) ||
            ' rows_other=' || execute_r1(p_other, p_client) ||
            ' reference_minus_other=' || minus_count(c_avant, p_other, p_client) ||
            ' other_minus_reference=' || minus_count(p_other, c_avant, p_client));
    END;
    -- MINUS ignores order: compare both results position by position.
    PROCEDURE compare_order(p_case VARCHAR2, p_client NUMBER) IS
        v_ids_a t_numbers;  v_ids_b t_numbers;
        v_dat_a t_dates;    v_dat_b t_dates;
        v_sta_a t_texts;    v_sta_b t_texts;
        v_amt_a t_numbers;  v_amt_b t_numbers;
        v_diff  PLS_INTEGER := 0;
    BEGIN
        EXECUTE IMMEDIATE c_avant BULK COLLECT INTO v_ids_a, v_dat_a, v_sta_a, v_amt_a
            USING p_client, c_from, c_to;
        EXECUTE IMMEDIATE c_apres BULK COLLECT INTO v_ids_b, v_dat_b, v_sta_b, v_amt_b
            USING p_client, c_from, c_to;
        FOR i IN 1 .. LEAST(v_ids_a.COUNT, v_ids_b.COUNT) LOOP
            IF v_ids_a(i) <> v_ids_b(i) OR v_dat_a(i) <> v_dat_b(i)
               OR v_sta_a(i) <> v_sta_b(i) OR v_amt_a(i) <> v_amt_b(i) THEN
                v_diff := v_diff + 1;
            END IF;
        END LOOP;
        DBMS_OUTPUT.PUT_LINE(p_case || ' order: rows=' || v_ids_a.COUNT || '/' || v_ids_b.COUNT ||
            ' positions_differing=' || v_diff ||
            ' first_ids=' || v_ids_b(1) || ',' || v_ids_b(2) || ',' || v_ids_b(3));
    END;
BEGIN
    measure('GROS', 4895);
    measure('TYPIQUE', 7);

    DBMS_OUTPUT.PUT_LINE(CHR(10) || '=== Equivalence on the generated data (expected: 0 and 0)');
    compare('GROS', 4895, c_apres, 'rewrite');
    compare('TYPIQUE', 7, c_apres, 'rewrite');

    -- The schema allows an order without lines, the generator creates none.
    -- Add one as the most recent order of each client, compare, then roll back.
    DBMS_OUTPUT.PUT_LINE(CHR(10) || '=== Same comparison with a most recent order without lines');
    INSERT INTO commandes (id_commande, id_client, date_commande, statut)
    VALUES (-1, 4895, DATE '2026-01-01' - 1 / 86400, 'EN_ATTENTE');
    INSERT INTO commandes (id_commande, id_client, date_commande, statut)
    VALUES (-2, 7, DATE '2026-01-01' - 1 / 86400, 'EN_ATTENTE');

    compare('GROS', 4895, c_apres, 'rewrite');
    compare('TYPIQUE', 7, c_apres, 'rewrite');
    -- Counter-example: without EXISTS the empty order takes one of the 20 places.
    DECLARE
        v_naive VARCHAR2(4000) := REGEXP_REPLACE(c_apres,
            '\s+AND EXISTS \(SELECT 1 FROM lignes_commande e\s+WHERE e\.id_commande = c\.id_commande\)');
    BEGIN
        compare('GROS', 4895, v_naive, 'without EXISTS');
        compare('TYPIQUE', 7, v_naive, 'without EXISTS');
    END;
    ROLLBACK;

    DBMS_OUTPUT.PUT_LINE(CHR(10) || '=== Row order (expected: 0 differing positions)');
    compare_order('GROS', 4895);
    compare_order('TYPIQUE', 7);

    -- Two orders with the same timestamp exercise the second sort key. The
    -- expected first ids are -3 then -4 (identifier descending).
    DBMS_OUTPUT.PUT_LINE('=== Row order with two orders on the same timestamp');
    FOR i IN 3 .. 4 LOOP
        INSERT INTO commandes (id_commande, id_client, date_commande, statut)
        VALUES (-i, 4895, DATE '2026-01-01' - 1 / 86400, 'EN_ATTENTE');
        INSERT INTO lignes_commande (id_commande, id_produit, quantite, prix_unitaire)
        VALUES (-i, 1, i, 10);
    END LOOP;
    compare_order('GROS', 4895);
    ROLLBACK;
END;
/

PROMPT === Orders without lines left after the test (expected: 0)
SELECT COUNT(*) AS orders_without_lines
FROM commandes c
WHERE NOT EXISTS (SELECT 1 FROM lignes_commande l WHERE l.id_commande = c.id_commande);
