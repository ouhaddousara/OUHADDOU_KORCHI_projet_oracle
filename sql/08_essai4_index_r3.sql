-- Trial 4: covering index for the date filter of R3. The index is created
-- INVISIBLE: only statements carrying USE_INVISIBLE_INDEXES can see it, so the
-- two sides can alternate. R1 and R2 are replayed to detect side effects.
-- Requires the index of trial 1. Can be run alone or from 08_optimisations.sql.
@@_session.sql
ALTER SESSION SET CURRENT_SCHEMA = commerce;
SET SERVEROUTPUT ON SIZE UNLIMITED
SET LINESIZE 200
SET PAGESIZE 100
SET TRIMOUT ON
SET TAB OFF

DROP INDEX IF EXISTS ix_commandes_date_statut;
DROP TABLE IF EXISTS e4_resultats PURGE;

-- date_commande carries the range, statut the filter, id_commande the join.
CREATE INDEX ix_commandes_date_statut
    ON commandes (date_commande, statut, id_commande) INVISIBLE;

-- One row per result row, to compare content and order.
CREATE TABLE e4_resultats (
    cas     VARCHAR2(20) NOT NULL,
    version VARCHAR2(10) NOT NULL,
    rang    NUMBER NOT NULL,
    ligne   VARCHAR2(400)
);

DECLARE
    c_runs      CONSTANT PLS_INTEGER := 21; -- measured pairs, after one warm-up each
    c_invisible CONSTANT VARCHAR2(30) := 'USE_INVISIBLE_INDEXES';
    -- Hint retained after trial 3.
    c_r2_hint   CONSTANT VARCHAR2(100) := 'LEADING(c l) USE_HASH(l) NO_SWAP_JOIN_INPUTS(l)';

    -- R1: rewrite retained after trial 2.
    c_r1 CONSTANT VARCHAR2(4000) := q'[SELECT /*TAG*/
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
    FUNCTION variant(p_query VARCHAR2, p_hints VARCHAR2, p_tag VARCHAR2) RETURN VARCHAR2 IS
        v_hints VARCHAR2(300) := TRIM(CASE WHEN p_query = 'R2' THEN c_r2_hint END ||
                                      ' ' || p_hints);
    BEGIN
        RETURN REPLACE(CASE p_query WHEN 'R1' THEN c_r1 WHEN 'R2' THEN c_r2 ELSE c_r3 END,
            '/*TAG*/',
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
            'INSERT INTO e4_resultats SELECT :cas, :version, ROWNUM, ' ||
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

    PROCEDURE report(p_label VARCHAR2, p_times IN OUT NOCOPY t_numbers, p_spilled PLS_INTEGER,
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
            ' RUNS_WITH_TEMP=' || p_spilled || '/' || c_runs ||
            ' CONSISTENT_GETS=' || p_gets || ' ROWS_RETURNED=' || p_rows);
    END;

    PROCEDURE show_plan(p_query VARCHAR2, p_hints VARCHAR2, p_tag VARCHAR2,
                        p_client NUMBER, p_from DATE, p_to DATE) IS
        v_rows   PLS_INTEGER;
        v_sql_id VARCHAR2(13);
        v_child  NUMBER;
    BEGIN
        v_rows := execute_query(p_query,
            variant(p_query, TRIM('GATHER_PLAN_STATISTICS ' || p_hints), p_tag),
            p_client, p_from, p_to);
        SELECT sql_id, child_number INTO v_sql_id, v_child
        FROM v$sql
        WHERE sql_text LIKE 'SELECT /*+ %GATHER_PLAN_STATISTICS%/* ' || p_tag || ' */%'
        ORDER BY last_active_time DESC
        FETCH FIRST 1 ROW ONLY;
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '--- Plan ' || p_tag);
        FOR r IN (SELECT plan_table_output
                  FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(v_sql_id, v_child,
                             'ALLSTATS LAST +HINT_REPORT'))) LOOP
            DBMS_OUTPUT.PUT_LINE(r.plan_table_output);
        END LOOP;
    END;

    -- Alternates "index ignored" (SANS) and "index visible to the statement" (AVEC).
    PROCEDURE measure(p_case VARCHAR2, p_query VARCHAR2, p_client NUMBER,
                      p_from DATE, p_to DATE) IS
        v_sql_a   VARCHAR2(4000) := variant(p_query, NULL, 'A4E4_SANS_' || p_case);
        v_sql_b   VARCHAR2(4000) := variant(p_query, c_invisible, 'A4E4_AVEC_' || p_case);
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
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '################ TRIAL 4 - ' || p_case);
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
        report('SANS', v_times_a, v_spill_a, ROUND(v_gets_a / c_runs), v_rows_a);
        report('AVEC', v_times_b, v_spill_b, ROUND(v_gets_b / c_runs), v_rows_b);
        show_plan(p_query, NULL, 'A4E4_PSANS_' || p_case, p_client, p_from, p_to);
        show_plan(p_query, c_invisible, 'A4E4_PAVEC_' || p_case, p_client, p_from, p_to);

        keep(p_case, 'SANS', p_query, v_sql_a, p_client, p_from, p_to);
        keep(p_case, 'AVEC', p_query, v_sql_b, p_client, p_from, p_to);
        SELECT COUNT(*) INTO v_missing FROM (
            SELECT ligne FROM e4_resultats WHERE cas = p_case AND version = 'SANS'
            MINUS
            SELECT ligne FROM e4_resultats WHERE cas = p_case AND version = 'AVEC');
        SELECT COUNT(*) INTO v_extra FROM (
            SELECT ligne FROM e4_resultats WHERE cas = p_case AND version = 'AVEC'
            MINUS
            SELECT ligne FROM e4_resultats WHERE cas = p_case AND version = 'SANS');
        SELECT COUNT(*) INTO v_order FROM (
            SELECT rang, ligne FROM e4_resultats WHERE cas = p_case AND version = 'SANS'
            MINUS
            SELECT rang, ligne FROM e4_resultats WHERE cas = p_case AND version = 'AVEC');
        DBMS_OUTPUT.PUT_LINE('Equivalence ' || p_case || ': rows=' || v_rows_a || '/' || v_rows_b ||
            ' sans_minus_avec=' || v_missing || ' avec_minus_sans=' || v_extra ||
            ' positions_differing=' || v_order);
    END;
BEGIN
    measure('R3_3MOIS', 'R3', NULL, DATE '2025-10-01', DATE '2026-01-01');
    measure('R1_GROS', 'R1', 4895, DATE '2025-01-01', DATE '2026-01-01');
    measure('R1_TYPIQUE', 'R1', 7, DATE '2025-01-01', DATE '2026-01-01');
    measure('R2_1MOIS', 'R2', NULL, DATE '2025-03-01', DATE '2025-04-01');
    measure('R2_12MOIS', 'R2', NULL, DATE '2025-01-01', DATE '2026-01-01');
    COMMIT;
END;
/

PROMPT === Indexes of COMMANDES
COLUMN index_name FORMAT a28
SELECT i.index_name, i.visibility, ROUND(s.bytes / 1024 / 1024, 2) AS mb,
       i.blevel, i.leaf_blocks
FROM dba_indexes i
JOIN dba_segments s ON s.owner = i.owner AND s.segment_name = i.index_name
WHERE i.owner = 'COMMERCE' AND i.table_name = 'COMMANDES'
ORDER BY i.index_name;

DROP TABLE e4_resultats PURGE;

-- Trial rejected (see resultats/A4_synthese.md): a few milliseconds gained on
-- R3 do not justify 7 MB and slower writes on COMMANDES.
DROP INDEX ix_commandes_date_statut;

PROMPT === Trial 4 index left in the schema (expected: 0)
SELECT COUNT(*) AS trial4_indexes
FROM dba_indexes
WHERE owner = 'COMMERCE' AND index_name = 'IX_COMMANDES_DATE_STATUT';
