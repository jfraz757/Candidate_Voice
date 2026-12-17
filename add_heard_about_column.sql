-- Add "How did you hear about CandidateVoice?" (optional) to review submissions.
-- Run once in the Supabase SQL Editor of THIS project only (lawteswyjpkovzagnshn).
--
-- Stored on submissions only, never copied to reviews: it is about the submitter, not the
-- employer, and reviews is publicly readable. admin.html shows it as a "Heard via" tag.
--
-- Order does not matter: before this runs, the updated pages still submit fine because
-- jsonb_populate_record ignores keys that are not columns (the answer is just dropped).
--
-- Values: free text typed by the submitter, trimmed and capped at 100 characters; NULL if skipped.
-- Read it in admin like any other submitted text: it can be anything.

alter table public.submissions add column if not exists heard_about text;

-- Same function as turnstile_server_check.sql, with heard_about added to the column list.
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

-- create or replace keeps existing grants, but restate them so this file stands alone.
revoke all on function public.submit_review(jsonb, text) from public;
grant execute on function public.submit_review(jsonb, text) to anon, authenticated;

notify pgrst, 'reload schema';

-- Check (expected: true):
select exists (select 1 from information_schema.columns
  where table_schema = 'public' and table_name = 'submissions' and column_name = 'heard_about')
  as heard_about_ready;

-- Later, to see where submitters came from:
--   select created_at::date, employer_name, heard_about
--   from submissions where heard_about is not null
--   order by created_at desc limit 50;
