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

  -- Open Q1 (correct answer is C)
  update public.config
  set status = 'question_open',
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
end $$;

rollback;
