-- Quick health check: row counts, constraint states and orders without lines.
@@_session.sql
ALTER SESSION SET CURRENT_SCHEMA = commerce;

SELECT 'CLIENTS' AS table_name, COUNT(*) AS row_count FROM clients
UNION ALL SELECT 'CATEGORIES', COUNT(*) FROM categories
UNION ALL SELECT 'PRODUITS', COUNT(*) FROM produits
UNION ALL SELECT 'COMMANDES', COUNT(*) FROM commandes
UNION ALL SELECT 'LIGNES_COMMANDE', COUNT(*) FROM lignes_commande;

-- Expected: no rows.
SELECT constraint_name, status, validated
FROM dba_constraints
WHERE owner = 'COMMERCE' AND (status <> 'ENABLED' OR validated <> 'VALIDATED');

-- Expected: 0.
SELECT COUNT(*) AS orders_without_lines
FROM commandes c
WHERE NOT EXISTS (SELECT 1 FROM lignes_commande l WHERE l.id_commande = c.id_commande);
