# GAP ANALYSIS — THE INSTINCT // ROUND 1

Audit of the repository against the Final Master Prompt.

| Area | Requirement | Status | Current Coverage / Gap |
| :--- | :--- | :--- | :--- |
| **Hard Rule 1** | `WHERE` on every `DELETE`/`UPDATE` (`pg-safeupdate`), no `TRUNCATE` | **PARTIAL** | `0006` & `0007` compliant; `0001` & `0004` had unguarded statements. Consolidated `run_all.sql` will enforce `WHERE` everywhere. |
| **Hard Rule 2** | Consolidated idempotent `supabase/consolidated/run_all.sql` + `schema_version` | **MISSING** | Only incremental `0001`–`0008` exist. Must create `supabase/consolidated/run_all.sql` and `0009_final_complete.sql`. |
| **Hard Rule 3** | DB version check on start, `/admin` banner, missing RPC list, `verify-live.mjs` check | **MISSING** | Must add `get_schema_status()` RPC, `/admin` blocking banner, Health Check item, and `verify-live.mjs` check. |
| **Hard Rule 4** | `admin_reset_event` with `WHERE true`, clears new tables, keeps teams & questions | **PARTIAL** | Present in `0007`; must extend to clear `event_snapshots`, `score_adjustments`, `question_adjustments`, `announcements`, `tiebreak_audience`, `client_errors`. |
| **Hard Rule 5** | Specific server error messages + "Details" code + loading/empty/error + Retry | **PARTIAL** | `errors.ts` maps team errors; must preserve server error + `Details` code and ensure every screen has loading/empty/error + Retry. |
| **Phase 1.1** | Config settings (`flow_mode`, `scoring_mode`, `base_points`, `speed_bonus_max`, etc.) | **PRESENT** | `0007_self_paced_and_speed_scoring.sql` (`config` table). |
| **Phase 1.2** | Tables: `teams` (college, phone, checked_in, takeover_count), `staff_users`, `event_snapshots`, `score_adjustments`, `question_adjustments`, `announcements`, `tiebreak_audience`, `client_errors`, `rate_limit_counters`, `schema_version` | **MISSING / PARTIAL** | `teams`, `team_progress`, `answers`, `questions`, `question_keys`, `event_log`, `login_attempts` exist; `staff_users`, `event_snapshots`, `score_adjustments`, `question_adjustments`, `announcements`, `tiebreak_audience`, `client_errors`, `schema_version`, and extra `teams` columns are missing. |
| **Phase 1.3** | Seed 15 questions + unscored practice question + SQL key assertion | **PARTIAL** | 15 questions seeded in `0002`; unscored practice question & SQL key assertion missing. |
| **Phase 1.4–1.5** | RLS, `SET search_path = public`, indexes, `statement_timeout`, cache | **PARTIAL** | RLS & indexes exist; new tables need RLS, RPCs need `statement_timeout`. |
| **Phase 2** | Self-paced flow (`team_begin_mission`, `team_advance`, `round_ends_at`), Synced flow (`advance_event`), Pause/Resume, per-team extension | **PARTIAL** | Present in `0007`; per-team option shuffle & `round_ends_at` / `results_open` integration complete, option shuffle missing. |
| **Phase 3** | Speed formula (`500–1000`), `flat` = `base_points`, dynamic SQL calc (void/alt/adjustment), tie marker, rules screen | **PARTIAL** | `calculate_question_points` exists (`flat` returns 10 instead of `base_points`, needs fix); `award_all`/`exclude`, alt option, manual adjustment, and in-app Rules screen missing. |
| **Phase 4.1** | `staff_users` (`admin`, `volunteer`), RPC role enforcement, `/admin/staff` | **MISSING** | Currently only `admin_users` exists. |
| **Phase 4.2** | CSV team import (`team_name, member1, member2, member3, college, phone`), dup check, preview | **PARTIAL** | `AdminTeams.tsx` imports `team_name, members` without preview or case-insensitive dup rejection. |
| **Phase 4.3** | Team codes, regenerate, enable/disable, edit team details | **PARTIAL** | Regenerate & remove/restore exist; edit team details missing. |
| **Phase 4.4** | Print Codes: 8 cards/A4, cut lines, QR code with `#CODE` fragment stripped on load | **PARTIAL** | `AdminPrintCodes.tsx` exists; QR code + URL fragment reading/stripping missing. |
| **Phase 4.5** | Check-in (`checked_in`, `checked in X / Y`), team & member names on team header | **MISSING** | Not yet implemented. |
| **Phase 4.6** | Takeover limit (3 per team per 2 min, then volunteer release) | **MISSING** | Takeover works (`45s` rule); rate limit of 3 per 2 min missing. |
| **Phase 5.1** | `questions.shuffle_options` + scan seeded Qs + per-team option shuffle | **MISSING** | Not yet implemented. |
| **Phase 5.2** | No question/key in `dist/` or early endpoints | **PRESENT** | Verified in `dist/` audit. |
| **Phase 5.3** | Focus-loss count + seconds per question (`left page 3x`), rules notice | **PARTIAL** | `tab_leaves` count exists; duration seconds & rules screen notice missing. |
| **Phase 5.4** | Deterrents (no select/context menu on question panel, no pull-to-refresh) | **PARTIAL** | CSS `overscroll-behavior-y: contain` exists; question panel `select-none` & context menu handler missing. |
| **Phase 5.5** | Rate limits: 60/min per-IP, 300/min global login; 5/s `submit_answer` per session | **PARTIAL** | 20/min global login exists; 60/min IP, 300/min global, 5/s submit missing. |
| **Phase 6** | Dark console UI, fonts, `/dev/ui`, `ConfirmDialog`, Rules screen, Practice runner, Announcements, Latency indicator, Stuck (>30s) flag, Activity log | **PARTIAL** | Theme, fonts, `/dev/ui`, `ConfirmDialog` present; Rules screen, Practice runner, Announcements, Latency indicator, Stuck flag, Staff/Results tabs, Activity log missing. |
| **Phase 7** | Announcements, `admin_void_question(qno, mode)`, `admin_add_accepted_answer`, score adjustment, live reset protection (`RESET LIVE EVENT`), accelerated rehearsal | **PARTIAL** | Rehearsal & basic void exist; announcements, `award_all`/`exclude`, accepted alt, score adjustment, `RESET LIVE EVENT` guard missing. |
| **Phase 8** | Tiebreaker question (`is_tiebreak` + `tiebreak_audience`), manual tie choice with reason, Round 2 qualified export + printable sheet | **PARTIAL** | Manual cutoff override exists; tiebreak question/audience & Round 2 qualified export/print missing. |
| **Phase 9** | `event_snapshots`, JSON "Backup everything", printable A4 final results, "Purge event data", privacy notice, `report_client_error` + Health Check panel | **MISSING** | Only basic CSV exports exist. |
| **Phase 10** | `vercel.json`, `smoke.mjs`, `DEPLOY.md`, `PLAN_B.md`, `INFRASTRUCTURE.md`, updated runbook/checklist | **PARTIAL** | `vercel.json` present; `smoke.mjs` & 3 new docs missing. |
| **Phase 11** | Full SQL tests, `verify-live.mjs` (100 virtual teams), E2E screenshots, chaos/security checks, `docs/FINAL_REPORT.md` | **PARTIAL** | Unit tests (23) & `verify-live.mjs` exist; new features & `FINAL_REPORT.md` to be completed. |
