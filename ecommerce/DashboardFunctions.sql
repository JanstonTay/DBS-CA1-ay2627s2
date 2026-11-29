-- ============================================
-- CA1: ADMIN DASHBOARD FUNCTION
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
-- Rules:
--   * the start date cannot be after the end date
--   * the status must be one of the three above
--   * an order with no items still shows (quantity 0, total 0),
--     so it is not lost from the order count
-- Newest orders first.
-- Usage: SELECT * FROM get_sale_order_summary('2025-01-01', '2025-03-31', 'COMPLETED');
--        SELECT * FROM get_sale_order_summary();   -- everything
-- --------------------------------------------
DROP FUNCTION IF EXISTS public.get_sale_order_summary;

CREATE FUNCTION public.get_sale_order_summary(
    p_start_date DATE    DEFAULT NULL,
    p_end_date   DATE    DEFAULT NULL,
    p_status     VARCHAR DEFAULT NULL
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
BEGIN
    IF p_start_date > p_end_date THEN
        RAISE EXCEPTION 'The start date cannot be after the end date.' USING ERRCODE = '22023';
    END IF;

    IF p_status IS NOT NULL AND p_status NOT IN ('COMPLETED', 'PACKING', 'CANCELLED') THEN
        RAISE EXCEPTION 'Status must be COMPLETED, PACKING or CANCELLED.' USING ERRCODE = '22023';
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
     WHERE (p_start_date IS NULL OR so.order_datetime >= p_start_date)
       AND (p_end_date   IS NULL OR so.order_datetime <  p_end_date + 1)  -- whole end day
       AND (p_status     IS NULL OR so.status = p_status)
     ORDER BY so.order_datetime DESC, so.id, i.id;
END;
$$;

COMMIT;
