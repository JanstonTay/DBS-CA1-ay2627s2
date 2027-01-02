--
-- PostgreSQL database dump
--

\restrict 0BBoJ8cF2lOwJRyC74ETuYPfWvmjUbjSUVpW77Ti6Mh78wKugq6qbSLnrHuAWio

-- Dumped from database version 18.3
-- Dumped by pg_dump version 18.3

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: create_comment(integer, integer, integer, text, integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.create_comment(IN p_member_id integer, IN p_review_id integer, IN p_parent_comment_id integer, IN p_comment_text text, INOUT p_comment_id integer DEFAULT NULL::integer)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_review_author INTEGER;
    v_parent_review INTEGER;
    v_parent_deleted TIMESTAMP;
BEGIN
    -- \S = any visible character, so only spaces, tabs or new lines counts as empty
    IF p_comment_text IS NULL OR p_comment_text !~ '\S' THEN
        RAISE EXCEPTION 'Comment can''t be empty.' USING ERRCODE = '22023';
    END IF;

    IF length(btrim(p_comment_text, E' \t\r\n')) > 500 THEN
        RAISE EXCEPTION 'Comment cannot be longer than 500 characters.' USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.member WHERE id = p_member_id) THEN
        RAISE EXCEPTION 'Member not found.' USING ERRCODE = 'P0002';
    END IF;

    SELECT member_id INTO v_review_author
      FROM public.review
     WHERE id = p_review_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Review not found.' USING ERRCODE = 'P0002';
    END IF;

    IF p_parent_comment_id IS NULL THEN
        IF v_review_author = p_member_id THEN
            RAISE EXCEPTION 'You can''t comment on your own review - reply instead.' USING ERRCODE = '42501';
        END IF;
    ELSE
        -- lock the parent so it can't be deleted while we reply to it
        SELECT review_id, deleted_at INTO v_parent_review, v_parent_deleted
          FROM public.comment
         WHERE id = p_parent_comment_id
           FOR UPDATE;

        IF NOT FOUND OR v_parent_review <> p_review_id THEN
            RAISE EXCEPTION 'Comment not found.' USING ERRCODE = 'P0002';
        END IF;

        IF v_parent_deleted IS NOT NULL THEN
            RAISE EXCEPTION 'You can''t reply to a deleted comment.' USING ERRCODE = '22023';
        END IF;
    END IF;

    INSERT INTO public.comment (review_id, member_id, parent_comment_id, comment_text)
    VALUES (p_review_id, p_member_id, p_parent_comment_id, btrim(p_comment_text, E' \t\r\n'))
    RETURNING id INTO p_comment_id;
END;
$$;


--
-- Name: create_review(integer, integer, integer, text, integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.create_review(IN p_member_id integer, IN p_product_id integer, IN p_rating integer, IN p_review_text text, INOUT p_review_id integer DEFAULT NULL::integer)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_has_ordered   BOOLEAN;
    v_has_completed BOOLEAN;
    v_has_pending   BOOLEAN;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.member WHERE id = p_member_id) THEN
        RAISE EXCEPTION 'Member not found.' USING ERRCODE = 'P0002';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.product WHERE id = p_product_id) THEN
        RAISE EXCEPTION 'Product not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM public.validate_review_input(p_rating, p_review_text);

    -- What has this member ordered for this product?
    SELECT COUNT(*) > 0,
           COUNT(*) FILTER (WHERE so.status = 'COMPLETED') > 0,
           COUNT(*) FILTER (WHERE so.status = 'PACKING') > 0
      INTO v_has_ordered, v_has_completed, v_has_pending
      FROM public.sale_order so
      JOIN public.sale_order_item soi ON soi.sale_order_id = so.id
     WHERE so.member_id = p_member_id
       AND soi.product_id = p_product_id;

    IF NOT v_has_ordered THEN
        RAISE EXCEPTION 'You can only review products you have purchased.' USING ERRCODE = '42501';
    END IF;

    IF NOT v_has_completed THEN
        IF v_has_pending THEN
            RAISE EXCEPTION 'Your order for this product is not completed yet. You can review it once it is completed.' USING ERRCODE = '42501';
        ELSE
            RAISE EXCEPTION 'Your order for this product was cancelled, so it cannot be reviewed.' USING ERRCODE = '42501';
        END IF;
    END IF;

    IF EXISTS (SELECT 1 FROM public.review WHERE member_id = p_member_id AND product_id = p_product_id) THEN
        RAISE EXCEPTION 'You have already reviewed this product. You can edit your existing review instead.' USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.review (member_id, product_id, rating, review_text)
    VALUES (p_member_id, p_product_id, p_rating, btrim(p_review_text, E' \t\r\n'))
    RETURNING id INTO p_review_id;

EXCEPTION
    -- Two identical requests at the same moment: the UNIQUE constraint wins
    WHEN unique_violation THEN
        RAISE EXCEPTION 'You have already reviewed this product. You can edit your existing review instead.' USING ERRCODE = '23505';
END;
$$;


--
-- Name: delete_comment(integer, integer, boolean); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.delete_comment(IN p_member_id integer, IN p_comment_id integer, INOUT p_kept_as_placeholder boolean DEFAULT NULL::boolean)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_owner   INTEGER;
    v_deleted TIMESTAMP;
    v_parent  INTEGER;
BEGIN
    -- lock the row so a reply can't be added while we delete it
    SELECT member_id, deleted_at, parent_comment_id
      INTO v_owner, v_deleted, v_parent
      FROM public.comment
     WHERE id = p_comment_id
       FOR UPDATE;

    IF NOT FOUND OR v_deleted IS NOT NULL THEN
        RAISE EXCEPTION 'Comment not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_owner IS DISTINCT FROM p_member_id THEN
        RAISE EXCEPTION 'You can only delete your own comments.' USING ERRCODE = '42501';
    END IF;

    IF EXISTS (SELECT 1 FROM public.comment WHERE parent_comment_id = p_comment_id) THEN
        UPDATE public.comment
           SET deleted_at = now(), comment_text = NULL
         WHERE id = p_comment_id;
        p_kept_as_placeholder := TRUE;
        RETURN;
    END IF;

    DELETE FROM public.comment WHERE id = p_comment_id;
    p_kept_as_placeholder := FALSE;

    -- tidy up: remove '[deleted]' parents that now have no replies left
    WHILE v_parent IS NOT NULL LOOP
        DELETE FROM public.comment c
         WHERE c.id = v_parent
           AND c.deleted_at IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM public.comment r WHERE r.parent_comment_id = c.id)
        RETURNING c.parent_comment_id INTO v_parent;

        EXIT WHEN NOT FOUND;
    END LOOP;
END;
$$;


--
-- Name: delete_review(integer, integer, integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.delete_review(IN p_member_id integer, IN p_review_id integer, INOUT p_comments_deleted integer DEFAULT NULL::integer)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_owner_id INTEGER;
BEGIN
    SELECT member_id INTO v_owner_id
      FROM public.review
     WHERE id = p_review_id
       FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Review not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_owner_id IS DISTINCT FROM p_member_id THEN
        RAISE EXCEPTION 'You can only delete your own reviews.' USING ERRCODE = '42501';
    END IF;

    -- Remove the review's comments (and all their replies) and votes explicitly,
    -- so the behaviour is clear here and not only in the ON DELETE CASCADE rules.
    DELETE FROM public.comment WHERE review_id = p_review_id;
    GET DIAGNOSTICS p_comments_deleted = ROW_COUNT;

    DELETE FROM public.review_vote WHERE review_id = p_review_id;

    DELETE FROM public.review WHERE id = p_review_id;
END;
$$;


--
-- Name: get_comments(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_comments(p_review_id integer) RETURNS TABLE(comment_id integer, parent_comment_id integer, member_id integer, username character varying, comment_text text, created_at timestamp without time zone, is_deleted boolean, is_review_author boolean, depth integer)
    LANGUAGE plpgsql STABLE
    AS $$
DECLARE
    v_review_author INTEGER;
BEGIN
    SELECT r.member_id INTO v_review_author
      FROM public.review r
     WHERE r.id = p_review_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Review not found.' USING ERRCODE = 'P0002';
    END IF;

    RETURN QUERY
    WITH RECURSIVE
    -- number each comment among its siblings: oldest first
    numbered AS (
        SELECT c.id AS c_id, c.parent_comment_id AS c_parent, c.member_id AS c_member,
               c.comment_text AS c_text, c.created_at AS c_created, c.deleted_at AS c_deleted,
               ROW_NUMBER() OVER (PARTITION BY c.parent_comment_id
                                  ORDER BY c.created_at, c.id)::INTEGER AS sibling_no
          FROM public.comment c
         WHERE c.review_id = p_review_id
    ),
    -- walk down from the top-level comments, building a sort path
    thread AS (
        SELECT n.*, 0 AS lvl, ARRAY[n.sibling_no] AS sort_path
          FROM numbered n
         WHERE n.c_parent IS NULL
        UNION ALL
        SELECT n.*, t.lvl + 1, t.sort_path || n.sibling_no
          FROM numbered n
          JOIN thread t ON n.c_parent = t.c_id
    )
    SELECT t.c_id,
           t.c_parent,
           CASE WHEN t.c_deleted IS NULL THEN t.c_member END,
           CASE WHEN t.c_deleted IS NULL THEN m.username END,
           COALESCE(t.c_text, '[deleted]'),
           t.c_created,
           t.c_deleted IS NOT NULL,
           t.c_deleted IS NULL AND t.c_member = v_review_author,
           t.lvl
      FROM thread t
      JOIN public.member m ON m.id = t.c_member
     ORDER BY t.sort_path;
END;
$$;


--
-- Name: get_reviews(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_reviews(p_member_id integer) RETURNS TABLE(review_id integer, product_id integer, product_name character varying, rating smallint, review_text text, created_at timestamp without time zone, updated_at timestamp without time zone, is_edited boolean, helpful_count integer, comment_count integer)
    LANGUAGE plpgsql STABLE
    AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.member WHERE id = p_member_id) THEN
        RAISE EXCEPTION 'Member not found.' USING ERRCODE = 'P0002';
    END IF;

    RETURN QUERY
    SELECT r.id,
           r.product_id,
           p.name,
           r.rating,
           r.review_text,
           r.created_at,
           r.updated_at,
           r.updated_at > r.created_at,
           (SELECT COUNT(*)::INTEGER FROM public.review_vote rv WHERE rv.review_id = r.id),
           (SELECT COUNT(*)::INTEGER FROM public.comment c WHERE c.review_id = r.id AND c.deleted_at IS NULL)
      FROM public.review r
      JOIN public.product p ON p.id = r.product_id
     WHERE r.member_id = p_member_id
     ORDER BY r.updated_at DESC, r.id DESC;
END;
$$;


--
-- Name: get_sale_group_summary(character varying, date, date, character varying, character varying, character, character varying, character varying, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_sale_group_summary(p_group_by character varying, p_start_date date DEFAULT NULL::date, p_end_date date DEFAULT NULL::date, p_status character varying DEFAULT NULL::character varying, p_product_type character varying DEFAULT NULL::character varying, p_gender character DEFAULT NULL::bpchar, p_age_group character varying DEFAULT NULL::character varying, p_sort_by character varying DEFAULT NULL::character varying, p_top_n integer DEFAULT NULL::integer) RETURNS TABLE(rank_no bigint, group_name character varying, order_count bigint, total_quantity numeric, total_revenue numeric, growth_pct numeric)
    LANGUAGE plpgsql STABLE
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


--
-- Name: get_sale_order_summary(date, date, character varying, character varying, character, character varying, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_sale_order_summary(p_start_date date DEFAULT NULL::date, p_end_date date DEFAULT NULL::date, p_status character varying DEFAULT NULL::character varying, p_product_type character varying DEFAULT NULL::character varying, p_gender character DEFAULT NULL::bpchar, p_age_group character varying DEFAULT NULL::character varying, p_sort_by character varying DEFAULT NULL::character varying) RETURNS TABLE(order_id integer, order_datetime timestamp without time zone, customer_name character varying, gender character, product_name character varying, product_type character varying, quantity numeric, unit_price numeric, total_amount numeric, status character varying)
    LANGUAGE plpgsql STABLE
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


--
-- Name: get_sale_rollup_summary(date, date, character varying, character varying, character, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_sale_rollup_summary(p_start_date date DEFAULT NULL::date, p_end_date date DEFAULT NULL::date, p_status character varying DEFAULT NULL::character varying, p_product_type character varying DEFAULT NULL::character varying, p_gender character DEFAULT NULL::bpchar, p_age_group character varying DEFAULT NULL::character varying) RETURNS TABLE(row_type character varying, category character varying, product_name character varying, order_count bigint, total_quantity numeric, total_revenue numeric)
    LANGUAGE plpgsql STABLE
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


--
-- Name: set_review_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_review_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at := now();
    NEW.created_at := OLD.created_at;  -- the posted date can never be changed
    RETURN NEW;
END;
$$;


--
-- Name: toggle_review_vote(integer, integer, boolean, integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.toggle_review_vote(IN p_member_id integer, IN p_review_id integer, INOUT p_voted boolean DEFAULT NULL::boolean, INOUT p_helpful_count integer DEFAULT NULL::integer)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_owner_id INTEGER;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.member WHERE id = p_member_id) THEN
        RAISE EXCEPTION 'Member not found.' USING ERRCODE = 'P0002';
    END IF;

    SELECT member_id INTO v_owner_id FROM public.review WHERE id = p_review_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Review not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_owner_id = p_member_id THEN
        RAISE EXCEPTION 'You cannot vote on your own review.' USING ERRCODE = '42501';
    END IF;

    DELETE FROM public.review_vote WHERE member_id = p_member_id AND review_id = p_review_id;

    IF FOUND THEN
        p_voted := FALSE;
    ELSE
        INSERT INTO public.review_vote (member_id, review_id)
        VALUES (p_member_id, p_review_id)
        ON CONFLICT DO NOTHING;   -- a simultaneous identical click is ignored
        p_voted := TRUE;
    END IF;

    SELECT COUNT(*)::INTEGER INTO p_helpful_count
      FROM public.review_vote WHERE review_id = p_review_id;
END;
$$;


--
-- Name: update_review(integer, integer, integer, text); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.update_review(IN p_member_id integer, IN p_review_id integer, IN p_rating integer, IN p_review_text text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_owner_id INTEGER;
BEGIN
    SELECT member_id INTO v_owner_id
      FROM public.review
     WHERE id = p_review_id
       FOR UPDATE;   -- lock the row so two edits can't overlap

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Review not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_owner_id IS DISTINCT FROM p_member_id THEN
        RAISE EXCEPTION 'You can only edit your own reviews.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.validate_review_input(p_rating, p_review_text);

    UPDATE public.review
       SET rating = p_rating,
           review_text = btrim(p_review_text, E' \t\r\n')
     WHERE id = p_review_id;
END;
$$;


--
-- Name: validate_review_input(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_review_input(p_rating integer, p_review_text text) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF p_rating IS NULL THEN
        RAISE EXCEPTION 'Please choose a rating.' USING ERRCODE = '22023';
    END IF;

    IF p_rating NOT BETWEEN 1 AND 5 THEN
        RAISE EXCEPTION 'Rating must be between 1 and 5.' USING ERRCODE = '22023';
    END IF;

    -- \S = any visible character, so only spaces, tabs or new lines counts as empty
    IF p_review_text IS NULL OR p_review_text !~ '\S' THEN
        RAISE EXCEPTION 'Review text cannot be empty.' USING ERRCODE = '22023';
    END IF;

    IF length(btrim(p_review_text, E' \t\r\n')) > 1000 THEN
        RAISE EXCEPTION 'Review text cannot be longer than 1000 characters.' USING ERRCODE = '22023';
    END IF;
END;
$$;


--
-- Name: comment; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.comment (
    id integer NOT NULL,
    review_id integer NOT NULL,
    member_id integer NOT NULL,
    parent_comment_id integer,
    comment_text text,
    created_at timestamp without time zone DEFAULT now() NOT NULL,
    deleted_at timestamp without time zone,
    CONSTRAINT chk_comment_not_own_parent CHECK ((parent_comment_id <> id)),
    CONSTRAINT chk_comment_text_state CHECK ((((deleted_at IS NULL) AND (comment_text IS NOT NULL) AND (comment_text ~ '\S'::text)) OR ((deleted_at IS NOT NULL) AND (comment_text IS NULL))))
);


--
-- Name: comment_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.comment_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: comment_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.comment_id_seq OWNED BY public.comment.id;


--
-- Name: member; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member (
    id integer NOT NULL,
    username character varying(50) NOT NULL,
    email character varying(50) NOT NULL,
    dob date NOT NULL,
    password character varying(255) NOT NULL,
    role integer NOT NULL,
    gender character(1) NOT NULL
);


--
-- Name: member_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.member_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: member_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.member_id_seq OWNED BY public.member.id;


--
-- Name: member_role; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_role (
    id integer NOT NULL,
    name character varying(25)
);


--
-- Name: member_role_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.member_role_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: member_role_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.member_role_id_seq OWNED BY public.member_role.id;


--
-- Name: product; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.product (
    id integer NOT NULL,
    name character varying(255),
    description text,
    unit_price numeric NOT NULL,
    stock_quantity numeric DEFAULT 0 NOT NULL,
    country character varying(100),
    product_type character varying(50),
    image_url character varying(255) DEFAULT '/images/product.png'::character varying,
    manufactured_on timestamp without time zone
);


--
-- Name: product_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.product_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: product_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.product_id_seq OWNED BY public.product.id;


--
-- Name: review; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.review (
    id integer NOT NULL,
    member_id integer NOT NULL,
    product_id integer NOT NULL,
    rating smallint NOT NULL,
    review_text text NOT NULL,
    created_at timestamp without time zone DEFAULT now() NOT NULL,
    updated_at timestamp without time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_review_dates CHECK ((updated_at >= created_at)),
    CONSTRAINT chk_review_rating CHECK (((rating >= 1) AND (rating <= 5))),
    CONSTRAINT chk_review_text CHECK ((review_text ~ '\S'::text))
);


--
-- Name: product_rating_summary; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.product_rating_summary AS
 SELECT p.id AS product_id,
    (count(r.id))::integer AS review_count,
    COALESCE(round(avg(r.rating), 1), (0)::numeric) AS average_rating,
    (count(*) FILTER (WHERE (r.rating = 5)))::integer AS five_star,
    (count(*) FILTER (WHERE (r.rating = 4)))::integer AS four_star,
    (count(*) FILTER (WHERE (r.rating = 3)))::integer AS three_star,
    (count(*) FILTER (WHERE (r.rating = 2)))::integer AS two_star,
    (count(*) FILTER (WHERE (r.rating = 1)))::integer AS one_star
   FROM (public.product p
     LEFT JOIN public.review r ON ((r.product_id = p.id)))
  GROUP BY p.id;


--
-- Name: review_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.review_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: review_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.review_id_seq OWNED BY public.review.id;


--
-- Name: review_vote; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.review_vote (
    member_id integer NOT NULL,
    review_id integer NOT NULL,
    created_at timestamp without time zone DEFAULT now() NOT NULL
);


--
-- Name: sale_order; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sale_order (
    id integer NOT NULL,
    member_id integer,
    order_datetime timestamp without time zone NOT NULL,
    status character varying(10)
);


--
-- Name: sale_order_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sale_order_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sale_order_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sale_order_id_seq OWNED BY public.sale_order.id;


--
-- Name: sale_order_item; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sale_order_item (
    id integer NOT NULL,
    sale_order_id integer NOT NULL,
    product_id integer NOT NULL,
    quantity numeric NOT NULL
);


--
-- Name: sale_order_item_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sale_order_item_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sale_order_item_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sale_order_item_id_seq OWNED BY public.sale_order_item.id;


--
-- Name: comment id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.comment ALTER COLUMN id SET DEFAULT nextval('public.comment_id_seq'::regclass);


--
-- Name: member id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member ALTER COLUMN id SET DEFAULT nextval('public.member_id_seq'::regclass);


--
-- Name: member_role id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_role ALTER COLUMN id SET DEFAULT nextval('public.member_role_id_seq'::regclass);


--
-- Name: product id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product ALTER COLUMN id SET DEFAULT nextval('public.product_id_seq'::regclass);


--
-- Name: review id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review ALTER COLUMN id SET DEFAULT nextval('public.review_id_seq'::regclass);


--
-- Name: sale_order id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_order ALTER COLUMN id SET DEFAULT nextval('public.sale_order_id_seq'::regclass);


--
-- Name: sale_order_item id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_order_item ALTER COLUMN id SET DEFAULT nextval('public.sale_order_item_id_seq'::regclass);


--
-- Name: comment comment_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.comment
    ADD CONSTRAINT comment_pkey PRIMARY KEY (id);


--
-- Name: member member_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member
    ADD CONSTRAINT member_email_key UNIQUE (email);


--
-- Name: member member_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member
    ADD CONSTRAINT member_pkey PRIMARY KEY (id);


--
-- Name: member_role member_role_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_role
    ADD CONSTRAINT member_role_pkey PRIMARY KEY (id);


--
-- Name: member member_username_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member
    ADD CONSTRAINT member_username_key UNIQUE (username);


--
-- Name: review_vote pk_review_vote; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review_vote
    ADD CONSTRAINT pk_review_vote PRIMARY KEY (member_id, review_id);


--
-- Name: product product_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product
    ADD CONSTRAINT product_pkey PRIMARY KEY (id);


--
-- Name: review review_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review
    ADD CONSTRAINT review_pkey PRIMARY KEY (id);


--
-- Name: sale_order_item sale_order_item_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_order_item
    ADD CONSTRAINT sale_order_item_pkey PRIMARY KEY (id);


--
-- Name: sale_order sale_order_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_order
    ADD CONSTRAINT sale_order_pkey PRIMARY KEY (id);


--
-- Name: comment uq_comment_id_review; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.comment
    ADD CONSTRAINT uq_comment_id_review UNIQUE (id, review_id);


--
-- Name: review uq_review_member_product; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review
    ADD CONSTRAINT uq_review_member_product UNIQUE (member_id, product_id);


--
-- Name: idx_comment_parent_comment_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_comment_parent_comment_id ON public.comment USING btree (parent_comment_id);


--
-- Name: idx_comment_review_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_comment_review_id ON public.comment USING btree (review_id);


--
-- Name: idx_review_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_review_product_id ON public.review USING btree (product_id);


--
-- Name: idx_review_vote_review_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_review_vote_review_id ON public.review_vote USING btree (review_id);


--
-- Name: review trg_review_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_review_updated_at BEFORE UPDATE ON public.review FOR EACH ROW EXECUTE FUNCTION public.set_review_updated_at();


--
-- Name: comment fk_comment_member; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.comment
    ADD CONSTRAINT fk_comment_member FOREIGN KEY (member_id) REFERENCES public.member(id);


--
-- Name: comment fk_comment_parent_same_review; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.comment
    ADD CONSTRAINT fk_comment_parent_same_review FOREIGN KEY (parent_comment_id, review_id) REFERENCES public.comment(id, review_id) ON DELETE CASCADE;


--
-- Name: comment fk_comment_review; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.comment
    ADD CONSTRAINT fk_comment_review FOREIGN KEY (review_id) REFERENCES public.review(id) ON DELETE CASCADE;


--
-- Name: member fk_member_role_id; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member
    ADD CONSTRAINT fk_member_role_id FOREIGN KEY (role) REFERENCES public.member_role(id);


--
-- Name: review fk_review_member; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review
    ADD CONSTRAINT fk_review_member FOREIGN KEY (member_id) REFERENCES public.member(id);


--
-- Name: review fk_review_product; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review
    ADD CONSTRAINT fk_review_product FOREIGN KEY (product_id) REFERENCES public.product(id);


--
-- Name: review_vote fk_review_vote_member; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review_vote
    ADD CONSTRAINT fk_review_vote_member FOREIGN KEY (member_id) REFERENCES public.member(id);


--
-- Name: review_vote fk_review_vote_review; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.review_vote
    ADD CONSTRAINT fk_review_vote_review FOREIGN KEY (review_id) REFERENCES public.review(id) ON DELETE CASCADE;


--
-- Name: sale_order_item fk_sale_order_item_product; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_order_item
    ADD CONSTRAINT fk_sale_order_item_product FOREIGN KEY (product_id) REFERENCES public.product(id);


--
-- Name: sale_order_item fk_sale_order_item_sale_order; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_order_item
    ADD CONSTRAINT fk_sale_order_item_sale_order FOREIGN KEY (sale_order_id) REFERENCES public.sale_order(id);


--
-- Name: sale_order fk_sale_order_member; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_order
    ADD CONSTRAINT fk_sale_order_member FOREIGN KEY (member_id) REFERENCES public.member(id);


--
-- PostgreSQL database dump complete
--

\unrestrict 0BBoJ8cF2lOwJRyC74ETuYPfWvmjUbjSUVpW77Ti6Mh78wKugq6qbSLnrHuAWio

