-- Surveys the instance, then creates the tablespace and the schema owner.
-- DESTRUCTIVE: drops COMMERCE and everything it owns first.
@@_session.sql
SET FEEDBACK OFF
SET TAB OFF

PROMPT === Oracle version
SELECT banner_full FROM v$version;

PROMPT === Architecture
-- A multitenant instance hosts the application schema in a pluggable database:
-- every script connects to FREEPDB1 through _session.sql.
SELECT d.cdb AS is_cdb,
       d.name AS container_db,
       SYS_CONTEXT('USERENV', 'CON_NAME') AS current_container,
       d.platform_name,
       d.log_mode
FROM v$database d;

PROMPT === Host and instance
SELECT i.host_name,
       i.instance_name,
       i.version_full,
       i.startup_time,
       (SELECT value FROM v$parameter WHERE name = 'cpu_count') AS cpu_count
FROM v$instance i;

PROMPT === Memory
-- SGA and PGA sizing explains how much of the data set stays in cache: a buffer
-- cache larger than the segments hides physical reads from the measurements.
SELECT name, ROUND(value / 1024 / 1024) AS size_mb
FROM v$parameter
WHERE name IN ('sga_target', 'sga_max_size', 'pga_aggregate_target',
               'db_cache_size', 'memory_target')
ORDER BY name;

SELECT name, ROUND(value / 1024 / 1024) AS size_mb FROM v$sga ORDER BY name;

SELECT component, ROUND(current_size / 1024 / 1024) AS current_mb
FROM v$memory_dynamic_components
WHERE current_size > 0
ORDER BY current_size DESC;

PROMPT === Tablespace sizing before the rebuild
SELECT t.tablespace_name,
       ROUND(SUM(d.bytes) / 1024 / 1024) AS allocated_mb,
       t.extent_management,
       t.segment_space_management
FROM dba_tablespaces t
         JOIN dba_data_files d ON d.tablespace_name = t.tablespace_name
WHERE t.tablespace_name IN ('SYSTEM', 'SYSAUX', 'USERS', 'TS_COMMERCE')
GROUP BY t.tablespace_name, t.extent_management, t.segment_space_management
ORDER BY t.tablespace_name;

SET FEEDBACK 6

DECLARE
    v_count PLS_INTEGER;
    v_dir   VARCHAR2(500);
BEGIN
    SELECT COUNT(*) INTO v_count FROM dba_users WHERE username = 'COMMERCE';
    IF v_count > 0 THEN
        EXECUTE IMMEDIATE 'DROP USER commerce CASCADE';
    END IF;

    SELECT COUNT(*) INTO v_count FROM dba_tablespaces WHERE tablespace_name = 'TS_COMMERCE';
    IF v_count = 0 THEN
        -- Put the datafile next to the SYSTEM one, whatever the installation path.
        SELECT REGEXP_REPLACE(file_name, '[^/\\]+$') INTO v_dir
        FROM dba_data_files
        WHERE tablespace_name = 'SYSTEM' AND ROWNUM = 1;

        -- 500M covers the full data set; autoextend absorbs the indexes added
        -- by the optimisation tests without reserving the space up front.
        EXECUTE IMMEDIATE 'CREATE TABLESPACE ts_commerce DATAFILE ''' || v_dir ||
            'ts_commerce01.dbf'' SIZE 500M AUTOEXTEND ON NEXT 100M MAXSIZE 4G';
    END IF;
END;
/

-- The owner cannot log in: scripts run as an administrator with CURRENT_SCHEMA.
-- The quota is explicit rather than UNLIMITED. It equals the 4G maximum of the
-- datafile, so it does not stop a runaway load any earlier: it only keeps the
-- owner from growing further if the datafile limit is raised or a file added.
CREATE USER commerce NO AUTHENTICATION
    DEFAULT TABLESPACE ts_commerce
    QUOTA 4G ON ts_commerce;

PROMPT === Schema owner
SELECT u.username, u.account_status, u.authentication_type,
       u.default_tablespace,
       CASE WHEN q.max_bytes = -1 THEN 'UNLIMITED'
            ELSE TO_CHAR(ROUND(q.max_bytes / 1024 / 1024)) END AS quota_mb
FROM dba_users u
         LEFT JOIN dba_ts_quotas q
                   ON q.username = u.username AND q.tablespace_name = 'TS_COMMERCE'
WHERE u.username = 'COMMERCE';
