# THE INSTINCT // ROUND 1 — COMPLETE SYSTEM INVENTORY

This inventory documents every route, screen, state, interactive control (by role), database table, helper function, and RPC contract in the application.

---

## 1. Routes (`src/App.tsx`)

| Path | Component | Bundle / Lazy | Notes |
| --- | --- | --- | --- |
| `/` | `TeamApp` | Main bundle | Team mobile/laptop console |
| `/admin` | `AdminApp` (`initialTab="dashboard"`) | Lazy chunk | Host / Volunteer command center |
| `/admin/staff` | `AdminApp` (`initialTab="staff"`) | Lazy chunk | Direct entry to Staff tab |
| `/screen` | `ProjectorScreen` | Lazy chunk | Public 16:9 auditorium projector view |
| `/dev/ui` | `UiShowcase` | Lazy (`import.meta.env.DEV` only) | Component & token showcase, excluded from prod build |
| `*` | `<Navigate to="/" replace />` | Main bundle | Fallback redirect |

Global guards wrapping routes: `NotConfiguredScreen` (when `.env` missing in prod without mock), `Suspense` fallback, `ErrorBoundary` (reload button + `report_client_error`), global `unhandledrejection` listener (`src/main.tsx`).

---

## 2. Role: Team (`/`) — Screens, States & Controls

### States (`src/pages/team/TeamApp.tsx`)
1. `SESSION_REPLACED` -> `TakenOverScreen`
2. Unauthenticated (`!token`) -> `LoginScreen`
3. Rules overlay (`showRules`) -> `RulesScreen`
4. Initial loading (`!state && !loadError`) -> Skeleton panel (`CONNECTING`)
5. Initial error (`!state && loadError`) -> `CONNECTION ERROR` panel + `RETRY`
6. Practice active (`practice_active && phase === 'lobby'`) -> `PracticeScreen`
7. Tiebreaker active (`in_tiebreak && tiebreak_question`) -> Tiebreaker Q16 panel
8. Self-Paced `lobby` -> `LobbyScreen`
9. Self-Paced `not_started` -> `BeginMissionScreen`
10. Self-Paced `in_progress` (transition gap `in_transition`) -> `NEXT SCENARIO` panel
11. Self-Paced `in_progress` (question open) -> `QuestionScreen`
12. Self-Paced `finished` / `timed_out` (results closed -> results open -> final revealed `SAFE` / `ELIMINATED`) -> `MissionCompleteScreen`
13. Synced `lobby` -> `LobbyScreen`
14. Synced `open` -> `QuestionScreen`
15. Synced `closed` (reveal) -> `RevealScreen`
16. Synced `gap` -> `GapScreen`
17. Synced `finished` (verifying -> final revealed `SAFE` / `ELIMINATED`) -> `FinishedScreen`
18. Global overlays: Host announcement `<Toast>`, `EmergencyShell` `RECONNECTING...` banner, connection latency badge (`OK` / `SLOW` / `OFFLINE` / `PAUSED`).

### Interactive Controls
- **`LoginScreen`**: `#team-code-input` (6-char uppercase auto-normalized + `#CODE` QR hash prefill + paste), `ENTER CONSOLE` submit, takeover prompt (`YES, TAKE OVER`, `CANCEL`).
- **`TakenOverScreen`**: `TAKE OVER AGAIN` button.
- **`LobbyScreen`**: `VIEW RULES` button.
- **`RulesScreen`**: `BACK TO TERMINAL` button.
- **`PracticeScreen`**: 4 `OptionCard` buttons (`A..D`), `LOCK PRACTICE ANSWER` button.
- **`BeginMissionScreen`**: `BEGIN MISSION` button (disabled while loading or paused).
- **`QuestionScreen`**: 4 `OptionCard` buttons (`A..D`), `LOCK ANSWER` sticky button (disabled until selected / when locked, paused, sending, or expired).
- **Tiebreaker panel (`TeamApp`)**: 4 `Button` options (`A..D`) calling `submitTiebreakAnswer`.
- **`ErrorBoundary`**: `Reload Page` button.

---

## 3. Role: Volunteer (`/admin` or `/admin/staff` when authenticated as `volunteer`)

- **Allowed Screens**: Login (`AdminLogin`), Loading, Outdated DB Alert, Auth error/sign-out, `TEAMS` tab only (`AdminTeams` with `role="volunteer"`).
- **Controls**:
  - `AdminLogin`: `#admin-email`, `#admin-password`, `SIGN IN`.
  - `AdminApp` header: `SIGN OUT`, `TEAMS` tab button.
  - `AdminTeams` (volunteer view): Search input, per-row `CHECK IN` / `CHECKED IN` toggle (`staff_check_in_team`), per-row `RELEASE SESSION` button (`staff_release_session`).

---

## 4. Role: Admin (`/admin`, `/admin/staff`)

- **Top Bar (`AdminApp`)**: Phase badge, live server-synced `Timer` (round window / question / reveal / gap), `ONLINE · CHECKED IN` telemetry, `SIGN OUT`, Outdated Schema blocking banner.
- **Tabs**: `CONTROL`, `TEAMS`, `QUESTIONS`, `PRINT CODES`, `HEALTH CHECK`, `REHEARSAL`, `STAFF`.
- **`CONTROL` (`AdminDashboard` + `AdminIntegrityPanel`)**:
  - Flow Control: `START ROUND`, `PAUSE FLOW` / `RESUME FLOW`, `MANUAL NEXT: OPEN Qn`, `+15 s (ALL)`, `+30 s (ALL)`, `END ROUND NOW` / `END NOW` (ConfirmDialog `"END"`), `SKIP TO NEXT` (ConfirmDialog).
  - Mode & Scoring Settings: `FLOW MODE` (`self_paced` / `synced`), `SCORING MODE` (`speed` / `flat`), `BASE PTS`, `BONUS MAX`, `WINDOW (M)`, `SAVE SCORING / WINDOW`, `SHOW LEADERBOARD DURING ROUND`, `REVEAL` / `GAP` / `MIN OPEN` + `SAVE SYNCED TIMINGS`, `QUESTION DURATION` / `ELIMINATE COUNT` + `SAVE`, `auto_advance` / `early_close_when_all_locked` / `show_leaderboard_to_teams` / `auto_lock_on_timeout` controls.
  - Boundary Tie Panel: `ADVANCE <team1>`, `ADVANCE <team2>`, `LAUNCH/HIDE TIEBREAKER QUESTION`, tiebreaker question/options/key inputs + `SEND TIEBREAKER`.
  - Leaderboard & Exports: `INCLUDE TEST` checkbox, `CSV: BOARD`, `CSV: ANSWERS`, `CSV: LOG`, `CSV: QUALIFIED`, `JSON: BACKUP`, `PRINT: RESULTS`, `SNAPSHOT NOW`.
  - Danger Zone: `OPEN RESULTS TO TEAMS`, `FINISH QUIZ (LOCK FINAL RANKS)` (ConfirmDialog `"END"`), `REVEAL ELIMINATIONS` (ConfirmDialog), `RESET EVENT` (ConfirmDialog `"RESET"` or `"RESET LIVE EVENT"`), `PURGE EVENT DATA` (ConfirmDialog `"PURGE"`).
  - Integrity & Broadcast (`AdminIntegrityPanel`): Announcement text input + `POST ANNOUNCEMENT` + `CLEAR` + `START/STOP PRACTICE Q0`, `VOID Q#` + mode + reason + `APPLY VOID`, `ALT KEY Q#` + option + reason + `ADD KEY`, Team + delta + reason + `ADJUST PTS`, Recent Activity Log table.
- **`TEAMS` (`AdminTeams`)**: Add Single Team form, Import Teams CSV (`team_name,member1,member2,member3,college,phone` + preview confirm/cancel), Search, per-row `CHECK IN`, `+30s`, `RELEASE SESSION`, `NEW CODE`, `REMOVE` / `RESTORE`, Edit team details.
- **`QUESTIONS` (`AdminQuestions`)**: CSV upload + preview + `CONFIRM & SAVE` (locked once quiz starts).
- **`PRINT CODES` (`AdminPrintCodes`)**: `PRINT CARDS` button (8 cards per A4 page, `#CODE` QR).
- **`HEALTH CHECK` (`AdminHealthCheck`)**: Schema version check + missing RPC list, 15 questions, 15 keys, active teams count, admin count, Realtime status, Client Errors panel.
- **`REHEARSAL` (`AdminRehearsal`)**: `RUN FULL SELF-PACED REHEARSAL`, `RUN SYNCED 3X REHEARSAL`, spawn test teams, simulate answers `Q1..15`, `DELETE TEST DATA`.
- **`STAFF` (`AdminStaff`)**: Add/Update staff UUID + email + role + `SAVE STAFF`, per-row `DEACTIVATE` / `REACTIVATE`.

---

## 5. Role: Projector (`/screen`)

- Read-only (`0` interactive controls), polls `get_public_state` every 2s + subscribes to `config` Realtime + runs `useAutoAdvanceDriver` (synced mode only).
- **States**: Initializing, Host Announcement banner, Lobby (URL + units online), Self-Paced Live Mission Board + round countdown / paused badge, Synced Open (Q#/15, 120px+ timer, locked count), Synced Closed (correct option, A-D bar chart, Top 15 leaderboard + rank deltas + next-scenario timer), Gap (huge countdown / paused), Finished Pre-Reveal (`Verifying results`), Final Disposition Reveal (sorted standings with bottom-up 800ms elimination reveal showing SAFE vs ELIMINATED).

---

## 6. Database Schema & RPC Contracts

- **19 Tables (all RLS enabled, `REVOKE ALL FROM anon, authenticated`, except `config` `SELECT` for `anon, authenticated`)**:
  `config`, `teams`, `questions`, `question_keys`, `answers`, `admin_users`, `staff_users`, `team_progress`, `event_log`, `login_attempts`, `leaderboard_cache`, `schema_version`, `event_snapshots`, `score_adjustments`, `question_adjustments`, `announcements`, `tiebreak_audience`, `client_errors`, `rate_limit_counters`.
- **Views / Triggers**: None.
- **Realtime**: `public.config` only.
- **RPC Caller Matrix (`SECURITY DEFINER`, `SET search_path = public`)**:
  - `anon` / Team token: `team_login`, `team_heartbeat`, `record_tab_leave`, `get_state`, `get_current_question`, `submit_answer`, `get_leaderboard`, `get_final_result` (legacy), `team_begin_mission`, `team_advance`, `get_round_review`, `submit_practice_answer`, `submit_tiebreak_answer`, `get_public_state`, `advance_event`, `get_schema_status`, `report_client_error`.
  - `authenticated` (`is_staff()`): `staff_check_status`, `staff_get_dashboard`, `staff_check_in_team`, `staff_release_session`.
  - `authenticated` (`is_admin()`): All `admin_*` RPCs (`admin_check_status`, `admin_get_dashboard`, `admin_start_round`, `admin_set_pause`, `admin_update_flow_settings`, `admin_skip_to_next`, `admin_open_question`, `admin_extend`, `admin_extend_team`, `admin_end_question`, `admin_end_round_now`, `admin_finish`, `admin_reveal_final`, `admin_open_results`, `admin_set_option`, `admin_update_scoring_and_mode`, `admin_void_question`, `admin_add_accepted_answer`, `admin_adjust_score`, `admin_set_practice`, `admin_post_announcement`, `admin_clear_announcement`, `admin_create_snapshot`, `admin_purge_event_data`, `admin_reset_event`, `admin_create_team`, `admin_import_teams`, `admin_remove_team`, `admin_restore_team`, `admin_reset_device_lock`, `admin_regenerate_code`, `admin_import_questions`, `admin_boundary_override`, `admin_upsert_staff`, `admin_list_staff`, `admin_start_tiebreak`, `admin_export_*`, `admin_create_test_teams`, `admin_simulate_answers`, `admin_delete_test_data`).
