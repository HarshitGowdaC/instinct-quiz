# Architecture & Safety Decisions (`THE INSTINCT // ROUND 1`)

Where the specification was silent, the safest option was chosen and documented here:

1. **Lobby `current_question_no` after reset:** `admin_reset_event` sets `status = 'lobby'`, `flow_phase = 'lobby'`, and `current_question_no = 0` (rather than `1`) so `admin_start_round()` and `admin_open_question(1, 0)` cleanly open Question 1 without thinking Q1 already started.
2. **Dynamic Scoring Source of Truth:** `compute_leaderboard_rows()` and `get_round_review()` compute points on the fly from `answers.is_correct`, `answers.is_unanswered`, `answers.response_ms`, `questions.is_void`, and `config` (`scoring_mode`, `base_points`, `speed_bonus_max`, `question_duration_s`). Voiding a question or changing `scoring_mode` immediately recalculates all standings.
3. **Voided Question Scoring:** A voided question (`questions.is_void = true`) awards `0` points to every team (including teams that answered correctly or incorrectly), preserving fairness across different question orders.
4. **Per-Team Question Order in `self_paced` Mode:** `admin_start_round()` generates a Fisher-Yates permutation of `{1..15}` into `team_progress.question_order` for each active team; late joiners receive a shuffled order lazily via `ensure_team_progress()` when they log in or press `BEGIN MISSION`.
5. **Projector Cap in `self_paced` Mode:** `get_public_state()` returns `mission_board` progress (`0..15`, status, and points only if `show_leaderboard_during_round` is enabled). The projector grid displays up to 24 active units cleanly without scrolling on `1920×1080`.
6. **`pg-safeupdate` Compliance:** Every `DELETE` and `UPDATE` in `0006` and `0007` carries an explicit `WHERE` clause (`WHERE id IS NOT NULL`, `WHERE team_id IS NOT NULL`, `WHERE id = 1`, etc.) and avoids `TRUNCATE`.
