# THE INSTINCT // ROUND 1

Live crisis-survival quiz platform for **AWS SBG Club, DBIT** (Round 1).
Designed for 40–80 teams (150+ simultaneous connections) on mobile devices over college Wi-Fi, with a host Admin Command (`/admin`) and a public 16:9 Projector Screen (`/screen`).

---

## Tech Stack

- **Frontend:** Vite + React 19 + TypeScript + Tailwind CSS v4 + React Router
- **Backend:** Supabase (Postgres, Row Level Security, Realtime on `config`, Supabase Auth for Admin only, `SECURITY DEFINER` RPC functions)
- **Testing:** Vitest (unit tests) + `supabase/tests/security_and_scoring.sql` (Postgres SQL verification suite)

---

## Setup Steps

1. **Install dependencies:**
   ```bash
   npm install
   ```

2. **Configure environment variables:**
   Copy `.env.example` to `.env` and fill in your Supabase Project URL and Anon Key:
   ```env
   VITE_SUPABASE_URL=https://your-project-id.supabase.co
   VITE_SUPABASE_ANON_KEY=your-anon-key-here
   ```
   > **Security:** Never put `SUPABASE_SERVICE_ROLE_KEY` in `.env` or any frontend file. If `.env` is missing, the app displays a `"Supabase is not configured"` screen.

3. **Run locally:**
   ```bash
   npm run dev
   ```
   - Team app: `http://localhost:5173/`
   - Admin panel: `http://localhost:5173/admin`
   - Projector screen: `http://localhost:5173/screen`

   *(For local UI testing without a Supabase project, append `?mock=1` to any route to use the in-browser mock RPC backend.)*

---

## Database Migrations

> **Note:** Supabase CLI and Docker were not installed in the build environment, so migrations and `supabase/tests/security_and_scoring.sql` have not been executed against a local Docker Postgres instance. Review and run them in your Supabase SQL Editor before the event.

1. Open your Supabase project → **SQL Editor**.
2. Run `supabase/migrations/0001_schema_and_functions.sql` (creates tables, constraints, indexes, RLS policies, revokes, Realtime publication for `config`, and all RPC functions).
3. Run `supabase/migrations/0002_seed_questions.sql` (seeds all 15 crisis questions and answer keys).
4. Run `supabase/migrations/0003_public_option_counts.sql` (adds `option_counts` to `get_public_state()` when a question is closed, powering the projector's response distribution chart).
5. Run `supabase/migrations/0004_auto_advance.sql` (adds automatic question flow: `advance_event()`, 20s active-team early close, `admin_start_round()`, `admin_set_pause()`, `admin_update_flow_settings()`, `admin_skip_to_next()`, and optional `pg_cron` backup schedule if `pg_cron` is enabled).
6. Run `supabase/migrations/0005_reset_complete.sql` and `supabase/migrations/0006_safeupdate_where_clauses.sql` (fixes Supabase `pg-safeupdate` by adding explicit `WHERE` clauses to every `DELETE` and `UPDATE` in `admin_reset_event()` and `admin_import_questions()`, clears `answers` + `event_log` + `login_attempts` + team results, and resets all flow state cleanly to `lobby`).
7. Run `supabase/migrations/0007_self_paced_and_speed_scoring.sql` (adds dynamic SQL speed-based scoring `500–1000 pts`, `self_paced` flow mode, `team_progress`, `team_begin_mission()`, `team_advance()`, `get_round_review()`, per-team shuffled question order, Mission Board projector, and `admin_void_question()`).
8. Optionally run `supabase/tests/security_and_scoring.sql` in the SQL Editor (wrapped in `BEGIN ... ROLLBACK`) to verify RLS revokes, duplicate-answer idempotency, late-submission rejection, tie-breaking, elimination counts, auto-advance, and self-paced + speed scoring.

---

## Creating the First Admin User

1. In the Supabase Dashboard, go to **Authentication → Users → Add User** and create an email/password account for the host.
2. Copy the new user's **UUID**.
3. Run the following in the **SQL Editor**:
   ```sql
   insert into public.admin_users (user_id)
   values ('PASTE-ADMIN-USER-UUID-HERE')
   on conflict do nothing;
   ```
4. Sign in at `/admin` with that email and password.

---

## Importing Teams & Questions

### Teams CSV
In `/admin` → **TEAMS**, upload a `.csv` file (max 1 MB) with header:
```csv
team_name,members
Phoenix,"Aarav, Diya, Kabir"
Vanguard,"Rohan, Meera, Sid"
```
Each team receives a unique 6-character code from the unambiguous alphabet `ABCDEFGHJKMNPQRSTUVWXYZ23456789` (no `0`, `O`, `1`, `I`, `L`). Use `/admin` → **PRINT CODES** to print A4 cut-friendly cards.

### Questions CSV
15 crisis questions are already seeded by `0002_seed_questions.sql` (also saved in `seed/questions.csv`). To replace them before the quiz starts, go to `/admin` → **QUESTIONS** and upload a 15-row CSV with columns:
```
question_no,question,option_a,option_b,option_c,option_d,correct_option,explanation
```
Editing is automatically blocked once Question 1 has been opened.

---

## Design Decisions (Where Spec Was Silent)

- **Tie-breaking & rank numbering:** `compute_leaderboard_rows` orders by `points DESC, total_ms ASC, team_name ASC, id ASC` using `row_number()` so ranks `1..N` are always contiguous, while `admin_get_dashboard()` explicitly checks for identical `points` and `total_ms` at the elimination boundary and surfaces a manual override UI.
- **Session activity window:** Both `teams_joined` count and the takeover prompt use `last_seen_at > now() - interval '45 seconds'`, matching the 10-second heartbeat and 45-second dead-device threshold.
- **Leaderboard cache:** `get_cached_leaderboard` caches the computed JSONB leaderboard for 1 second in `leaderboard_cache` and force-refreshes on `admin_open_question`, `admin_end_question`, `admin_finish`, and team removals/overrides.
- **CSP in `index.html`:** Allows `'self'` scripts and `https://*.supabase.co` / `wss://*.supabase.co` connections; `style-src 'unsafe-inline'` is retained for Vite/Tailwind runtime styles.

---

## How to Run Verification

1. Paste 5–80 test team codes (one per line) into `scripts/codes.txt` (this file is gitignored).
2. Run:
   ```bash
   node scripts/verify-live.mjs
   ```
3. When prompted by the script, open a question in `/admin`, wait for the concurrent load burst to finish, then click `END NOW` in `/admin` to verify closed-question scoring and ranking.

---

## Deploy to Vercel

1. Push this repository to GitHub/GitLab/Bitbucket (confirm `.env` and `scripts/codes.txt` are NOT tracked).
2. Import the project in **Vercel** (Framework Preset: **Vite**, Build Command: `npm run build`, Output Directory: `dist`).
3. Set these **exact** Environment Variables in Vercel Project Settings (Production & Preview):
   - `VITE_SUPABASE_URL` = your Supabase project URL
   - `VITE_SUPABASE_ANON_KEY` = your Supabase anon/public key
4. `vercel.json` automatically configures SPA rewrites (`/admin`, `/screen` work on refresh), immutable caching on `/assets/*`, and strict security headers (`Content-Security-Policy`, `X-Content-Type-Options`, `Referrer-Policy: no-referrer`, `X-Frame-Options: DENY`).

### Deploy Checklist
- [ ] Migrations `0001`, `0002`, and `0003` applied to Supabase.
- [ ] Admin user UUID inserted into `public.admin_users`.
- [ ] `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` set in Vercel (no service-role key).
- [ ] Verified `/`, `/admin`, and `/screen` load and refresh cleanly on the deployed Vercel URL.
- [ ] Verified `/?mock=1` is ignored on the deployed production URL.

---

## Event-Day Checklist

- [ ] **Supabase Plan:** Use a Supabase plan that supports **at least 200 concurrent Realtime connections** for event day (Pro plan or higher recommended for 80 teams + projector + admin).
- [ ] **Full Rehearsal:** Run a full rehearsal using `/admin` → **REHEARSAL** (spawn test teams, open questions, simulate answers, finish, reveal, then **DELETE TEST DATA** and **RESET EVENT**).
- [ ] **Pre-Event Health Check:** Open `/admin` → **HEALTH CHECK** and confirm all 5 items are green (`PASS`).
- [ ] **Print Codes:** Print and cut team code cards from `/admin` → **PRINT CODES**.
- [ ] **Projector Setup:** Open `/screen` in full-screen mode (`F11`) on the hall projector.
- [ ] **Mid-Event Backups:** Use **LEADERBOARD CSV**, **ANSWERS CSV**, and **EVENT LOG CSV** on `/admin` anytime for offline backups.

---

## Acceptance Checklist

- [x] **Unit & Build Verification:** `npx tsc --noEmit`, `npm run lint`, `npm test` (8 Vitest tests for server-time offset, median, clock skew, and CSV parsing/formula escaping), and `npm run build` all pass.
- [x] **Supabase unconfigured guard:** Verified in browser that missing `.env` renders `"Supabase is not configured"` cleanly without crashing.
- [x] **Team login, question, lock, reveal, admin controls, projector (mock mode):** Verified in browser via `?mock=1` end-to-end walkthrough (see walkthrough artifact).
- [x] **360 px mobile layout:** Verified at 360 px viewport width with no horizontal overflow.
- [ ] **Live Supabase RLS & anon query isolation (`question_keys`, `answers`, `teams`):** NOT VERIFIED against live Supabase/Docker Postgres (SQL test provided in `supabase/tests/security_and_scoring.sql`).
- [ ] **Duplicate `submit_answer` & post-deadline `grace_ms` rejection in Postgres:** NOT VERIFIED against live Postgres (implemented in `0001_schema_and_functions.sql` and covered in `security_and_scoring.sql`).
- [ ] **80 simulated teams answering within 2 seconds load test:** NOT VERIFIED against live Supabase instance.
