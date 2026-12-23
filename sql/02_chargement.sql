-- Seeded synthetic data generator. Re-runnable: empties the five tables first.
-- Usage: @02_chargement.sql [full|small]   (default: full)
@@_session.sql
ALTER SESSION SET CURRENT_SCHEMA = commerce;

-- Read the optional argument without prompting when it is missing.
SET DEFINE ON
SET VERIFY OFF
SET FEEDBACK OFF
COLUMN 1 NEW_VALUE 1 NOPRINT
SELECT NULL AS "1" FROM dual WHERE 1 = 0;
COLUMN load_mode NEW_VALUE load_mode NOPRINT
SELECT LOWER(NVL('&1', 'full')) AS load_mode FROM dual;
SET FEEDBACK ON
PROMPT Load mode: &load_mode

-- TRUNCATE is refused while a foreign key points to the table, so disable
-- them, empty the tables, then validate them again before loading.
DECLARE
    PROCEDURE set_foreign_keys(p_action VARCHAR2) IS
    BEGIN
        FOR c IN (SELECT table_name, constraint_name
                  FROM dba_constraints
                  WHERE owner = 'COMMERCE' AND constraint_type = 'R'
                    AND table_name IN ('PRODUITS', 'COMMANDES', 'LIGNES_COMMANDE')) LOOP
            EXECUTE IMMEDIATE 'ALTER TABLE commerce.' || c.table_name || ' ' || p_action ||
                              ' CONSTRAINT ' || c.constraint_name;
        END LOOP;
    END;
BEGIN
    IF '&load_mode' NOT IN ('full', 'small') THEN
        RAISE_APPLICATION_ERROR(-20001, 'Unknown load mode: use full or small');
    END IF;

    set_foreign_keys('DISABLE');
    FOR t IN (SELECT column_value AS table_name
              FROM TABLE(sys.odcivarchar2list(
                  'lignes_commande', 'commandes', 'produits', 'categories', 'clients'))) LOOP
        EXECUTE IMMEDIATE 'TRUNCATE TABLE commerce.' || t.table_name;
    END LOOP;
    set_foreign_keys('ENABLE VALIDATE');
END;
/

SET TIMING ON
DECLARE
    c_mode   CONSTANT VARCHAR2(5) := '&load_mode';
    c_seed   CONSTANT PLS_INTEGER := 20240101;

    -- Volumes.
    c_clients    CONSTANT PLS_INTEGER := CASE c_mode WHEN 'full' THEN 20000 ELSE 1000 END;
    c_products   CONSTANT PLS_INTEGER := CASE c_mode WHEN 'full' THEN 5000 ELSE 500 END;
    c_orders     CONSTANT PLS_INTEGER := CASE c_mode WHEN 'full' THEN 200000 ELSE 10000 END;
    c_categories CONSTANT PLS_INTEGER := 30;
    c_batch      CONSTANT PLS_INTEGER := 10000;

    -- Distributions.
    c_hot_products CONSTANT PLS_INTEGER := c_products * 0.20; -- 20 % of the catalogue
    c_hot_share    CONSTANT NUMBER := 0.80;                   -- receives 80 % of the lines
    c_big_clients  CONSTANT PLS_INTEGER := c_clients * 0.005; -- 0.5 % of the clients
    c_big_share    CONSTANT NUMBER := 0.20;                   -- place 20 % of the orders
    c_cancel_rate  CONSTANT NUMBER := 0.05;

    c_first_day CONSTANT DATE := DATE '2024-01-01';
    c_days      CONSTANT PLS_INTEGER := DATE '2026-01-01' - DATE '2024-01-01';

    TYPE t_numbers    IS TABLE OF NUMBER INDEX BY PLS_INTEGER;
    TYPE t_names      IS TABLE OF VARCHAR2(80 CHAR);
    TYPE t_categories IS TABLE OF categories%ROWTYPE INDEX BY PLS_INTEGER;
    TYPE t_clients    IS TABLE OF clients%ROWTYPE INDEX BY PLS_INTEGER;
    TYPE t_products   IS TABLE OF produits%ROWTYPE INDEX BY PLS_INTEGER;
    TYPE t_orders     IS TABLE OF commandes%ROWTYPE INDEX BY PLS_INTEGER;
    TYPE t_lines      IS TABLE OF lignes_commande%ROWTYPE INDEX BY PLS_INTEGER;

    v_category_names t_names := t_names(
        'Informatique', 'Téléphonie', 'Image et son', 'Électroménager', 'Cuisine',
        'Maison', 'Décoration', 'Literie', 'Bricolage', 'Jardin',
        'Auto et moto', 'Sport', 'Plein air', 'Mode femme', 'Mode homme',
        'Mode enfant', 'Chaussures', 'Bagagerie', 'Bijoux et montres', 'Beauté',
        'Santé', 'Bébé', 'Jouets', 'Jeux vidéo', 'Livres',
        'Papeterie', 'Musique', 'Animalerie', 'Épicerie', 'Artisanat');
    v_first_names t_names := t_names(
        'Amine', 'Salma', 'Youssef', 'Imane', 'Mehdi', 'Khadija', 'Omar', 'Hajar',
        'Anas', 'Meryem', 'Hamza', 'Nada', 'Ayoub', 'Zineb', 'Reda', 'Asmae');
    v_last_names t_names := t_names(
        'Alaoui', 'Bennani', 'Chraibi', 'Daoudi', 'El Fassi', 'Filali', 'Guessous',
        'Hajji', 'Idrissi', 'Jabri', 'Kettani', 'Lahlou', 'Mansouri', 'Naciri',
        'Ouazzani', 'Rami', 'Sebti', 'Tazi', 'Berrada', 'Ziani');
    v_regions t_names := t_names('Nord', 'Centre', 'Sud', 'Est', 'Ouest');

    v_categories t_categories;
    v_clients    t_clients;
    v_products   t_products;
    v_orders     t_orders;
    v_lines      t_lines;

    v_product_rank  t_numbers; -- shuffled product ids, hot ones first
    v_client_rank   t_numbers; -- shuffled client ids, big ones first
    v_client_cumul  t_numbers; -- cumulative ordering weight per client rank
    v_day_cumul     t_numbers; -- cumulative weight per calendar day
    v_day_orders    t_numbers; -- number of orders per calendar day

    v_order_id  PLS_INTEGER := 0;
    v_line_no   PLS_INTEGER := 0;
    v_total     NUMBER := 0;
    v_day       DATE;
    v_factor    NUMBER;

    -- Uniform integer between 1 and p_max.
    FUNCTION rand_int(p_max PLS_INTEGER) RETURN PLS_INTEGER IS
    BEGIN
        RETURN 1 + TRUNC(DBMS_RANDOM.VALUE * p_max);
    END;

    -- Position of the first cumulative weight above a random draw.
    FUNCTION weighted_pick(p_cumul t_numbers, p_low PLS_INTEGER, p_high PLS_INTEGER)
        RETURN PLS_INTEGER IS
        v_low    PLS_INTEGER := p_low;
        v_high   PLS_INTEGER := p_high;
        v_mid    PLS_INTEGER;
        v_target NUMBER := DBMS_RANDOM.VALUE * p_cumul(p_high);
    BEGIN
        WHILE v_low < v_high LOOP
            v_mid := TRUNC((v_low + v_high) / 2);
            IF p_cumul(v_mid) > v_target THEN
                v_high := v_mid;
            ELSE
                v_low := v_mid + 1;
            END IF;
        END LOOP;
        RETURN v_low;
    END;

    -- Fisher-Yates permutation of 1..p_size.
    PROCEDURE shuffle(p_ids IN OUT NOCOPY t_numbers, p_size PLS_INTEGER) IS
        v_other PLS_INTEGER;
        v_tmp   NUMBER;
    BEGIN
        FOR i IN 1 .. p_size LOOP
            p_ids(i) := i;
        END LOOP;
        FOR i IN REVERSE 2 .. p_size LOOP
            v_other := rand_int(i);
            v_tmp := p_ids(i);
            p_ids(i) := p_ids(v_other);
            p_ids(v_other) := v_tmp;
        END LOOP;
    END;

    -- Winter sales, summer sales and end of year are busier.
    FUNCTION day_weight(p_day DATE) RETURN NUMBER IS
        v_mmdd VARCHAR2(4) := TO_CHAR(p_day, 'MMDD');
    BEGIN
        RETURN CASE
                   WHEN v_mmdd BETWEEN '0107' AND '0207' THEN 2.0
                   WHEN v_mmdd BETWEEN '0701' AND '0731' THEN 1.8
                   WHEN v_mmdd BETWEEN '1115' AND '1231' THEN 2.5
                   ELSE 1.0
               END;
    END;

    FUNCTION order_status(p_day DATE) RETURN VARCHAR2 IS
        v_draw NUMBER;
    BEGIN
        IF DBMS_RANDOM.VALUE < c_cancel_rate THEN
            RETURN 'ANNULEE';
        END IF;
        v_draw := DBMS_RANDOM.VALUE;
        IF p_day >= DATE '2025-12-25' THEN
            RETURN CASE WHEN v_draw < 0.5 THEN 'EN_ATTENTE' ELSE 'PAYEE' END;
        ELSIF p_day >= DATE '2025-12-01' THEN
            RETURN CASE WHEN v_draw < 0.2 THEN 'PAYEE'
                        WHEN v_draw < 0.5 THEN 'EXPEDIEE'
                        ELSE 'LIVREE' END;
        END IF;
        RETURN CASE WHEN v_draw < 0.01 THEN 'PAYEE'
                    WHEN v_draw < 0.03 THEN 'EXPEDIEE'
                    ELSE 'LIVREE' END;
    END;

    FUNCTION line_count RETURN PLS_INTEGER IS
        v_draw NUMBER := DBMS_RANDOM.VALUE;
    BEGIN
        -- Mean 3.04 lines per order.
        RETURN CASE WHEN v_draw < 0.10 THEN 1
                    WHEN v_draw < 0.34 THEN 2
                    WHEN v_draw < 0.64 THEN 3
                    WHEN v_draw < 0.88 THEN 4
                    ELSE 5 END;
    END;

    FUNCTION quantity RETURN PLS_INTEGER IS
        v_draw NUMBER := DBMS_RANDOM.VALUE;
    BEGIN
        RETURN CASE WHEN v_draw < 0.55 THEN 1
                    WHEN v_draw < 0.80 THEN 2
                    WHEN v_draw < 0.90 THEN 3
                    WHEN v_draw < 0.96 THEN 4
                    ELSE 5 END;
    END;

    PROCEDURE add_lines(p_order_id PLS_INTEGER, p_price_factor NUMBER) IS
        v_used    t_numbers;
        v_count   PLS_INTEGER := line_count;
        v_added   PLS_INTEGER := 0;
        v_rank    PLS_INTEGER;
        v_product PLS_INTEGER;
    BEGIN
        WHILE v_added < v_count LOOP
            IF DBMS_RANDOM.VALUE < c_hot_share THEN
                -- Slight slope inside the hot group so that a top 10 stands out.
                v_rank := 1 + TRUNC(c_hot_products * POWER(DBMS_RANDOM.VALUE, 1.5));
            ELSE
                v_rank := c_hot_products + rand_int(c_products - c_hot_products);
            END IF;
            v_product := v_product_rank(v_rank);

            -- A product appears at most once per order.
            IF NOT v_used.EXISTS(v_product) THEN
                v_used(v_product) := 1;
                v_added := v_added + 1;
                v_line_no := v_line_no + 1;
                v_lines(v_line_no).id_commande := p_order_id;
                v_lines(v_line_no).id_produit := v_product;
                v_lines(v_line_no).quantite := quantity;
                v_lines(v_line_no).prix_unitaire :=
                    ROUND(v_products(v_product).prix_courant * p_price_factor, 2);
            END IF;
        END LOOP;
    END;

    -- Orders go first: the lines reference them.
    PROCEDURE flush_orders IS
    BEGIN
        FORALL i IN 1 .. v_orders.COUNT
            INSERT INTO commandes VALUES v_orders(i);
        FORALL i IN 1 .. v_lines.COUNT
            INSERT INTO lignes_commande VALUES v_lines(i);
        v_orders.DELETE;
        v_lines.DELETE;
        v_line_no := 0;
    END;
BEGIN
    -- A single seed and a fixed call order make the data set reproducible.
    DBMS_RANDOM.SEED(c_seed);

    FOR i IN 1 .. c_categories LOOP
        v_categories(i).id_categorie := i;
        v_categories(i).nom := v_category_names(i);
    END LOOP;
    FORALL i IN 1 .. c_categories
        INSERT INTO categories VALUES v_categories(i);

    FOR i IN 1 .. c_clients LOOP
        v_clients(i).id_client := i;
        v_clients(i).nom := v_first_names(rand_int(v_first_names.COUNT)) || ' ' ||
                            v_last_names(rand_int(v_last_names.COUNT));
        v_clients(i).email := 'client' || i || '@example.com';
        v_clients(i).telephone := '06' || LPAD(rand_int(100000000) - 1, 8, '0');
        v_clients(i).adresse := rand_int(200) || ' rue ' || rand_int(500);
        v_clients(i).region := v_regions(rand_int(v_regions.COUNT));
        -- Every client registered before the first order date.
        v_clients(i).date_inscription := DATE '2022-01-01' + rand_int(730) - 1;
    END LOOP;
    FORALL i IN 1 .. c_clients
        INSERT INTO clients VALUES v_clients(i);

    FOR i IN 1 .. c_products LOOP
        v_products(i).id_produit := i;
        v_products(i).id_categorie := rand_int(c_categories);
        v_products(i).nom := 'Produit ' || i;
        -- Many cheap products, few expensive ones.
        v_products(i).prix_courant := ROUND(10 + POWER(DBMS_RANDOM.VALUE, 3) * 2990, 2);
    END LOOP;
    FORALL i IN 1 .. c_products
        INSERT INTO produits VALUES v_products(i);

    shuffle(v_product_rank, c_products);
    shuffle(v_client_rank, c_clients);

    -- Big clients share c_big_share evenly. The others get uneven weights, so
    -- most are occasional buyers and some never order.
    FOR i IN 1 .. c_big_clients LOOP
        v_total := v_total + c_big_share / c_big_clients;
        v_client_cumul(i) := v_total;
    END LOOP;
    DECLARE
        v_weights t_numbers;
        v_sum     NUMBER := 0;
    BEGIN
        FOR i IN c_big_clients + 1 .. c_clients LOOP
            v_weights(i) := POWER(DBMS_RANDOM.VALUE, 3);
            v_sum := v_sum + v_weights(i);
        END LOOP;
        FOR i IN c_big_clients + 1 .. c_clients LOOP
            v_total := v_total + (1 - c_big_share) * v_weights(i) / v_sum;
            v_client_cumul(i) := v_total;
        END LOOP;
    END;

    -- Draw how many orders each day receives, then create them day by day so
    -- that identifiers grow with time, as in a live system.
    v_total := 0;
    FOR d IN 1 .. c_days LOOP
        v_total := v_total + day_weight(c_first_day + d - 1);
        v_day_cumul(d) := v_total;
        v_day_orders(d) := 0;
    END LOOP;
    FOR i IN 1 .. c_orders LOOP
        DECLARE
            v_index PLS_INTEGER := weighted_pick(v_day_cumul, 1, c_days);
        BEGIN
            v_day_orders(v_index) := v_day_orders(v_index) + 1;
        END;
    END LOOP;

    FOR d IN 1 .. c_days LOOP
        v_day := c_first_day + d - 1;
        -- Historical price: 2024 was 5 % cheaper, sales periods give 20 % off.
        v_factor := CASE WHEN v_day < DATE '2025-01-01' THEN 0.95 ELSE 1 END *
                    CASE WHEN day_weight(v_day) IN (2.0, 1.8) THEN 0.80 ELSE 1 END;

        FOR k IN 1 .. v_day_orders(d) LOOP
            v_order_id := v_order_id + 1;
            DECLARE
                v_slot PLS_INTEGER := v_orders.COUNT + 1;
            BEGIN
                v_orders(v_slot).id_commande := v_order_id;
                v_orders(v_slot).id_client :=
                    v_client_rank(weighted_pick(v_client_cumul, 1, c_clients));
                v_orders(v_slot).date_commande :=
                    v_day + TRUNC((k - 1 + DBMS_RANDOM.VALUE) / v_day_orders(d) * 86400) / 86400;
                v_orders(v_slot).statut := order_status(v_day);
            END;
            add_lines(v_order_id, v_factor);

            IF v_orders.COUNT >= c_batch THEN
                flush_orders;
            END IF;
        END LOOP;
    END LOOP;
    flush_orders;
    COMMIT;
END;
/

-- Move identity sequences past the explicit ids.
ALTER TABLE clients MODIFY (id_client GENERATED BY DEFAULT ON NULL AS IDENTITY (START WITH LIMIT VALUE));
ALTER TABLE categories MODIFY (id_categorie GENERATED BY DEFAULT ON NULL AS IDENTITY (START WITH LIMIT VALUE));
ALTER TABLE produits MODIFY (id_produit GENERATED BY DEFAULT ON NULL AS IDENTITY (START WITH LIMIT VALUE));
ALTER TABLE commandes MODIFY (id_commande GENERATED BY DEFAULT ON NULL AS IDENTITY (START WITH LIMIT VALUE));

EXEC DBMS_STATS.GATHER_SCHEMA_STATS('COMMERCE')
SET TIMING OFF

PROMPT === Row counts
SELECT 'CLIENTS' AS table_name, COUNT(*) AS row_count FROM clients
UNION ALL SELECT 'CATEGORIES', COUNT(*) FROM categories
UNION ALL SELECT 'PRODUITS', COUNT(*) FROM produits
UNION ALL SELECT 'COMMANDES', COUNT(*) FROM commandes
UNION ALL SELECT 'LIGNES_COMMANDE', COUNT(*) FROM lignes_commande;

PROMPT === Popularity: share of quantities sold by the best 20 % of products
WITH sales AS (
    SELECT p.id_produit, NVL(SUM(l.quantite), 0) AS qty
    FROM produits p LEFT JOIN lignes_commande l ON l.id_produit = p.id_produit
    GROUP BY p.id_produit
), ranked AS (
    SELECT qty, NTILE(5) OVER (ORDER BY qty DESC, id_produit) AS quintile FROM sales
)
SELECT ROUND(100 * SUM(CASE WHEN quintile = 1 THEN qty END) / SUM(qty), 1) AS top_20_pct_share
FROM ranked;

PROMPT === Seasonality: average orders per day by period
WITH days AS (
    SELECT TRUNC(date_commande) AS jour, COUNT(*) AS orders
    FROM commandes GROUP BY TRUNC(date_commande)
)
SELECT CASE
           WHEN TO_CHAR(jour, 'MMDD') BETWEEN '0107' AND '0207' THEN 'Soldes hiver'
           WHEN TO_CHAR(jour, 'MMDD') BETWEEN '0701' AND '0731' THEN 'Soldes ete'
           WHEN TO_CHAR(jour, 'MMDD') BETWEEN '1115' AND '1231' THEN 'Fin d annee'
           ELSE 'Hors periode'
       END AS periode,
       COUNT(*) AS days_count,
       SUM(orders) AS orders,
       ROUND(AVG(orders), 1) AS orders_per_day
FROM days
GROUP BY CASE
           WHEN TO_CHAR(jour, 'MMDD') BETWEEN '0107' AND '0207' THEN 'Soldes hiver'
           WHEN TO_CHAR(jour, 'MMDD') BETWEEN '0701' AND '0731' THEN 'Soldes ete'
           WHEN TO_CHAR(jour, 'MMDD') BETWEEN '1115' AND '1231' THEN 'Fin d annee'
           ELSE 'Hors periode'
       END
ORDER BY orders_per_day DESC;

PROMPT === Clients by number of orders
WITH per_client AS (
    SELECT c.id_client, COUNT(o.id_commande) AS orders
    FROM clients c LEFT JOIN commandes o ON o.id_client = c.id_client
    GROUP BY c.id_client
)
SELECT CASE
           WHEN orders = 0 THEN '0'
           WHEN orders <= 5 THEN '1-5'
           WHEN orders <= 20 THEN '6-20'
           WHEN orders <= 99 THEN '21-99'
           ELSE '100+'
       END AS order_range,
       COUNT(*) AS clients,
       MIN(orders) AS min_orders,
       MAX(orders) AS max_orders,
       SUM(orders) AS total_orders
FROM per_client
GROUP BY CASE
           WHEN orders = 0 THEN '0'
           WHEN orders <= 5 THEN '1-5'
           WHEN orders <= 20 THEN '6-20'
           WHEN orders <= 99 THEN '21-99'
           ELSE '100+'
       END
ORDER BY min_orders;

PROMPT === Order statuses
SELECT statut, COUNT(*) AS orders,
       ROUND(100 * RATIO_TO_REPORT(COUNT(*)) OVER (), 2) AS pct
FROM commandes
GROUP BY statut
ORDER BY orders DESC;

PROMPT === Lines per order, dates and historical prices
SELECT MIN(n) AS min_lines, ROUND(AVG(n), 2) AS avg_lines, MAX(n) AS max_lines
FROM (SELECT COUNT(*) AS n FROM lignes_commande GROUP BY id_commande);
SELECT TO_CHAR(MIN(date_commande), 'YYYY-MM-DD') AS first_order,
       TO_CHAR(MAX(date_commande), 'YYYY-MM-DD') AS last_order
FROM commandes;
SELECT ROUND(100 * AVG(CASE WHEN l.prix_unitaire <> p.prix_courant THEN 1 ELSE 0 END), 1)
           AS pct_lines_price_differs
FROM lignes_commande l JOIN produits p ON p.id_produit = l.id_produit;

-- Identical values after two loads prove that the data set is reproducible.
PROMPT === Fingerprints
COLUMN fingerprint FORMAT 999999999999999999999
SELECT 'CLIENTS' AS table_name,
       SUM(ORA_HASH(id_client || '|' || nom || '|' || email || '|' || telephone || '|' ||
                    adresse || '|' || region || '|' ||
                    TO_CHAR(date_inscription, 'YYYYMMDD'))) AS fingerprint
FROM clients
UNION ALL
SELECT 'PRODUITS', SUM(ORA_HASH(id_produit || '|' || id_categorie || '|' || prix_courant))
FROM produits
UNION ALL
SELECT 'COMMANDES', SUM(ORA_HASH(id_commande || '|' || id_client || '|' ||
                                 TO_CHAR(date_commande, 'YYYYMMDDHH24MISS') || '|' || statut))
FROM commandes
UNION ALL
SELECT 'LIGNES_COMMANDE', SUM(ORA_HASH(id_commande || '|' || id_produit || '|' ||
                                       quantite || '|' || prix_unitaire))
FROM lignes_commande;

SET DEFINE OFF
