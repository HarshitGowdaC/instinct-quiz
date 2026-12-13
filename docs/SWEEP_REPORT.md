# THE INSTINCT // ROUND 1 — TOTAL BUG SWEEP & VERIFICATION REPORT

**Target:** `"THE INSTINCT // ROUND 1"` (AWS SBG Club, DBIT)
**Schema Version:** `15` (`supabase/consolidated/run_all.sql`, migrations `0001` through `0015`)
**Unit / Regression / Load Suite:** `8` files, `42/42` tests passing (`vitest run`)
**Production Team Route Size:** `168.35 kB` gzipped (`index.js` `101.07 kB` + `supabase.js` `60.25 kB` + `index.css` `7.03 kB`; target `< 250 kB`)

---

## 1. Summary of Findings (`docs/BUG_LEDGER.md`)

**60 issues logged (`BUG-001` through `BUG-060`) across all sweep iterations:**

| Dimension | Breakdown |
| :--- | :--- |
| **By Severity** | `13 BLOCKER` · `27 MAJOR` · `20 MINOR` (Total: `60`) |
| **Verified in Code / Browser / Tests** | `37 VERIFIED` · `3 VERIFIED (Client/Mock)` · `3 VERIFIED (Client)` · `3 VERIFIED (Client) / FIXED (Pending User SQL Run)` |
| **SQL Fixed Pending Execution** | `13 FIXED (Pending User SQL Run)` |
| **Pending One-Time Live DB Sync** | `1 OPEN` (`BUG-033`: live Supabase is at schema `v13` while consolidated script is `v15`) |

---

## 2. Most Important Fixes in Plain Language

1. **Stopped infinite polling & Realtime channel thrashing (`BUG-001`):** `TeamApp` previously recreated its `fetchState` callback on every poll response, causing continuous `get_state` storms and Realtime reconnect churn. Moved mutable state lookup into a `ref` so polling stays at a steady `4s +/- 1s` jitter and backs off / pauses after `>60s` hidden tab time.
2. **Prevented stale question / answer leakage between questions (`BUG-004`, `BUG-034`, `BUG-043`, `BUG-052`):** Cleared previous question payloads before loading the next scenario, discarded out-of-order `getCurrentQuestion` replies, matched `locked_option` back through the team's shuffled display map (`0012`), and prevented the 4-second lobby poll from resetting Practice Q0 in `self_paced` mode.
3. **Hardened scoring, placement & reveal integrity (`BUG-005`, `BUG-007`, `BUG-012`, `BUG-013`, `BUG-039`, `BUG-042`, `BUG-044`, `BUG-048`):**
   - Locked `question_duration_s` once a round starts (`0013`) so mid-round edits cannot shift locked speed scores retroactively (`798 -> 500`).
   - Recomputed `teams.final_rank` and `teams.eliminated` dynamically if `eliminate_count`, voids, alternative answers, or score adjustments occur after finish and before reveal (`0014`).
   - Suppressed pre-reveal scores (`SCORE: 0 PTS`), answers, and leaderboards on team/projector screens when hidden.
   - Fixed `/screen` final reveal pagination so >18 teams and >24 teams always display eliminated teams bottom-up cleanly.
4. **Hardened database privileges, `pg-safeupdate`, and CSP (`BUG-009`, `BUG-020`, `BUG-025`, `BUG-040`, `BUG-058`):**
   - Added explicit non-constant `WHERE` clauses (`where id is not null`, `where id = 1`, etc.) to all `DELETE`/`UPDATE` statements for Supabase `pg-safeupdate`.
   - Revoked implicit `PUBLIC`/`anon` `EXECUTE` privileges on all `admin_*` and `staff_*` RPCs and dropped unused legacy `get_final_result(uuid)` (`0015`).
   - Injected strict production CSP into `dist/index.html` at build time (`vite.config.ts`) + `vercel.json`, while keeping `vite dev` HMR clean.
   - Untracked `node_modules/` (`6,732` files) and `tsconfig.app.tsbuildinfo` from the Git index and added `REQUIRED_SCHEMA_VERSION = 15` startup checks in `/admin` and `scripts/verify-live.mjs`.
5. **Fixed Admin rehearsal, reset defaults, and mock parity (`BUG-021`, `BUG-022`, `BUG-045`, `BUG-055`, `BUG-057`, `BUG-059`, `BUG-060`):**
   - Disabled full-rehearsal triggers during active rounds, restored default timings (`60s` question, `20m` window, `1500ms` transition) on `admin_reset_event`, fixed Practice Q0 + announcement persistence in dev mock mode, capped concurrent RPCs cleanly (`<= 4`), and capped submit retry backoff + jitter at `<= 3000ms`.

---

## 3. Exact SQL Action Required From Host (Run Once)

Because local CLI/Docker Postgres and the Supabase `service_role` key are intentionally absent from this environment, run the following **once** in the **Supabase Dashboard → SQL Editor**:

1. Copy the entire contents of [`supabase/consolidated/run_all.sql`](../supabase/consolidated/run_all.sql) and execute it in the SQL Editor.
   - This idempotently applies migrations `0001` through `0015` (schema `v15`), preserves existing teams/questions/staff data, and updates `schema_version` to `15`.
2. *(Optional pre-event verification)* Paste test team codes into `scripts/codes.txt` (gitignored) and run `node scripts/verify-live.mjs` — confirm `SCHEMA-1` reports `version=15/15 PASS`. You may also run `supabase/tests/security_and_scoring.sql` (wrapped in `BEGIN ... ROLLBACK`) inside the SQL Editor.

---

## 4. Verification Passes (A–L) & Measured Evidence

| Pass | Scope | Status | Measured Evidence & Notes |
| :--- | :--- | :--- | :--- |
| **A** | Console & network zero tolerance | **PASS** | `0` console errors, `0` pageerrors, `0` unexpected failed HTTP requests across `:4185` (prod preview) and `:5185` (dev mock). |
| **B** | Control-by-control & dialogs | **PASS** | Shared `ConfirmDialog` (`RESET`, `RESET LIVE EVENT`, `END`, `REVEAL`) tested in `Modal.test.tsx` (3/3) and Chromium with trimmed lowercase + Enter; Print Codes, Rehearsal guards, Toggles, Settings locks verified. |
| **C** | State machine transitions | **PASS** | `self_paced` & `synced` flows (`lobby`, Practice Q0, pause/resume, `START ROUND` -> Q1 -> Q2 -> `FINISHED` -> `results_open` -> `final_revealed` -> `RESET`) verified in Vitest (`autoAdvance.test.ts` 4/4, `selfPaced.test.ts` 4/4) & Chromium. *(SQL `advance_event` concurrency test in Sec 8 awaits SQL Editor run.)* |
| **D** | Backend RPC & RLS contracts | **PARTIAL (`PASS` live v13 anon probes; `NOT VERIFIED` v14–v15 SQL live)** | `node scripts/verify-live.mjs` against real Supabase: `SEC-1` (`PASS`, all 6 tables blocked/empty for anon), `SEC-2` (`PASS`, all 6 sampled `admin_*` RPCs rejected for anon), `SESS-1` (`PASS`, `INVALID_CODE`), `SCHEMA-1` (`FAIL`, `version=13/15` until user runs `run_all.sql` v15). `security_and_scoring.sql` (Sec 1–15) written & audited; cannot execute locally without Docker/Postgres. |
| **E** | Data & scoring integrity | **PASS (Client/Mock) / NOT VERIFIED (Live DB)** | Speed & flat scoring boundary unit tests (`scoring.test.ts` 3/3) + post-finish `eliminate_count` / void recomputation (`BUG-048`) pass; `security_and_scoring.sql` Sec 5 & Sec 14 unexecuted locally. |
| **F** | Time sync & timer accuracy | **PASS** | `time.test.ts` (5/5) verifies rolling median of 5 RTT-adjusted offsets under +-10 min client skew; Chromium mid-question reload & pause/resume preserved remaining countdown cleanly. |
| **G** | Multi-client sync & takeover | **PASS (Mock) / NOT VERIFIED (Live multi-device)** | Simultaneous Admin + Team + Projector browser contexts verified in `?mock=1` (`<= 1.5s` reset return to Standby, live Practice Q0 & announcements). Live multi-device takeover & `LOAD` awaiting `scripts/codes.txt` + `run_all.sql` v15. |
| **H** | Visual, responsive & desktop scroll | **PASS** | Chromium verified `360x640` (zero horizontal overflow, sticky `LOCK ANSWER` reachable), `768x1024`, `1366x768` (wheel scroll verified on `/`, `/?mock=1`), and `1920x1080` projector (`/screen`, `FINAL DISPOSITION`). |
| **I** | Offline, error & retry resilience | **PASS** | `sweepRegressions.test.tsx` (`BUG-015`, `BUG-017`, `BUG-036`, `BUG-037`, `BUG-059`) proves non-network errors surface real server codes + `Details`, deadline extensions reset expired state, retries stay `<= 3000ms`, and concurrent RPCs stay `<= 4`. |
| **J** | Reset & multi-run repeatability | **PASS (Mock) / NOT VERIFIED (Live DB under `pg-safeupdate`)** | Multiple rehearsal -> reset -> live-mode -> reset runs verified in Chromium (`?mock=1`), restoring `60s` duration cleanly. Live SQL `admin_reset_event` (`v15`) awaiting user `run_all.sql` execution. |
| **K** | Performance, load & bundle size | **PASS (Client/Mock 100-team) / NOT VERIFIED (Live Supabase 100-team)** | `loadAndConcurrency.test.ts` (`100` virtual teams × `15` Qs = `1,500/1,500` answers accepted, `0` double transitions in `200` parallel `advance_event()` calls, `begin_p95=3.621ms`, `fetch_p95=7.479ms`, `submit_p95=8.028ms`, `submit_max=51.972ms`). Prod bundle: `index` `101.07 kB` + `supabase` `60.25 kB` + `css` `7.03 kB` = **`168.35 kB` gzipped** (`AdminApp` `31.78 kB` lazy, `ProjectorScreen` `4.50 kB` lazy). |
| **L** | Security, audit, lint, types & hygiene | **PASS** | `npx tsc --noEmit` (`0` errors), `npm run lint` (`0` errors), `npm test` (`8` files, `42/42` passed), `npm run build` (`PASS`), `npm audit --omit=dev` (`0` vulnerabilities), `dist/` scan (`0` mock/key/question_keys/admin leaks in team & projector chunks), `node_modules/` & `.env` & `scripts/codes.txt` untracked/ignored. |

---

## 5. Honest Residual Risks & Unverified Items

- **Live Supabase SQL Execution (`v13` -> `v15`):** `0014` (post-finish placement recomputation) and `0015` (revoking `PUBLIC`/`anon` `EXECUTE` on `admin_*`/`staff_*` and dropping legacy `get_final_result`) exist in `supabase/consolidated/run_all.sql`, which **must be executed once by the host in the Supabase SQL Editor**. Until then, `/admin` and `verify-live.mjs` intentionally report schema `v13 / v15`.
- **SQL Test Suite (`supabase/tests/security_and_scoring.sql`):** Verified by static SQL audit, not run against a local Postgres/Docker daemon (Docker/Supabase CLI not installed on this workstation).
- **Live Venue Load Test (`80–100` real phones against live Supabase):** Simulated in-memory (`1,500` answers, `p95 = 8.028ms`); real network latency against your Supabase project should be verified once by adding test team codes to `scripts/codes.txt` and running `node scripts/verify-live.mjs` after applying `run_all.sql`.
