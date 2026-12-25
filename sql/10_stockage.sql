-- Read-only storage survey of the COMMERCE schema. Nothing is modified, so the
-- script can be replayed as often as needed: once after the load, once after
-- the optimisation tests, to measure what the added indexes cost in space.
@@_session.sql
SET FEEDBACK OFF
SET TAB OFF
COLUMN segment_name FORMAT A28
COLUMN indexed_table FORMAT A20
COLUMN tablespace_name FORMAT A16

PROMPT === Survey time
SELECT TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS') AS surveyed_at FROM dual;

PROMPT === Tables
SELECT s.segment_name,
       s.tablespace_name,
       ROUND(s.bytes / 1024 / 1024, 2) AS size_mb,
       s.blocks,
       s.extents,
       t.num_rows,
       TO_CHAR(t.last_analyzed, 'YYYY-MM-DD HH24:MI') AS last_analyzed
FROM dba_segments s
         LEFT JOIN dba_tables t
                   ON t.owner = s.owner AND t.table_name = s.segment_name
WHERE s.owner = 'COMMERCE' AND s.segment_type = 'TABLE'
ORDER BY s.bytes DESC;

PROMPT === Indexes
-- Each index is shown with the table it belongs to and its columns, so the
-- report can tell a baseline index from one added by an optimisation test.
SELECT s.segment_name,
       i.table_name AS indexed_table,
       ROUND(s.bytes / 1024 / 1024, 2) AS size_mb,
       s.blocks,
       i.uniqueness,
       (SELECT LISTAGG(c.column_name, ',') WITHIN GROUP (ORDER BY c.column_position)
        FROM dba_ind_columns c
        WHERE c.index_owner = i.owner AND c.index_name = i.index_name) AS columns
FROM dba_segments s
         JOIN dba_indexes i
              ON i.owner = s.owner AND i.index_name = s.segment_name
WHERE s.owner = 'COMMERCE' AND s.segment_type = 'INDEX'
ORDER BY s.bytes DESC;

PROMPT === Totals
SELECT segment_type,
       COUNT(*) AS segments,
       ROUND(SUM(bytes) / 1024 / 1024, 2) AS size_mb
FROM dba_segments
WHERE owner = 'COMMERCE'
GROUP BY ROLLUP (segment_type)
ORDER BY segment_type NULLS LAST;

PROMPT === Tablespace occupancy
-- Free space is what is left inside the datafile at its current size; the
-- datafile still autoextends up to its maximum beyond that.
SELECT d.tablespace_name,
       ROUND(SUM(d.bytes) / 1024 / 1024) AS allocated_mb,
       ROUND(SUM(d.maxbytes) / 1024 / 1024) AS max_mb,
       (SELECT ROUND(SUM(f.bytes) / 1024 / 1024)
        FROM dba_free_space f
        WHERE f.tablespace_name = d.tablespace_name) AS free_mb
FROM dba_data_files d
WHERE d.tablespace_name = 'TS_COMMERCE'
GROUP BY d.tablespace_name;

PROMPT === Quota used by the schema owner
SELECT tablespace_name,
       ROUND(bytes / 1024 / 1024, 2) AS used_mb,
       CASE WHEN max_bytes = -1 THEN 'UNLIMITED'
            ELSE TO_CHAR(ROUND(max_bytes / 1024 / 1024)) END AS quota_mb
FROM dba_ts_quotas
WHERE username = 'COMMERCE';
