# CandidateVoice.org — Technical Reference for Claude Sessions

**Purpose:** This document gives Claude full working context before making any changes to CandidateVoice.org. Read this before writing any code, editing any file, or making any Supabase recommendations. Every architectural decision here is intentional.

This file holds what is true now. The full story behind past fixes is in `CandidateVoice_History.md`; read that only when you need the reason for a rule.

---

## 1. Project Overview

CandidateVoice.org is an anonymous job application experience review platform. Job seekers submit reviews of hiring processes (not jobs themselves). Reviews are scored, moderated, and displayed publicly. The platform is built and operated by Education to Action LLC (Joe Frazier, Louisville, KY).

**Live URL:** candidatevoice.org
**GitHub Repo:** github.com/jfraz757/Candidate_Voice
**Branch:** main (auto-deploys to GitHub Pages on push)
**DNS/CDN:** Cloudflare (proxied)
**Contact email:** contact@candidatevoice.org — a Google Workspace alias on joe@educationtoaction.net (candidatevoice.org added as a secondary domain, July 2026). MX records on Cloudflare point to Google; Cloudflare Email Routing is disabled and must stay disabled — re-enabling it would break mail delivery by reclaiming the MX records. DKIM (`google._domainkey`) and DMARC (`_dmarc`) TXT records live in Cloudflare DNS. Replies go out as contact@ via Gmail "Send mail as" + "Reply from the same address the message was sent to." Site mailto links pre-fill the subject "Candidate Voice" (`?subject=Candidate%20Voice`).

---

## 2. Tech Stack and Keys

- **Frontend:** Vanilla HTML, CSS, JavaScript — no frameworks, no build step
- **Database:** Supabase (PostgreSQL) — accessed via REST API only
- **Hosting:** GitHub Pages behind Cloudflare
- **Fonts:** Google Fonts (Inter)
- **Favicon lookup:** Google Favicon API (`https://www.google.com/s2/favicons?domain=X&sz=32`)
- **Analytics:** Cloudflare Web Analytics (automatic, no code) + Microsoft Clarity (project `xr6km3ywvh`) on every deployed page
- **Ads:** Meta Pixel (`1701634191063097`) on every deployed page. Fires `Lead` on a successful submission. Advanced Matching stays off, so no PII goes to Meta.

**Who holds which key**

| Where | Key | What it can do |
|---|---|---|
| Every deployed page | Publishable key (`SUPABASE_KEY`), public on purpose | Read approved reviews and comments; call `submit_review`, `submit_company_comment` and `increment_upvotes`. No direct writes to any table |
| `.env` (gitignored) | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` (an `sb_secret_` key) | Everything; bypasses RLS. Used by `admin_server.py`, `backup_supabase.py`, `notify_pending.ps1` |
| `admin.html` | None | Its calls go through `admin_server.py`, which adds the key |

```
SUPABASE_URL = "https://lawteswyjpkovzagnshn.supabase.co"
SUPABASE_KEY = "sb_publishable_piPBYVy1yGEj_Iv0RCLtnA_PGzdT1bz"
```

- The service key never goes in a deployed file, the repo or a page. Supabase refuses `sb_secret_` keys sent from a browser anyway.
- The legacy JWT keys (anon and service_role) were disabled on 2026-12-07.

**Admin launcher.** `admin_server.py` runs at login (Startup shortcut "CandidateVoice Admin Server") and serves `http://localhost:8766/admin.html` on this PC only. It requires a per-launch `X-Admin-Token` and checks the Host header, then forwards `/rest/v1/` calls to Supabase. It serves only `admin.html`, `admin_sw.js`, `manifest.json`, images in `assets/`, and `/pages-status`. `python admin_server.py --open` starts it if needed and opens the page.

**Bot protection.** Cloudflare Turnstile (widget "Website forms", Managed, site key `0x4AAAAAAGkviwfohdcA5q0w`, shared with thepeoplesledger.net) is on all four public forms: `#turnstile-review` (index modal), `#turnstile-submit` (submit.html), `#turnstile-comment` (company.html), `#turnstile-edit` (entry.html edit). The token is checked inside Postgres by `submit_review` and `submit_company_comment` (`turnstile_server_check.sql`; widget secret in Supabase Vault as `turnstile_secret_key`), which reject tokens from other sites and always insert `status = 'pending'`.

**CSP.** The block is identical on 8 pages; edit them together. Exception: index, submit and company also allow `https://challenges.cloudflare.com` in `script-src` and `frame-src`. `form-action` and `frame-src` must keep `https://www.facebook.com` (Meta Pixel's fallback for long events). `<meta charset="UTF-8">` stays the first line of `<head>`, above everything.

### Escaping rule (public pages and admin.html)

Review text, employer names and websites come from anonymous strangers. Moderation doesn't protect the admin page, because reviewing a submission means rendering it. **Every `${...}` inside an `innerHTML` template must be escaped for where it lands**, unless it is an integer the database generated:

| Helper | Use for |
|---|---|
| `esc()` | Text and ordinary attributes |
| `safeUrl()` | Link targets. Allows only `http(s)`; escaping alone doesn't stop `javascript:` |
| `jsAttr()` | Values inside a quoted JS string in an inline handler |
| `encodeURIComponent()` | URL parameters, including favicon domains |

`document.title =` and `.textContent =` are left unescaped on purpose; escaping there would show `&amp;` to visitors.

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
├── generate-employer-pages.js  # Builds the static pages in employers/ (Section 11)
├── rebuild_employer_pages.py   # Runs the generator after approvals; publishes if switched on
├── employers/          # Generated employer pages, index and sitemap (committed)
├── backup_supabase.py  # Daily DB dump to backups/ (reads .env)
├── notify_pending.ps1  # Pending-item Windows notifications (reads .env)
├── backup_to_external.py  # Copies both site folders + CandidateVoice_Marketing to D:\Website_Backups
├── CandidateVoice_Technical_Reference.md  # This file: current rules
├── CandidateVoice_History.md   # Full story behind past fixes and decisions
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
| heard_about | text | How the submitter found the site, free text, max 100 chars (added December 2026). Submissions only, never copied to reviews. See Section 10 |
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
| status | text | pending / approved / rejected — column default `'pending'`, CHECK constraint enforces the three values. `submit_company_comment` always sets `pending` |
| created_at | timestamptz | default `now()` |

No scoring, no trigger, no edit/update branching — comments are simpler than reviews. There is no `submissions`-style holding queue for comments: a single table holds all three statuses, and the moderation split is done purely by `status` + RLS (public reads only `status = 'approved'`; admin reads pending through admin_server.py). Index: `company_comments_employer_status_idx` on `(employer_name, status)` to keep the company.html lookup fast.

Schema/migration SQL lives in `company_comments_schema.sql` (run once in the Supabase SQL editor for this project; safe to run as one script — all statements are additive).

---

## 5. Access Rules (RLS, grants, RPCs)

RLS is on for all three tables. What each role can do today:

| Table | Public (anon) | Admin (service key, through the launcher) |
|---|---|---|
| `reviews` | SELECT approved rows only. No INSERT, UPDATE or DELETE | Everything |
| `submissions` | Nothing directly. Rows arrive only through `submit_review` | Everything |
| `company_comments` | SELECT approved rows only. Rows arrive only through `submit_company_comment` | Everything |

- **New reviews are added only by the admin approval step.** Anon's direct INSERT on `submissions` and `company_comments`, and its UPDATE on `reviews`, were revoked on 2026-12-07; a direct attempt gets `401 / 42501`. Some old policies ("Public insert submissions", "Public insert comments", "Public patch upvotes") still exist but grant nothing.
- **Me Too** calls `increment_upvotes` with `{"review_id": id}` (`bigint`). It adds exactly 1 and only touches approved rows. `localStorage` (`voted_{id}`) stops casual double-clicks only.
- **An RLS policy answers "which rows?" A `GRANT` answers "which columns?"** Set both whenever you give a role write access. Check columns with `has_column_privilege`, not `has_table_privilege`.
- To test a write rule without touching data, PATCH `id=eq.-1`, which matches no rows.
- `authenticated` still has a table-wide UPDATE grant on `reviews`. There are no user logins, so nobody holds that role; revoke it before adding any.
- Never add an anon SELECT policy on `submissions` or on pending comments. The queue is private and includes email addresses.
- After any change here, test the public forms and Me Too, then admin approve and reject, separately.

**Reading errors**

| You see | It usually means |
|---|---|
| 401 with `error=42501` in the `proxy-status` header | A permission rule blocked it, not a bad key |
| 401 on admin reads | Service key in `.env` is wrong or missing |
| 403 on admin calls | The launcher restarted; reload the page |
| PATCH returns 200 but nothing changed | RLS matched no rows |

To list a table's policies:

```sql
select polname, polcmd, polpermissive, pg_get_expr(polwithcheck, polrelid) as with_check, polroles::regrole[] as roles
from pg_policy where polrelid = 'public.submissions'::regclass;
```

`submissions` policies as captured in June 2026: "Public insert submissions" (INSERT; anon, authenticated; check `true`), "Allow select submissions" (SELECT; authenticated), "Allow update submissions" (UPDATE; authenticated; status must be pending, approved or rejected).

### Backups

- `backup_supabase.py` dumps all three tables to `backups/<timestamp>/`. The "CandidateVoice DB Backup" task runs it daily (9:00 AM daylight time, 8:00 AM standard). It exits with an error on an empty dump. Supabase's free tier has no backups of its own, so run it before any schema or permission change.
- Each good run deletes backups older than 14 days but keeps the first of each month. `--prune` previews; `--prune --yes` deletes.
- "Website Repos - External Drive Backup" copies everything to `D:\Website_Backups` 30 minutes later and never deletes.
- `backups/` stays gitignored: it holds the pending queue and submitter emails.

### Pending-item notifications

- "CandidateVoice Pending Alert" runs `notify_pending.ps1` every 10 minutes and shows one notification per new item. "CandidateVoice Pending Reminder" runs it with `-Remind` after logon and unlock, summarizing everything pending.
- `install_pending_alert.ps1` creates both tasks (`-Minutes N`, `-Uninstall`); `notify_pending.ps1 -Test` shows a sample. Errors go to `backups/notify_pending.log`.
- Keep `run_hidden.pyw`; the tasks use it to start without a window. The script sends a non-browser User-Agent on purpose, because Supabase refuses secret keys from "Mozilla".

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
        ↓
admin_server.py rebuilds the static employer pages two minutes later (Section 11)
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
- Review grid with search, pagination, and outcome, score and industry filters. Industry pills are built from live data, not hardcoded.
- The whole card is a link to `entry.html?id=`. The employer name inside it is a `<span role="link">` that calls `goToEmployer(e, name)` and opens `company.html?name=`; the name comes from `data-employer`. **Never make it an `<a>`:** nested links broke the grid on launch day.
- Submit modal (same fields as submit.html). Honeypot: `sub_company_confirm`.
- Startup loads in two phases: grid and stat counts first, then autocomplete and industry pills on the warm connection. Don't put them back in parallel.
- Mobile (640px and below): outcome and score rows scroll sideways (`.scroll-row`); the industry filter collapses with `toggleIndustry()` and `.industry-open`. **Show and hide that row with CSS classes only.** Setting `style.display` on `#industry-filter-row` breaks it.
- Calls to action: the hero button (`.btn-hero-cta`) is "Look up a company" and runs `focusSearch()`; `.sticky-cta-bar` is the mobile "Share Your Experience" bar. Most visitors come from Facebook or Instagram on phones, where the header links are hidden behind the menu.
- A search with no results and no filters shows "No reviews for {X} yet" with a button that opens the modal pre-filled (`addNewCompany()`).

### submit.html
- Standalone form. Posts to `/rest/v1/rpc/submit_review`. Honeypot: `company_confirm`.
- `?employer=Name` pre-fills the employer and swaps in the exact existing spelling when there's a match. Use it for links in posts and replies.
- Only employer name and outcome are required. The website is optional, and its preview check is only a favicon lookup.
- Errors show in the inline `.form-error` banner with `.field-invalid` on the field, never `alert()`. Use the same pattern for new validation.

### entry.html
- One review with a score breakdown tooltip, Me Too, share, and "Edit / Update".
- Edits post through `submit_review` with `update_notes: "Update to review ID {id}"` and go through moderation. Fields default to "No change" and stay null.
- Footer links: "Discuss {Employer}" goes to `company.html?name=...#comments`; "All {Employer} reviews" goes to the top of the same page.

### company.html
- `?name=CompanyName`, an exact match on `employer_name`. Shows totals, ghosted rate, hires, average response time and score, a ghosting streak badge (3 or more most recent reviews all ghosted), and a position filter.
- **Discussion section** (`id="comments"`; the code still says "comments"): approved rows from `company_comments`, plus a form (10–1,000 characters, honeypot `comment_confirm`) that posts to `submit_company_comment`. It isn't on the static employer pages.
- The page scrolls to `#comments` itself after reviews and comments load, because the browser's own jump happens too early. Do the same for any new anchor below loaded content.

### leaderboard.html
- Loads all approved reviews and groups them in the browser. Tabs: Worst Offenders and Best Experience (at least 3 reviews), Most Reviewed, Ghosting Rate (at least 2).
- Equal average scores are ordered by review count, highest first. `scorePill()` always shows the number, including 0.

### admin.html (local only, not in the repo)
- The password screen only hides the page. The real protection is the launcher: this PC only, per-launch token. The password is in the file, which is one reason it stays gitignored.
- Tabs: Pending (`submissions`), Approved and Rejected (`reviews`), Comments (`company_comments`), Stats.
- Approve either POSTs a new `reviews` row and saves its id to `submissions.review_id`, or, for an edit, PATCHes only the fields that were sent, using `!= null` checks so a real `0` isn't dropped. It touches `updated_at` to rescore.
- Pending cards with no website offer a lookup (Clearbit autocomplete, then a Google search link).
- The gray line under the title shows the last employer page rebuild (red if it failed or was held).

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

## 10. Rules That Prevent Known Bugs

The numbers in brackets are the original notes in `CandidateVoice_History.md`, Section 10.

**Data and database**
- `submissions` and `reviews` stay separate; that separation is the moderation system [2].
- Never score in JavaScript. The database trigger does it; touch `updated_at` to rescore [3].
- `submissions.status` must default to `'pending'`. If items skip the queue, check that first [11].
- `update_notes` must be exactly `"Update to review ID {id}"` [7].
- Supabase returns at most 1,000 rows per request. Anything that reads all reviews must use `fetchAllRows()` [25].

**Adding a field to the forms** — miss one of these and the value silently disappears [17, 18, 20, 26]
1. Run the SQL to add the column first.
2. Add it to the column list inside the `submit_review` function.
3. Collect it in submit.html, the index.html modal and, if it can be edited, the entry.html edit modal.
4. In admin.html: the pending card, the "Changes submitted" list, the edit PATCH and the new-review INSERT.

`had_referral` is stored but not scored or displayed. `heard_about` stays on `submissions` only, because it describes the submitter and `reviews` is public.

**Numbers and blanks**
- `interview_rounds` can be 0. Use `!= null` or `!== ""`, never `value || null` or a truthiness check [12, 17, 18].

**Page code**
- Declare `SUPABASE_KEY` once per script block; a duplicate kills the whole script silently [1].
- Plain dates need `T00:00:00` before `new Date()` [5; Section 8].
- Website fields pre-fill `https://`, so pasted links can double it. Both forms strip repeats on input, blur and submit; keep all three [21].
- Open the admin page at `http://localhost:8766/admin.html`, never as a file [13].

**Judging traffic**
- Don't judge the submit funnel from `submit.html` page views alone, because the index.html modal never creates one. Use Clarity's "Submit form" event or recordings [22; Section 7 history].

---

## 11. Employer SEO Pages

Static pages in `/employers/`, committed to the repo: one per employer, an index by industry (`index.html`), and `sitemap.xml`. `company.html` reads live data; these pages are snapshots.

**They rebuild themselves.** `admin_server.py` runs `rebuild_employer_pages.py` two minutes after the last review change made in the admin page, and about a minute after it starts. The result shows under the title on the admin page and in `backups/employer_pages.log`.

**Publishing is a separate switch.** With `AUTO_PUBLISH_EMPLOYER_PAGES=1` in `.env`, each rebuild also commits the changed files in `employers/` and pushes them, which updates the live site. Without it, pages are rebuilt on this PC only. Publishing stops and says why if the repo isn't on `main`, has staged changes, is behind GitHub, has unpushed commits that touch anything else, or would delete more than 10 pages. The secret-guard hooks run as usual. Pushes name the `jfraz757` account and never prompt, so an unattended run can't hang on a sign-in window.

```bash
python rebuild_employer_pages.py            # rebuild now
python rebuild_employer_pages.py --publish  # rebuild and publish once
```

**How the generator works** (`generate-employer-pages.js`, Node 18+)
- Reads all approved reviews and groups them by slug, so "Mastercard" and "MasterCard" share one page under the more common spelling.
- Each page has stats, a written summary, the reviews, links to up to 8 employers in the same industry, and links to submit and discuss.
- Files are written only when their content changes, so the sitemap's `lastmod` dates are real.
- Pages for employers that no longer have approved reviews are removed, unless the fetch came back suspiciously small.
- Reviews with no industry are listed under "Other" and get no related-employer links.

**Slugs:** lowercase, other characters become hyphens, ends trimmed. `slugify()` also exists in index.html; keep the two identical.

**Search Console:** the sitemap is https://candidatevoice.org/employers/sitemap.xml. Resubmit it at https://search.google.com/search-console after new employers are published, so their pages get crawled sooner.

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
- **Sticky mobile CTA bar (`.sticky-cta-bar`, added July 2026):** `display: none` by default; at ≤640px becomes `position: fixed; bottom: 0`, white background, `#e8eaf0` top border, soft upward box-shadow, containing one full-width orange button. Exists specifically because the hamburger-gated nav CTA was going undiscovered on mobile (history note 22).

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
- A bug is found and fixed: put the rule that prevents it in Section 10, in a line or two, and the full story in `CandidateVoice_History.md`
- A known-bad approach is attempted and reverted (same split: the rule here, the story there)
- An architectural decision is made (RLS changes, schema changes, new tables)
- A new file is added to the repo

**One-off SQL fixes are NOT repo files.** For ad-hoc Supabase data corrections (like the doubled-protocol cleanup), show the SQL in the chat window for Joe to copy/paste into the SQL Editor — do not save it as a .sql file in the repo. Repo .sql files are reserved for schema changes that future sessions need (e.g., `add_referral_column.sql`). Document the fix itself in `CandidateVoice_History.md` instead.

**Commit it like any other file:**
```bash
git add CandidateVoice_Technical_Reference.md CandidateVoice_History.md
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
- [ ] Does the change add or modify a field on `reviews`/`submissions`? If so, confirm all three touch it: entry.html's edit modal collects it, admin.html's `approveSubmission()` patch object applies it, and `buildSubmissionCard()` displays it for review before approval. See "Adding a field" in Section 10.

---

## 16. Recurring Maintenance

**After approving reviews**
- Check the employer pages line on the admin page. If it says the pages weren't published, publish them (Section 11).
- If new employers were added, resubmit the sitemap in Search Console.

**Every few weeks**
- Compare one employer's review count on `employers/{slug}.html` with `company.html?name=`. If they differ after a rebuild, two spellings of the name are in use; fix the name in admin.
- Look at Clarity to see whether submissions are improving. A proper funnel (homepage, form, submitted) hasn't been set up yet.

**Before spending on ads again**
- In July 2026, $90.63 bought 329 landing page views and no submissions. Both campaigns were optimized for landing page views, which buys people who load a page and leave. The page itself passed every check.
- Don't switch the objective to Conversions until submissions are regular; those campaigns need about 50 conversions a week per ad set.
- The data is the draw: the best ad cited 544 real experiences. Full review in `CandidateVoice_History.md`, Section 16.

**Before every push**
- Run the local test in Section 13.
