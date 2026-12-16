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
2. For a new database, run **`supabase/consolidated/run_all.sql`**. For an existing database, apply any missing migrations through `0016_question_forfeit.sql` before deploying the Skip feature.
   - Individual incremental migrations are in `supabase/migrations/`.
   - If the `pg_cron` extension is enabled, `advance_event()` is optionally scheduled every 1 minute (`* * * * *`) as a backup driver for `synced` mode; the app does not depend on `pg_cron` because clients drive phase transitions safely.
3. Optionally run `supabase/tests/security_and_scoring.sql` in the SQL Editor (wrapped in `BEGIN ... ROLLBACK`) to verify RLS revokes, duplicate-answer idempotency, late-submission rejection, tie-breaking, elimination counts, auto-advance, self-paced + speed scoring, pause/resume, `pg-safeupdate` resets, and duration locks.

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
To install a private question bank before the quiz starts, go to `/admin` → **QUESTIONS** and upload a 15-row CSV. Keep the event CSV outside version control. The CSV columns are:
```
question_no,question,option_a,option_b,option_c,option_d,correct_option,explanation
```
Editing is automatically blocked once Question 1 has been opened.

---

## Design Decisions (Where Spec Was Silent)

- **Tie-breaking & rank numbering:** `compute_leaderboard_rows` orders by `points DESC, total_ms ASC` without silently breaking identical-score/identical-time ties by team name; identical rows share a visible `TIE` marker, and the admin dashboard checks the elimination cutoff boundary for ties and surfaces manual override / audience tiebreaker controls (see `docs/DECISIONS.md`).
- **Session activity window:** Both `teams_joined` count and the takeover prompt use `last_seen_at > now() - interval '45 seconds'`, matching the 10-second heartbeat and 45-second dead-device threshold.
- **Leaderboard cache:** `get_cached_leaderboard` caches the computed JSONB leaderboard for 1 second in `leaderboard_cache` and force-refreshes on `admin_open_question`, `admin_end_question`, `admin_finish`, and team removals/overrides.
- **Production CSP (`vite.config.ts` & `vercel.json`):** Allows `'self'` scripts and `https://*.supabase.co` / `wss://*.supabase.co` connections; `style-src 'unsafe-inline'` is retained for Tailwind runtime styles, and CSP is injected only in production builds so `vite dev` HMR stays clean.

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

### Deploy on Netlify

Connect the GitHub repository in Netlify. The checked-in `netlify.toml` builds the app to `dist`, and `public/_redirects` keeps direct links such as `/admin` working.

Set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` in the Netlify build environment. The admin signs in with the existing Supabase Auth account. Load the private question bank into Supabase before running Round 1.

### Deploy Checklist
- [ ] `supabase/consolidated/run_all.sql` applied in Supabase SQL Editor (`schema_version = 16`).
- [ ] Admin user UUID inserted into `public.admin_users` / `public.staff_users`.
- [ ] `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` set in Vercel (no service-role key).
- [ ] Verified `/`, `/admin`, and `/screen` load and refresh cleanly on the deployed Vercel URL.
- [ ] Verified `/?mock=1` is ignored on the deployed production URL.

---

## Event-Day Checklist

- [ ] **Supabase Plan:** Use a Supabase plan that supports **at least 200 concurrent Realtime connections** for event day (Pro plan or higher recommended for 80 teams + projector + admin).
- [ ] **Full Rehearsal:** Run a full rehearsal using `/admin` → **REHEARSAL** (run self-paced or synced 3x rehearsal, finish, reveal, then **DELETE TEST DATA** and **RESET EVENT** — reset restores `60s` question duration and `20m` window defaults).
- [ ] **Pre-Event Health Check:** Open `/admin` → **HEALTH CHECK** and confirm all checks are green (`PASS`, including Schema v15).
- [ ] **Print Codes:** Print and cut team code cards from `/admin` → **PRINT CODES**.
- [ ] **Projector Setup:** Open `/screen` in full-screen mode (`F11`) on the hall projector.
- [ ] **Mid-Event Backups:** Use **LEADERBOARD CSV**, **ANSWERS CSV**, and **EVENT LOG CSV** on `/admin` anytime for offline backups.

---

## Verification Summary

- See `docs/SWEEP_REPORT.md` and `docs/BUG_LEDGER.md` for full Pass A–L verification evidence, bundle sizes, unit/load benchmarks, and items pending `run_all.sql` execution in the live Supabase SQL Editor.
