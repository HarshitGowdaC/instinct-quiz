-- THE INSTINCT // ROUND 1 - Security & Scoring Verification SQL Tests
-- Run inside a transaction (ROLLBACK at end) in Supabase SQL Editor or psql.

begin;

-- 1. Verify anon cannot read question_keys, answers, or teams directly
do $$
declare
  v_err text;
begin
  set local role anon;
  begin
    perform * from public.question_keys limit 1;
    raise exception 'FAIL: anon was able to read question_keys';
  exception when insufficient_privilege then
    null; -- expected
  end;

  begin
    perform * from public.answers limit 1;
    raise exception 'FAIL: anon was able to read answers';
  exception when insufficient_privilege then
    null; -- expected
  end;

  begin
    perform * from public.teams limit 1;
    raise exception 'FAIL: anon was able to read teams';
  exception when insufficient_privilege then
    null; -- expected
  end;

  reset role;
end $$;

-- 2. Setup test data as superuser/postgres
insert into public.teams (id, team_code, team_name, status, is_test)
values
  ('11111111-1111-1111-1111-111111111111', 'TESTAA', 'Alpha Squad', 'active', false),
  ('22222222-2222-2222-2222-222222222222', 'TESTBB', 'Beta Squad', 'active', false),
  ('33333333-3333-3333-3333-333333333333', 'TESTCC', 'Gamma Squad', 'active', false)
on conflict (team_code) do nothing;

-- Login as Alpha
do $$
declare
  v_login jsonb;
  v_token uuid;
  v_res1 jsonb;
  v_res2 jsonb;
  v_late jsonb;
  v_lb jsonb;
begin
  v_login := public.team_login('testaa', false);
  assert (v_login->>'ok')::boolean = true, 'team_login should succeed';
  v_token := (v_login->>'session_token')::uuid;

  -- Open Q1 (correct canonical answer is C; set synced+flat+base=10+unshuffled for legacy flat test)
  update public.questions set shuffle_options = false where question_no = 1;

  update public.config
  set status = 'question_open',
      flow_mode = 'synced',
      flow_phase = 'open',
      scoring_mode = 'flat',
      base_points = 10,
      current_question_no = 1,
      question_started_at = now() - interval '10 seconds',
      question_ends_at = now() + interval '50 seconds',
      eliminate_count = 1
  where id = 1;

  -- Duplicate submit keeps the first answer (C), ignores second (A)
  v_res1 := public.submit_answer(v_token, 1, 'C');
  assert (v_res1->>'status') = 'LOCKED', 'First submit should return LOCKED';

  v_res2 := public.submit_answer(v_token, 1, 'A');
  assert (v_res2->>'status') = 'ALREADY_LOCKED', 'Second submit should return ALREADY_LOCKED';
  assert (v_res2->>'option') = 'C', 'Second submit must keep first option C';

  -- Leaderboard must exclude open question Q1
  v_lb := public.compute_leaderboard_rows(public.closed_question_count(), false);
  assert (v_lb->0->>'points')::int = 0, 'Open question must not be counted in leaderboard';

  -- Late answer after question_ends_at + grace_ms is rejected
  update public.config
  set question_started_at = now() - interval '70 seconds',
      question_ends_at = now() - interval '10 seconds'
  where id = 1;

  v_late := public.submit_answer(
    (public.team_login('TESTBB', false)->>'session_token')::uuid,
    1,
    'C'
  );
  assert (v_late->>'ok')::boolean = false and (v_late->>'error') = 'TIME_EXPIRED', 'Late answer must be rejected';

  -- Now Q1 is CLOSED; Alpha should have 10 points, Beta & Gamma 0 points with 60000ms
  v_lb := public.compute_leaderboard_rows(public.closed_question_count(), false);
  assert (v_lb->0->>'team_name') = 'Alpha Squad', 'Alpha should rank #1';
  assert (v_lb->0->>'points')::int = 10, 'Alpha should have 10 points';
  assert (v_lb->1->>'team_name') = 'Beta Squad', 'Beta should tie-break before Gamma alphabetically';
  assert (v_lb->1->>'total_ms')::bigint = 60000, 'Missing answer should count 60000ms';

  -- Test bottom N elimination logic (Q15 closed, eliminate_count = 1 out of 3 active teams)
  update public.config
  set status = 'question_open',
      current_question_no = 15,
      question_started_at = now() - interval '70 seconds',
      question_ends_at = now() - interval '10 seconds',
      eliminate_count = 1
  where id = 1;

  -- Simulate admin_finish ranking assignment
  with rows as (
    select
      (el->>'team_id')::uuid as tid,
      (el->>'rank')::int as rnk
    from jsonb_array_elements(public.compute_leaderboard_rows(15, false)) el
  )
  update public.teams t
  set final_rank = r.rnk,
      eliminated = (r.rnk > (3 - 1))
  from rows r
  where t.id = r.tid;

  assert (select count(*) from public.teams where id in (
    '11111111-1111-1111-1111-111111111111',
    '22222222-2222-2222-2222-222222222222',
    '33333333-3333-3333-3333-333333333333'
  ) and eliminated = true) = 1, 'Exactly bottom 1 team must be eliminated';
  assert (select eliminated from public.teams where id = '33333333-3333-3333-3333-333333333333') = true, 'Gamma Squad (#3) must be eliminated';

  -- 3. Auto-advance state machine & edge cases (0004_auto_advance.sql)
  -- Reset to Q1 open, only Alpha active (last_seen_at = now()), Beta & Gamma offline (> 20s)
  update public.teams set last_seen_at = now() where id = '11111111-1111-1111-1111-111111111111';
  update public.teams set last_seen_at = now() - interval '30 seconds' where id in ('22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333');

  -- Before min_open_seconds (started 2s ago), even with all active locked, advance_event stays open
  update public.config
  set status = 'question_open',
      flow_phase = 'open',
      current_question_no = 1,
      question_started_at = now() - interval '2 seconds',
      question_ends_at = now() + interval '58 seconds',
      min_open_seconds = 10,
      early_close_when_all_locked = true,
      auto_advance = true,
      paused = false
  where id = 1;

  perform public.advance_event();
  assert (select flow_phase from public.config where id = 1) = 'open', 'Must not early-close before min_open_seconds';

  -- After min_open_seconds (started 12s ago), all active (Alpha) locked -> transitions open -> reveal
  update public.config set question_started_at = now() - interval '12 seconds' where id = 1;
  perform public.advance_event();
  assert (select flow_phase from public.config where id = 1) = 'reveal', 'Must early-close to reveal after min_open_seconds when all active locked';

  -- Calling advance_event again immediately must NOT skip reveal
  perform public.advance_event();
  assert (select flow_phase from public.config where id = 1) = 'reveal', 'Idempotent advance_event must stay in reveal before phase_ends_at';

  -- Paused must block advance_event even when phase_ends_at is in the past
  update public.config set paused = true, phase_ends_at = now() - interval '5 seconds' where id = 1;
  perform public.advance_event();
  assert (select flow_phase from public.config where id = 1) = 'reveal', 'Paused must prevent advance_event from advancing';

  -- Q15 gap -> finished (never opens Q16)
  update public.config
  set current_question_no = 15,
      flow_phase = 'gap',
      paused = false,
      phase_ends_at = now() - interval '1 second'
  where id = 1;
  perform public.advance_event();
  assert (select flow_phase from public.config where id = 1) = 'finished', 'Q15 gap must transition to finished';
  assert (select current_question_no from public.config where id = 1) = 15, 'Must never open Q16';

  -- 4. Admin reset test (0006_safeupdate_where_clauses.sql)
  -- Simulate an admin session via request.jwt.claim.sub and call admin_reset_event('RESET')
  insert into auth.users (id, email)
  values ('99999999-9999-9999-9999-999999999999', 'test-admin@example.com')
  on conflict (id) do nothing;

  insert into public.admin_users (user_id)
  values ('99999999-9999-9999-9999-999999999999')
  on conflict (user_id) do nothing;

  perform set_config('request.jwt.claim.sub', '99999999-9999-9999-9999-999999999999', true);

  assert (public.admin_reset_event('RESET')->>'ok')::boolean = true, 'admin_reset_event must succeed';
  assert (select count(*) from public.answers) = 0, 'answers must be empty after reset';
  assert (select count(*) from public.event_log) = 1, 'event_log must contain only RESET_EVENT';
  assert (select count(*) from public.teams) >= 3, 'teams must be preserved after reset';
  assert (select count(*) from public.questions where question_no between 1 and 15) = 15, 'questions must be preserved after reset';
  assert (select status from public.config where id = 1) = 'lobby', 'status must be lobby';
  assert (select flow_phase from public.config where id = 1) = 'lobby', 'flow_phase must be lobby';
  assert (select current_question_no from public.config where id = 1) = 0, 'current_question_no must reset to 0';

  -- 5. Speed scoring boundaries (0007_self_paced_and_speed_scoring.sql)
  assert public.calculate_question_points(true, false, false, 0, 60000, 'speed', 500, 500) = 1000, '0ms must earn 1000';
  assert public.calculate_question_points(true, false, false, 1, 60000, 'speed', 500, 500) = 1000, '1ms must earn 1000';
  assert public.calculate_question_points(true, false, false, 10000, 60000, 'speed', 500, 500) = 917, '10s must earn 917';
  assert public.calculate_question_points(true, false, false, 40000, 60000, 'speed', 500, 500) = 667, '40s must earn 667';
  assert public.calculate_question_points(true, false, false, 60000, 60000, 'speed', 500, 500) = 500, '60s must earn 500';
  assert public.calculate_question_points(true, false, false, 61500, 60000, 'speed', 500, 500) = 500, 'grace period clamped to 500';
  assert public.calculate_question_points(false, false, false, 1000, 60000, 'speed', 500, 500) = 0, 'wrong must earn 0';
  assert public.calculate_question_points(true, false, true, 60000, 60000, 'speed', 500, 500) = 0, 'unanswered must earn 0';
  assert public.calculate_question_points(true, true, false, 1000, 60000, 'speed', 500, 500) = 0, 'voided must earn 0';

  -- 6. Self-paced round start, per-team order, and no answer leak
  perform public.admin_update_scoring_and_mode('self_paced', 'speed', 500, 500, 20, 0, false);
  perform public.admin_start_round();
  assert (select count(*) from public.team_progress) >= 3, 'team_progress rows created for active teams';

  declare
    v_tok1 uuid := (public.team_login('TESTAA', true)->>'session_token')::uuid;
    v_q jsonb;
  begin
    perform public.team_begin_mission(v_tok1);
    v_q := public.get_current_question(v_tok1);
    assert (v_q ? 'correct_option') = false, 'self_paced get_current_question must not leak correct_option';
    assert (v_q ? 'explanation') = false, 'self_paced get_current_question must not leak explanation';
  end;

  -- 7. Seeded Answer Key Verification (Q1..Q15 + Practice Q0)
  declare
    v_expected text[] := array['C','A','D','B','C','A','B','D','C','A','B','D','A','B','C'];
    v_i int;
    v_key text;
  begin
    for v_i in 1..15 loop
      select correct_option into v_key from public.question_keys where question_no = v_i;
      assert v_key = v_expected[v_i], format('Q%s key mismatch: got %s expected %s', v_i, v_key, v_expected[v_i]);
    end loop;
    select correct_option into v_key from public.question_keys where question_no = 0;
    assert v_key = 'B', 'Practice Q0 key must be B';
  end;

  -- 8. Volunteer Role Restriction Check (0009_final_complete.sql)
  insert into auth.users (id, email)
  values ('88888888-8888-8888-8888-888888888888', 'test-volunteer@example.com')
  on conflict (id) do nothing;

  insert into public.staff_users (user_id, email, role, active)
  values ('88888888-8888-8888-8888-888888888888', 'test-volunteer@example.com', 'volunteer', true)
  on conflict (user_id) do update set role = 'volunteer', active = true;

  perform set_config('request.jwt.claim.sub', '88888888-8888-8888-8888-888888888888', true);
  assert (public.admin_reset_event('RESET')->>'error') = 'UNAUTHORIZED', 'Volunteer must not reset event';
  assert (public.admin_void_question(1, 'exclude', 'test')->>'error') = 'UNAUTHORIZED', 'Volunteer must not void question';

  -- Restore admin context & test 0011/0012 fixes: advance_event guard in self_paced, key check, Q0 preserve, staff revoke, purge
  perform set_config('request.jwt.claim.sub', '99999999-9999-9999-9999-999999999999', true);

  -- Pause before resetting active round from Section 6 (live-event reset guard)
  assert (public.admin_reset_event('RESET')->>'error') = 'PAUSE_OR_FINISH_REQUIRED', 'Unpaused live round must require pause/finish before reset';
  perform public.admin_set_pause(true);

  -- 9. Self-paced round must NOT be hijacked by advance_event()
  assert (public.admin_reset_event('RESET')->>'ok')::boolean = true, 'Paused round reset must succeed';
  perform public.admin_update_scoring_and_mode('self_paced', 'speed', 500, 500, 20, 0, false);
  perform public.admin_start_round();
  update public.config set question_ends_at = now() - interval '5 seconds' where id = 1;
  perform public.advance_event();
  assert (select flow_phase from public.config where id = 1) = 'open', 'advance_event must ignore self_paced mode';
  assert (select status from public.config where id = 1) = 'question_open', 'self_paced must stay question_open';

  -- 10. Verify get_state().locked_option matches shuffled display option in synced mode + single RPC overloads
  perform public.admin_set_pause(true);
  assert (public.admin_reset_event('RESET')->>'ok')::boolean = true, 'Paused reset before synced lock test';
  update public.questions set shuffle_options = true where question_no = 1;
  perform public.admin_update_scoring_and_mode('synced', 'speed', 500, 500, 20, 0, false);
  perform public.admin_start_round();
  declare
    v_tok_sync uuid := (public.team_login('TESTAA', true)->>'session_token')::uuid;
    v_sub_sync jsonb;
    v_state_sync jsonb;
  begin
    v_sub_sync := public.submit_answer(v_tok_sync, 1, 'B');
    v_state_sync := public.get_state(v_tok_sync);
    assert (v_state_sync->>'locked_option') = (v_sub_sync->>'option'), 'get_state locked_option must match submit_answer display option';
  end;

  assert (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'record_tab_leave') = 1, 'record_tab_leave must have 1 overload';
  assert (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'admin_void_question') = 1, 'admin_void_question must have 1 overload';

  -- 11. Deactivated legacy admin_users row must lose is_admin()
  perform public.admin_upsert_staff('88888888-8888-8888-8888-888888888888', 'test-volunteer@example.com', 'admin', true);
  perform public.admin_upsert_staff('88888888-8888-8888-8888-888888888888', 'test-volunteer@example.com', 'volunteer', true);
  assert (select count(*) from public.admin_users where user_id = '88888888-8888-8888-8888-888888888888') = 0, 'demoted staff must be removed from admin_users';

  -- 12. Pause & purge event data
  perform public.admin_set_pause(true);
  assert (public.admin_purge_event_data('PURGE')->>'ok')::boolean = true, 'admin_purge_event_data must succeed';
  assert (select count(*) from public.team_progress) = 0, 'team_progress must be empty after purge';
  assert (select count(*) from public.teams) = 0, 'teams must be empty after purge';

  -- 13. Final sweep guards: duration locked after round start & reset restores default timings
  perform public.admin_set_option(null, null, 15, null);
  perform public.admin_start_round();
  assert (public.admin_set_option(null, null, 45, null)->>'error') = 'ROUND_ALREADY_STARTED', 'Duration must be locked once round starts';
  perform public.admin_set_pause(true);
  assert (public.admin_reset_event('RESET')->>'ok')::boolean = true, 'Paused reset must succeed in Sec 13';
  assert (select question_duration_s from public.config where id = 1) = 60, 'Reset must restore default 60s duration';
  assert (select round_window_minutes from public.config where id = 1) = 20, 'Reset must restore default 20m window';
  assert (select transition_ms from public.config where id = 1) = 1500, 'Reset must restore default 1500ms transition';

  -- 14. Post-finish eliminate_count & score changes recompute placements before reveal
  perform public.admin_create_team('Sec14 Alpha', '');
  perform public.admin_create_team('Sec14 Bravo', '');
  perform public.admin_create_team('Sec14 Charlie', '');
  perform public.admin_update_scoring_and_mode('synced', 'flat', 500, 500, 20, 0, false);
  perform public.admin_set_option(null, null, 60, 1);
  perform public.admin_start_round();
  perform public.admin_end_round_now();
  assert (public.admin_set_option(null, null, null, 2)->>'ok')::boolean = true, 'Post-finish pre-reveal eliminate_count edit must succeed';
  assert (select count(*) from public.teams where is_test = false and status = 'active' and eliminated = true) = 2, 'Updated eliminate_count=2 must recompute eliminated count to 2';
  assert (public.admin_reveal_final()->>'ok')::boolean = true, 'Reveal final must succeed';
  assert (public.admin_set_option(null, null, null, 1)->>'error') = 'ALREADY_REVEALED', 'Cannot alter eliminate_count after reveal';

  -- 15. Anon must NOT have EXECUTE privilege on any admin_* or staff_* RPC; get_final_result must be dropped
  assert not exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'get_final_result'
  ), 'Legacy get_final_result must be dropped';
  assert not exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and (p.proname like 'admin\_%' escape '\' or p.proname like 'staff\_%' escape '\')
      and has_function_privilege('anon', p.oid, 'execute')
  ), 'anon must not have EXECUTE on any admin_* or staff_* RPC';
end $$;

rollback;
