-- Atomic upvote RPC: replaces the client-side PATCH that was open to race conditions
-- and vote stuffing (any caller could set upvotes to any number). The function adds
-- exactly 1, only on approved reviews.
--
-- Run in the Supabase SQL Editor (Dashboard > SQL Editor > New query), in two steps.
-- Take a backup first: python backup_supabase.py
--
-- Rollback for step 1: DROP FUNCTION IF EXISTS increment_upvotes(bigint);

-- ─── STEP 1: run now, BEFORE pushing the new entry.html ───────────────────
-- reviews.id is an integer, so the parameter is bigint (a uuid parameter would make
-- every call fail). search_path is pinned because SECURITY DEFINER functions run with
-- the owner's rights and must not resolve table names through a caller-controlled path.
CREATE OR REPLACE FUNCTION public.increment_upvotes(review_id bigint)
RETURNS void
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $$
  UPDATE public.reviews
  SET upvotes = upvotes + 1
  WHERE id = review_id
    AND status = 'approved';
$$;

REVOKE EXECUTE ON FUNCTION public.increment_upvotes(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.increment_upvotes(bigint) TO anon, authenticated;

-- Verify (should succeed and change nothing, since no review has id 0):
--   SELECT public.increment_upvotes(0);


-- ─── STEP 2: run only AFTER the new entry.html is live and Me Too works ───
-- (Applied 2026-12-07; anon PATCH of upvotes now returns 401 / 42501.)
-- Removes the direct write the old button relied on. Until this runs, anyone can still
-- PATCH upvotes to any number straight through the REST API.
--
--   REVOKE UPDATE (upvotes) ON public.reviews FROM anon;
--
-- Verify (expected: false):
--   SELECT has_column_privilege('anon', 'public.reviews', 'upvotes', 'UPDATE');
