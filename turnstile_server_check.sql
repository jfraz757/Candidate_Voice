-- Server-side Cloudflare Turnstile check for the public forms (CandidateVoice).
--
-- Why: the Turnstile widgets only check in the browser. Anyone can skip the page and POST
-- straight to /rest/v1/submissions or /rest/v1/company_comments with the publishable key.
-- Worse, the "Public insert comments" policy is `with check (true)` and the status column
-- allows 'approved', so a direct POST can publish a comment with no moderation at all.
-- This moves both inserts behind functions that verify the Turnstile token with Cloudflare
-- first and force status = 'pending':
--   public.submit_review(p, turnstile_token)          index.html modal, submit.html, entry.html edit
--   public.submit_company_comment(p, turnstile_token) company.html
--
-- Prerequisite: the widget's SECRET key stored in Supabase Vault under the exact name
--   turnstile_secret_key
-- (Dashboard > Integrations > Vault > Add new secret). Never put it in this file or the repo.
--
-- Run in the SQL Editor of THIS project only (lawteswyjpkovzagnshn), in two steps.
-- Rollback for step 1: drop function public.submit_review(jsonb, text);
--                      drop function public.submit_company_comment(jsonb, text);
--                      drop function public.verify_turnstile(text);

-- ─── STEP 1: run now (changes nothing for visitors until the forms switch over) ───

create extension if not exists http with schema extensions;

create or replace function public.verify_turnstile(token text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  secret text;
  resp   extensions.http_response;
  body   jsonb;
begin
  if token is null or length(token) < 20 or length(token) > 4096 then
    raise exception 'turnstile: missing or malformed token';
  end if;

  select decrypted_secret into secret
  from vault.decrypted_secrets
  where name = 'turnstile_secret_key'
  limit 1;
  if secret is null then
    raise exception 'turnstile: secret not configured';
  end if;

  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '8000');
  resp := extensions.http_post(
    'https://challenges.cloudflare.com/turnstile/v0/siteverify',
    'secret=' || extensions.urlencode(secret) || '&response=' || extensions.urlencode(token),
    'application/x-www-form-urlencoded');

  if resp.status <> 200 then
    raise exception 'turnstile: verification service returned %', resp.status;
  end if;

  body := resp.content::jsonb;
  if coalesce((body ->> 'success')::boolean, false) is not true then
    -- error-codes never contain the secret; "invalid-input-response" means a bad/used token,
    -- "invalid-input-secret" means the Vault secret is wrong.
    raise exception 'turnstile: verification failed %', coalesce(body ->> 'error-codes', '[]');
  end if;

  -- One widget serves two sites; only accept tokens issued on this one.
  if coalesce(body ->> 'hostname', '') not in ('candidatevoice.org', 'www.candidatevoice.org') then
    raise exception 'turnstile: token was issued for a different site';
  end if;
end;
$$;

-- Internal only: callable by the submit functions, not by visitors.
revoke all on function public.verify_turnstile(text) from public, anon, authenticated;

create or replace function public.submit_review(p jsonb, turnstile_token text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  r public.submissions;
begin
  if p is null or jsonb_typeof(p) <> 'object' or octet_length(p::text) > 30000 then
    raise exception 'submission: invalid payload';
  end if;

  r := jsonb_populate_record(null::public.submissions, p);
  if coalesce(btrim(r.employer_name), '') = '' or r.ghosted_status is null then
    raise exception 'submission: employer name and outcome are required';
  end if;

  perform public.verify_turnstile(turnstile_token);

  -- Explicit column list: exactly what the three review forms collect (heard_about added
  -- December 2026 by add_heard_about_column.sql; run that first on a fresh database). status is forced to
  -- pending; update_notes carries "Update to review ID {id}" from the entry.html edit form.
  insert into public.submissions (
    employer_name, employer_website, position_applied, date_applied, date_rejected,
    ghosted_status, industry, when_ghosted, interview_invite, interview_rounds,
    salary_disclosed, cover_letter_required, take_home_assignment, essay_responses,
    resume_reentry, had_referral, heard_about, review_general, review_best, review_worst,
    submitter_email, update_notes, status)
  values (
    r.employer_name, r.employer_website, r.position_applied, r.date_applied, r.date_rejected,
    r.ghosted_status, r.industry, r.when_ghosted, r.interview_invite, r.interview_rounds,
    r.salary_disclosed, r.cover_letter_required, r.take_home_assignment, r.essay_responses,
    r.resume_reentry, r.had_referral, left(nullif(btrim(r.heard_about), ''), 100), r.review_general, r.review_best,
    r.review_worst, r.submitter_email, r.update_notes, 'pending');
end;
$$;

create or replace function public.submit_company_comment(p jsonb, turnstile_token text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  employer text := btrim(p ->> 'employer_name');
  body     text := btrim(p ->> 'comment_text');
begin
  if coalesce(employer, '') = '' or char_length(coalesce(body, '')) not between 10 and 1000 then
    raise exception 'comment: employer name and a 10-1000 character comment are required';
  end if;

  perform public.verify_turnstile(turnstile_token);

  insert into public.company_comments (employer_name, comment_text, status)
  values (employer, body, 'pending');
end;
$$;

revoke all on function public.submit_review(jsonb, text) from public;
revoke all on function public.submit_company_comment(jsonb, text) from public;
grant execute on function public.submit_review(jsonb, text) to anon, authenticated;
grant execute on function public.submit_company_comment(jsonb, text) to anon, authenticated;

notify pgrst, 'reload schema';

-- Readiness check (expected: 21, true, true):
select
  (select count(*) from information_schema.columns
    where table_schema = 'public' and table_name = 'submissions'
      and column_name in ('employer_name','employer_website','position_applied','date_applied',
        'date_rejected','ghosted_status','industry','when_ghosted','interview_invite',
        'interview_rounds','salary_disclosed','cover_letter_required','take_home_assignment',
        'essay_responses','resume_reentry','had_referral','review_general','review_best',
        'review_worst','submitter_email','update_notes')) as form_columns_found_of_21,
  exists (select 1 from vault.secrets where name = 'turnstile_secret_key') as secret_stored,
  exists (select 1 from pg_extension where extname = 'http') as http_ready;


-- ─── STEP 2: run only AFTER all four forms use the functions and real test posts work ───
-- (Steps 1 and 2 applied 2026-12-07; direct POSTs to both tables now return 401 / 42501.)
-- Closes the direct routes, so every submission and comment must pass Turnstile on the server
-- (and nobody can post an already-approved comment).
--
--   revoke insert on public.submissions      from anon, authenticated;
--   revoke insert on public.company_comments from anon, authenticated;
--
-- Verify (expected: all false):
--   select has_table_privilege('anon', 'public.submissions', 'INSERT'),
--          has_table_privilege('anon', 'public.company_comments', 'INSERT'),
--          has_table_privilege('authenticated', 'public.submissions', 'INSERT'),
--          has_table_privilege('authenticated', 'public.company_comments', 'INSERT');
