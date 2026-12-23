-- Creates the tablespace and the schema owner. DESTRUCTIVE: drops COMMERCE first.
@@_session.sql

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

        EXECUTE IMMEDIATE 'CREATE TABLESPACE ts_commerce DATAFILE ''' || v_dir ||
            'ts_commerce01.dbf'' SIZE 500M AUTOEXTEND ON NEXT 100M MAXSIZE 4G';
    END IF;
END;
/

-- The owner cannot log in: scripts run as an administrator with CURRENT_SCHEMA.
CREATE USER commerce NO AUTHENTICATION
    DEFAULT TABLESPACE ts_commerce
    QUOTA 4G ON ts_commerce;
