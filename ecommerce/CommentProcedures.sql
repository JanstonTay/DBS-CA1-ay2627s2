-- ============================================
-- CA1: COMMENT STORED PROCEDURES AND FUNCTIONS
-- Run AFTER CreateReviewCommentTables.sql and ReviewProcedures.sql.
--
-- Write operations are PROCEDURES (call with CALL ...).
-- Read operations are FUNCTIONS    (call with SELECT * FROM ...).
-- Same error codes as ReviewProcedures.sql:
--   22023 -> 400, 42501 -> 403, P0002 -> 404
-- ============================================

BEGIN;

-- --------------------------------------------
-- create_comment: comment on a review, or reply to a comment
-- Rules:
--   * the text cannot be empty or longer than 500 characters
--   * the member must exist
--   * the review must exist
--   * top-level comment (no parent): not allowed on your own review,
--     the review's author may only reply
--   * reply: the parent must be a comment on the same review and
--     must not be deleted
-- The new comment's id is returned in p_comment_id.
-- Usage: CALL create_comment(3, 1, NULL, 'Is it dishwasher safe?', NULL);
--        CALL create_comment(2, 1, 1, 'Yes, the lid too.', NULL);
-- --------------------------------------------
CREATE OR REPLACE PROCEDURE public.create_comment(
    p_member_id         INTEGER,
    p_review_id         INTEGER,
    p_parent_comment_id INTEGER,
    p_comment_text      TEXT,
    INOUT p_comment_id  INTEGER DEFAULT NULL
)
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

-- --------------------------------------------
-- get_comments: the whole conversation on one review, as a thread
-- Rules:
--   * the review must exist (no comments yet = 0 rows, not an error)
--   * top-level comments and replies to any depth (WITH RECURSIVE)
--   * each comment is followed by its replies; siblings oldest first
--   * depth 0 = top-level comment, 1 = reply, 2 = reply to a reply ...
--   * a deleted comment still shows (so its replies keep their place)
--     as '[deleted]', without the writer's id or username
--   * is_review_author = the writer also wrote the review ("Author" badge)
-- Usage: SELECT * FROM get_comments(1);
-- --------------------------------------------
CREATE OR REPLACE FUNCTION public.get_comments(
    p_review_id INTEGER
)
RETURNS TABLE (
    comment_id        INTEGER,
    parent_comment_id INTEGER,
    member_id         INTEGER,
    username          VARCHAR,
    comment_text      TEXT,
    created_at        TIMESTAMP,
    is_deleted        BOOLEAN,
    is_review_author  BOOLEAN,
    depth             INTEGER
)
LANGUAGE plpgsql
STABLE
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

-- --------------------------------------------
-- delete_comment: a member deletes their own comment
-- Rules:
--   * the comment must exist and not already be deleted
--   * only the writer can delete it
--   * no replies: the comment is removed completely
--   * has replies: it becomes '[deleted]' (text erased) so the
--     replies keep their place
--   * a '[deleted]' placeholder whose last reply is removed is
--     removed too, all the way up the thread
-- p_kept_as_placeholder returns TRUE when it became '[deleted]'.
-- Usage: CALL delete_comment(3, 1, NULL);
-- --------------------------------------------
CREATE OR REPLACE PROCEDURE public.delete_comment(
    p_member_id   INTEGER,
    p_comment_id  INTEGER,
    INOUT p_kept_as_placeholder BOOLEAN DEFAULT NULL
)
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

COMMIT;
