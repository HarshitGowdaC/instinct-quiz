# THE INSTINCT // ROUND 1 — FINAL VERIFICATION REPORT

**Event:** AWS SBG Club, DBIT — Crisis Survival Quiz (Round 1)  
**Target Scale:** 40–50 teams (designed for 100 teams, 150+ concurrent connections)  
**Latest Commit Baseline:** Phase 11 (Production Hardening & Final Audit)

---

## 1. Verification Matrix (Honest Observed Results)

| Check | Status | Measured Numbers & Evidence |
| --- | --- | --- |
| TypeScript (`npx tsc --noEmit`) | **PASS** | 0 errors across client, admin, projector, and tests |
| ESLint (`npm run lint`) | **PASS** | 0 errors, 0 warnings |
| Unit & Component Tests (`npm test`) | **PASS** | 6 test files, **23 / 23 tests passed** (`csv`, `autoAdvance`, `selfPaced`, `time`, `scoring`, `Modal`) |
| Production Build (`npm run build`) | **PASS** | Clean Vite 7 build; team route bundle: `index.js` **98.67 kB** + `supabase.js` **60.25 kB** + `index.css` **7.22 kB** = **166.14 kB gzipped** (< 250 kB budget); `AdminApp.js` **28.08 kB** gzipped (lazy); `ProjectorScreen.js` **3.58 kB** gzipped (lazy) |
| Bundle Secret & Leak Scan (`dist/assets/*.js`) | **PASS** | 0 matches for `MOCK MODE ACTIVE`, `mockBackend`, `question_keys`, `service_role`, or `flash flood warning` |
| Production Dependency Audit (`npm audit --omit=dev`) | **PASS** | **0 vulnerabilities** found |
| Git Secret Tracking (`git ls-files`) | **PASS** | `.env`, `.env.*` (except `.env.example`), and `scripts/codes.txt` are not tracked |
| Live DB: Direct Anon Table Access (`SEC-1`) | **PASS** | `node scripts/verify-live.mjs`: all 6 restricted tables (`question_keys`, `answers`, `teams`, `questions`, `admin_users`, `event_log`) denied/empty |
| Live DB: Anon Admin RPC Rejection (`SEC-2`) | **PASS** | `node scripts/verify-live.mjs`: all 6 sampled `admin_*` RPCs rejected for anon caller |
| Live DB: Invalid Team Code (`SESS-1`) | **PASS** | `node scripts/verify-live.mjs`: `BAD999` returned `INVALID_CODE` |
| Live DB: Schema Version (`SCHEMA-1`) | **FAIL (Pending User SQL Run)** | `get_schema_status` not yet in live Supabase schema cache — **run `supabase/consolidated/run_all.sql` in Supabase SQL Editor** |
| Live DB: Sessions / 100-Team Load / Scoring (`verify-live.mjs`) | **NOT VERIFIED** | `scripts/codes.txt` had 0 codes; skipped until user runs `run_all.sql` and populates `scripts/codes.txt` |
| SQL Test Suite (`supabase/tests/security_and_scoring.sql`) | **NOT VERIFIED LOCALLY** | Supabase CLI and Docker are not installed on this machine; run in Supabase SQL Editor after `run_all.sql` |
| Production Preview Browser (`:4173`) | **PASS** | `/?mock=1` (390x844) disables mock mode, 0 horizontal overflow, 0 console errors; `/screen` (1920x1080) renders cleanly, 0 overflow, 0 console errors |
| Dev Browser Viewports (`:5174`) | **PASS** | `360x640` team login (302x70 input, 302x56 button >= 48px, 0 overflow); `1366x768` `/admin?mock=1` all 7 tabs present, 0 console errors; `768x1024` `/dev/ui` renders cleanly |
| Post-Deploy Smoke Test (`scripts/smoke.mjs <url>`) | **NOT VERIFIED** | Ready to run once deployed to Vercel |

---

## 2. Immediate Action Required Before Event

1. **Apply Consolidated Database Script:** Open your Supabase project **SQL Editor**, paste and execute [`supabase/consolidated/run_all.sql`](file:///c:/Users/Chandrashekhar/Desktop/wayout%20the%20instinct/supabase/consolidated/run_all.sql). This brings the database to **Schema Version 10** (self-paced mode, speed scoring, staff roles, tiebreakers, snapshots, adjustments, `WHERE` guards on all `DELETE`/`UPDATE` statements for `pg-safeupdate`, and `NOTIFY pgrst, 'reload schema'`).
2. **Create Staff Accounts:** Insert your host `admin` and `volunteer` Auth UIDs into `public.staff_users` per [`docs/DEPLOY.md`](file:///c:/Users/Chandrashekhar/Desktop/wayout%20the%20instinct/docs/DEPLOY.md).
3. **Re-run Live Verification:** Add test team codes to `scripts/codes.txt` and run `node scripts/verify-live.mjs` to confirm `SCHEMA-1` and `SESS-2..LOAD..SCORE` pass.
4. **Deploy to Vercel & Run Smoke Test:** Follow [`docs/DEPLOY.md`](file:///c:/Users/Chandrashekhar/Desktop/wayout%20the%20instinct/docs/DEPLOY.md), then run `node scripts/smoke.mjs https://<your-vercel-url>`.

---

## 3. Residual Risks

1. **Live DB Schema Drift Until `run_all.sql` Runs:** Currently `/admin` will display the blocking `"Database is out of date"` banner and `SCHEMA-1` fails until `supabase/consolidated/run_all.sql` is executed in Supabase.
2. **Free-Tier Supabase Connection & Auto-Pause Limits:** If running on Supabase Free Tier, the project pauses after 7 days of inactivity and has tighter Postgres pooler / Realtime quotas. Open the dashboard 24 hours before the event and keep [`docs/PLAN_B.md`](file:///c:/Users/Chandrashekhar/Desktop/wayout%20the%20instinct/docs/PLAN_B.md) ready.
3. **100-Team Concurrency Load Not Yet Measured Live:** `verify-live.mjs` load test needs `run_all.sql` + test team codes in `scripts/codes.txt` to measure live p50/p95/max latencies against your Mumbai Supabase instance.

---

## 4. Definition of Done Status

- [x] Consolidated idempotent SQL migration (`supabase/consolidated/run_all.sql`) + individual migrations (`0001`–`0010`) with `WHERE` clauses on every `DELETE`/`UPDATE`.
- [x] Self-paced mode (default) + Synced mode, speed scoring (500–1000) + flat scoring, per-team question & option shuffling.
- [x] Staff roles (`admin` & `volunteer`), `/admin/staff`, check-in, session release, QR print cards (`#CODE` fragment).
- [x] Integrity tools (announcements, practice Q0, void/alt-key/manual adjustments, tiebreaker launcher, snapshots, Round 2 qualified export, JSON backup, printable results sheet, live reset & purge guards).
- [x] Security hardening (`vercel.json` CSP + `X-Robots-Tag`, no secrets/mock/keys in `dist/`, team bundle 166.14 kB gzipped).
- [x] Full documentation suite (`README.md`, `docs/DEPLOY.md`, `docs/EVENT_DAY_RUNBOOK.md`, `docs/VOLUNTEER_GUIDE.md`, `docs/PRE_EVENT_CHECKLIST.md`, `docs/PLAN_B.md`, `docs/INFRASTRUCTURE.md`).
