-- Stops the master script if an enabled audit policy targets COMMERCE objects:
-- the measurements of 07 to 09 would then include audit writes. Read-only.
@@_session.sql
SET SERVEROUTPUT ON
DECLARE
    v_count PLS_INTEGER;
BEGIN
    SELECT COUNT(*) INTO v_count
    FROM audit_unified_policies p
    JOIN audit_unified_enabled_policies e ON e.policy_name = p.policy_name
    WHERE p.object_schema = 'COMMERCE';
    IF v_count > 0 THEN
        RAISE_APPLICATION_ERROR(-20300, 'Audit actif sur COMMERCE : mesures refusees.');
    END IF;
    DBMS_OUTPUT.PUT_LINE('Audit sur les objets COMMERCE : aucun.');
END;
/
