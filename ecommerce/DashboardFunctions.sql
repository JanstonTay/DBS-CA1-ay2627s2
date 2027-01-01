-- ============================================
-- CA1: ADMIN DASHBOARD FUNCTIONS
-- Reads the 5 existing tables only; no new tables are needed
-- because every figure is worked out when the admin searches.
-- Same error codes as the other procedure files:
--   22023 -> 400 (bad input)
-- ============================================

BEGIN;

-- --------------------------------------------
-- get_sale_order_summary: one row per order line, for the admin
-- Filters (all optional, NULL = no filter, they combine):
--   * p_start_date / p_end_date: order date range, both days included
--   * p_status: COMPLETED, PACKING or CANCELLED
--   * p_product_type: product category, e.g. 'Insulated Bottle'
--   * p_gender: the customer's gender, M or F
--   * p_age_group: Under 18, 18-24, 25-34, 35-44 or 45+
--     (the customer's age on the order date)
-- Rules:
--   * the start date cannot be after the end date
--   * the status must be one of the three above
--   * the gender must be M or F
--   * the category must belong to at least one product
--   * the age group must be one of the five above
--   * an order with no items still shows (quantity 0, total 0),
--     so it is not lost from the order count
--   * with a category chosen, orders with no items drop out
--     (they have no category)
-- p_sort_by: 'order_date' (newest first, the default), 'total_amount'
--   (highest first), 'customer_name' (A-Z) or 'status' (A-Z).
--   Rows that tie are shown newest order first.
-- Usage: SELECT * FROM get_sale_order_summary('2025-01-01', '2025-03-31', 'COMPLETED');
--        SELECT * FROM get_sale_order_summary(NULL, NULL, NULL, 'Insulated Bottle', 'F');
--        SELECT * FROM get_sale_order_summary(p_age_group => '25-34');
--        SELECT * FROM get_sale_order_summary(p_gender => 'F', p_sort_by => 'total_amount');
--        SELECT * FROM get_sale_order_summary();   -- everything
-- --------------------------------------------
DROP FUNCTION IF EXISTS public.get_sale_order_summary;

CREATE FUNCTION public.get_sale_order_summary(
    p_start_date   DATE    DEFAULT NULL,
    p_end_date     DATE    DEFAULT NULL,
    p_status       VARCHAR DEFAULT NULL,
    p_product_type VARCHAR DEFAULT NULL,
    p_gender       CHAR(1) DEFAULT NULL,
    p_age_group    VARCHAR DEFAULT NULL,
    p_sort_by      VARCHAR DEFAULT NULL
)
RETURNS TABLE (
    order_id       INTEGER,
    order_datetime TIMESTAMP,
    customer_name  VARCHAR,
    gender         CHAR(1),
    product_name   VARCHAR,
    product_type   VARCHAR,
    quantity       NUMERIC,
    unit_price     NUMERIC,
    total_amount   NUMERIC,
    status         VARCHAR
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_sort VARCHAR := COALESCE(p_sort_by, 'order_date');
BEGIN
    IF p_start_date > p_end_date THEN
        RAISE EXCEPTION 'The start date cannot be after the end date.' USING ERRCODE = '22023';
    END IF;

    IF p_status IS NOT NULL AND p_status NOT IN ('COMPLETED', 'PACKING', 'CANCELLED') THEN
        RAISE EXCEPTION 'Status must be COMPLETED, PACKING or CANCELLED.' USING ERRCODE = '22023';
    END IF;

    IF p_gender IS NOT NULL AND p_gender NOT IN ('M', 'F') THEN
        RAISE EXCEPTION 'Gender must be M or F.' USING ERRCODE = '22023';
    END IF;

    IF p_product_type IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM public.product pr WHERE pr.product_type = p_product_type) THEN
        RAISE EXCEPTION 'Unknown product category.' USING ERRCODE = '22023';
    END IF;

    IF p_age_group IS NOT NULL AND p_age_group NOT IN ('Under 18', '18-24', '25-34', '35-44', '45+') THEN
        RAISE EXCEPTION 'Age group must be Under 18, 18-24, 25-34, 35-44 or 45+.' USING ERRCODE = '22023';
    END IF;

    IF v_sort NOT IN ('order_date', 'total_amount', 'customer_name', 'status') THEN
        RAISE EXCEPTION 'Sort by must be order_date, total_amount, customer_name or status.' USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT so.id,
           so.order_datetime,
           m.username,
           m.gender,
           p.name,
           p.product_type,
           COALESCE(i.quantity, 0),
           p.unit_price,
           COALESCE(i.quantity * p.unit_price, 0),
           so.status
      FROM public.sale_order so
      JOIN public.member m            ON m.id = so.member_id
      LEFT JOIN public.sale_order_item i ON i.sale_order_id = so.id  -- keeps orders with no items
      LEFT JOIN public.product p      ON p.id = i.product_id
     CROSS JOIN LATERAL (SELECT date_part('year', age(so.order_datetime::date, m.dob))::int AS age) a
     WHERE (p_start_date IS NULL OR so.order_datetime >= p_start_date)
       AND (p_end_date   IS NULL OR so.order_datetime <  p_end_date + 1)  -- whole end day
       AND (p_status     IS NULL OR so.status = p_status)
       AND (p_product_type IS NULL OR p.product_type = p_product_type)
       AND (p_gender       IS NULL OR m.gender = p_gender)
       AND (p_age_group    IS NULL OR p_age_group = CASE WHEN a.age < 18 THEN 'Under 18'
                                                         WHEN a.age < 25 THEN '18-24'
                                                         WHEN a.age < 35 THEN '25-34'
                                                         WHEN a.age < 45 THEN '35-44'
                                                         ELSE '45+' END)
     ORDER BY CASE WHEN v_sort = 'total_amount' THEN COALESCE(i.quantity * p.unit_price, 0) END DESC,
              CASE v_sort WHEN 'customer_name' THEN m.username
                          WHEN 'status'        THEN so.status END,
              so.order_datetime DESC, so.id, i.id;  -- default order, and the tie-break for the others
END;
$$;

-- --------------------------------------------
-- get_sale_group_summary: totals per product, category, member (customer) or month
-- p_group_by: 'product', 'category', 'member' or 'month' (required)
-- The other six filters are the same as get_sale_order_summary,
-- which this reads from, so they share the same rules and errors.
-- Orders with no items are left out (they have no product), except
-- the member and month views keep them (they are still orders), so
-- their order counts match the order list.
-- growth_pct (month view only): revenue change on the month before, in %,
-- worked out with LAG(); NULL for the first month.
-- p_sort_by: 'revenue', 'orders', 'quantity' (highest first) or 'name' (A-Z /
--   oldest month first). Default: 'name' for months, 'revenue' otherwise.
-- rank_no: RANK() on the sort figure (revenue when sorting by name);
--   ties share a rank.
-- p_top_n: keep only rank_no <= N (ties at the cut-off are kept). Must be >= 1.
-- Usage: SELECT * FROM get_sale_group_summary('category');
--        SELECT * FROM get_sale_group_summary('product', '2025-01-01', '2025-03-31');
--        SELECT * FROM get_sale_group_summary('member', p_sort_by => 'orders', p_top_n => 5);
--        SELECT * FROM get_sale_group_summary('month');
-- --------------------------------------------
DROP FUNCTION IF EXISTS public.get_sale_group_summary;

CREATE FUNCTION public.get_sale_group_summary(
    p_group_by     VARCHAR,
    p_start_date   DATE    DEFAULT NULL,
    p_end_date     DATE    DEFAULT NULL,
    p_status       VARCHAR DEFAULT NULL,
    p_product_type VARCHAR DEFAULT NULL,
    p_gender       CHAR(1) DEFAULT NULL,
    p_age_group    VARCHAR DEFAULT NULL,
    p_sort_by      VARCHAR DEFAULT NULL,
    p_top_n        INTEGER DEFAULT NULL
)
RETURNS TABLE (
    rank_no        BIGINT,
    group_name     VARCHAR,
    order_count    BIGINT,
    total_quantity NUMERIC,
    total_revenue  NUMERIC,
    growth_pct     NUMERIC
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_sort VARCHAR := COALESCE(p_sort_by, CASE WHEN p_group_by = 'month' THEN 'name' ELSE 'revenue' END);
BEGIN
    IF p_group_by IS NULL OR p_group_by NOT IN ('product', 'category', 'member', 'month') THEN
        RAISE EXCEPTION 'Group by must be product, category, member or month.' USING ERRCODE = '22023';
    END IF;

    IF v_sort NOT IN ('revenue', 'orders', 'quantity', 'name') THEN
        RAISE EXCEPTION 'Sort by must be revenue, orders, quantity or name.' USING ERRCODE = '22023';
    END IF;

    IF p_top_n < 1 THEN
        RAISE EXCEPTION 'Top N must be at least 1.' USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    WITH g AS (
        SELECT (CASE p_group_by WHEN 'product'  THEN s.product_name
                                WHEN 'category' THEN s.product_type
                                WHEN 'member'   THEN s.customer_name
                                ELSE to_char(s.order_datetime, 'YYYY-MM') END)::VARCHAR AS grp,
               count(DISTINCT s.order_id) AS orders,
               sum(s.quantity)            AS qty,
               sum(s.total_amount)        AS revenue
          FROM public.get_sale_order_summary(p_start_date, p_end_date, p_status,
                                             p_product_type, p_gender, p_age_group) s
         WHERE p_group_by IN ('member', 'month') OR s.product_name IS NOT NULL  -- product/category views skip orders with no items
         GROUP BY 1
    ), r AS (  -- growth and rank are worked out before Top N cuts any rows
        SELECT g.*,
               CASE WHEN p_group_by = 'month' THEN
                    round((g.revenue - lag(g.revenue) OVER (ORDER BY g.grp)) * 100
                          / NULLIF(lag(g.revenue) OVER (ORDER BY g.grp), 0), 1)
               END AS growth,
               rank() OVER (ORDER BY CASE v_sort WHEN 'orders'   THEN g.orders
                                                 WHEN 'quantity' THEN g.qty
                                                 ELSE g.revenue END DESC) AS rnk
          FROM g
    )
    SELECT r.rnk, r.grp, r.orders, r.qty, r.revenue, r.growth
      FROM r
     WHERE p_top_n IS NULL OR r.rnk <= p_top_n
     ORDER BY CASE WHEN v_sort = 'name' THEN r.grp END, r.rnk, r.grp;
END;
$$;

-- --------------------------------------------
-- get_sale_rollup_summary: sales per product with a subtotal per category
-- and a grand total, in one result, using GROUP BY ROLLUP
-- The six filters are the same as get_sale_order_summary, which this
-- reads from, so they share the same rules and errors.
-- Orders with no items are left out (they have no category).
-- row_type, from GROUPING(): 'Product', 'Category subtotal' or 'Grand total'.
-- Order: categories A-Z, products highest revenue first, then the
-- category's subtotal; the grand total comes last.
-- Usage: SELECT * FROM get_sale_rollup_summary();
--        SELECT * FROM get_sale_rollup_summary('2025-01-01', '2025-03-31', 'COMPLETED');
--        SELECT * FROM get_sale_rollup_summary(p_product_type => 'Insulated Bottle');
-- --------------------------------------------
DROP FUNCTION IF EXISTS public.get_sale_rollup_summary;

CREATE FUNCTION public.get_sale_rollup_summary(
    p_start_date   DATE    DEFAULT NULL,
    p_end_date     DATE    DEFAULT NULL,
    p_status       VARCHAR DEFAULT NULL,
    p_product_type VARCHAR DEFAULT NULL,
    p_gender       CHAR(1) DEFAULT NULL,
    p_age_group    VARCHAR DEFAULT NULL
)
RETURNS TABLE (
    row_type       VARCHAR,
    category       VARCHAR,
    product_name   VARCHAR,
    order_count    BIGINT,
    total_quantity NUMERIC,
    total_revenue  NUMERIC
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN QUERY
    SELECT (CASE WHEN GROUPING(s.product_type) = 1 THEN 'Grand total'
                 WHEN GROUPING(s.product_name) = 1 THEN 'Category subtotal'
                 ELSE 'Product' END)::VARCHAR,
           (CASE WHEN GROUPING(s.product_type) = 1 THEN 'All categories' ELSE s.product_type END)::VARCHAR,
           (CASE WHEN GROUPING(s.product_name) = 1 THEN 'All products' ELSE s.product_name END)::VARCHAR,
           count(DISTINCT s.order_id),
           sum(s.quantity),
           sum(s.total_amount)
      FROM public.get_sale_order_summary(p_start_date, p_end_date, p_status,
                                         p_product_type, p_gender, p_age_group) s
     WHERE s.product_name IS NOT NULL  -- orders with no items have no category
     GROUP BY ROLLUP (s.product_type, s.product_name)
     ORDER BY GROUPING(s.product_type), s.product_type,
              GROUPING(s.product_name), sum(s.total_amount) DESC, s.product_name;
END;
$$;

COMMIT;
