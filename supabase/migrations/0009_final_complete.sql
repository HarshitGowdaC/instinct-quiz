-- THE INSTINCT // ROUND 1 - Migration 0009: Complete Production Schema, Roles, Option Shuffle,
-- Practice Question, Integrity Tools, Tiebreak, Snapshots, Client Errors, and Schema Version.
-- Every DELETE and UPDATE has an explicit WHERE clause (pg-safeupdate compliant).

-- ============================================================================
-- 1. SCHEMA VERSION & NEW TABLES / COLUMNS
-- ============================================================================

create table if not exists public.schema_version (
  id int primary key default 1 check (id = 1),
  version int not null,
  updated_at timestamptz not null default now(),
  note text null
);

alter table public.config
  add column if not exists practice_active boolean not null default false,
  add column if not exists tiebreak_active boolean not null default false;

alter table public.teams
  add column if not exists college text null,
  add column if not exists phone text null,
  add column if not exists checked_in boolean not null default false,
  add column if not exists takeover_count int not null default 0,
  add column if not exists takeover_window_start timestamptz null,
  add column if not exists focus_loss_seconds int not null default 0;

alter table public.questions
  add column if not exists shuffle_options boolean not null default true,
  add column if not exists is_tiebreak boolean not null default false,
  add column if not exists is_practice boolean not null default false;

alter table public.questions drop constraint if exists questions_question_no_check;
alter table public.questions
  add constraint questions_question_no_check check (question_no between 0 and 16);

create table if not exists public.staff_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text null,
  role text not null check (role in ('admin', 'volunteer')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Backfill existing admin_users into staff_users
insert into public.staff_users (user_id, role, active)
select user_id, 'admin', true
from public.admin_users
on conflict (user_id) do nothing;

create table if not exists public.event_snapshots (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  label text not null,
  flow_phase text null,
  question_no int null,
  leaderboard_json jsonb not null
);

create table if not exists public.score_adjustments (
  id bigint generated always as identity primary key,
  team_id uuid not null references public.teams(id) on delete cascade,
  delta int not null,
  reason text not null,
  actor text not null,
  created_at timestamptz not null default now()
);

create table if not exists public.question_adjustments (
  question_no int primary key references public.questions(question_no) on delete cascade,
  void_mode text not null default 'none' check (void_mode in ('none', 'exclude', 'award_all')),
  accepted_options char(1)[] not null default '{}',
  reason text null,
  updated_at timestamptz not null default now()
);

create table if not exists public.announcements (
  id bigint generated always as identity primary key,
  message text not null check (char_length(message) <= 140),
  active boolean not null default true,
  created_by text not null,
  created_at timestamptz not null default now()
);

create table if not exists public.tiebreak_audience (
  team_id uuid primary key references public.teams(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.client_errors (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  route text not null,
  message text not null,
  detail text null
);

create table if not exists public.rate_limit_counters (
  bucket_key text primary key,
  count int not null default 0,
  window_start timestamptz not null default now()
);

-- Indexes
create index if not exists idx_event_log_at on public.event_log(at desc);
create index if not exists idx_score_adj_team on public.score_adjustments(team_id);
create index if not exists idx_client_errors_at on public.client_errors(at desc);
create index if not exists idx_announcements_active on public.announcements(active, created_at desc);

-- RLS & Revokes on all new tables
alter table public.schema_version enable row level security;
alter table public.staff_users enable row level security;
alter table public.event_snapshots enable row level security;
alter table public.score_adjustments enable row level security;
alter table public.question_adjustments enable row level security;
alter table public.announcements enable row level security;
alter table public.tiebreak_audience enable row level security;
alter table public.client_errors enable row level security;
alter table public.rate_limit_counters enable row level security;

revoke all on public.schema_version from anon, authenticated;
revoke all on public.staff_users from anon, authenticated;
revoke all on public.event_snapshots from anon, authenticated;
revoke all on public.score_adjustments from anon, authenticated;
revoke all on public.question_adjustments from anon, authenticated;
revoke all on public.announcements from anon, authenticated;
revoke all on public.tiebreak_audience from anon, authenticated;
revoke all on public.client_errors from anon, authenticated;
revoke all on public.rate_limit_counters from anon, authenticated;

-- Seed unscored Practice Question (question_no = 0)
insert into public.questions (question_no, body, option_a, option_b, option_c, option_d, shuffle_options, is_practice)
values (
  0,
  'A flash flood warning is issued while your team is in a ground-floor classroom. What do you do first?',
  'Wait for the water to rise before acting.',
  'Move to the highest floor and stay there.',
  'Collect your belongings from the lobby.',
  'Go outside to check the water level.',
  true,
  true
)
on conflict (question_no) do update set
  body = excluded.body,
  option_a = excluded.option_a,
  option_b = excluded.option_b,
  option_c = excluded.option_c,
  option_d = excluded.option_d,
  is_practice = true;

insert into public.question_keys (question_no, correct_option, explanation)
values (
  0,
  'B',
  'Moving immediately to the highest floor keeps you above rising floodwater; collecting belongings or going outside wastes critical time.'
)
on conflict (question_no) do update set
  correct_option = excluded.correct_option,
  explanation = excluded.explanation;

-- Auto-disable option shuffle on any question referencing other options/letters
update public.questions
set shuffle_options = false
where question_no >= 1
  and (
    body ~* '(all of the above|none of the above|none of these|both a and b|a and c)'
    or option_a ~* '(all of the above|none of the above|none of these|both a and b|a and c)'
    or option_b ~* '(all of the above|none of the above|none of these|both a and b|a and c)'
    or option_c ~* '(all of the above|none of the above|none of these|both a and b|a and c)'
    or option_d ~* '(all of the above|none of the above|none of these|both a and b|a and c)'
  );

-- ============================================================================
-- 2. ROLE HELPERS & SCHEMA STATUS
-- ============================================================================

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.admin_users au where au.user_id = auth.uid()
  ) or exists (
    select 1 from public.staff_users su
    where su.user_id = auth.uid() and su.role = 'admin' and su.active = true
  );
$$;

create or replace function public.staff_role()
returns text
language sql
stable
security definer
set search_path = public
as $$
  select case
    when public.is_admin() then 'admin'
    when exists (
      select 1 from public.staff_users su
      where su.user_id = auth.uid() and su.role = 'volunteer' and su.active = true
    ) then 'volunteer'
    else null
  end;
$$;

create or replace function public.is_staff()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.staff_role() is not null;
$$;

create or replace function public.get_schema_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_ver int := 0;
  v_required int := 9;
  v_expected text[] := array[
    'team_login', 'team_heartbeat', 'record_tab_leave', 'get_state',
    'get_current_question', 'submit_answer', 'get_leaderboard', 'get_final_result',
    'get_public_state', 'advance_event', 'team_begin_mission', 'team_advance',
    'get_round_review', 'report_client_error', 'submit_practice_answer',
    'admin_check_status', 'admin_get_dashboard', 'admin_start_round',
    'admin_set_pause', 'admin_end_round_now', 'admin_open_results',
    'admin_update_scoring_and_mode', 'admin_void_question', 'admin_add_accepted_answer',
    'admin_adjust_score', 'admin_post_announcement', 'admin_clear_announcement',
    'admin_create_snapshot', 'admin_purge_event_data', 'admin_reset_event',
    'staff_release_session', 'staff_check_in_team', 'admin_upsert_staff', 'admin_list_staff',
    'admin_start_tiebreak', 'submit_tiebreak_answer'
  ];
  v_fn text;
  v_missing text[] := '{}';
begin
  select version into v_ver from public.schema_version where id = 1;
  v_ver := coalesce(v_ver, 0);

  foreach v_fn in array v_expected loop
    if not exists (
      select 1
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = v_fn
    ) then
      v_missing := array_append(v_missing, v_fn);
    end if;
  end loop;

  return jsonb_build_object(
    'ok', true,
    'version', v_ver,
    'required_version', v_required,
    'up_to_date', (v_ver >= v_required and array_length(v_missing, 1) is null),
    'missing_rpcs', to_jsonb(v_missing),
    'server_now', now()
  );
end;
$$;

-- ============================================================================
-- 3. DETERMINISTIC PER-TEAM OPTION SHUFFLE & DYNAMIC SCORING
-- ============================================================================

create or replace function public.option_order_for_team(
  p_team_id uuid,
  p_question_no int,
  p_shuffle boolean
)
returns char(1)[]
language plpgsql
immutable
security definer
set search_path = public
as $$
declare
  v_arr char(1)[] := array['A'::char(1), 'B'::char(1), 'C'::char(1), 'D'::char(1)];
  v_seed bigint;
  v_i int;
  v_j int;
  v_tmp char(1);
begin
  if not coalesce(p_shuffle, true) then
    return v_arr;
  end if;
  v_seed := abs(hashtext(p_team_id::text || ':' || p_question_no::text)::bigint);
  for v_i in reverse 4..2 loop
    v_j := 1 + ((v_seed + v_i * 31) % v_i)::int;
    v_tmp := v_arr[v_i];
    v_arr[v_i] := v_arr[v_j];
    v_arr[v_j] := v_tmp;
  end loop;
  return v_arr;
end;
$$;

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
    return p_base_points;
  end if;

  v_dur := greatest(1, p_duration_ms);
  v_clamped_ms := greatest(0, least(v_dur, coalesce(p_response_ms, v_dur)));
  v_bonus := round(p_speed_bonus_max::numeric * (1.0 - (v_clamped_ms::numeric / v_dur::numeric)))::int;
  return greatest(p_base_points, least(p_base_points + p_speed_bonus_max, p_base_points + v_bonus));
end;
$$;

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
      case
        when coalesce(qa.void_mode, case when q.is_void then 'exclude' else 'none' end) = 'exclude' then 0
        when coalesce(qa.void_mode, 'none') = 'award_all' then
          case when cfg.scoring_mode = 'flat' then cfg.base_points else cfg.base_points + cfg.speed_bonus_max end
        else public.calculate_question_points(
          (a.is_correct or (a.selected_option is not null and a.selected_option = any(coalesce(qa.accepted_options, '{}')))),
          false,
          coalesce(a.is_unanswered, false),
          a.response_ms,
          cfg.duration_ms,
          cfg.scoring_mode,
          cfg.base_points,
          cfg.speed_bonus_max
        )
      end as calc_points
    from public.answers a
    join public.questions q on q.question_no = a.question_no
    left join public.question_adjustments qa on qa.question_no = a.question_no
    cross join cfg
    where q.question_no between 1 and 15
      and (cfg.flow_mode = 'self_paced' or a.question_no <= p_closed_up_to)
  ),
  adj_sum as (
    select team_id, coalesce(sum(delta), 0)::int as total_delta, count(*)::int as adj_count
    from public.score_adjustments
    group by team_id
  ),
  team_scores as (
    select
      t.id as team_id,
      t.team_name,
      t.is_test,
      t.eliminated,
      t.final_rank,
      (coalesce(sum(s.calc_points), 0) + coalesce(adj.total_delta, 0))::int as points,
      (coalesce(adj.adj_count, 0) > 0) as is_adjusted,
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
    left join adj_sum adj on adj.team_id = t.id
    where t.status = 'active'
      and (p_include_test or t.is_test = false)
    group by t.id, t.team_name, t.is_test, t.eliminated, t.final_rank, cfg.flow_mode, cfg.duration_ms, adj.total_delta, adj.adj_count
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
      is_adjusted,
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
        'is_adjusted', is_adjusted,
        'is_tied', is_tied
      )
      order by rank asc
    ),
    '[]'::jsonb
  )
  from ranked;
$$;

-- ============================================================================
-- 4. RATE-LIMITED LOGIN, TAKEOVER CAP (3/2min), FOCUS-LOSS SECONDS
-- ============================================================================

create or replace function public.check_rate_limit(
  p_bucket text,
  p_max int,
  p_window_seconds int
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row public.rate_limit_counters%rowtype;
  v_now timestamptz := now();
begin
  select * into v_row from public.rate_limit_counters where bucket_key = p_bucket for update;
  if not found or v_now - v_row.window_start > (p_window_seconds || ' seconds')::interval then
    insert into public.rate_limit_counters (bucket_key, count, window_start)
    values (p_bucket, 1, v_now)
    on conflict (bucket_key) do update set count = 1, window_start = v_now;
    return true;
  end if;

  if v_row.count >= p_max then
    return false;
  end if;

  update public.rate_limit_counters set count = count + 1 where bucket_key = p_bucket;
  return true;
end;
$$;

create or replace function public.team_login(
  p_code text,
  p_takeover boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_norm text;
  v_team public.teams%rowtype;
  v_new_token uuid;
  v_is_takeover boolean := false;
  v_now timestamptz := now();
  v_win_start timestamptz;
  v_win_count int;
begin
  if not public.check_rate_limit('login_global', 300, 60) then
    return jsonb_build_object('ok', false, 'error', 'TOO_MANY_ATTEMPTS', 'server_now', v_now);
  end if;

  v_norm := public.normalize_team_code(p_code);

  select * into v_team
  from public.teams
  where team_code = v_norm and status = 'active';

  if not found then
    if not public.check_rate_limit('login_fail:' || coalesce(left(v_norm, 3), 'x'), 60, 60) then
      return jsonb_build_object('ok', false, 'error', 'TOO_MANY_ATTEMPTS', 'server_now', v_now);
    end if;
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE', 'server_now', v_now);
  end if;

  v_is_takeover := (
    v_team.session_token is not null
    and v_team.last_seen_at is not null
    and v_team.last_seen_at > v_now - interval '45 seconds'
  );

  if v_is_takeover and not coalesce(p_takeover, false) then
    return jsonb_build_object(
      'ok', false,
      'error', 'ACTIVE_ELSEWHERE',
      'team_name', v_team.team_name,
      'server_now', v_now
    );
  end if;

  if v_is_takeover and coalesce(p_takeover, false) then
    if v_team.takeover_window_start is null or v_now - v_team.takeover_window_start > interval '2 minutes' then
      v_win_start := v_now;
      v_win_count := 1;
    else
      v_win_start := v_team.takeover_window_start;
      v_win_count := coalesce(v_team.takeover_count, 0) + 1;
    end if;

    if v_win_count > 3 then
      return jsonb_build_object('ok', false, 'error', 'TAKEOVER_LIMIT_REACHED', 'server_now', v_now);
    end if;
  else
    v_win_start := v_team.takeover_window_start;
    v_win_count := coalesce(v_team.takeover_count, 0);
  end if;

  v_new_token := gen_random_uuid();
  update public.teams
  set session_token = v_new_token,
      session_started_at = v_now,
      last_seen_at = v_now,
      takeover_window_start = v_win_start,
      takeover_count = v_win_count
  where id = v_team.id;

  insert into public.event_log (actor, action, detail)
  values (
    'team:' || v_team.team_code,
    case when v_is_takeover then 'TEAM_TAKEOVER' else 'TEAM_LOGIN' end,
    jsonb_build_object('team_id', v_team.id, 'team_name', v_team.team_name)
  );

  return jsonb_build_object(
    'ok', true,
    'session_token', v_new_token,
    'team_id', v_team.id,
    'team_name', v_team.team_name,
    'members', v_team.members,
    'server_now', v_now
  );
end;
$$;

create or replace function public.record_tab_leave(
  p_token uuid,
  p_seconds int default 0
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team_id uuid;
  v_sec int := greatest(0, least(600, coalesce(p_seconds, 0)));
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  update public.teams
  set tab_leaves = tab_leaves + case when v_sec = 0 then 1 else 0 end,
      focus_loss_seconds = focus_loss_seconds + v_sec
  where session_token = p_token and status = 'active'
  returning id into v_team_id;

  if v_team_id is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

-- ============================================================================
-- 5. PRACTICE QUESTION, OPTION SHUFFLE IN GET_CURRENT_QUESTION & SUBMIT_ANSWER
-- ============================================================================

create or replace function public.submit_practice_answer(
  p_token uuid,
  p_option text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_opt char(1);
  v_key public.question_keys%rowtype;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;
  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  v_opt := upper(trim(coalesce(p_option, '')));
  if v_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION', 'server_now', now());
  end if;

  select * into v_key from public.question_keys where question_no = 0;
  return jsonb_build_object(
    'ok', true,
    'is_correct', (v_opt = v_key.correct_option),
    'correct_option', v_key.correct_option,
    'explanation', v_key.explanation,
    'server_now', now()
  );
end;
$$;

-- Helper to map canonical option -> display option & display option -> canonical option
create or replace function public.map_option_to_display(
  p_team_id uuid,
  p_qno int,
  p_shuffle boolean,
  p_canonical char(1)
)
returns char(1)
language plpgsql
immutable
security definer
set search_path = public
as $$
declare
  v_ord char(1)[] := public.option_order_for_team(p_team_id, p_qno, p_shuffle);
  v_idx int;
begin
  if p_canonical is null then return null; end if;
  for v_idx in 1..4 loop
    if v_ord[v_idx] = p_canonical then
      return substr('ABCD', v_idx, 1)::char(1);
    end if;
  end loop;
  return p_canonical;
end;
$$;

create or replace function public.map_display_to_canonical(
  p_team_id uuid,
  p_qno int,
  p_shuffle boolean,
  p_display char(1)
)
returns char(1)
language plpgsql
immutable
security definer
set search_path = public
as $$
declare
  v_ord char(1)[] := public.option_order_for_team(p_team_id, p_qno, p_shuffle);
  v_pos int := strpos('ABCD', p_display);
begin
  if v_pos < 1 or v_pos > 4 then return p_display; end if;
  return v_ord[v_pos];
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
  v_ord char(1)[];
  v_opts text[];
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

  -- Practice question in lobby when practice_active = true
  if v_cfg.status = 'lobby' and v_cfg.practice_active then
    select * into v_q from public.questions where question_no = 0;
    if found then
      return jsonb_build_object(
        'ok', true,
        'phase', 'practice',
        'server_now', v_now,
        'question', jsonb_build_object(
          'question_no', 0,
          'display_no', 0,
          'body', v_q.body,
          'option_a', v_q.option_a,
          'option_b', v_q.option_b,
          'option_c', v_q.option_c,
          'option_d', v_q.option_d
        )
      );
    end if;
  end if;

  -- Self-paced mode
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
        'ok', true, 'phase', 'open', 'in_transition', true,
        'next_starts_at', v_tp.question_started_at, 'team_index', v_tp.current_index,
        'question', null, 'server_now', v_now
      );
    end if;

    v_real_qno := v_tp.question_order[v_tp.current_index];
    select * into v_q from public.questions where question_no = v_real_qno;
    v_ord := public.option_order_for_team(v_team.id, v_q.question_no, v_q.shuffle_options);
    v_opts := array[
      case v_ord[1] when 'A' then v_q.option_a when 'B' then v_q.option_b when 'C' then v_q.option_c else v_q.option_d end,
      case v_ord[2] when 'A' then v_q.option_a when 'B' then v_q.option_b when 'C' then v_q.option_c else v_q.option_d end,
      case v_ord[3] when 'A' then v_q.option_a when 'B' then v_q.option_b when 'C' then v_q.option_c else v_q.option_d end,
      case v_ord[4] when 'A' then v_q.option_a when 'B' then v_q.option_b when 'C' then v_q.option_c else v_q.option_d end
    ];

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
        'option_a', v_opts[1],
        'option_b', v_opts[2],
        'option_c', v_opts[3],
        'option_d', v_opts[4]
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

  v_ord := public.option_order_for_team(v_team.id, v_q.question_no, v_q.shuffle_options);
  v_opts := array[
    case v_ord[1] when 'A' then v_q.option_a when 'B' then v_q.option_b when 'C' then v_q.option_c else v_q.option_d end,
    case v_ord[2] when 'A' then v_q.option_a when 'B' then v_q.option_b when 'C' then v_q.option_c else v_q.option_d end,
    case v_ord[3] when 'A' then v_q.option_a when 'B' then v_q.option_b when 'C' then v_q.option_c else v_q.option_d end,
    case v_ord[4] when 'A' then v_q.option_a when 'B' then v_q.option_b when 'C' then v_q.option_c else v_q.option_d end
  ];

  select * into v_ans from public.answers where team_id = v_team.id and question_no = v_cfg.current_question_no;

  if v_phase = 'open' then
    return jsonb_build_object(
      'ok', true,
      'phase', 'open',
      'server_now', v_now,
      'question', jsonb_build_object(
        'question_no', v_q.question_no,
        'body', v_q.body,
        'option_a', v_opts[1],
        'option_b', v_opts[2],
        'option_c', v_opts[3],
        'option_d', v_opts[4]
      ),
      'my_selected_option', public.map_option_to_display(v_team.id, v_q.question_no, v_q.shuffle_options, v_ans.selected_option)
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
      'option_a', v_opts[1],
      'option_b', v_opts[2],
      'option_c', v_opts[3],
      'option_d', v_opts[4]
    ),
    'correct_option', public.map_option_to_display(v_team.id, v_q.question_no, v_q.shuffle_options, v_key.correct_option),
    'explanation', v_key.explanation,
    'my_selected_option', public.map_option_to_display(v_team.id, v_q.question_no, v_q.shuffle_options, v_ans.selected_option),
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
  v_q public.questions%rowtype;
  v_disp_opt char(1);
  v_canon_opt char(1);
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

  if not public.check_rate_limit('submit:' || p_token::text, 5, 1) then
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED', 'server_now', v_now);
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  v_disp_opt := upper(trim(coalesce(p_option, '')));
  if v_disp_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION', 'server_now', v_now);
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.paused then
    return jsonb_build_object('ok', false, 'error', 'PAUSED', 'server_now', v_now);
  end if;

  select * into v_q from public.questions where question_no = p_question_no;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_OPEN', 'server_now', v_now);
  end if;

  v_canon_opt := public.map_display_to_canonical(v_team.id, p_question_no, v_q.shuffle_options, v_disp_opt);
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
      return jsonb_build_object(
        'ok', true, 'status', 'ALREADY_LOCKED',
        'option', public.map_option_to_display(v_team.id, p_question_no, v_q.shuffle_options, v_existing.selected_option),
        'server_now', v_now
      );
    end if;

    if v_now > v_tp.question_ends_at + (v_cfg.grace_ms || ' milliseconds')::interval then
      perform public.team_advance(p_token);
      return jsonb_build_object('ok', false, 'error', 'TIME_EXPIRED', 'server_now', v_now);
    end if;

    select k.correct_option, q.is_void into v_correct_opt, v_is_void
    from public.question_keys k
    join public.questions q on q.question_no = k.question_no
    where k.question_no = p_question_no;

    v_is_correct := (v_canon_opt = v_correct_opt);
    v_response_ms := greatest(0, least(v_dur_ms, floor(extract(epoch from (v_now - v_tp.question_started_at)) * 1000)::int));
    v_points := public.calculate_question_points(v_is_correct, v_is_void, false, v_response_ms, v_dur_ms, v_cfg.scoring_mode, v_cfg.base_points, v_cfg.speed_bonus_max);

    insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
    values (v_team.id, p_question_no, v_canon_opt, v_now, v_response_ms, v_is_correct, v_points, false)
    on conflict (team_id, question_no) do nothing;

    if v_tp.current_index >= 15 then
      update public.team_progress
      set status = 'finished', current_index = 16, finished_at = v_now, updated_at = v_now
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

    return jsonb_build_object('ok', true, 'status', 'LOCKED', 'option', v_disp_opt, 'server_now', v_now);
  end if;

  -- SYNCED MODE
  if v_cfg.status <> 'question_open' or v_cfg.flow_phase <> 'open' or p_question_no is distinct from v_cfg.current_question_no then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_OPEN', 'server_now', v_now);
  end if;

  select * into v_existing from public.answers where team_id = v_team.id and question_no = p_question_no;
  if found then
    select all_active_locked into v_all_locked from public.active_lock_summary(p_question_no);
    return jsonb_build_object(
      'ok', true, 'status', 'ALREADY_LOCKED',
      'option', public.map_option_to_display(v_team.id, p_question_no, v_q.shuffle_options, v_existing.selected_option),
      'all_active_locked', v_all_locked, 'server_now', v_now
    );
  end if;

  if v_now > v_cfg.question_ends_at + (v_cfg.grace_ms || ' milliseconds')::interval then
    return jsonb_build_object('ok', false, 'error', 'TIME_EXPIRED', 'server_now', v_now);
  end if;

  select k.correct_option, q.is_void into v_correct_opt, v_is_void
  from public.question_keys k
  join public.questions q on q.question_no = k.question_no
  where k.question_no = p_question_no;

  v_is_correct := (v_canon_opt = v_correct_opt);
  v_response_ms := greatest(0, least(v_dur_ms, floor(extract(epoch from (v_now - v_cfg.question_started_at)) * 1000)::int));
  v_points := public.calculate_question_points(v_is_correct, v_is_void, false, v_response_ms, v_dur_ms, v_cfg.scoring_mode, v_cfg.base_points, v_cfg.speed_bonus_max);

  insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
  values (v_team.id, p_question_no, v_canon_opt, v_now, v_response_ms, v_is_correct, v_points, false)
  on conflict (team_id, question_no) do nothing;

  select * into v_existing from public.answers where team_id = v_team.id and question_no = p_question_no;
  select all_active_locked into v_all_locked from public.active_lock_summary(p_question_no);

  if v_existing.selected_option <> v_canon_opt then
    return jsonb_build_object(
      'ok', true, 'status', 'ALREADY_LOCKED',
      'option', public.map_option_to_display(v_team.id, p_question_no, v_q.shuffle_options, v_existing.selected_option),
      'all_active_locked', v_all_locked, 'server_now', v_now
    );
  end if;

  return jsonb_build_object('ok', true, 'status', 'LOCKED', 'option', v_disp_opt, 'all_active_locked', v_all_locked, 'server_now', v_now);
end;
$$;

-- ============================================================================
-- 6. INTEGRITY TOOLS, ANNOUNCEMENTS, SNAPSHOTS, CLIENT ERRORS, STAFF, TIEBREAK
-- ============================================================================

create or replace function public.report_client_error(
  p_route text,
  p_message text,
  p_detail text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.check_rate_limit('client_err_global', 20, 60) then
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED');
  end if;
  insert into public.client_errors (route, message, detail)
  values (
    left(coalesce(p_route, '/'), 64),
    left(coalesce(p_message, 'Unknown error'), 300),
    left(p_detail, 500)
  );
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_post_announcement(p_message text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_msg text := trim(coalesce(p_message, ''));
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if length(v_msg) < 1 or length(v_msg) > 140 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_ANNOUNCEMENT');
  end if;
  if not public.check_rate_limit('announce:' || auth.uid()::text, 5, 60) then
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED');
  end if;

  update public.announcements set active = false where active = true;
  insert into public.announcements (message, active, created_by)
  values (v_msg, true, auth.uid()::text);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'POST_ANNOUNCEMENT', jsonb_build_object('message', v_msg));

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_clear_announcement()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  update public.announcements set active = false where active = true;
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'CLEAR_ANNOUNCEMENT', '{}'::jsonb);
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_void_question(
  p_question_no int,
  p_mode text,
  p_reason text default 'Host adjustment'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if p_mode not in ('none', 'exclude', 'award_all') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_MODE');
  end if;

  update public.questions set is_void = (p_mode = 'exclude') where question_no = p_question_no;
  insert into public.question_adjustments (question_no, void_mode, reason, updated_at)
  values (p_question_no, p_mode, trim(coalesce(p_reason, 'Host adjustment')), now())
  on conflict (question_no) do update set
    void_mode = excluded.void_mode,
    reason = excluded.reason,
    updated_at = now();

  perform public.get_cached_leaderboard(true);
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'VOID_QUESTION', jsonb_build_object('question_no', p_question_no, 'mode', p_mode, 'reason', p_reason));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_add_accepted_answer(
  p_question_no int,
  p_option text,
  p_reason text default 'Alternative accepted'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_opt char(1) := upper(trim(coalesce(p_option, '')));
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if v_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION');
  end if;

  insert into public.question_adjustments (question_no, accepted_options, reason, updated_at)
  values (p_question_no, array[v_opt], trim(coalesce(p_reason, 'Alternative accepted')), now())
  on conflict (question_no) do update set
    accepted_options = (
      select array_agg(distinct x)
      from unnest(public.question_adjustments.accepted_options || array[v_opt]) as x
    ),
    reason = excluded.reason,
    updated_at = now();

  perform public.get_cached_leaderboard(true);
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'ADD_ACCEPTED_ANSWER', jsonb_build_object('question_no', p_question_no, 'option', v_opt, 'reason', p_reason));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_adjust_score(
  p_team_id uuid,
  p_delta int,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if trim(coalesce(p_reason, '')) = '' then
    return jsonb_build_object('ok', false, 'error', 'REASON_REQUIRED');
  end if;

  insert into public.score_adjustments (team_id, delta, reason, actor)
  values (p_team_id, p_delta, trim(p_reason), 'admin:' || auth.uid()::text);

  perform public.get_cached_leaderboard(true);
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'ADJUST_SCORE', jsonb_build_object('team_id', p_team_id, 'delta', p_delta, 'reason', trim(p_reason)));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_set_practice(p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  update public.config set practice_active = coalesce(p_active, false), updated_at = now() where id = 1;
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'SET_PRACTICE', jsonb_build_object('active', p_active));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_create_snapshot(p_label text default 'Manual snapshot')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_lb jsonb;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  select * into v_cfg from public.config where id = 1;
  v_lb := public.compute_leaderboard_rows(public.closed_question_count(), false);
  insert into public.event_snapshots (label, flow_phase, question_no, leaderboard_json)
  values (coalesce(nullif(trim(p_label), ''), 'Snapshot'), v_cfg.flow_phase, v_cfg.current_question_no, v_lb);
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_purge_event_data(p_confirm text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if upper(trim(coalesce(p_confirm, ''))) is distinct from 'PURGE' then
    return jsonb_build_object('ok', false, 'error', 'CONFIRM_REQUIRED');
  end if;

  delete from public.answers where id is not null;
  delete from public.team_progress where team_id is not null;
  delete from public.score_adjustments where id is not null;
  delete from public.question_adjustments where question_no is not null;
  delete from public.event_snapshots where id is not null;
  delete from public.announcements where id is not null;
  delete from public.tiebreak_audience where team_id is not null;
  delete from public.client_errors where id is not null;
  delete from public.event_log where id is not null;
  delete from public.teams where id is not null;
  delete from public.rate_limit_counters where bucket_key is not null;

  update public.config
  set status = 'lobby', flow_phase = 'lobby', current_question_no = 0,
      round_started_at = null, round_ends_at = null, question_started_at = null,
      question_ends_at = null, phase_ends_at = null, paused = false, paused_at = null,
      paused_remaining_ms = null, final_revealed = false, results_open = false,
      practice_active = false, tiebreak_active = false, updated_at = now()
  where id = 1;

  perform public.get_cached_leaderboard(true);
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

-- Staff / Volunteer RPCs
create or replace function public.staff_check_status()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  return jsonb_build_object(
    'ok', true,
    'role', public.staff_role(),
    'is_admin', public.is_admin(),
    'is_staff', public.is_staff(),
    'user_id', auth.uid(),
    'server_now', now()
  );
end;
$$;

create or replace function public.staff_check_in_team(
  p_team_id uuid,
  p_checked_in boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_staff() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  update public.teams set checked_in = coalesce(p_checked_in, true) where id = p_team_id;
  insert into public.event_log (actor, action, detail)
  values (public.staff_role() || ':' || auth.uid()::text, 'CHECK_IN_TEAM', jsonb_build_object('team_id', p_team_id, 'checked_in', p_checked_in));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.staff_release_session(p_team_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_staff() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  update public.teams
  set session_token = null,
      last_seen_at = null,
      takeover_count = 0,
      takeover_window_start = null
  where id = p_team_id;
  insert into public.event_log (actor, action, detail)
  values (public.staff_role() || ':' || auth.uid()::text, 'RELEASE_SESSION', jsonb_build_object('team_id', p_team_id));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_upsert_staff(
  p_user_id uuid,
  p_email text,
  p_role text,
  p_active boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if p_role not in ('admin', 'volunteer') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_ROLE');
  end if;
  insert into public.staff_users (user_id, email, role, active)
  values (p_user_id, nullif(trim(coalesce(p_email, '')), ''), p_role, coalesce(p_active, true))
  on conflict (user_id) do update set
    email = coalesce(excluded.email, public.staff_users.email),
    role = excluded.role,
    active = excluded.active;
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'UPSERT_STAFF', jsonb_build_object('target_user_id', p_user_id, 'role', p_role, 'active', p_active));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_list_staff()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_rows jsonb;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'user_id', s.user_id,
        'email', s.email,
        'role', s.role,
        'active', s.active,
        'created_at', s.created_at
      )
      order by s.role asc, s.created_at asc
    ),
    '[]'::jsonb
  )
  into v_rows
  from public.staff_users s;
  return jsonb_build_object('ok', true, 'rows', v_rows, 'server_now', now());
end;
$$;

-- Tiebreak RPCs
create or replace function public.admin_start_tiebreak(
  p_team_ids uuid[],
  p_body text,
  p_option_a text,
  p_option_b text,
  p_option_c text,
  p_option_d text,
  p_correct_option text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tid uuid;
  v_opt char(1) := upper(trim(coalesce(p_correct_option, '')));
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if v_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION');
  end if;

  delete from public.answers where question_no = 16;
  insert into public.questions (question_no, body, option_a, option_b, option_c, option_d, shuffle_options, is_tiebreak)
  values (16, trim(p_body), trim(p_option_a), trim(p_option_b), trim(p_option_c), trim(p_option_d), false, true)
  on conflict (question_no) do update set
    body = excluded.body, option_a = excluded.option_a, option_b = excluded.option_b,
    option_c = excluded.option_c, option_d = excluded.option_d, is_tiebreak = true;

  insert into public.question_keys (question_no, correct_option, explanation)
  values (16, v_opt, 'Tiebreaker')
  on conflict (question_no) do update set correct_option = excluded.correct_option;

  delete from public.tiebreak_audience where team_id is not null;
  foreach v_tid in array p_team_ids loop
    insert into public.tiebreak_audience (team_id) values (v_tid) on conflict do nothing;
  end loop;

  update public.config set tiebreak_active = true, updated_at = now() where id = 1;
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'START_TIEBREAK', jsonb_build_object('team_ids', p_team_ids));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.submit_tiebreak_answer(
  p_token uuid,
  p_option text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_opt char(1) := upper(trim(coalesce(p_option, '')));
  v_correct char(1);
  v_now timestamptz := now();
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;
  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;
  if not exists (select 1 from public.tiebreak_audience where team_id = v_team.id) then
    return jsonb_build_object('ok', false, 'error', 'NOT_IN_TIEBREAK', 'server_now', v_now);
  end if;
  if v_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION', 'server_now', v_now);
  end if;

  select correct_option into v_correct from public.question_keys where question_no = 16;
  insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
  values (v_team.id, 16, v_opt, v_now, 0, (v_opt = v_correct), case when v_opt = v_correct then 1 else 0 end, false)
  on conflict (team_id, question_no) do nothing;

  return jsonb_build_object('ok', true, 'status', 'LOCKED', 'server_now', v_now);
end;
$$;

-- Update admin_reset_event with live-reset protection & clearing new tables (keeping WHERE true)
create or replace function public.admin_reset_event(p_confirm text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_norm text := upper(trim(coalesce(p_confirm, '')));
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  if v_cfg.status <> 'lobby' or v_cfg.final_revealed then
    if not (v_cfg.paused or v_cfg.status = 'finished') then
      return jsonb_build_object('ok', false, 'error', 'PAUSE_OR_FINISH_REQUIRED');
    end if;
    if v_norm not in ('RESET', 'RESET LIVE EVENT') then
      return jsonb_build_object('ok', false, 'error', 'CONFIRM_REQUIRED');
    end if;
  else
    if v_norm is distinct from 'RESET' then
      return jsonb_build_object('ok', false, 'error', 'CONFIRM_REQUIRED');
    end if;
  end if;

  delete from public.answers where true;
  delete from public.team_progress where true;
  delete from public.score_adjustments where true;
  delete from public.question_adjustments where true;
  delete from public.event_snapshots where true;
  delete from public.announcements where true;
  delete from public.tiebreak_audience where true;
  delete from public.client_errors where true;
  delete from public.event_log where true;
  delete from public.login_attempts where true;
  delete from public.rate_limit_counters where true;

  update public.questions set is_void = false where true;

  update public.teams
  set final_rank = null,
      eliminated = null,
      tab_leaves = 0,
      focus_loss_seconds = 0,
      takeover_count = 0,
      takeover_window_start = null
  where true;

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
      practice_active = false,
      tiebreak_active = false,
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

-- ============================================================================
-- 7. GRANTS & RECORD SCHEMA VERSION 9
-- ============================================================================

grant execute on function public.get_schema_status() to anon, authenticated;
grant execute on function public.report_client_error(text, text, text) to anon, authenticated;
grant execute on function public.submit_practice_answer(uuid, text) to anon, authenticated;
grant execute on function public.submit_tiebreak_answer(uuid, text) to anon, authenticated;
grant execute on function public.record_tab_leave(uuid, int) to anon, authenticated;

grant execute on function public.staff_check_status() to authenticated;
grant execute on function public.staff_check_in_team(uuid, boolean) to authenticated;
grant execute on function public.staff_release_session(uuid) to authenticated;
grant execute on function public.admin_upsert_staff(uuid, text, text, boolean) to authenticated;
grant execute on function public.admin_list_staff() to authenticated;
grant execute on function public.admin_post_announcement(text) to authenticated;
grant execute on function public.admin_clear_announcement() to authenticated;
grant execute on function public.admin_void_question(int, text, text) to authenticated;
grant execute on function public.admin_add_accepted_answer(int, text, text) to authenticated;
grant execute on function public.admin_adjust_score(uuid, int, text) to authenticated;
grant execute on function public.admin_set_practice(boolean) to authenticated;
grant execute on function public.admin_create_snapshot(text) to authenticated;
grant execute on function public.admin_purge_event_data(text) to authenticated;
grant execute on function public.admin_start_tiebreak(uuid[], text, text, text, text, text, text) to authenticated;

revoke all on function public.check_rate_limit(text, int, int) from public;
revoke all on function public.option_order_for_team(uuid, int, boolean) from public;
revoke all on function public.map_option_to_display(uuid, int, boolean, char) from public;
revoke all on function public.map_display_to_canonical(uuid, int, boolean, char) from public;

insert into public.schema_version (id, version, updated_at, note)
values (1, 9, now(), 'Final Master Schema v9')
on conflict (id) do update set
  version = excluded.version,
  updated_at = excluded.updated_at,
  note = excluded.note;

notify pgrst, 'reload schema';
