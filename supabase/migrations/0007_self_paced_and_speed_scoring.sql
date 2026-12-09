-- THE INSTINCT // ROUND 1 - Migration 0007: Self-Paced Flow + Speed-Based Scoring
-- Every DELETE and UPDATE includes an explicit WHERE clause for pg-safeupdate.

-- ============================================================================
-- 1. SCHEMA EXTENSIONS
-- ============================================================================

alter table public.config
  add column if not exists scoring_mode text not null default 'speed' check (scoring_mode in ('flat', 'speed')),
  add column if not exists base_points int not null default 500 check (base_points between 0 and 10000),
  add column if not exists speed_bonus_max int not null default 500 check (speed_bonus_max between 0 and 10000),
  add column if not exists flow_mode text not null default 'self_paced' check (flow_mode in ('self_paced', 'synced')),
  add column if not exists round_window_minutes int not null default 20 check (round_window_minutes between 10 and 60),
  add column if not exists transition_ms int not null default 1500 check (transition_ms between 0 and 5000),
  add column if not exists show_leaderboard_during_round boolean not null default false,
  add column if not exists results_open boolean not null default false,
  add column if not exists round_started_at timestamptz null,
  add column if not exists round_ends_at timestamptz null,
  add column if not exists paused_at timestamptz null;

alter table public.questions
  add column if not exists is_void boolean not null default false;

alter table public.answers
  add column if not exists is_unanswered boolean not null default false;

alter table public.answers drop constraint if exists answers_selected_option_check;
alter table public.answers alter column selected_option drop not null;
alter table public.answers
  add constraint answers_selected_option_check
  check (selected_option is null or selected_option in ('A', 'B', 'C', 'D'));

create table if not exists public.team_progress (
  team_id uuid primary key references public.teams(id) on delete cascade,
  question_order int[] not null,
  current_index int not null default 0 check (current_index between 0 and 16),
  question_started_at timestamptz null,
  question_ends_at timestamptz null,
  extra_ms int not null default 0,
  status text not null default 'not_started' check (status in ('not_started', 'in_progress', 'finished', 'timed_out')),
  started_at timestamptz null,
  finished_at timestamptz null,
  updated_at timestamptz not null default now()
);

create index if not exists idx_team_progress_status on public.team_progress(status);

alter table public.team_progress enable row level security;
revoke all on public.team_progress from anon, authenticated;

-- ============================================================================
-- 2. DYNAMIC SPEED-BASED SCORING & SHUFFLE HELPERS
-- ============================================================================

create or replace function public.calculate_question_points(
  p_is_correct boolean,
  p_is_void boolean,
  p_is_unanswered boolean,
  p_response_ms int,
  p_duration_ms int,
  p_scoring_mode text,
  p_base_points int,
  p_speed_bonus_max int
)
returns int
language plpgsql
immutable
security definer
set search_path = public
as $$
declare
  v_clamped_ms int;
  v_dur int;
  v_bonus int;
begin
  if p_is_void or p_is_unanswered or not p_is_correct then
    return 0;
  end if;

  if p_scoring_mode = 'flat' then
    return 10;
  end if;

  v_dur := greatest(1, p_duration_ms);
  v_clamped_ms := greatest(0, least(v_dur, coalesce(p_response_ms, v_dur)));
  v_bonus := round(p_speed_bonus_max::numeric * (1.0 - (v_clamped_ms::numeric / v_dur::numeric)))::int;
  return greatest(p_base_points, least(p_base_points + p_speed_bonus_max, p_base_points + v_bonus));
end;
$$;

create or replace function public.generate_question_order()
returns int[]
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_arr int[] := array[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15];
  v_i int;
  v_j int;
  v_tmp int;
begin
  for v_i in reverse 15..2 loop
    v_j := 1 + floor(random() * v_i)::int;
    if v_j > v_i then v_j := v_i; end if;
    v_tmp := v_arr[v_i];
    v_arr[v_i] := v_arr[v_j];
    v_arr[v_j] := v_tmp;
  end loop;
  return v_arr;
end;
$$;

-- Dynamic leaderboard computation from raw answers + questions.is_void + config
create or replace function public.compute_leaderboard_rows(
  p_closed_up_to int,
  p_include_test boolean default false
)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  with cfg as (
    select
      flow_mode,
      scoring_mode,
      base_points,
      speed_bonus_max,
      (question_duration_s * 1000)::int as duration_ms
    from public.config
    where id = 1
  ),
  ans_scored as (
    select
      a.team_id,
      a.question_no,
      a.response_ms,
      public.calculate_question_points(
        a.is_correct,
        coalesce(q.is_void, false),
        coalesce(a.is_unanswered, false),
        a.response_ms,
        cfg.duration_ms,
        cfg.scoring_mode,
        cfg.base_points,
        cfg.speed_bonus_max
      ) as calc_points
    from public.answers a
    join public.questions q on q.question_no = a.question_no
    cross join cfg
    where (cfg.flow_mode = 'self_paced' or a.question_no <= p_closed_up_to)
  ),
  team_scores as (
    select
      t.id as team_id,
      t.team_name,
      t.is_test,
      t.eliminated,
      t.final_rank,
      coalesce(sum(s.calc_points), 0)::int as points,
      case
        when cfg.flow_mode = 'self_paced' then coalesce(sum(s.response_ms), 0)::bigint
        else (
          coalesce(sum(s.response_ms), 0)
          + greatest(0, p_closed_up_to - count(s.question_no)) * cfg.duration_ms
        )::bigint
      end as total_ms
    from public.teams t
    cross join cfg
    left join ans_scored s on s.team_id = t.id
    where t.status = 'active'
      and (p_include_test or t.is_test = false)
    group by t.id, t.team_name, t.is_test, t.eliminated, t.final_rank, cfg.flow_mode, cfg.duration_ms
  ),
  ranked as (
    select
      coalesce(
        final_rank,
        row_number() over (order by points desc, total_ms asc, team_name asc, team_id asc)::int
      ) as rank,
      team_id,
      team_name,
      points,
      total_ms,
      is_test,
      eliminated,
      (count(*) over (partition by points, total_ms) > 1) as is_tied
    from team_scores
  )
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'rank', rank,
        'team_id', team_id,
        'team_name', team_name,
        'points', points,
        'total_ms', total_ms,
        'is_test', is_test,
        'eliminated', eliminated,
        'is_tied', is_tied
      )
      order by rank asc
    ),
    '[]'::jsonb
  )
  from ranked;
$$;

-- ============================================================================
-- 3. SELF-PACED LAZY ADVANCER & ROUND COMPLETION
-- ============================================================================

create or replace function public.finalize_round_internal()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_rows jsonb;
  v_total int;
  v_elim_count int;
  v_cutoff int;
  v_el jsonb;
  v_rank int;
begin
  select * into v_cfg from public.config where id = 1;
  if v_cfg.status = 'finished' then
    return;
  end if;

  v_rows := public.compute_leaderboard_rows(15, false);
  v_total := jsonb_array_length(v_rows);

  if v_total < v_cfg.eliminate_count + 1 then
    v_elim_count := 0;
  else
    v_elim_count := v_cfg.eliminate_count;
  end if;

  v_cutoff := v_total - v_elim_count;
  update public.teams set final_rank = null, eliminated = null where is_test = true;

  for v_el in select value from jsonb_array_elements(v_rows) loop
    v_rank := (v_el->>'rank')::int;
    update public.teams
    set final_rank = v_rank,
        eliminated = (v_elim_count > 0 and v_rank > v_cutoff)
    where id = (v_el->>'team_id')::uuid;
  end loop;

  update public.config
  set status = 'finished',
      flow_phase = 'finished',
      phase_ends_at = null,
      paused = false,
      paused_at = null,
      paused_remaining_ms = null,
      updated_at = now()
  where id = 1;

  perform public.get_cached_leaderboard(true);
end;
$$;

create or replace function public.ensure_team_progress(p_team_id uuid)
returns public.team_progress
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tp public.team_progress%rowtype;
begin
  select * into v_tp from public.team_progress where team_id = p_team_id;
  if not found then
    insert into public.team_progress (team_id, question_order, current_index, status)
    values (p_team_id, public.generate_question_order(), 0, 'not_started')
    on conflict (team_id) do nothing;
    select * into v_tp from public.team_progress where team_id = p_team_id;
  end if;
  return v_tp;
end;
$$;

create or replace function public.team_advance(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_tp public.team_progress%rowtype;
  v_now timestamptz := now();
  v_dur_ms int;
  v_qno int;
  v_idx int;
  v_next_start timestamptz;
  v_active_incomplete int;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_team
  from public.teams
  where session_token = p_token
    and status = 'active';

  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.flow_mode <> 'self_paced' or v_cfg.status <> 'question_open' or v_cfg.paused then
    return jsonb_build_object('ok', true, 'server_now', v_now);
  end if;

  perform public.ensure_team_progress(v_team.id);
  select * into v_tp from public.team_progress where team_id = v_team.id for update;
  v_dur_ms := v_cfg.question_duration_s * 1000;

  -- Global round deadline passed: mark all remaining questions unanswered
  if v_cfg.round_ends_at is not null and v_now >= v_cfg.round_ends_at then
    if v_tp.status not in ('finished', 'timed_out') then
      for v_idx in greatest(1, v_tp.current_index)..15 loop
        v_qno := v_tp.question_order[v_idx];
        insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
        values (v_team.id, v_qno, null, v_now, v_dur_ms, false, 0, true)
        on conflict (team_id, question_no) do nothing;
      end loop;

      update public.team_progress
      set status = 'timed_out',
          current_index = 16,
          finished_at = v_now,
          updated_at = v_now
      where team_id = v_team.id;
    end if;
  elsif v_tp.status = 'in_progress' and v_tp.current_index between 1 and 15 then
    -- Lazily advance past expired questions
    while v_tp.status = 'in_progress'
      and v_tp.current_index between 1 and 15
      and v_tp.question_ends_at is not null
      and v_now > v_tp.question_ends_at + (v_cfg.grace_ms || ' milliseconds')::interval loop

      v_qno := v_tp.question_order[v_tp.current_index];
      insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
      values (v_team.id, v_qno, null, v_now, v_dur_ms, false, 0, true)
      on conflict (team_id, question_no) do nothing;

      if v_tp.current_index >= 15 then
        update public.team_progress
        set status = 'finished',
            current_index = 16,
            finished_at = v_now,
            updated_at = v_now
        where team_id = v_team.id
        returning * into v_tp;
      else
        v_next_start := v_tp.question_ends_at + (v_cfg.grace_ms || ' milliseconds')::interval;
        update public.team_progress
        set current_index = v_tp.current_index + 1,
            question_started_at = v_next_start,
            question_ends_at = v_next_start + (v_dur_ms || ' milliseconds')::interval,
            updated_at = v_now
        where team_id = v_team.id
        returning * into v_tp;
      end if;
    end loop;
  end if;

  -- Check if all active non-test teams are done or round_ends_at passed
  if v_cfg.round_ends_at is not null and v_now >= v_cfg.round_ends_at then
    -- Mark all remaining active non-test teams timed_out
    for v_tp in
      select tp.*
      from public.team_progress tp
      join public.teams t on t.id = tp.team_id
      where t.status = 'active' and t.is_test = false and tp.status in ('not_started', 'in_progress')
    loop
      for v_idx in greatest(1, v_tp.current_index)..15 loop
        v_qno := v_tp.question_order[v_idx];
        insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
        values (v_tp.team_id, v_qno, null, v_now, v_dur_ms, false, 0, true)
        on conflict (team_id, question_no) do nothing;
      end loop;
      update public.team_progress
      set status = 'timed_out',
          current_index = 16,
          finished_at = v_now,
          updated_at = v_now
      where team_id = v_tp.team_id;
    end loop;
    perform public.finalize_round_internal();
  else
    select count(*)::int into v_active_incomplete
    from public.teams t
    left join public.team_progress tp on tp.team_id = t.id
    where t.status = 'active'
      and t.is_test = false
      and coalesce(tp.status, 'not_started') not in ('finished', 'timed_out');

    if v_active_incomplete = 0 and exists (
      select 1 from public.teams where status = 'active' and is_test = false
    ) then
      perform public.finalize_round_internal();
    end if;
  end if;

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

create or replace function public.team_begin_mission(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_tp public.team_progress%rowtype;
  v_now timestamptz := now();
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.flow_mode <> 'self_paced' or v_cfg.status <> 'question_open' then
    return jsonb_build_object('ok', false, 'error', 'ROUND_NOT_ACTIVE', 'server_now', v_now);
  end if;
  if v_cfg.paused then
    return jsonb_build_object('ok', false, 'error', 'PAUSED', 'server_now', v_now);
  end if;

  perform public.ensure_team_progress(v_team.id);
  select * into v_tp from public.team_progress where team_id = v_team.id for update;

  if v_tp.status = 'not_started' then
    update public.team_progress
    set status = 'in_progress',
        current_index = 1,
        started_at = v_now,
        question_started_at = v_now,
        question_ends_at = v_now + (v_cfg.question_duration_s || ' seconds')::interval,
        updated_at = v_now
    where team_id = v_team.id;
  end if;

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

-- ============================================================================
-- 4. UPDATED TEAM-FACING RPCs (SUPPORTING BOTH MODES)
-- ============================================================================

create or replace function public.get_state(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_tp public.team_progress%rowtype;
  v_phase text;
  v_closed int;
  v_my_points int := 0;
  v_my_rank int := null;
  v_locked_option char(1) := null;
  v_teams_joined int := 0;
  v_active_count int := 0;
  v_teams_locked int := 0;
  v_all_active_locked boolean := false;
  v_lb jsonb;
  v_entry jsonb;
  v_answered_count int := 0;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'question_open' then
    perform public.team_advance(p_token);
    select * into v_cfg from public.config where id = 1;
    perform public.ensure_team_progress(v_team.id);
    select * into v_tp from public.team_progress where team_id = v_team.id;
  end if;

  v_phase := public.game_phase();
  v_closed := public.closed_question_count();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active' and is_test = false and last_seen_at > now() - interval '45 seconds';

  if v_cfg.flow_mode = 'synced' and v_cfg.current_question_no > 0 then
    select active_count, locked_count, all_active_locked
    into v_active_count, v_teams_locked, v_all_active_locked
    from public.active_lock_summary(v_cfg.current_question_no);

    select a.selected_option into v_locked_option
    from public.answers a
    where a.team_id = v_team.id and a.question_no = v_cfg.current_question_no;
  end if;

  select count(*)::int into v_answered_count
  from public.answers where team_id = v_team.id;

  v_lb := public.get_cached_leaderboard(false);
  for v_entry in select value from jsonb_array_elements(v_lb) loop
    if (v_entry->>'team_id')::uuid = v_team.id then
      v_my_rank := (v_entry->>'rank')::int;
      v_my_points := (v_entry->>'points')::int;
      exit;
    end if;
  end loop;

  return jsonb_build_object(
    'ok', true,
    'flow_mode', v_cfg.flow_mode,
    'scoring_mode', v_cfg.scoring_mode,
    'base_points', v_cfg.base_points,
    'speed_bonus_max', v_cfg.speed_bonus_max,
    'phase', v_phase,
    'flow_phase', v_cfg.flow_phase,
    'current_question_no', case
      when v_cfg.flow_mode = 'self_paced' and v_tp.current_index between 1 and 15 then v_tp.current_index
      else v_cfg.current_question_no
    end,
    'question_ends_at', case
      when v_cfg.flow_mode = 'self_paced' then v_tp.question_ends_at
      else v_cfg.question_ends_at
    end,
    'question_started_at', case
      when v_cfg.flow_mode = 'self_paced' then v_tp.question_started_at
      else v_cfg.question_started_at
    end,
    'round_started_at', v_cfg.round_started_at,
    'round_ends_at', v_cfg.round_ends_at,
    'round_window_minutes', v_cfg.round_window_minutes,
    'phase_ends_at', v_cfg.phase_ends_at,
    'question_duration_s', v_cfg.question_duration_s,
    'reveal_seconds', v_cfg.reveal_seconds,
    'gap_seconds', v_cfg.gap_seconds,
    'auto_advance', v_cfg.auto_advance,
    'paused', v_cfg.paused,
    'paused_remaining_ms', v_cfg.paused_remaining_ms,
    'grace_ms', v_cfg.grace_ms,
    'server_now', now(),
    'team_id', v_team.id,
    'team_name', v_team.team_name,
    'team_status', coalesce(v_tp.status, 'not_started'),
    'team_index', coalesce(v_tp.current_index, 0),
    'answered_count', v_answered_count,
    'my_points', case
      when v_cfg.flow_mode = 'self_paced' and v_cfg.status <> 'finished' and not v_cfg.show_leaderboard_during_round then null
      else v_my_points
    end,
    'my_rank', case
      when v_cfg.flow_mode = 'self_paced' and v_cfg.status <> 'finished' and not v_cfg.show_leaderboard_during_round then null
      else v_my_rank
    end,
    'has_locked', (v_locked_option is not null),
    'locked_option', v_locked_option,
    'teams_joined', v_teams_joined,
    'active_teams_count', v_active_count,
    'teams_locked', v_teams_locked,
    'all_active_locked', v_all_active_locked,
    'show_leaderboard_to_teams', v_cfg.show_leaderboard_to_teams,
    'show_leaderboard_during_round', v_cfg.show_leaderboard_during_round,
    'auto_lock_on_timeout', v_cfg.auto_lock_on_timeout,
    'results_open', v_cfg.results_open,
    'final_revealed', v_cfg.final_revealed,
    'final_result', case
      when v_cfg.final_revealed then jsonb_build_object(
        'final_rank', coalesce(v_team.final_rank, v_my_rank),
        'eliminated', coalesce(v_team.eliminated, false),
        'points', v_my_points
      )
      else null
    end
  );
end;
$$;

create or replace function public.get_current_question(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_tp public.team_progress%rowtype;
  v_phase text;
  v_q public.questions%rowtype;
  v_key public.question_keys%rowtype;
  v_ans public.answers%rowtype;
  v_real_qno int;
  v_now timestamptz := now();
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_cfg from public.config where id = 1;

  -- Self-paced mode: serve team's own current question ONLY if started and past transition_ms
  if v_cfg.flow_mode = 'self_paced' then
    if v_cfg.status <> 'question_open' then
      return jsonb_build_object('ok', true, 'phase', public.game_phase(), 'question', null, 'server_now', v_now);
    end if;
    if v_cfg.paused then
      return jsonb_build_object('ok', false, 'error', 'PAUSED', 'server_now', v_now);
    end if;

    perform public.team_advance(p_token);
    select * into v_tp from public.team_progress where team_id = v_team.id;

    if v_tp.status <> 'in_progress' or v_tp.current_index not between 1 and 15 then
      return jsonb_build_object('ok', true, 'phase', 'lobby', 'question', null, 'server_now', v_now);
    end if;

    if v_tp.question_started_at > v_now then
      return jsonb_build_object(
        'ok', true,
        'phase', 'open',
        'in_transition', true,
        'next_starts_at', v_tp.question_started_at,
        'team_index', v_tp.current_index,
        'question', null,
        'server_now', v_now
      );
    end if;

    v_real_qno := v_tp.question_order[v_tp.current_index];
    select * into v_q from public.questions where question_no = v_real_qno;

    return jsonb_build_object(
      'ok', true,
      'phase', 'open',
      'in_transition', false,
      'team_index', v_tp.current_index,
      'question_ends_at', v_tp.question_ends_at,
      'server_now', v_now,
      'question', jsonb_build_object(
        'question_no', v_q.question_no,
        'display_no', v_tp.current_index,
        'body', v_q.body,
        'option_a', v_q.option_a,
        'option_b', v_q.option_b,
        'option_c', v_q.option_c,
        'option_d', v_q.option_d
      ),
      'my_selected_option', null
    );
  end if;

  -- Synced mode
  v_phase := public.game_phase();
  if v_phase not in ('open', 'closed') or v_cfg.current_question_no < 1 then
    return jsonb_build_object('ok', true, 'phase', v_phase, 'question', null, 'server_now', v_now);
  end if;

  select * into v_q from public.questions where question_no = v_cfg.current_question_no;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_FOUND', 'server_now', v_now);
  end if;

  select * into v_ans from public.answers where team_id = v_team.id and question_no = v_cfg.current_question_no;

  if v_phase = 'open' then
    return jsonb_build_object(
      'ok', true,
      'phase', 'open',
      'server_now', v_now,
      'question', jsonb_build_object(
        'question_no', v_q.question_no,
        'body', v_q.body,
        'option_a', v_q.option_a,
        'option_b', v_q.option_b,
        'option_c', v_q.option_c,
        'option_d', v_q.option_d
      ),
      'my_selected_option', v_ans.selected_option
    );
  end if;

  select * into v_key from public.question_keys where question_no = v_cfg.current_question_no;

  return jsonb_build_object(
    'ok', true,
    'phase', 'closed',
    'server_now', v_now,
    'question', jsonb_build_object(
      'question_no', v_q.question_no,
      'body', v_q.body,
      'option_a', v_q.option_a,
      'option_b', v_q.option_b,
      'option_c', v_q.option_c,
      'option_d', v_q.option_d
    ),
    'correct_option', v_key.correct_option,
    'explanation', v_key.explanation,
    'my_selected_option', v_ans.selected_option,
    'my_points', public.calculate_question_points(
      coalesce(v_ans.is_correct, false),
      coalesce(v_q.is_void, false),
      coalesce(v_ans.is_unanswered, false),
      coalesce(v_ans.response_ms, v_cfg.question_duration_s * 1000),
      v_cfg.question_duration_s * 1000,
      v_cfg.scoring_mode,
      v_cfg.base_points,
      v_cfg.speed_bonus_max
    )
  );
end;
$$;

create or replace function public.submit_answer(
  p_token uuid,
  p_question_no int,
  p_option text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_tp public.team_progress%rowtype;
  v_opt char(1);
  v_now timestamptz := now();
  v_existing public.answers%rowtype;
  v_correct_opt char(1);
  v_is_void boolean := false;
  v_is_correct boolean;
  v_points int;
  v_response_ms int;
  v_dur_ms int;
  v_all_locked boolean := false;
  v_next_start timestamptz;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  v_opt := upper(trim(coalesce(p_option, '')));
  if v_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION', 'server_now', v_now);
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.paused then
    return jsonb_build_object('ok', false, 'error', 'PAUSED', 'server_now', v_now);
  end if;

  v_dur_ms := v_cfg.question_duration_s * 1000;

  -- SELF-PACED MODE
  if v_cfg.flow_mode = 'self_paced' then
    if v_cfg.status <> 'question_open' then
      return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_OPEN', 'server_now', v_now);
    end if;

    perform public.team_advance(p_token);
    select * into v_tp from public.team_progress where team_id = v_team.id for update;

    if v_tp.status <> 'in_progress' or v_tp.current_index not between 1 and 15 then
      return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_OPEN', 'server_now', v_now);
    end if;

    if p_question_no is distinct from v_tp.question_order[v_tp.current_index] then
      return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_OPEN', 'server_now', v_now);
    end if;

    if v_now < v_tp.question_started_at then
      return jsonb_build_object('ok', false, 'error', 'IN_TRANSITION', 'server_now', v_now);
    end if;

    select * into v_existing from public.answers where team_id = v_team.id and question_no = p_question_no;
    if found then
      return jsonb_build_object('ok', true, 'status', 'ALREADY_LOCKED', 'option', v_existing.selected_option, 'server_now', v_now);
    end if;

    if v_now > v_tp.question_ends_at + (v_cfg.grace_ms || ' milliseconds')::interval then
      perform public.team_advance(p_token);
      return jsonb_build_object('ok', false, 'error', 'TIME_EXPIRED', 'server_now', v_now);
    end if;

    select k.correct_option, q.is_void into v_correct_opt, v_is_void
    from public.question_keys k
    join public.questions q on q.question_no = k.question_no
    where k.question_no = p_question_no;

    v_is_correct := (v_opt = v_correct_opt);
    v_response_ms := greatest(0, least(v_dur_ms, floor(extract(epoch from (v_now - v_tp.question_started_at)) * 1000)::int));
    v_points := public.calculate_question_points(v_is_correct, v_is_void, false, v_response_ms, v_dur_ms, v_cfg.scoring_mode, v_cfg.base_points, v_cfg.speed_bonus_max);

    insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
    values (v_team.id, p_question_no, v_opt, v_now, v_response_ms, v_is_correct, v_points, false)
    on conflict (team_id, question_no) do nothing;

    if v_tp.current_index >= 15 then
      update public.team_progress
      set status = 'finished',
          current_index = 16,
          finished_at = v_now,
          updated_at = v_now
      where team_id = v_team.id;
      perform public.team_advance(p_token);
    else
      v_next_start := v_now + (v_cfg.transition_ms || ' milliseconds')::interval;
      update public.team_progress
      set current_index = v_tp.current_index + 1,
          question_started_at = v_next_start,
          question_ends_at = v_next_start + (v_dur_ms || ' milliseconds')::interval,
          updated_at = v_now
      where team_id = v_team.id;
    end if;

    return jsonb_build_object(
      'ok', true,
      'status', 'LOCKED',
      'option', v_opt,
      'server_now', v_now
    );
  end if;

  -- SYNCED MODE
  if v_cfg.status <> 'question_open'
     or v_cfg.flow_phase <> 'open'
     or p_question_no is distinct from v_cfg.current_question_no then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_OPEN', 'server_now', v_now);
  end if;

  select * into v_existing from public.answers where team_id = v_team.id and question_no = p_question_no;
  if found then
    select all_active_locked into v_all_locked from public.active_lock_summary(p_question_no);
    return jsonb_build_object('ok', true, 'status', 'ALREADY_LOCKED', 'option', v_existing.selected_option, 'all_active_locked', v_all_locked, 'server_now', v_now);
  end if;

  if v_now > v_cfg.question_ends_at + (v_cfg.grace_ms || ' milliseconds')::interval then
    return jsonb_build_object('ok', false, 'error', 'TIME_EXPIRED', 'server_now', v_now);
  end if;

  select k.correct_option, q.is_void into v_correct_opt, v_is_void
  from public.question_keys k
  join public.questions q on q.question_no = k.question_no
  where k.question_no = p_question_no;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'KEY_MISSING', 'server_now', v_now);
  end if;

  v_is_correct := (v_opt = v_correct_opt);
  v_response_ms := greatest(0, least(v_dur_ms, floor(extract(epoch from (v_now - v_cfg.question_started_at)) * 1000)::int));
  v_points := public.calculate_question_points(v_is_correct, v_is_void, false, v_response_ms, v_dur_ms, v_cfg.scoring_mode, v_cfg.base_points, v_cfg.speed_bonus_max);

  insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
  values (v_team.id, p_question_no, v_opt, v_now, v_response_ms, v_is_correct, v_points, false)
  on conflict (team_id, question_no) do nothing;

  select * into v_existing from public.answers where team_id = v_team.id and question_no = p_question_no;
  select all_active_locked into v_all_locked from public.active_lock_summary(p_question_no);

  if v_existing.selected_option <> v_opt then
    return jsonb_build_object('ok', true, 'status', 'ALREADY_LOCKED', 'option', v_existing.selected_option, 'all_active_locked', v_all_locked, 'server_now', v_now);
  end if;

  return jsonb_build_object('ok', true, 'status', 'LOCKED', 'option', v_opt, 'all_active_locked', v_all_locked, 'server_now', v_now);
end;
$$;

create or replace function public.get_leaderboard(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_all jsonb;
  v_top10 jsonb;
  v_mine jsonb := null;
  v_entry jsonb;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_cfg from public.config where id = 1;

  if (v_cfg.flow_mode = 'self_paced' and v_cfg.status <> 'finished' and not v_cfg.show_leaderboard_during_round)
     or (v_cfg.flow_mode = 'synced' and not v_cfg.show_leaderboard_to_teams) then
    return jsonb_build_object('ok', true, 'hidden', true, 'top', '[]'::jsonb, 'mine', null, 'server_now', now());
  end if;

  v_all := public.get_cached_leaderboard(false);

  select coalesce(jsonb_agg(elem), '[]'::jsonb)
  into v_top10
  from (select value as elem from jsonb_array_elements(v_all) limit 10) sub;

  for v_entry in select value from jsonb_array_elements(v_all) loop
    if (v_entry->>'team_id')::uuid = v_team.id then
      v_mine := v_entry;
      exit;
    end if;
  end loop;

  return jsonb_build_object('ok', true, 'hidden', false, 'top', v_top10, 'mine', v_mine, 'server_now', now());
end;
$$;

create or replace function public.get_round_review(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_tp public.team_progress%rowtype;
  v_rows jsonb := '[]'::jsonb;
  v_dur_ms int;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.status <> 'finished' or (v_cfg.flow_mode = 'self_paced' and not v_cfg.results_open) then
    return jsonb_build_object('ok', false, 'error', 'RESULTS_NOT_OPEN', 'server_now', now());
  end if;

  v_dur_ms := v_cfg.question_duration_s * 1000;
  select * into v_tp from public.team_progress where team_id = v_team.id;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'display_no', ord.idx,
        'question_no', q.question_no,
        'body', q.body,
        'is_void', q.is_void,
        'selected_option', a.selected_option,
        'correct_option', k.correct_option,
        'explanation', k.explanation,
        'is_correct', coalesce(a.is_correct, false),
        'is_unanswered', coalesce(a.is_unanswered, a.id is null),
        'response_ms', coalesce(a.response_ms, v_dur_ms),
        'points', public.calculate_question_points(
          coalesce(a.is_correct, false),
          q.is_void,
          coalesce(a.is_unanswered, a.id is null),
          coalesce(a.response_ms, v_dur_ms),
          v_dur_ms,
          v_cfg.scoring_mode,
          v_cfg.base_points,
          v_cfg.speed_bonus_max
        )
      )
      order by ord.idx asc
    ),
    '[]'::jsonb
  )
  into v_rows
  from unnest(coalesce(v_tp.question_order, array[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15])) with ordinality as ord(qno, idx)
  join public.questions q on q.question_no = ord.qno
  join public.question_keys k on k.question_no = q.question_no
  left join public.answers a on a.team_id = v_team.id and a.question_no = q.question_no;

  return jsonb_build_object('ok', true, 'items', v_rows, 'server_now', now());
end;
$$;

-- ============================================================================
-- 5. PUBLIC PROJECTOR RPC (MISSION BOARD IN SELF-PACED MODE)
-- ============================================================================

create or replace function public.get_public_state()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_phase text;
  v_teams_joined int := 0;
  v_teams_locked int := 0;
  v_active_count int := 0;
  v_all_active_locked boolean := false;
  v_correct_option char(1) := null;
  v_option_counts jsonb := null;
  v_leaderboard jsonb := '[]'::jsonb;
  v_mission_board jsonb := '[]'::jsonb;
begin
  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active' and is_test = false and last_seen_at > now() - interval '45 seconds';

  if v_cfg.flow_mode = 'self_paced' then
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'team_name', t.team_name,
          'status', coalesce(tp.status, 'not_started'),
          'progress', case
            when coalesce(tp.status, 'not_started') in ('finished', 'timed_out') then 15
            when tp.current_index between 1 and 15 then tp.current_index - 1
            else 0
          end,
          'current_index', coalesce(tp.current_index, 0),
          'points', case
            when v_cfg.show_leaderboard_during_round or v_cfg.status = 'finished' then (
              select (el->>'points')::int
              from jsonb_array_elements(public.get_cached_leaderboard(false)) el
              where (el->>'team_id')::uuid = t.id
              limit 1
            )
            else null
          end
        )
        order by
          (coalesce(tp.status, 'not_started') in ('finished', 'timed_out')) desc,
          coalesce(tp.current_index, 0) desc,
          t.team_name asc
      ),
      '[]'::jsonb
    )
    into v_mission_board
    from public.teams t
    left join public.team_progress tp on tp.team_id = t.id
    where t.status = 'active' and t.is_test = false;
  end if;

  if v_cfg.flow_mode = 'synced' and v_cfg.current_question_no > 0 then
    select active_count, locked_count, all_active_locked
    into v_active_count, v_teams_locked, v_all_active_locked
    from public.active_lock_summary(v_cfg.current_question_no);
  else
    select count(*)::int into v_active_count
    from public.teams
    where status = 'active' and is_test = false and last_seen_at > now() - interval '20 seconds';
  end if;

  if v_cfg.flow_mode = 'synced' and v_phase = 'closed' and v_cfg.current_question_no > 0 then
    select correct_option into v_correct_option
    from public.question_keys where question_no = v_cfg.current_question_no;

    select jsonb_build_object(
      'A', count(*) filter (where a.selected_option = 'A')::int,
      'B', count(*) filter (where a.selected_option = 'B')::int,
      'C', count(*) filter (where a.selected_option = 'C')::int,
      'D', count(*) filter (where a.selected_option = 'D')::int
    )
    into v_option_counts
    from public.answers a
    join public.teams t on t.id = a.team_id
    where a.question_no = v_cfg.current_question_no and t.status = 'active' and t.is_test = false;
  end if;

  if (v_cfg.flow_mode = 'synced' and v_phase in ('closed', 'finished'))
     or (v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'finished') then
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'rank', (elem->>'rank')::int,
          'team_name', elem->>'team_name',
          'points', (elem->>'points')::int,
          'total_ms', (elem->>'total_ms')::bigint,
          'is_tied', coalesce((elem->>'is_tied')::boolean, false),
          'eliminated', case when v_cfg.final_revealed then (elem->>'eliminated')::boolean else null end
        )
      ),
      '[]'::jsonb
    )
    into v_leaderboard
    from jsonb_array_elements(public.get_cached_leaderboard(false)) as elem;
  end if;

  return jsonb_build_object(
    'ok', true,
    'flow_mode', v_cfg.flow_mode,
    'scoring_mode', v_cfg.scoring_mode,
    'phase', v_phase,
    'flow_phase', v_cfg.flow_phase,
    'current_question_no', v_cfg.current_question_no,
    'question_ends_at', v_cfg.question_ends_at,
    'round_started_at', v_cfg.round_started_at,
    'round_ends_at', v_cfg.round_ends_at,
    'round_window_minutes', v_cfg.round_window_minutes,
    'phase_ends_at', v_cfg.phase_ends_at,
    'question_duration_s', v_cfg.question_duration_s,
    'reveal_seconds', v_cfg.reveal_seconds,
    'gap_seconds', v_cfg.gap_seconds,
    'min_open_seconds', v_cfg.min_open_seconds,
    'auto_advance', v_cfg.auto_advance,
    'early_close_when_all_locked', v_cfg.early_close_when_all_locked,
    'paused', v_cfg.paused,
    'paused_remaining_ms', v_cfg.paused_remaining_ms,
    'show_leaderboard_during_round', v_cfg.show_leaderboard_during_round,
    'results_open', v_cfg.results_open,
    'final_revealed', v_cfg.final_revealed,
    'eliminate_count', v_cfg.eliminate_count,
    'teams_joined', v_teams_joined,
    'active_teams_count', v_active_count,
    'teams_locked', v_teams_locked,
    'all_active_locked', v_all_active_locked,
    'correct_option', v_correct_option,
    'option_counts', v_option_counts,
    'mission_board', v_mission_board,
    'leaderboard', v_leaderboard,
    'server_now', now()
  );
end;
$$;

-- ============================================================================
-- 6. ADMIN RPCs FOR SELF-PACED + SPEED SCORING
-- ============================================================================

create or replace function public.admin_start_round()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_now timestamptz := now();
  v_ends timestamptz;
  v_team record;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  if v_cfg.flow_phase <> 'lobby' or v_cfg.status <> 'lobby' then
    return jsonb_build_object('ok', false, 'error', 'ALREADY_STARTED');
  end if;

  if v_cfg.flow_mode = 'self_paced' then
    v_ends := v_now + (v_cfg.round_window_minutes || ' minutes')::interval;
    delete from public.team_progress where team_id is not null;
    for v_team in select id from public.teams where status = 'active' loop
      insert into public.team_progress (team_id, question_order, current_index, status)
      values (v_team.id, public.generate_question_order(), 0, 'not_started');
    end loop;

    update public.config
    set status = 'question_open',
        flow_phase = 'open',
        current_question_no = 1,
        round_started_at = v_now,
        round_ends_at = v_ends,
        question_started_at = v_now,
        question_ends_at = v_ends,
        phase_ends_at = null,
        paused = false,
        paused_at = null,
        paused_remaining_ms = null,
        results_open = false,
        updated_at = v_now
    where id = 1;
  else
    v_ends := v_now + (v_cfg.question_duration_s || ' seconds')::interval;
    update public.config
    set status = 'question_open',
        flow_phase = 'open',
        current_question_no = 1,
        question_started_at = v_now,
        question_ends_at = v_ends,
        phase_ends_at = null,
        paused = false,
        paused_at = null,
        paused_remaining_ms = null,
        updated_at = v_now
    where id = 1;
  end if;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'START_ROUND', jsonb_build_object('flow_mode', v_cfg.flow_mode, 'scoring_mode', v_cfg.scoring_mode));

  return jsonb_build_object('ok', true, 'round_ends_at', v_ends, 'server_now', v_now);
end;
$$;

create or replace function public.admin_set_pause(p_paused boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_now timestamptz := now();
  v_rem_ms int := 0;
  v_pause_len interval;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  if p_paused = v_cfg.paused then
    return jsonb_build_object('ok', true, 'paused', v_cfg.paused, 'server_now', v_now);
  end if;

  if v_cfg.flow_mode = 'self_paced' then
    if p_paused then
      update public.config
      set paused = true, paused_at = v_now, updated_at = v_now
      where id = 1;
    else
      v_pause_len := coalesce(v_now - v_cfg.paused_at, interval '0 seconds');
      update public.config
      set paused = false,
          paused_at = null,
          round_ends_at = round_ends_at + v_pause_len,
          updated_at = v_now
      where id = 1;

      update public.team_progress
      set question_started_at = question_started_at + v_pause_len,
          question_ends_at = question_ends_at + v_pause_len,
          updated_at = v_now
      where status = 'in_progress';
    end if;
    insert into public.event_log (actor, action, detail)
    values ('admin:' || auth.uid()::text, case when p_paused then 'PAUSE_EVENT' else 'RESUME_EVENT' end, jsonb_build_object('flow_mode', 'self_paced'));
    return jsonb_build_object('ok', true, 'paused', p_paused, 'server_now', v_now);
  end if;

  -- Synced mode pause/resume
  if p_paused then
    if v_cfg.flow_phase = 'open' and v_cfg.question_ends_at is not null then
      v_rem_ms := greatest(1000, floor(extract(epoch from (v_cfg.question_ends_at - v_now)) * 1000)::int);
    elsif v_cfg.flow_phase in ('reveal', 'gap') and v_cfg.phase_ends_at is not null then
      v_rem_ms := greatest(1000, floor(extract(epoch from (v_cfg.phase_ends_at - v_now)) * 1000)::int);
    end if;
    update public.config set paused = true, paused_remaining_ms = v_rem_ms, updated_at = v_now where id = 1;
  else
    v_rem_ms := coalesce(v_cfg.paused_remaining_ms, 5000);
    if v_cfg.flow_phase = 'open' then
      update public.config set paused = false, question_ends_at = v_now + (v_rem_ms || ' milliseconds')::interval, paused_remaining_ms = null, updated_at = v_now where id = 1;
    elsif v_cfg.flow_phase in ('reveal', 'gap') then
      update public.config set paused = false, phase_ends_at = v_now + (v_rem_ms || ' milliseconds')::interval, paused_remaining_ms = null, updated_at = v_now where id = 1;
    else
      update public.config set paused = false, paused_remaining_ms = null, updated_at = v_now where id = 1;
    end if;
  end if;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, case when p_paused then 'PAUSE_EVENT' else 'RESUME_EVENT' end, jsonb_build_object('flow_phase', v_cfg.flow_phase));
  return jsonb_build_object('ok', true, 'paused', p_paused, 'server_now', v_now);
end;
$$;

create or replace function public.admin_extend(p_seconds int)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_now timestamptz := now();
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if p_seconds is null or p_seconds < 1 or p_seconds > 600 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_SECONDS');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  if v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'question_open' then
    update public.config
    set round_ends_at = round_ends_at + (p_seconds || ' seconds')::interval,
        updated_at = v_now
    where id = 1;

    update public.team_progress
    set question_ends_at = question_ends_at + (p_seconds || ' seconds')::interval,
        extra_ms = extra_ms + (p_seconds * 1000),
        updated_at = v_now
    where status = 'in_progress';

    insert into public.event_log (actor, action, detail)
    values ('admin:' || auth.uid()::text, 'EXTEND_ALL_TEAMS', jsonb_build_object('seconds', p_seconds));
    return jsonb_build_object('ok', true, 'server_now', v_now);
  end if;

  if public.game_phase() <> 'open' then
    return jsonb_build_object('ok', false, 'error', 'NOT_OPEN');
  end if;
  update public.config
  set question_ends_at = question_ends_at + (p_seconds || ' seconds')::interval,
      updated_at = v_now
  where id = 1;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'EXTEND_TIMER', jsonb_build_object('question_no', v_cfg.current_question_no, 'seconds', p_seconds));
  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

create or replace function public.admin_extend_team(
  p_team_id uuid,
  p_seconds int,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := now();
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if p_seconds is null or p_seconds < 1 or p_seconds > 600 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_SECONDS');
  end if;
  if trim(coalesce(p_reason, '')) = '' then
    return jsonb_build_object('ok', false, 'error', 'REASON_REQUIRED');
  end if;

  update public.team_progress
  set question_ends_at = question_ends_at + (p_seconds || ' seconds')::interval,
      extra_ms = extra_ms + (p_seconds * 1000),
      updated_at = v_now
  where team_id = p_team_id and status = 'in_progress';

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'EXTEND_TEAM', jsonb_build_object('team_id', p_team_id, 'seconds', p_seconds, 'reason', trim(p_reason)));

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

create or replace function public.admin_end_round_now()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_tp record;
  v_idx int;
  v_qno int;
  v_dur_ms int;
  v_now timestamptz := now();
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  v_dur_ms := v_cfg.question_duration_s * 1000;

  if v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'question_open' then
    for v_tp in
      select tp.*
      from public.team_progress tp
      join public.teams t on t.id = tp.team_id
      where t.status = 'active' and tp.status in ('not_started', 'in_progress')
    loop
      for v_idx in greatest(1, v_tp.current_index)..15 loop
        v_qno := v_tp.question_order[v_idx];
        insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
        values (v_tp.team_id, v_qno, null, v_now, v_dur_ms, false, 0, true)
        on conflict (team_id, question_no) do nothing;
      end loop;
      update public.team_progress
      set status = 'timed_out', current_index = 16, finished_at = v_now, updated_at = v_now
      where team_id = v_tp.team_id;
    end loop;
  end if;

  perform public.finalize_round_internal();

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'END_ROUND_NOW', '{}'::jsonb);

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

create or replace function public.admin_open_results()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  update public.config set results_open = true, updated_at = now() where id = 1;
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'OPEN_RESULTS', '{}'::jsonb);
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_update_scoring_and_mode(
  p_flow_mode text default null,
  p_scoring_mode text default null,
  p_base_points int default null,
  p_speed_bonus_max int default null,
  p_round_window_minutes int default null,
  p_transition_ms int default null,
  p_show_leaderboard_during_round boolean default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;

  if (p_flow_mode is not null or p_scoring_mode is not null or p_base_points is not null or p_speed_bonus_max is not null)
     and v_cfg.status <> 'lobby' then
    return jsonb_build_object('ok', false, 'error', 'ROUND_ALREADY_STARTED');
  end if;

  if p_flow_mode is not null and p_flow_mode not in ('self_paced', 'synced') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_FLOW_MODE');
  end if;
  if p_scoring_mode is not null and p_scoring_mode not in ('flat', 'speed') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_SCORING_MODE');
  end if;
  if p_base_points is not null and (p_base_points < 0 or p_base_points > 10000) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_BASE_POINTS');
  end if;
  if p_speed_bonus_max is not null and (p_speed_bonus_max < 0 or p_speed_bonus_max > 10000) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_SPEED_BONUS');
  end if;
  if p_round_window_minutes is not null and (p_round_window_minutes < 10 or p_round_window_minutes > 60) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_WINDOW');
  end if;
  if p_transition_ms is not null and (p_transition_ms < 0 or p_transition_ms > 5000) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_TRANSITION_MS');
  end if;

  update public.config
  set flow_mode = coalesce(p_flow_mode, flow_mode),
      scoring_mode = coalesce(p_scoring_mode, scoring_mode),
      base_points = coalesce(p_base_points, base_points),
      speed_bonus_max = coalesce(p_speed_bonus_max, speed_bonus_max),
      round_window_minutes = coalesce(p_round_window_minutes, round_window_minutes),
      transition_ms = coalesce(p_transition_ms, transition_ms),
      show_leaderboard_during_round = coalesce(p_show_leaderboard_during_round, show_leaderboard_during_round),
      updated_at = now()
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'UPDATE_SCORING_MODE', jsonb_build_object(
    'flow_mode', p_flow_mode, 'scoring_mode', p_scoring_mode, 'base_points', p_base_points, 'speed_bonus_max', p_speed_bonus_max
  ));

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_void_question(p_question_no int, p_is_void boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  update public.questions set is_void = coalesce(p_is_void, false) where question_no = p_question_no;
  perform public.get_cached_leaderboard(true);
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'VOID_QUESTION', jsonb_build_object('question_no', p_question_no, 'is_void', p_is_void));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

-- Update admin_get_dashboard to include team_progress details
create or replace function public.admin_get_dashboard()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_phase text;
  v_question jsonb := null;
  v_teams jsonb;
  v_not_locked jsonb := '[]'::jsonb;
  v_lb jsonb;
  v_q_count int;
  v_k_count int;
  v_active_team_count int;
  v_admin_count int;
  v_boundary_tie jsonb := null;
  v_adv_last jsonb;
  v_elim_first jsonb;
  v_active_non_test int;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();

  if v_cfg.flow_mode = 'synced' and v_cfg.current_question_no > 0 then
    select jsonb_build_object(
      'question_no', q.question_no,
      'body', q.body,
      'option_a', q.option_a,
      'option_b', q.option_b,
      'option_c', q.option_c,
      'option_d', q.option_d,
      'correct_option', k.correct_option,
      'explanation', k.explanation,
      'is_void', q.is_void
    )
    into v_question
    from public.questions q
    left join public.question_keys k on k.question_no = q.question_no
    where q.question_no = v_cfg.current_question_no;

    select coalesce(jsonb_agg(t.team_name order by t.team_name), '[]'::jsonb)
    into v_not_locked
    from public.teams t
    where t.status = 'active' and t.is_test = false
      and not exists (
        select 1 from public.answers a where a.team_id = t.id and a.question_no = v_cfg.current_question_no
      );
  end if;

  v_lb := public.compute_leaderboard_rows(public.closed_question_count(), true);

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', t.id,
        'team_code', t.team_code,
        'team_name', t.team_name,
        'members', t.members,
        'status', t.status,
        'is_test', t.is_test,
        'online', (t.session_token is not null and t.last_seen_at > now() - interval '45 seconds'),
        'has_session', (t.session_token is not null),
        'last_seen_at', t.last_seen_at,
        'tab_leaves', t.tab_leaves,
        'final_rank', t.final_rank,
        'eliminated', t.eliminated,
        'progress_status', coalesce(tp.status, 'not_started'),
        'current_index', coalesce(tp.current_index, 0),
        'question_ends_at', tp.question_ends_at,
        'points', coalesce((
          select (el->>'points')::int from jsonb_array_elements(v_lb) el where (el->>'team_id')::uuid = t.id limit 1
        ), 0),
        'rank', (
          select (el->>'rank')::int from jsonb_array_elements(v_lb) el where (el->>'team_id')::uuid = t.id limit 1
        )
      )
      order by t.is_test asc, coalesce(tp.current_index, 0) desc, t.status asc, t.team_name asc
    ),
    '[]'::jsonb
  )
  into v_teams
  from public.teams t
  left join public.team_progress tp on tp.team_id = t.id;

  select count(*)::int into v_q_count from public.questions;
  select count(*)::int into v_k_count from public.question_keys;
  select count(*)::int into v_active_team_count from public.teams where status = 'active' and is_test = false;
  select count(*)::int into v_admin_count from public.admin_users;

  v_lb := public.compute_leaderboard_rows(public.closed_question_count(), false);
  v_active_non_test := jsonb_array_length(v_lb);
  if v_phase = 'finished' and v_cfg.eliminate_count > 0 and v_active_non_test >= v_cfg.eliminate_count + 1 then
    v_adv_last := v_lb->(v_active_non_test - v_cfg.eliminate_count - 1);
    v_elim_first := v_lb->(v_active_non_test - v_cfg.eliminate_count);
    if (v_adv_last->>'points')::int = (v_elim_first->>'points')::int
       and (v_adv_last->>'total_ms')::bigint = (v_elim_first->>'total_ms')::bigint then
      v_boundary_tie := jsonb_build_object('advancing_team', v_adv_last, 'eliminated_team', v_elim_first);
    end if;
  end if;

  return jsonb_build_object(
    'ok', true,
    'server_now', now(),
    'phase', v_phase,
    'config', to_jsonb(v_cfg),
    'current_question', v_question,
    'not_locked_teams', v_not_locked,
    'teams', v_teams,
    'boundary_tie', v_boundary_tie,
    'health', jsonb_build_object(
      'questions_count', v_q_count,
      'keys_count', v_k_count,
      'active_teams_count', v_active_team_count,
      'eliminate_count', v_cfg.eliminate_count,
      'admin_count', v_admin_count
    )
  );
end;
$$;

-- Extend admin_reset_event cleanly with WHERE clauses on every DELETE & UPDATE
create or replace function public.admin_reset_event(p_confirm text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  if upper(trim(coalesce(p_confirm, ''))) is distinct from 'RESET' then
    return jsonb_build_object('ok', false, 'error', 'CONFIRM_REQUIRED');
  end if;

  delete from public.answers where id is not null;
  delete from public.team_progress where team_id is not null;
  delete from public.event_log where id is not null;
  delete from public.login_attempts where id is not null;

  update public.questions
  set is_void = false
  where id is not null;

  update public.teams
  set final_rank = null,
      eliminated = null,
      tab_leaves = 0
  where id is not null;

  update public.config
  set status = 'lobby',
      flow_phase = 'lobby',
      current_question_no = 0,
      round_started_at = null,
      round_ends_at = null,
      question_started_at = null,
      question_ends_at = null,
      phase_ends_at = null,
      paused = false,
      paused_at = null,
      paused_remaining_ms = null,
      final_revealed = false,
      results_open = false,
      auto_advance = true,
      reveal_seconds = 8,
      gap_seconds = 4,
      min_open_seconds = 10,
      early_close_when_all_locked = true,
      updated_at = now()
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'RESET_EVENT', '{}'::jsonb);

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

-- Grants
grant execute on function public.team_begin_mission(uuid) to anon, authenticated;
grant execute on function public.team_advance(uuid) to anon, authenticated;
grant execute on function public.get_round_review(uuid) to anon, authenticated;

grant execute on function public.admin_extend_team(uuid, int, text) to authenticated;
grant execute on function public.admin_end_round_now() to authenticated;
grant execute on function public.admin_open_results() to authenticated;
grant execute on function public.admin_update_scoring_and_mode(text, text, int, int, int, int, boolean) to authenticated;
grant execute on function public.admin_void_question(int, boolean) to authenticated;

revoke all on function public.calculate_question_points(boolean, boolean, boolean, int, int, text, int, int) from public;
revoke all on function public.generate_question_order() from public;
revoke all on function public.finalize_round_internal() from public;
revoke all on function public.ensure_team_progress(uuid) from public;
