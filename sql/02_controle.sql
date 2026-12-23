-- Read-only checks of the loaded data set: volumes, distributions, integrity
-- and fingerprints. Two loads with the same seed must print identical output.
@@_session.sql
ALTER SESSION SET CURRENT_SCHEMA = commerce;
SET FEEDBACK OFF
SET TAB OFF

PROMPT === Oracle version
SELECT banner_full FROM v$version;

PROMPT === Volumes
SELECT 'CLIENTS' AS table_name, COUNT(*) AS row_count FROM clients
UNION ALL SELECT 'CATEGORIES', COUNT(*) FROM categories
UNION ALL SELECT 'PRODUITS', COUNT(*) FROM produits
UNION ALL SELECT 'COMMANDES', COUNT(*) FROM commandes
UNION ALL SELECT 'LIGNES_COMMANDE', COUNT(*) FROM lignes_commande;

PROMPT === Order date range
SELECT TO_CHAR(MIN(date_commande), 'YYYY-MM-DD HH24:MI:SS') AS first_order,
       TO_CHAR(MAX(date_commande), 'YYYY-MM-DD HH24:MI:SS') AS last_order,
       SUM(CASE WHEN date_commande < DATE '2024-01-01'
                  OR date_commande >= DATE '2026-01-01' THEN 1 ELSE 0 END) AS out_of_range
FROM commandes;

PROMPT === Popularity: share of quantities by product quintile (1 = best sellers)
WITH sales AS (
    SELECT p.id_produit, NVL(SUM(l.quantite), 0) AS qty
    FROM produits p LEFT JOIN lignes_commande l ON l.id_produit = p.id_produit
    GROUP BY p.id_produit
), ranked AS (
    SELECT qty, NTILE(5) OVER (ORDER BY qty DESC, id_produit) AS quintile FROM sales
)
SELECT quintile, COUNT(*) AS products, SUM(qty) AS quantity,
       ROUND(100 * RATIO_TO_REPORT(SUM(qty)) OVER (), 2) AS pct_quantity
FROM ranked
GROUP BY quintile
ORDER BY quintile;

PROMPT === Seasonality: orders per day, month by month
SELECT TO_CHAR(TRUNC(date_commande, 'MM'), 'YYYY-MM') AS month,
       COUNT(*) AS orders,
       ROUND(COUNT(*) / EXTRACT(DAY FROM LAST_DAY(TRUNC(date_commande, 'MM'))), 1)
           AS orders_per_day
FROM commandes
GROUP BY TRUNC(date_commande, 'MM')
ORDER BY TRUNC(date_commande, 'MM');

PROMPT === Clients by number of orders
WITH per_client AS (
    SELECT c.id_client, COUNT(o.id_commande) AS orders
    FROM clients c LEFT JOIN commandes o ON o.id_client = c.id_client
    GROUP BY c.id_client
), bucketed AS (
    SELECT orders,
           CASE WHEN orders = 0 THEN '0'
                WHEN orders <= 5 THEN '1-5'
                WHEN orders <= 20 THEN '6-20'
                WHEN orders <= 99 THEN '21-99'
                WHEN orders <= 199 THEN '100-199'
                ELSE '200+'
           END AS order_range
    FROM per_client
)
SELECT order_range, COUNT(*) AS clients, MIN(orders) AS min_orders,
       MAX(orders) AS max_orders, SUM(orders) AS total_orders
FROM bucketed
GROUP BY order_range
ORDER BY min_orders;

PROMPT === Ten most active clients
SELECT id_client, COUNT(*) AS orders
FROM commandes
GROUP BY id_client
ORDER BY orders DESC, id_client
FETCH FIRST 10 ROWS ONLY;

PROMPT === Order statuses
SELECT statut, COUNT(*) AS orders,
       ROUND(100 * RATIO_TO_REPORT(COUNT(*)) OVER (), 2) AS pct
FROM commandes
GROUP BY statut
ORDER BY statut;

PROMPT === Integrity (expected: 0 everywhere)
SELECT 'Orders without lines' AS check_name, COUNT(*) AS failures
FROM commandes c
WHERE NOT EXISTS (SELECT 1 FROM lignes_commande l WHERE l.id_commande = c.id_commande)
UNION ALL
SELECT 'Constraints not ENABLED VALIDATED', COUNT(*)
FROM dba_constraints
WHERE owner = 'COMMERCE' AND (status <> 'ENABLED' OR validated <> 'VALIDATED');

PROMPT === Constraints by type and state
SELECT constraint_type, status, validated, COUNT(*) AS constraints
FROM dba_constraints
WHERE owner = 'COMMERCE'
GROUP BY constraint_type, status, validated
ORDER BY constraint_type;

PROMPT === Monthly totals
SELECT TO_CHAR(TRUNC(o.date_commande, 'MM'), 'YYYY-MM') AS month,
       COUNT(DISTINCT o.id_commande) AS orders,
       COUNT(*) AS line_count,
       SUM(l.quantite) AS quantity,
       SUM(l.quantite * l.prix_unitaire) AS amount
FROM commandes o JOIN lignes_commande l ON l.id_commande = o.id_commande
GROUP BY TRUNC(o.date_commande, 'MM')
ORDER BY TRUNC(o.date_commande, 'MM');

-- Every column takes part: the generator never uses the current date.
PROMPT === Checksums
COLUMN checksum FORMAT 999999999999999999999
SELECT 'CLIENTS' AS table_name, COUNT(*) AS row_count,
       SUM(ORA_HASH(id_client || '|' || nom || '|' || email || '|' || telephone || '|' ||
                    adresse || '|' || region || '|' ||
                    TO_CHAR(date_inscription, 'YYYYMMDDHH24MISS'))) AS checksum
FROM clients
UNION ALL
SELECT 'CATEGORIES', COUNT(*), SUM(ORA_HASH(id_categorie || '|' || nom))
FROM categories
UNION ALL
SELECT 'PRODUITS', COUNT(*),
       SUM(ORA_HASH(id_produit || '|' || id_categorie || '|' || nom || '|' || prix_courant))
FROM produits
UNION ALL
SELECT 'COMMANDES', COUNT(*),
       SUM(ORA_HASH(id_commande || '|' || id_client || '|' ||
                    TO_CHAR(date_commande, 'YYYYMMDDHH24MISS') || '|' || statut))
FROM commandes
UNION ALL
SELECT 'LIGNES_COMMANDE', COUNT(*),
       SUM(ORA_HASH(id_commande || '|' || id_produit || '|' || quantite || '|' || prix_unitaire))
FROM lignes_commande;
