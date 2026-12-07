-- Atomic upvote RPC: replaces the client-side PATCH that was vulnerable to race
-- conditions and vote stuffing. The function increments upvotes in a single atomic
-- UPDATE, and only on approved reviews.
--
-- Run this in the Supabase SQL Editor (Dashboard > SQL Editor > New Query).
-- After running, verify with the test query at the bottom.
--
-- Rollback: DROP FUNCTION IF EXISTS increment_upvotes(uuid);

-- ─── Create the function ───────────────────────────────────────────────
CREATE OR REPLACE FUNCTION increment_upvotes(review_id uuid)
RETURNS void
LANGUAGE sql
VOLATILE
SECURITY DEFINER
AS $$
  UPDATE reviews
  SET upvotes = upvotes + 1
  WHERE id = review_id
    AND status = 'approved';
$$;

-- ─── Grant execute to anon (the role used by the public site) ──────────
GRANT EXECUTE ON FUNCTION increment_upvotes(uuid) TO anon;
GRANT EXECUTE ON FUNCTION increment_upvotes(uuid) TO authenticated;

-- ─── Verify ────────────────────────────────────────────────────────────
-- After running the above, test with:
--   SELECT increment_upvotes('00000000-0000-0000-0000-000000000000'::uuid);
-- It should return successfully (void) even for a nonexistent ID — it just updates 0 rows.
