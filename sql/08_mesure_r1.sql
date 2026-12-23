-- Measures R1 for the big and the typical client. Called by 08_optimisations.sql
-- with a label (AVANT, APRES), so both sides run exactly the same code.
SET DEFINE ON
SET VERIFY OFF
DECLARE
    c_label CONSTANT VARCHAR2(20) := '&1';
    c_runs  CONSTANT PLS_INTEGER := 21; -- measured runs, after one warm-up
    c_from  CONSTANT DATE := DATE '2025-01-01';
    c_to    CONSTANT DATE := DATE '2026-01-01';

    -- Same text as in 07_requetes_reference.sql.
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

    TYPE t_numbers IS TABLE OF NUMBER INDEX BY PLS_INTEGER;
    TYPE t_dates   IS TABLE OF DATE INDEX BY PLS_INTEGER;
    TYPE t_texts   IS TABLE OF VARCHAR2(20 CHAR) INDEX BY PLS_INTEGER;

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

    PROCEDURE measure(p_case VARCHAR2, p_client NUMBER) IS
        v_tag      VARCHAR2(60) := 'A4_' || c_label || '_' || p_case;
        v_sql      VARCHAR2(4000) := REPLACE(c_r1, '/*TAG*/', '/* ' || v_tag || ' */');
        v_plan_sql VARCHAR2(4000) := REPLACE(c_r1, '/*TAG*/',
                       '/*+ GATHER_PLAN_STATISTICS */ /* ' || v_tag || '_PLAN */');
        v_times    t_numbers;
        v_rows     PLS_INTEGER;
        v_start    TIMESTAMP;
        v_elapsed  INTERVAL DAY TO SECOND;
        v_gets     NUMBER;
        v_physical NUMBER;
        v_tmp      NUMBER;
        v_list     VARCHAR2(1000);
        v_sql_id   VARCHAR2(13);
        v_child    NUMBER;
    BEGIN
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '################ R1 ' || p_case || ' - ' || c_label ||
            ' (id_client=' || p_client || ')');

        v_rows := execute_r1(v_sql, p_client); -- warm-up
        v_gets := stat_value('consistent gets');
        v_physical := stat_value('physical reads');
        FOR i IN 1 .. c_runs LOOP
            v_start := SYSTIMESTAMP;
            v_rows := execute_r1(v_sql, p_client);
            v_elapsed := SYSTIMESTAMP - v_start;
            v_times(i) := ROUND(1000 * (EXTRACT(MINUTE FROM v_elapsed) * 60 +
                                        EXTRACT(SECOND FROM v_elapsed)), 2);
            v_list := v_list || ' ' || TO_CHAR(v_times(i), 'FM999990.00');
        END LOOP;
        v_gets := stat_value('consistent gets') - v_gets;
        v_physical := stat_value('physical reads') - v_physical;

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
        DBMS_OUTPUT.PUT_LINE('MEDIAN_MS=' || TO_CHAR(v_times((c_runs + 1) / 2), 'FM999990.00') ||
            ' MIN_MS=' || TO_CHAR(v_times(1), 'FM999990.00') ||
            ' MAX_MS=' || TO_CHAR(v_times(c_runs), 'FM999990.00') ||
            ' CONSISTENT_GETS=' || ROUND(v_gets / c_runs) ||
            ' PHYSICAL_READS_TOTAL=' || v_physical ||
            ' ROWS_RETURNED=' || v_rows);

        v_rows := execute_r1(v_plan_sql, p_client);
        SELECT sql_id, child_number INTO v_sql_id, v_child
        FROM v$sql
        WHERE sql_text LIKE 'SELECT /*+ GATHER_PLAN_STATISTICS */ /* ' || v_tag || '_PLAN */%'
        ORDER BY last_active_time DESC
        FETCH FIRST 1 ROW ONLY;
        FOR r IN (SELECT plan_table_output
                  FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(v_sql_id, v_child,
                             'ALLSTATS LAST +PEEKED_BINDS'))) LOOP
            DBMS_OUTPUT.PUT_LINE(r.plan_table_output);
        END LOOP;
    END;
BEGIN
    -- Same clients as the reference measurements (resultats/A3_synthese.md).
    measure('GROS', 4895);
    measure('TYPIQUE', 7);
END;
/
SET DEFINE OFF
