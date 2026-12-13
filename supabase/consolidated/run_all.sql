-- CONSOLIDATED IDEMPOTENT DEPLOY SCRIPT FOR THE INSTINCT // ROUND 1 (Schema v15)
-- Safe to run on empty, partial, or existing database states.

-- >>> 0001_schema_and_functions.sql
-- THE INSTINCT // ROUND 1 - Database Schema, RLS, and RPC Functions
-- Re-runnable migration for Supabase Postgres

create extension if not exists pgcrypto;

-- ============================================================================
-- 1. TABLES
-- ============================================================================

create table if not exists public.config (
  id int primary key default 1 check (id = 1),
  status text not null default 'lobby' check (status in ('lobby', 'question_open', 'finished')),
  current_question_no int not null default 0,
  question_started_at timestamptz null,
  question_ends_at timestamptz null,
  question_duration_s int not null default 60 check (question_duration_s between 10 and 600),
  grace_ms int not null default 1500 check (grace_ms between 0 and 10000),
  eliminate_count int not null default 10 check (eliminate_count >= 0),
  auto_lock_on_timeout boolean not null default false,
  show_leaderboard_to_teams boolean not null default true,
  final_revealed boolean not null default false,
  updated_at timestamptz not null default now()
);

insert into public.config (id) values (1) on conflict (id) do nothing;

create table if not exists public.teams (
  id uuid primary key default gen_random_uuid(),
  team_code text unique not null,
  team_name text not null,
  members text null,
  session_token uuid null,
  session_started_at timestamptz null,
  last_seen_at timestamptz null,
  status text not null default 'active' check (status in ('active', 'removed')),
  final_rank int null,
  eliminated boolean null,
  tab_leaves int not null default 0,
  is_test boolean not null default false
);

create table if not exists public.questions (
  id uuid primary key default gen_random_uuid(),
  question_no int unique not null check (question_no between 1 and 15),
  body text not null,
  option_a text not null,
  option_b text not null,
  option_c text not null,
  option_d text not null
);

create table if not exists public.question_keys (
  question_no int primary key references public.questions(question_no) on delete cascade,
  correct_option char(1) not null check (correct_option in ('A', 'B', 'C', 'D')),
  explanation text not null
);

create table if not exists public.answers (
  id uuid primary key default gen_random_uuid(),
  team_id uuid not null references public.teams(id) on delete cascade,
  question_no int not null references public.questions(question_no) on delete cascade,
  selected_option char(1) not null check (selected_option in ('A', 'B', 'C', 'D')),
  submitted_at timestamptz not null default now(),
  response_ms int not null,
  is_correct boolean not null,
  points int not null,
  unique (team_id, question_no)
);

create table if not exists public.admin_users (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create table if not exists public.event_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  actor text not null,
  action text not null,
  detail jsonb not null default '{}'::jsonb
);

create table if not exists public.login_attempts (
  id bigint generated always as identity primary key,
  attempted_at timestamptz not null default now(),
  code_tried text null
);

create table if not exists public.leaderboard_cache (
  id int primary key default 1 check (id = 1),
  computed_at timestamptz not null default to_timestamp(0),
  closed_up_to int not null default 0,
  rows_json jsonb not null default '[]'::jsonb
);

insert into public.leaderboard_cache (id) values (1) on conflict (id) do nothing;

-- ============================================================================
-- 2. INDEXES
-- ============================================================================

create index if not exists idx_answers_question_no on public.answers(question_no);
create index if not exists idx_teams_session_token on public.teams(session_token);
create index if not exists idx_teams_last_seen_at on public.teams(last_seen_at);
create index if not exists idx_login_attempts_attempted_at on public.login_attempts(attempted_at);

-- ============================================================================
-- 3. RLS, REVOKES & REALTIME
-- ============================================================================

alter table public.config enable row level security;
alter table public.teams enable row level security;
alter table public.questions enable row level security;
alter table public.question_keys enable row level security;
alter table public.answers enable row level security;
alter table public.admin_users enable row level security;
alter table public.event_log enable row level security;
alter table public.login_attempts enable row level security;
alter table public.leaderboard_cache enable row level security;

revoke all on all tables in schema public from anon, authenticated;

grant select on public.config to anon, authenticated;

drop policy if exists config_public_read on public.config;
create policy config_public_read
  on public.config
  for select
  to anon, authenticated
  using (true);

do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'config'
  ) then
    alter publication supabase_realtime add table public.config;
  end if;
exception
  when undefined_object then
    -- supabase_realtime publication may not exist in plain local Postgres
    null;
end $$;

-- ============================================================================
-- 4. CORE HELPER FUNCTIONS
-- ============================================================================

create or replace function public.game_phase()
returns text
language sql
stable
security definer
set search_path = public
as $$
  select case
    when c.status = 'lobby' then 'lobby'
    when c.status = 'finished' then 'finished'
    when c.status = 'question_open' and now() <= c.question_ends_at then 'open'
    when c.status = 'question_open' and now() > c.question_ends_at then 'closed'
    else 'lobby'
  end
  from public.config c
  where c.id = 1;
$$;

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.admin_users au
    where au.user_id = auth.uid()
  );
$$;

create or replace function public.normalize_team_code(p_code text)
returns text
language sql
immutable
security definer
set search_path = public
as $$
  select translate(
    regexp_replace(upper(trim(coalesce(p_code, ''))), '[\s\-]+', '', 'g'),
    'OIL',
    '011'
  );
$$;

create or replace function public.generate_team_code()
returns text
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_code text;
  v_i int;
  v_idx int;
begin
  loop
    v_code := '';
    for v_i in 1..6 loop
      v_idx := 1 + floor(random() * length(v_alphabet))::int;
      if v_idx > length(v_alphabet) then
        v_idx := length(v_alphabet);
      end if;
      v_code := v_code || substr(v_alphabet, v_idx, 1);
    end loop;
    exit when not exists (select 1 from public.teams where team_code = v_code);
  end loop;
  return v_code;
end;
$$;

create or replace function public.closed_question_count()
returns int
language sql
stable
security definer
set search_path = public
as $$
  select case
    when public.game_phase() = 'lobby' then 0
    when public.game_phase() = 'open' then greatest(0, c.current_question_no - 1)
    else c.current_question_no
  end
  from public.config c
  where c.id = 1;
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
  with team_scores as (
    select
      t.id as team_id,
      t.team_name,
      t.is_test,
      t.eliminated,
      t.final_rank,
      coalesce(sum(a.points) filter (where a.question_no <= p_closed_up_to), 0)::int as points,
      (
        coalesce(sum(a.response_ms) filter (where a.question_no <= p_closed_up_to), 0)
        + greatest(0, p_closed_up_to - count(a.id) filter (where a.question_no <= p_closed_up_to)) * 60000
      )::bigint as total_ms
    from public.teams t
    left join public.answers a on a.team_id = t.id
    where t.status = 'active'
      and (p_include_test or t.is_test = false)
    group by t.id, t.team_name, t.is_test, t.eliminated, t.final_rank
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
      eliminated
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
        'eliminated', eliminated
      )
      order by rank asc
    ),
    '[]'::jsonb
  )
  from ranked;
$$;

create or replace function public.get_cached_leaderboard(p_force boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_closed int;
  v_cache public.leaderboard_cache%rowtype;
  v_rows jsonb;
begin
  v_closed := public.closed_question_count();
  select * into v_cache from public.leaderboard_cache where id = 1;

  if not p_force
     and v_cache.closed_up_to = v_closed
     and v_cache.computed_at >= now() - interval '1 second' then
    return v_cache.rows_json;
  end if;

  v_rows := public.compute_leaderboard_rows(v_closed, false);

  update public.leaderboard_cache
  set computed_at = now(),
      closed_up_to = v_closed,
      rows_json = v_rows
  where id = 1;

  return v_rows;
end;
$$;

-- ============================================================================
-- 5. TEAM-FACING RPCs (granted to anon)
-- ============================================================================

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
  v_recent_failures int;
  v_team public.teams%rowtype;
  v_new_token uuid;
  v_is_takeover boolean := false;
begin
  v_norm := public.normalize_team_code(p_code);

  -- Rate limit unknown code attempts: >20 failures in last 60s
  select count(*) into v_recent_failures
  from public.login_attempts
  where attempted_at > now() - interval '60 seconds';

  select * into v_team
  from public.teams
  where team_code = v_norm
    and status = 'active';

  if not found then
    if v_recent_failures >= 20 then
      return jsonb_build_object(
        'ok', false,
        'error', 'TOO_MANY_ATTEMPTS',
        'server_now', now()
      );
    end if;

    insert into public.login_attempts (code_tried) values (left(coalesce(v_norm, ''), 12));
    -- Cleanup old attempts opportunistically
    delete from public.login_attempts where attempted_at < now() - interval '5 minutes';

    return jsonb_build_object(
      'ok', false,
      'error', 'INVALID_CODE',
      'server_now', now()
    );
  end if;

  if v_team.session_token is not null
     and v_team.last_seen_at is not null
     and v_team.last_seen_at > now() - interval '45 seconds'
     and not coalesce(p_takeover, false) then
    return jsonb_build_object(
      'ok', false,
      'error', 'ACTIVE_ELSEWHERE',
      'team_name', v_team.team_name,
      'server_now', now()
    );
  end if;

  v_is_takeover := (
    v_team.session_token is not null
    and v_team.last_seen_at is not null
    and v_team.last_seen_at > now() - interval '45 seconds'
    and coalesce(p_takeover, false)
  );

  v_new_token := gen_random_uuid();

  update public.teams
  set session_token = v_new_token,
      session_started_at = now(),
      last_seen_at = now()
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
    'server_now', now()
  );
end;
$$;

create or replace function public.team_heartbeat(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_phase text;
  v_teams_joined int;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_team
  from public.teams
  where session_token = p_token
    and status = 'active';

  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  update public.teams
  set last_seen_at = now()
  where id = v_team.id;

  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active'
    and is_test = false
    and last_seen_at > now() - interval '45 seconds';

  return jsonb_build_object(
    'ok', true,
    'phase', v_phase,
    'current_question_no', v_cfg.current_question_no,
    'question_ends_at', v_cfg.question_ends_at,
    'final_revealed', v_cfg.final_revealed,
    'show_leaderboard_to_teams', v_cfg.show_leaderboard_to_teams,
    'auto_lock_on_timeout', v_cfg.auto_lock_on_timeout,
    'teams_joined', v_teams_joined,
    'server_now', now()
  );
end;
$$;

create or replace function public.record_tab_leave(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team_id uuid;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  update public.teams
  set tab_leaves = tab_leaves + 1
  where session_token = p_token
    and status = 'active'
  returning id into v_team_id;

  if v_team_id is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.get_state(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_phase text;
  v_closed int;
  v_my_points int := 0;
  v_my_rank int := null;
  v_locked_option char(1) := null;
  v_teams_joined int := 0;
  v_lb jsonb;
  v_entry jsonb;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_team
  from public.teams
  where session_token = p_token
    and status = 'active';

  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();
  v_closed := public.closed_question_count();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active'
    and is_test = false
    and last_seen_at > now() - interval '45 seconds';

  if v_cfg.current_question_no > 0 then
    select a.selected_option into v_locked_option
    from public.answers a
    where a.team_id = v_team.id
      and a.question_no = v_cfg.current_question_no;
  end if;

  -- Compute team points from closed questions only
  select coalesce(sum(a.points), 0)::int into v_my_points
  from public.answers a
  where a.team_id = v_team.id
    and a.question_no <= v_closed;

  if not v_team.is_test then
    v_lb := public.get_cached_leaderboard(false);
    for v_entry in select value from jsonb_array_elements(v_lb) loop
      if (v_entry->>'team_id')::uuid = v_team.id then
        v_my_rank := (v_entry->>'rank')::int;
        exit;
      end if;
    end loop;
  end if;

  return jsonb_build_object(
    'ok', true,
    'phase', v_phase,
    'current_question_no', v_cfg.current_question_no,
    'question_ends_at', v_cfg.question_ends_at,
    'question_duration_s', v_cfg.question_duration_s,
    'grace_ms', v_cfg.grace_ms,
    'server_now', now(),
    'team_id', v_team.id,
    'team_name', v_team.team_name,
    'my_points', v_my_points,
    'my_rank', v_my_rank,
    'has_locked', (v_locked_option is not null),
    'locked_option', v_locked_option,
    'teams_joined', v_teams_joined,
    'show_leaderboard_to_teams', v_cfg.show_leaderboard_to_teams,
    'auto_lock_on_timeout', v_cfg.auto_lock_on_timeout,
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
  v_phase text;
  v_q public.questions%rowtype;
  v_key public.question_keys%rowtype;
  v_ans public.answers%rowtype;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_team
  from public.teams
  where session_token = p_token
    and status = 'active';

  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();

  if v_phase not in ('open', 'closed') or v_cfg.current_question_no < 1 then
    return jsonb_build_object(
      'ok', true,
      'phase', v_phase,
      'question', null,
      'server_now', now()
    );
  end if;

  select * into v_q
  from public.questions
  where question_no = v_cfg.current_question_no;

  if not found then
    return jsonb_build_object(
      'ok', false,
      'error', 'QUESTION_NOT_FOUND',
      'server_now', now()
    );
  end if;

  select * into v_ans
  from public.answers
  where team_id = v_team.id
    and question_no = v_cfg.current_question_no;

  if v_phase = 'open' then
    return jsonb_build_object(
      'ok', true,
      'phase', 'open',
      'server_now', now(),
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

  -- Phase is CLOSED: safe to return key, explanation, and team's points
  select * into v_key
  from public.question_keys
  where question_no = v_cfg.current_question_no;

  return jsonb_build_object(
    'ok', true,
    'phase', 'closed',
    'server_now', now(),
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
    'my_points', coalesce(v_ans.points, 0)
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
  v_opt char(1);
  v_now timestamptz := now();
  v_existing public.answers%rowtype;
  v_correct_opt char(1);
  v_is_correct boolean;
  v_points int;
  v_response_ms int;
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

  v_opt := upper(trim(coalesce(p_option, '')));
  if v_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION', 'server_now', v_now);
  end if;

  select * into v_cfg from public.config where id = 1;

  if v_cfg.status <> 'question_open' or p_question_no is distinct from v_cfg.current_question_no then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_OPEN', 'server_now', v_now);
  end if;

  -- Check if already locked first (idempotent even right around deadline)
  select * into v_existing
  from public.answers
  where team_id = v_team.id
    and question_no = p_question_no;

  if found then
    return jsonb_build_object(
      'ok', true,
      'status', 'ALREADY_LOCKED',
      'option', v_existing.selected_option,
      'server_now', v_now
    );
  end if;

  if v_now > v_cfg.question_ends_at + (v_cfg.grace_ms || ' milliseconds')::interval then
    return jsonb_build_object('ok', false, 'error', 'TIME_EXPIRED', 'server_now', v_now);
  end if;

  select correct_option into v_correct_opt
  from public.question_keys
  where question_no = p_question_no;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'KEY_MISSING', 'server_now', v_now);
  end if;

  v_is_correct := (v_opt = v_correct_opt);
  v_points := case when v_is_correct then 10 else 0 end;
  v_response_ms := greatest(
    0,
    least(
      v_cfg.question_duration_s * 1000,
      floor(extract(epoch from (v_now - v_cfg.question_started_at)) * 1000)::int
    )
  );

  insert into public.answers (
    team_id,
    question_no,
    selected_option,
    submitted_at,
    response_ms,
    is_correct,
    points
  ) values (
    v_team.id,
    p_question_no,
    v_opt,
    v_now,
    v_response_ms,
    v_is_correct,
    v_points
  )
  on conflict (team_id, question_no) do nothing;

  -- Re-check in case of concurrent duplicate tap
  select * into v_existing
  from public.answers
  where team_id = v_team.id
    and question_no = p_question_no;

  if v_existing.selected_option <> v_opt then
    return jsonb_build_object(
      'ok', true,
      'status', 'ALREADY_LOCKED',
      'option', v_existing.selected_option,
      'server_now', v_now
    );
  end if;

  return jsonb_build_object(
    'ok', true,
    'status', 'LOCKED',
    'option', v_opt,
    'server_now', v_now
  );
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

  select * into v_team
  from public.teams
  where session_token = p_token
    and status = 'active';

  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_cfg from public.config where id = 1;

  if not v_cfg.show_leaderboard_to_teams then
    return jsonb_build_object(
      'ok', true,
      'hidden', true,
      'top', '[]'::jsonb,
      'mine', null,
      'server_now', now()
    );
  end if;

  v_all := public.get_cached_leaderboard(false);

  select coalesce(jsonb_agg(elem), '[]'::jsonb)
  into v_top10
  from (
    select value as elem
    from jsonb_array_elements(v_all)
    limit 10
  ) sub;

  for v_entry in select value from jsonb_array_elements(v_all) loop
    if (v_entry->>'team_id')::uuid = v_team.id then
      v_mine := v_entry;
      exit;
    end if;
  end loop;

  return jsonb_build_object(
    'ok', true,
    'hidden', false,
    'top', v_top10,
    'mine', v_mine,
    'server_now', now()
  );
end;
$$;

create or replace function public.get_final_result(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
  v_points int;
  v_total_ms bigint;
  v_answered int;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_team
  from public.teams
  where session_token = p_token
    and status = 'active';

  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_cfg from public.config where id = 1;

  if not v_cfg.final_revealed then
    return jsonb_build_object('ok', false, 'error', 'NOT_REVEALED', 'server_now', now());
  end if;

  select
    coalesce(sum(points), 0)::int,
    coalesce(sum(response_ms), 0)::bigint,
    count(*)::int
  into v_points, v_total_ms, v_answered
  from public.answers
  where team_id = v_team.id;

  v_total_ms := v_total_ms + greatest(0, 15 - v_answered) * 60000;

  return jsonb_build_object(
    'ok', true,
    'team_name', v_team.team_name,
    'final_rank', v_team.final_rank,
    'eliminated', coalesce(v_team.eliminated, false),
    'points', v_points,
    'total_ms', v_total_ms,
    'server_now', now()
  );
end;
$$;

-- ============================================================================
-- 6. PUBLIC PROJECTOR RPC (granted to anon)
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
  v_correct_option char(1) := null;
  v_leaderboard jsonb := '[]'::jsonb;
begin
  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active'
    and is_test = false
    and last_seen_at > now() - interval '45 seconds';

  if v_cfg.current_question_no > 0 then
    select count(*)::int into v_teams_locked
    from public.answers a
    join public.teams t on t.id = a.team_id
    where a.question_no = v_cfg.current_question_no
      and t.status = 'active'
      and t.is_test = false;
  end if;

  if v_phase = 'closed' and v_cfg.current_question_no > 0 then
    select correct_option into v_correct_option
    from public.question_keys
    where question_no = v_cfg.current_question_no;
  end if;

  if v_phase in ('closed', 'finished') then
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'rank', (elem->>'rank')::int,
          'team_name', elem->>'team_name',
          'points', (elem->>'points')::int,
          'total_ms', (elem->>'total_ms')::bigint,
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
    'phase', v_phase,
    'current_question_no', v_cfg.current_question_no,
    'question_ends_at', v_cfg.question_ends_at,
    'question_duration_s', v_cfg.question_duration_s,
    'final_revealed', v_cfg.final_revealed,
    'eliminate_count', v_cfg.eliminate_count,
    'teams_joined', v_teams_joined,
    'teams_locked', v_teams_locked,
    'correct_option', v_correct_option,
    'leaderboard', v_leaderboard,
    'server_now', now()
  );
end;
$$;

-- ============================================================================
-- 7. ADMIN RPCs (granted to authenticated, enforced via is_admin())
-- ============================================================================

create or replace function public.admin_check_status()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  return jsonb_build_object(
    'ok', true,
    'is_admin', public.is_admin(),
    'user_id', auth.uid(),
    'server_now', now()
  );
end;
$$;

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

  if v_cfg.current_question_no > 0 then
    select jsonb_build_object(
      'question_no', q.question_no,
      'body', q.body,
      'option_a', q.option_a,
      'option_b', q.option_b,
      'option_c', q.option_c,
      'option_d', q.option_d,
      'correct_option', k.correct_option,
      'explanation', k.explanation
    )
    into v_question
    from public.questions q
    left join public.question_keys k on k.question_no = q.question_no
    where q.question_no = v_cfg.current_question_no;

    select coalesce(jsonb_agg(t.team_name order by t.team_name), '[]'::jsonb)
    into v_not_locked
    from public.teams t
    where t.status = 'active'
      and t.is_test = false
      and not exists (
        select 1 from public.answers a
        where a.team_id = t.id
          and a.question_no = v_cfg.current_question_no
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
        'points', coalesce((
          select (el->>'points')::int
          from jsonb_array_elements(v_lb) el
          where (el->>'team_id')::uuid = t.id
          limit 1
        ), 0),
        'rank', (
          select (el->>'rank')::int
          from jsonb_array_elements(v_lb) el
          where (el->>'team_id')::uuid = t.id
          limit 1
        )
      )
      order by t.is_test asc, t.status asc, t.team_name asc
    ),
    '[]'::jsonb
  )
  into v_teams
  from public.teams t;

  -- Health checks
  select count(*)::int into v_q_count from public.questions;
  select count(*)::int into v_k_count from public.question_keys;
  select count(*)::int into v_active_team_count from public.teams where status = 'active' and is_test = false;
  select count(*)::int into v_admin_count from public.admin_users;

  -- Boundary tie check among active non-test teams (only relevant once quiz is finished)
  v_lb := public.compute_leaderboard_rows(public.closed_question_count(), false);
  v_active_non_test := jsonb_array_length(v_lb);
  if v_phase = 'finished' and v_cfg.eliminate_count > 0 and v_active_non_test >= v_cfg.eliminate_count + 1 then
    v_adv_last := v_lb->(v_active_non_test - v_cfg.eliminate_count - 1);
    v_elim_first := v_lb->(v_active_non_test - v_cfg.eliminate_count);
    if (v_adv_last->>'points')::int = (v_elim_first->>'points')::int
       and (v_adv_last->>'total_ms')::bigint = (v_elim_first->>'total_ms')::bigint then
      v_boundary_tie := jsonb_build_object(
        'advancing_team', v_adv_last,
        'eliminated_team', v_elim_first
      );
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

create or replace function public.admin_open_question(
  p_question_no int,
  p_expected_current int
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_phase text;
  v_now timestamptz := now();
  v_ends timestamptz;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  v_phase := public.game_phase();

  if v_cfg.current_question_no <> p_expected_current then
    return jsonb_build_object('ok', false, 'error', 'STATE_MISMATCH');
  end if;

  if p_question_no <> v_cfg.current_question_no + 1 or p_question_no < 1 or p_question_no > 15 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_QUESTION_NO');
  end if;

  if v_phase not in ('lobby', 'closed') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_PHASE');
  end if;

  if v_phase = 'lobby' and p_question_no <> 1 then
    return jsonb_build_object('ok', false, 'error', 'MUST_START_AT_1');
  end if;

  if not exists (select 1 from public.questions where question_no = p_question_no) then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_MISSING');
  end if;

  v_ends := v_now + (v_cfg.question_duration_s || ' seconds')::interval;

  update public.config
  set status = 'question_open',
      current_question_no = p_question_no,
      question_started_at = v_now,
      question_ends_at = v_ends,
      updated_at = v_now
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'OPEN_QUESTION',
    jsonb_build_object('question_no', p_question_no, 'duration_s', v_cfg.question_duration_s)
  );

  return jsonb_build_object('ok', true, 'question_no', p_question_no, 'question_ends_at', v_ends, 'server_now', v_now);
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
  v_new_ends timestamptz;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  if p_seconds is null or p_seconds < 1 or p_seconds > 300 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_SECONDS');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  if public.game_phase() <> 'open' then
    return jsonb_build_object('ok', false, 'error', 'NOT_OPEN');
  end if;

  v_new_ends := v_cfg.question_ends_at + (p_seconds || ' seconds')::interval;

  update public.config
  set question_ends_at = v_new_ends,
      updated_at = now()
  where id = 1;

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'EXTEND_TIMER',
    jsonb_build_object('question_no', v_cfg.current_question_no, 'seconds', p_seconds)
  );

  return jsonb_build_object('ok', true, 'question_ends_at', v_new_ends, 'server_now', now());
end;
$$;

create or replace function public.admin_end_question()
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

  select * into v_cfg from public.config where id = 1 for update;
  if public.game_phase() <> 'open' then
    return jsonb_build_object('ok', false, 'error', 'NOT_OPEN');
  end if;

  update public.config
  set question_ends_at = v_now,
      updated_at = v_now
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'END_QUESTION',
    jsonb_build_object('question_no', v_cfg.current_question_no)
  );

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

create or replace function public.admin_finish()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_phase text;
  v_rows jsonb;
  v_total int;
  v_elim_count int;
  v_cutoff int;
  v_el jsonb;
  v_rank int;
  v_warn text := null;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  v_phase := public.game_phase();

  if v_phase = 'finished' then
    return jsonb_build_object('ok', true, 'already_finished', true, 'server_now', now());
  end if;

  if not (v_cfg.current_question_no = 15 and v_phase = 'closed') then
    return jsonb_build_object('ok', false, 'error', 'Q15_NOT_CLOSED');
  end if;

  v_rows := public.compute_leaderboard_rows(15, false);
  v_total := jsonb_array_length(v_rows);

  if v_total < v_cfg.eliminate_count + 1 then
    v_elim_count := 0;
    v_warn := 'FEWER_TEAMS_THAN_ELIMINATE_COUNT';
  else
    v_elim_count := v_cfg.eliminate_count;
  end if;

  v_cutoff := v_total - v_elim_count;

  -- Clear any stale test team ranks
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
      updated_at = now()
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'FINISH_QUIZ',
    jsonb_build_object('total_teams', v_total, 'eliminated_count', v_elim_count, 'warning', v_warn)
  );

  return jsonb_build_object('ok', true, 'total_teams', v_total, 'eliminated_count', v_elim_count, 'warning', v_warn, 'server_now', now());
end;
$$;

create or replace function public.admin_reveal_final()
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
  if v_cfg.status <> 'finished' then
    return jsonb_build_object('ok', false, 'error', 'NOT_FINISHED');
  end if;

  if v_cfg.final_revealed then
    return jsonb_build_object('ok', true, 'already_revealed', true, 'server_now', now());
  end if;

  update public.config
  set final_revealed = true,
      updated_at = now()
  where id = 1;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'REVEAL_FINAL', '{}'::jsonb);

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_set_option(
  p_show_leaderboard boolean default null,
  p_auto_lock boolean default null,
  p_duration_s int default null,
  p_eliminate_count int default null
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

  if p_duration_s is not null and (p_duration_s < 10 or p_duration_s > 600) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_DURATION');
  end if;

  if p_eliminate_count is not null and p_eliminate_count < 0 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_ELIMINATE_COUNT');
  end if;

  update public.config
  set show_leaderboard_to_teams = coalesce(p_show_leaderboard, show_leaderboard_to_teams),
      auto_lock_on_timeout = coalesce(p_auto_lock, auto_lock_on_timeout),
      question_duration_s = coalesce(p_duration_s, question_duration_s),
      eliminate_count = coalesce(p_eliminate_count, eliminate_count),
      updated_at = now()
  where id = 1;

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'SET_OPTION',
    jsonb_build_object(
      'show_leaderboard_to_teams', p_show_leaderboard,
      'auto_lock_on_timeout', p_auto_lock,
      'question_duration_s', p_duration_s,
      'eliminate_count', p_eliminate_count
    )
  );

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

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

  if p_confirm is distinct from 'RESET' then
    return jsonb_build_object('ok', false, 'error', 'CONFIRM_REQUIRED');
  end if;

  delete from public.answers;
  update public.teams
  set final_rank = null,
      eliminated = null,
      tab_leaves = 0;

  update public.config
  set status = 'lobby',
      current_question_no = 0,
      question_started_at = null,
      question_ends_at = null,
      final_revealed = false,
      updated_at = now()
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'RESET_EVENT', '{}'::jsonb);

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_create_team(
  p_team_name text,
  p_members text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name text := trim(coalesce(p_team_name, ''));
  v_code text;
  v_id uuid;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  if length(v_name) < 1 or length(v_name) > 80 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_TEAM_NAME');
  end if;

  v_code := public.generate_team_code();

  insert into public.teams (team_code, team_name, members)
  values (v_code, v_name, nullif(trim(coalesce(p_members, '')), ''))
  returning id into v_id;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'CREATE_TEAM', jsonb_build_object('team_id', v_id, 'team_name', v_name, 'team_code', v_code));

  return jsonb_build_object('ok', true, 'team_id', v_id, 'team_code', v_code, 'team_name', v_name);
end;
$$;

create or replace function public.admin_import_teams(p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row jsonb;
  v_name text;
  v_members text;
  v_code text;
  v_created int := 0;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  if jsonb_typeof(p_rows) <> 'array' then
    return jsonb_build_object('ok', false, 'error', 'INVALID_PAYLOAD');
  end if;

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_name := trim(coalesce(v_row->>'team_name', ''));
    v_members := nullif(trim(coalesce(v_row->>'members', '')), '');
    if length(v_name) >= 1 and length(v_name) <= 80 then
      v_code := public.generate_team_code();
      insert into public.teams (team_code, team_name, members)
      values (v_code, v_name, v_members);
      v_created := v_created + 1;
    end if;
  end loop;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'IMPORT_TEAMS', jsonb_build_object('count', v_created));

  return jsonb_build_object('ok', true, 'created', v_created);
end;
$$;

create or replace function public.admin_remove_team(p_team_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  update public.teams
  set status = 'removed',
      session_token = null
  where id = p_team_id;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'REMOVE_TEAM', jsonb_build_object('team_id', p_team_id));

  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_restore_team(p_team_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  update public.teams
  set status = 'active'
  where id = p_team_id;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'RESTORE_TEAM', jsonb_build_object('team_id', p_team_id));

  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_reset_device_lock(p_team_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  update public.teams
  set session_token = null,
      last_seen_at = null
  where id = p_team_id;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'RESET_DEVICE_LOCK', jsonb_build_object('team_id', p_team_id));

  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_regenerate_code(p_team_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_new_code text;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  v_new_code := public.generate_team_code();

  update public.teams
  set team_code = v_new_code,
      session_token = null
  where id = p_team_id;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'REGENERATE_CODE', jsonb_build_object('team_id', p_team_id, 'team_code', v_new_code));

  return jsonb_build_object('ok', true, 'team_code', v_new_code);
end;
$$;

create or replace function public.admin_import_questions(p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_row jsonb;
  v_qno int;
  v_opt char(1);
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.status <> 'lobby' or v_cfg.current_question_no > 0 then
    return jsonb_build_object('ok', false, 'error', 'QUIZ_ALREADY_STARTED');
  end if;

  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) <> 15 then
    return jsonb_build_object('ok', false, 'error', 'MUST_BE_15_ROWS');
  end if;

  -- Validate every row before replacing
  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_qno := (v_row->>'question_no')::int;
    v_opt := upper(trim(coalesce(v_row->>'correct_option', '')));
    if v_qno < 1 or v_qno > 15 or v_opt not in ('A', 'B', 'C', 'D') then
      return jsonb_build_object('ok', false, 'error', 'INVALID_ROW');
    end if;
    if trim(coalesce(v_row->>'body', '')) = ''
       or trim(coalesce(v_row->>'option_a', '')) = ''
       or trim(coalesce(v_row->>'option_b', '')) = ''
       or trim(coalesce(v_row->>'option_c', '')) = ''
       or trim(coalesce(v_row->>'option_d', '')) = ''
       or trim(coalesce(v_row->>'explanation', '')) = '' then
      return jsonb_build_object('ok', false, 'error', 'BLANK_FIELDS');
    end if;
  end loop;

  delete from public.question_keys;
  delete from public.questions;

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_qno := (v_row->>'question_no')::int;
    v_opt := upper(trim(v_row->>'correct_option'));

    insert into public.questions (question_no, body, option_a, option_b, option_c, option_d)
    values (
      v_qno,
      trim(v_row->>'body'),
      trim(v_row->>'option_a'),
      trim(v_row->>'option_b'),
      trim(v_row->>'option_c'),
      trim(v_row->>'option_d')
    );

    insert into public.question_keys (question_no, correct_option, explanation)
    values (v_qno, v_opt, trim(v_row->>'explanation'));
  end loop;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'IMPORT_QUESTIONS', jsonb_build_object('count', 15));

  return jsonb_build_object('ok', true, 'imported', 15);
end;
$$;

create or replace function public.admin_boundary_override(
  p_winner_team_id uuid,
  p_loser_team_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_winner public.teams%rowtype;
  v_loser public.teams%rowtype;
  v_w_rank int;
  v_l_rank int;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.status <> 'finished' then
    return jsonb_build_object('ok', false, 'error', 'NOT_FINISHED');
  end if;

  select * into v_winner from public.teams where id = p_winner_team_id and status = 'active' and is_test = false;
  select * into v_loser from public.teams where id = p_loser_team_id and status = 'active' and is_test = false;

  if v_winner.id is null or v_loser.id is null then
    return jsonb_build_object('ok', false, 'error', 'TEAM_NOT_FOUND');
  end if;

  v_w_rank := v_winner.final_rank;
  v_l_rank := v_loser.final_rank;

  if v_w_rank is not null and v_l_rank is not null and v_w_rank > v_l_rank then
    update public.teams set final_rank = v_l_rank, eliminated = false where id = v_winner.id;
    update public.teams set final_rank = v_w_rank, eliminated = true where id = v_loser.id;
  else
    update public.teams set eliminated = false where id = v_winner.id;
    update public.teams set eliminated = true where id = v_loser.id;
  end if;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'BOUNDARY_OVERRIDE',
    jsonb_build_object('winner_team_id', p_winner_team_id, 'loser_team_id', p_loser_team_id)
  );

  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_export_leaderboard(p_include_test boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  return jsonb_build_object(
    'ok', true,
    'rows', public.compute_leaderboard_rows(public.closed_question_count(), coalesce(p_include_test, false))
  );
end;
$$;

create or replace function public.admin_export_answers(p_include_test boolean default false)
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
        'team_name', t.team_name,
        'team_code', t.team_code,
        'question_no', a.question_no,
        'selected_option', a.selected_option,
        'is_correct', a.is_correct,
        'points', a.points,
        'response_ms', a.response_ms,
        'submitted_at', a.submitted_at
      )
      order by a.question_no asc, t.team_name asc
    ),
    '[]'::jsonb
  )
  into v_rows
  from public.answers a
  join public.teams t on t.id = a.team_id
  where (coalesce(p_include_test, false) or t.is_test = false);

  return jsonb_build_object('ok', true, 'rows', v_rows);
end;
$$;

create or replace function public.admin_export_event_log()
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
        'id', e.id,
        'at', e.at,
        'actor', e.actor,
        'action', e.action,
        'detail', e.detail
      )
      order by e.id asc
    ),
    '[]'::jsonb
  )
  into v_rows
  from public.event_log e;

  return jsonb_build_object('ok', true, 'rows', v_rows);
end;
$$;

-- ============================================================================
-- 8. REHEARSAL RPCs (admin only)
-- ============================================================================

create or replace function public.admin_create_test_teams(p_count int)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_i int;
  v_existing int;
  v_name text;
  v_code text;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  if p_count is null or p_count < 1 or p_count > 100 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_COUNT');
  end if;

  select count(*)::int into v_existing from public.teams where is_test = true;

  for v_i in 1..p_count loop
    v_name := 'TEST ' || lpad((v_existing + v_i)::text, 2, '0');
    v_code := public.generate_team_code();
    insert into public.teams (team_code, team_name, is_test, last_seen_at, session_token)
    values (v_code, v_name, true, now(), gen_random_uuid());
  end loop;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'CREATE_TEST_TEAMS', jsonb_build_object('count', p_count));

  return jsonb_build_object('ok', true, 'created', p_count);
end;
$$;

create or replace function public.admin_simulate_answers(p_question_no int)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_team record;
  v_opts text[] := array['A', 'B', 'C', 'D'];
  v_opt char(1);
  v_correct char(1);
  v_ms int;
  v_count int := 0;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1;
  select correct_option into v_correct from public.question_keys where question_no = p_question_no;
  if v_correct is null then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_FOUND');
  end if;

  for v_team in select id from public.teams where is_test = true and status = 'active' loop
    v_opt := v_opts[1 + floor(random() * 4)::int];
    v_ms := 1000 + floor(random() * greatest(1000, (v_cfg.question_duration_s - 2) * 1000))::int;
    insert into public.answers (team_id, question_no, selected_option, response_ms, is_correct, points)
    values (
      v_team.id,
      p_question_no,
      v_opt,
      v_ms,
      (v_opt = v_correct),
      case when v_opt = v_correct then 10 else 0 end
    )
    on conflict (team_id, question_no) do nothing;
    v_count := v_count + 1;
  end loop;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'SIMULATE_ANSWERS', jsonb_build_object('question_no', p_question_no, 'teams', v_count));

  return jsonb_build_object('ok', true, 'simulated', v_count);
end;
$$;

create or replace function public.admin_delete_test_data()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted int;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  delete from public.teams where is_test = true;
  get diagnostics v_deleted = row_count;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'DELETE_TEST_DATA', jsonb_build_object('deleted_teams', v_deleted));

  return jsonb_build_object('ok', true, 'deleted_teams', v_deleted);
end;
$$;

-- ============================================================================
-- 9. FUNCTION EXECUTE GRANTS
-- ============================================================================

revoke all on function public.game_phase() from public;
revoke all on function public.is_admin() from public;
revoke all on function public.normalize_team_code(text) from public;
revoke all on function public.generate_team_code() from public;
revoke all on function public.closed_question_count() from public;
revoke all on function public.compute_leaderboard_rows(int, boolean) from public;
revoke all on function public.get_cached_leaderboard(boolean) from public;

grant execute on function public.team_login(text, boolean) to anon, authenticated;
grant execute on function public.team_heartbeat(uuid) to anon, authenticated;
grant execute on function public.record_tab_leave(uuid) to anon, authenticated;
grant execute on function public.get_state(uuid) to anon, authenticated;
grant execute on function public.get_current_question(uuid) to anon, authenticated;
grant execute on function public.submit_answer(uuid, int, text) to anon, authenticated;
grant execute on function public.get_leaderboard(uuid) to anon, authenticated;
grant execute on function public.get_final_result(uuid) to anon, authenticated;
grant execute on function public.get_public_state() to anon, authenticated;

grant execute on function public.admin_check_status() to authenticated;
grant execute on function public.admin_get_dashboard() to authenticated;
grant execute on function public.admin_open_question(int, int) to authenticated;
grant execute on function public.admin_extend(int) to authenticated;
grant execute on function public.admin_end_question() to authenticated;
grant execute on function public.admin_finish() to authenticated;
grant execute on function public.admin_reveal_final() to authenticated;
grant execute on function public.admin_set_option(boolean, boolean, int, int) to authenticated;
grant execute on function public.admin_reset_event(text) to authenticated;
grant execute on function public.admin_create_team(text, text) to authenticated;
grant execute on function public.admin_import_teams(jsonb) to authenticated;
grant execute on function public.admin_remove_team(uuid) to authenticated;
grant execute on function public.admin_restore_team(uuid) to authenticated;
grant execute on function public.admin_reset_device_lock(uuid) to authenticated;
grant execute on function public.admin_regenerate_code(uuid) to authenticated;
grant execute on function public.admin_import_questions(jsonb) to authenticated;
grant execute on function public.admin_boundary_override(uuid, uuid) to authenticated;
grant execute on function public.admin_export_leaderboard(boolean) to authenticated;
grant execute on function public.admin_export_answers(boolean) to authenticated;
grant execute on function public.admin_export_event_log() to authenticated;
grant execute on function public.admin_create_test_teams(int) to authenticated;
grant execute on function public.admin_simulate_answers(int) to authenticated;
grant execute on function public.admin_delete_test_data() to authenticated;


-- >>> 0002_seed_questions.sql
-- THE INSTINCT // ROUND 1 - Seed 15 Crisis Questions and Answer Keys
-- Re-runnable migration (upserts questions and question_keys)

insert into public.questions (question_no, body, option_a, option_b, option_c, option_d)
values
  (1,
   'A landslide has blocked your bus on a hill road at night. A passenger has a suspected broken leg, and a blind bend lies just behind you. What do you do first?',
   'Carry the injured passenger out to open ground.',
   'Dig out the door so everyone can leave.',
   'Place a warning marker behind the bend, then keep the injured still.',
   'Send two people uphill to find help.'),
  (2,
   'An earthquake starts while you sit mid-row in a lecture hall, 10 metres from the exit. What do you do?',
   'Drop under a sturdy bench, cover your head and neck, and hold on.',
   'Sprint for the exit before the shaking grows.',
   'Move to the doorway and brace there.',
   'Rush to the staircase to leave the building.'),
  (3,
   'A nearby tank is leaking chlorine gas and you are in a four-storey building. What is your best move?',
   'Go to the basement to shelter.',
   'Open all windows to let fresh air in.',
   'Run along the road in the direction the wind is blowing.',
   'Move to an upper floor, close windows and seal gaps with tape or wet cloth.'),
  (4,
   'Your jeep dies in the desert at 11 a.m. You have two litres of water each and told a friend your route. What now?',
   'Walk towards the nearest road while you still have energy.',
   'Stay with the jeep, make shade, and move only when it is cool.',
   'Ration water to a few sips a day to make it last longer.',
   'Remove clothing to lose heat faster.'),
  (5,
   'A wildfire is climbing the hill towards you and the wind is blowing uphill. The trail behind you is cut off. What is the safest move?',
   'Run uphill to the ridge ahead of the flames.',
   'Shelter in a narrow gully.',
   'Move sideways across the slope to ground that has already burned or is bare.',
   'Climb a tall tree above the smoke.'),
  (6,
   'A cyclone''s winds suddenly drop and the sky clears after hours of storm. You are in a sturdy shelter. What do you do?',
   'Stay inside; the eye may be passing and winds will return from the opposite direction.',
   'Go out to check the roof.',
   'Drive to the nearest hospital while it is calm.',
   'Remove the window shutters to let in air.'),
  (7,
   'A friend is stuck gripping a live exposed wire. The main switch is five steps away. What first?',
   'Pull them off by the arm.',
   'Switch off the power at the main switch, then check their breathing.',
   'Pour water on the wire to cool it.',
   'Push the wire away with a metal rod.'),
  (8,
   'A trekker in a blizzard is soaked, shivering hard and getting drowsy. What do you do first?',
   'Rub their arms and legs briskly and give a sip of alcohol.',
   'Place them in very hot water.',
   'Give a hot drink and keep walking to warm up.',
   'Get them out of wind and wet, replace wet clothes, wrap them in layers and insulate them from the ground.'),
  (9,
   'A friend is struggling in a lake 20 metres from shore. There is no lifeguard and you swim well. What first?',
   'Swim out and grab them from behind.',
   'Shout encouragement and wait for them to tire.',
   'Throw something that floats, shout for help, and stay on shore.',
   'Wade out until you can grab their hand.'),
  (10,
   'A deep glass cut on a forearm soaks through your cloth within seconds. What do you do?',
   'Keep pressing, add more cloth on top, and raise the arm.',
   'Lift the cloth to check the wound.',
   'Wash the wound under a tap first.',
   'Tie a tight band just below the wound.'),
  (11,
   'At the beach, the sea suddenly pulls far back and the sand lies bare with stranded fish. No siren has sounded. What do you do?',
   'Walk out to see the stranded fish.',
   'Run inland to high ground right now.',
   'Go up to the cafe''s first floor to watch.',
   'Wait for the official warning before moving.'),
  (12,
   'Your only water is a muddy stream. You have a cloth, a metal pot and a lighter. What do you do?',
   'Drink it, since mud is harmless.',
   'Let it settle for an hour and drink the clear top.',
   'Add a pinch of salt to kill germs.',
   'Strain it through the cloth, then boil it at a rolling boil for at least one minute.'),
  (13,
   'Smoke fills the fifth-floor corridor. Your room door handle is hot, and the stairwell may be burning. What do you do?',
   'Keep the door closed, seal the gaps with wet cloth, and signal from the window.',
   'Open the door and run through the smoke to the stairs.',
   'Jump from the window onto the ground below.',
   'Take the lift, which is the fastest way down.'),
  (14,
   'You are lost in a forest an hour before dusk, with no phone signal. What is your best move?',
   'Keep walking until you find a road.',
   'Stay put, make yourself visible, and build shelter before dark.',
   'Climb the nearest hill to look for lights.',
   'Split up so one of you finds the way.'),
  (15,
   'You smell LPG in the kitchen at night. What do you do first?',
   'Switch on the exhaust fan to clear it.',
   'Turn on the light to find the leak.',
   'Close the regulator, open doors and windows, avoid all switches, and leave.',
   'Strike a match to trace the leak.')
on conflict (question_no) do update set
  body = excluded.body,
  option_a = excluded.option_a,
  option_b = excluded.option_b,
  option_c = excluded.option_c,
  option_d = excluded.option_d;

insert into public.question_keys (question_no, correct_option, explanation)
values
  (1, 'C', 'The biggest immediate risk is another vehicle hitting the bus from the blind bend, and the injured person should not be moved. Open ground is wet and unstable, standing on the road is dangerous, and the slope may slide again.'),
  (2, 'A', 'Most injuries happen from falling objects and from moving during shaking. Crowded exits and stairs are dangerous, and a doorway is no stronger than the rest of a modern building.'),
  (3, 'D', 'Chlorine is heavier than air and sinks into low spaces. Upper floors with sealed windows keep the gas out. Basements collect it, open windows let it in, and running downwind keeps you in the plume.'),
  (4, 'B', 'A vehicle is easier to spot than a walker, and walking in the heat wastes water through sweat. Rationing water does not reduce loss, and clothing protects against sun and sweat loss.'),
  (5, 'C', 'Fire travels uphill faster than a person can run, gullies funnel flames and heat, and trees burn. Already-burned or bare ground has no fuel left.'),
  (6, 'A', 'A calm can be the eye of the cyclone. The second half of the storm can be as strong as the first, and from the other side.'),
  (7, 'B', 'Touching them passes the current to you. Water and metal both conduct electricity. Cut the power first, then check and help.'),
  (8, 'D', 'Stop further heat loss first. Rubbing and alcohol make heat loss worse, very hot water can shock the body, and walking in wet clothes keeps cooling them.'),
  (9, 'C', 'Panicking swimmers can pull rescuers under. Throwing a float from safety is the first choice; going in yourself is the last resort.'),
  (10, 'A', 'Continuous firm pressure helps clot the blood, and lifting the cloth tears the clot. Washing delays pressure, and a band below the wound does not stop blood coming from above.'),
  (11, 'B', 'A sudden sea retreat is a natural tsunami warning. Waves can arrive within minutes, so move immediately, inland and uphill, without waiting for a siren.'),
  (12, 'D', 'Straining removes dirt and boiling kills germs. Settling alone leaves germs, and salt does not disinfect water.'),
  (13, 'A', 'A hot door means fire is right outside. Sealing gaps keeps smoke out while you signal rescuers. Running through smoke, jumping from the fifth floor or using a lift can all be fatal.'),
  (14, 'B', 'Moving at dusk risks injury and separation, and searchers begin at your last known location. Shelter, warmth and visibility come first.'),
  (15, 'C', 'Any spark, including switches and fans, can ignite the gas. Shut off the supply, ventilate and leave without creating a spark.')
on conflict (question_no) do update set
  correct_option = excluded.correct_option,
  explanation = excluded.explanation;


-- >>> 0003_public_option_counts.sql
-- THE INSTINCT // ROUND 1 - Migration 0003
-- Adds option_counts (A/B/C/D) to get_public_state() ONLY when phase = 'closed'
-- so the projector screen can render the reveal bar chart without leaking open-question data.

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
  v_correct_option char(1) := null;
  v_option_counts jsonb := null;
  v_leaderboard jsonb := '[]'::jsonb;
begin
  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active'
    and is_test = false
    and last_seen_at > now() - interval '45 seconds';

  if v_cfg.current_question_no > 0 then
    select count(*)::int into v_teams_locked
    from public.answers a
    join public.teams t on t.id = a.team_id
    where a.question_no = v_cfg.current_question_no
      and t.status = 'active'
      and t.is_test = false;
  end if;

  if v_phase = 'closed' and v_cfg.current_question_no > 0 then
    select correct_option into v_correct_option
    from public.question_keys
    where question_no = v_cfg.current_question_no;

    select jsonb_build_object(
      'A', count(*) filter (where a.selected_option = 'A')::int,
      'B', count(*) filter (where a.selected_option = 'B')::int,
      'C', count(*) filter (where a.selected_option = 'C')::int,
      'D', count(*) filter (where a.selected_option = 'D')::int
    )
    into v_option_counts
    from public.answers a
    join public.teams t on t.id = a.team_id
    where a.question_no = v_cfg.current_question_no
      and t.status = 'active'
      and t.is_test = false;
  end if;

  if v_phase in ('closed', 'finished') then
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'rank', (elem->>'rank')::int,
          'team_name', elem->>'team_name',
          'points', (elem->>'points')::int,
          'total_ms', (elem->>'total_ms')::bigint,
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
    'phase', v_phase,
    'current_question_no', v_cfg.current_question_no,
    'question_ends_at', v_cfg.question_ends_at,
    'question_duration_s', v_cfg.question_duration_s,
    'final_revealed', v_cfg.final_revealed,
    'eliminate_count', v_cfg.eliminate_count,
    'teams_joined', v_teams_joined,
    'teams_locked', v_teams_locked,
    'correct_option', v_correct_option,
    'option_counts', v_option_counts,
    'leaderboard', v_leaderboard,
    'server_now', now()
  );
end;
$$;


-- >>> 0004_auto_advance.sql
-- THE INSTINCT // ROUND 1 - Migration 0004: Automatic Question Flow
-- Adds auto-advance state machine, 20s active-team early close, pause/resume,
-- advance_event() idempotent driver, and admin flow controls.

-- 1. Extend config table
alter table public.config
  add column if not exists auto_advance boolean not null default true,
  add column if not exists reveal_seconds int not null default 8 check (reveal_seconds between 3 and 30),
  add column if not exists gap_seconds int not null default 4 check (gap_seconds between 2 and 15),
  add column if not exists min_open_seconds int not null default 10 check (min_open_seconds between 5 and 30),
  add column if not exists early_close_when_all_locked boolean not null default true,
  add column if not exists paused boolean not null default false,
  add column if not exists flow_phase text not null default 'lobby' check (flow_phase in ('lobby', 'open', 'reveal', 'gap', 'finished')),
  add column if not exists phase_ends_at timestamptz null,
  add column if not exists paused_remaining_ms int null;

-- Sync flow_phase with existing status if re-run
update public.config
set flow_phase = case
  when status = 'lobby' then 'lobby'
  when status = 'finished' then 'finished'
  when status = 'question_open' and now() <= question_ends_at then 'open'
  else 'reveal'
end
where id = 1 and flow_phase = 'lobby' and status <> 'lobby';

-- 2. Update game_phase() to respect flow_phase and paused
create or replace function public.game_phase()
returns text
language sql
stable
security definer
set search_path = public
as $$
  select case
    when c.flow_phase = 'lobby' or c.status = 'lobby' then 'lobby'
    when c.flow_phase = 'finished' or c.status = 'finished' then 'finished'
    when c.flow_phase = 'open' and (c.paused or now() <= c.question_ends_at) then 'open'
    else 'closed'
  end
  from public.config c
  where c.id = 1;
$$;

-- 3. Helper: active teams count (heartbeat within 20 seconds) and all-active-locked check
create or replace function public.active_lock_summary(p_question_no int)
returns table (
  active_count int,
  locked_count int,
  all_active_locked boolean
)
language sql
stable
security definer
set search_path = public
as $$
  with active_teams as (
    select id
    from public.teams
    where status = 'active'
      and is_test = false
      and last_seen_at > now() - interval '20 seconds'
  ),
  locked_active as (
    select a.team_id
    from public.answers a
    join active_teams at on at.id = a.team_id
    where a.question_no = p_question_no
  ),
  locked_all as (
    select count(*)::int as cnt
    from public.answers a
    join public.teams t on t.id = a.team_id
    where a.question_no = p_question_no
      and t.status = 'active'
      and t.is_test = false
  )
  select
    (select count(*)::int from active_teams) as active_count,
    (select cnt from locked_all) as locked_count,
    (
      (select count(*) from active_teams) >= 1
      and (select count(*) from locked_active) = (select count(*) from active_teams)
    ) as all_active_locked;
$$;

-- 4. Update get_public_state() with flow_phase, phase_ends_at, paused, and active lock counts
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
begin
  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active'
    and is_test = false
    and last_seen_at > now() - interval '45 seconds';

  if v_cfg.current_question_no > 0 then
    select active_count, locked_count, all_active_locked
    into v_active_count, v_teams_locked, v_all_active_locked
    from public.active_lock_summary(v_cfg.current_question_no);
  else
    select count(*)::int into v_active_count
    from public.teams
    where status = 'active'
      and is_test = false
      and last_seen_at > now() - interval '20 seconds';
  end if;

  if v_phase = 'closed' and v_cfg.current_question_no > 0 then
    select correct_option into v_correct_option
    from public.question_keys
    where question_no = v_cfg.current_question_no;

    select jsonb_build_object(
      'A', count(*) filter (where a.selected_option = 'A')::int,
      'B', count(*) filter (where a.selected_option = 'B')::int,
      'C', count(*) filter (where a.selected_option = 'C')::int,
      'D', count(*) filter (where a.selected_option = 'D')::int
    )
    into v_option_counts
    from public.answers a
    join public.teams t on t.id = a.team_id
    where a.question_no = v_cfg.current_question_no
      and t.status = 'active'
      and t.is_test = false;
  end if;

  if v_phase in ('closed', 'finished') then
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'rank', (elem->>'rank')::int,
          'team_name', elem->>'team_name',
          'points', (elem->>'points')::int,
          'total_ms', (elem->>'total_ms')::bigint,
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
    'phase', v_phase,
    'flow_phase', v_cfg.flow_phase,
    'current_question_no', v_cfg.current_question_no,
    'question_ends_at', v_cfg.question_ends_at,
    'phase_ends_at', v_cfg.phase_ends_at,
    'question_duration_s', v_cfg.question_duration_s,
    'reveal_seconds', v_cfg.reveal_seconds,
    'gap_seconds', v_cfg.gap_seconds,
    'min_open_seconds', v_cfg.min_open_seconds,
    'auto_advance', v_cfg.auto_advance,
    'early_close_when_all_locked', v_cfg.early_close_when_all_locked,
    'paused', v_cfg.paused,
    'paused_remaining_ms', v_cfg.paused_remaining_ms,
    'final_revealed', v_cfg.final_revealed,
    'eliminate_count', v_cfg.eliminate_count,
    'teams_joined', v_teams_joined,
    'active_teams_count', v_active_count,
    'teams_locked', v_teams_locked,
    'all_active_locked', v_all_active_locked,
    'correct_option', v_correct_option,
    'option_counts', v_option_counts,
    'leaderboard', v_leaderboard,
    'server_now', now()
  );
end;
$$;

-- 5. Update get_state() to include flow_phase, phase_ends_at, paused, teams_locked, active_teams_count
create or replace function public.get_state(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team public.teams%rowtype;
  v_cfg public.config%rowtype;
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
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_team
  from public.teams
  where session_token = p_token
    and status = 'active';

  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;

  select * into v_cfg from public.config where id = 1;
  v_phase := public.game_phase();
  v_closed := public.closed_question_count();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active'
    and is_test = false
    and last_seen_at > now() - interval '45 seconds';

  if v_cfg.current_question_no > 0 then
    select active_count, locked_count, all_active_locked
    into v_active_count, v_teams_locked, v_all_active_locked
    from public.active_lock_summary(v_cfg.current_question_no);

    select a.selected_option into v_locked_option
    from public.answers a
    where a.team_id = v_team.id
      and a.question_no = v_cfg.current_question_no;
  end if;

  select coalesce(sum(a.points), 0)::int into v_my_points
  from public.answers a
  where a.team_id = v_team.id
    and a.question_no <= v_closed;

  if not v_team.is_test then
    v_lb := public.get_cached_leaderboard(false);
    for v_entry in select value from jsonb_array_elements(v_lb) loop
      if (v_entry->>'team_id')::uuid = v_team.id then
        v_my_rank := (v_entry->>'rank')::int;
        exit;
      end if;
    end loop;
  end if;

  return jsonb_build_object(
    'ok', true,
    'phase', v_phase,
    'flow_phase', v_cfg.flow_phase,
    'current_question_no', v_cfg.current_question_no,
    'question_ends_at', v_cfg.question_ends_at,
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
    'my_points', v_my_points,
    'my_rank', v_my_rank,
    'has_locked', (v_locked_option is not null),
    'locked_option', v_locked_option,
    'teams_joined', v_teams_joined,
    'active_teams_count', v_active_count,
    'teams_locked', v_teams_locked,
    'all_active_locked', v_all_active_locked,
    'show_leaderboard_to_teams', v_cfg.show_leaderboard_to_teams,
    'auto_lock_on_timeout', v_cfg.auto_lock_on_timeout,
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

-- 6. Update submit_answer() to return all_active_locked (counts/flag only, never answers)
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
  v_opt char(1);
  v_now timestamptz := now();
  v_existing public.answers%rowtype;
  v_correct_opt char(1);
  v_is_correct boolean;
  v_points int;
  v_response_ms int;
  v_all_locked boolean := false;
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

  v_opt := upper(trim(coalesce(p_option, '')));
  if v_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION', 'server_now', v_now);
  end if;

  select * into v_cfg from public.config where id = 1;

  if v_cfg.status <> 'question_open'
     or v_cfg.flow_phase <> 'open'
     or v_cfg.paused
     or p_question_no is distinct from v_cfg.current_question_no then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_OPEN', 'server_now', v_now);
  end if;

  select * into v_existing
  from public.answers
  where team_id = v_team.id
    and question_no = p_question_no;

  if found then
    select all_active_locked into v_all_locked from public.active_lock_summary(p_question_no);
    return jsonb_build_object(
      'ok', true,
      'status', 'ALREADY_LOCKED',
      'option', v_existing.selected_option,
      'all_active_locked', v_all_locked,
      'server_now', v_now
    );
  end if;

  if v_now > v_cfg.question_ends_at + (v_cfg.grace_ms || ' milliseconds')::interval then
    return jsonb_build_object('ok', false, 'error', 'TIME_EXPIRED', 'server_now', v_now);
  end if;

  select correct_option into v_correct_opt
  from public.question_keys
  where question_no = p_question_no;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'KEY_MISSING', 'server_now', v_now);
  end if;

  v_is_correct := (v_opt = v_correct_opt);
  v_points := case when v_is_correct then 10 else 0 end;
  v_response_ms := greatest(
    0,
    least(
      v_cfg.question_duration_s * 1000,
      floor(extract(epoch from (v_now - v_cfg.question_started_at)) * 1000)::int
    )
  );

  insert into public.answers (
    team_id,
    question_no,
    selected_option,
    submitted_at,
    response_ms,
    is_correct,
    points
  ) values (
    v_team.id,
    p_question_no,
    v_opt,
    v_now,
    v_response_ms,
    v_is_correct,
    v_points
  )
  on conflict (team_id, question_no) do nothing;

  select * into v_existing
  from public.answers
  where team_id = v_team.id
    and question_no = p_question_no;

  select all_active_locked into v_all_locked from public.active_lock_summary(p_question_no);

  if v_existing.selected_option <> v_opt then
    return jsonb_build_object(
      'ok', true,
      'status', 'ALREADY_LOCKED',
      'option', v_existing.selected_option,
      'all_active_locked', v_all_locked,
      'server_now', v_now
    );
  end if;

  return jsonb_build_object(
    'ok', true,
    'status', 'LOCKED',
    'option', v_opt,
    'all_active_locked', v_all_locked,
    'server_now', v_now
  );
end;
$$;

-- 7. advance_event() - idempotent, row-locked state machine driver
create or replace function public.advance_event()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_now timestamptz := now();
  v_all_locked boolean := false;
  v_early_due boolean := false;
  v_timer_due boolean := false;
  v_next_q int;
  v_ends timestamptz;
  v_rows jsonb;
  v_total int;
  v_elim_count int;
  v_cutoff int;
  v_el jsonb;
  v_rank int;
  v_actor text := coalesce('user:' || auth.uid()::text, 'client:auto');
begin
  select * into v_cfg from public.config where id = 1 for update;

  if v_cfg.paused or not v_cfg.auto_advance or v_cfg.flow_phase in ('lobby', 'finished') then
    return public.get_public_state();
  end if;

  if v_cfg.flow_phase = 'open' then
    v_timer_due := (v_now > v_cfg.question_ends_at);
    if not v_timer_due and v_cfg.early_close_when_all_locked then
      if v_now >= v_cfg.question_started_at + (v_cfg.min_open_seconds || ' seconds')::interval then
        select all_active_locked into v_all_locked
        from public.active_lock_summary(v_cfg.current_question_no);
        v_early_due := coalesce(v_all_locked, false);
      end if;
    end if;

    if v_timer_due or v_early_due then
      update public.config
      set flow_phase = 'reveal',
          question_ends_at = least(question_ends_at, v_now),
          phase_ends_at = v_now + (v_cfg.reveal_seconds || ' seconds')::interval,
          updated_at = v_now
      where id = 1;

      perform public.get_cached_leaderboard(true);

      insert into public.event_log (actor, action, detail)
      values (
        v_actor,
        'AUTO_ADVANCE',
        jsonb_build_object(
          'from', 'open',
          'to', 'reveal',
          'question_no', v_cfg.current_question_no,
          'reason', case when v_early_due then 'all_active_locked' else 'timer_expired' end
        )
      );
    end if;

  elsif v_cfg.flow_phase = 'reveal' then
    if v_cfg.phase_ends_at is not null and v_now >= v_cfg.phase_ends_at then
      update public.config
      set flow_phase = 'gap',
          phase_ends_at = v_now + (v_cfg.gap_seconds || ' seconds')::interval,
          updated_at = v_now
      where id = 1;

      insert into public.event_log (actor, action, detail)
      values (
        v_actor,
        'AUTO_ADVANCE',
        jsonb_build_object('from', 'reveal', 'to', 'gap', 'question_no', v_cfg.current_question_no)
      );
    end if;

  elsif v_cfg.flow_phase = 'gap' then
    if v_cfg.phase_ends_at is not null and v_now >= v_cfg.phase_ends_at then
      if v_cfg.current_question_no >= 15 then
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
            updated_at = v_now
        where id = 1;

        perform public.get_cached_leaderboard(true);

        insert into public.event_log (actor, action, detail)
        values (
          v_actor,
          'AUTO_ADVANCE',
          jsonb_build_object('from', 'gap', 'to', 'finished', 'question_no', 15)
        );
      else
        v_next_q := v_cfg.current_question_no + 1;
        v_ends := v_now + (v_cfg.question_duration_s || ' seconds')::interval;

        update public.config
        set status = 'question_open',
            flow_phase = 'open',
            current_question_no = v_next_q,
            question_started_at = v_now,
            question_ends_at = v_ends,
            phase_ends_at = null,
            updated_at = v_now
        where id = 1;

        perform public.get_cached_leaderboard(true);

        insert into public.event_log (actor, action, detail)
        values (
          v_actor,
          'AUTO_ADVANCE',
          jsonb_build_object('from', 'gap', 'to', 'open', 'question_no', v_next_q)
        );
      end if;
    end if;
  end if;

  return public.get_public_state();
end;
$$;

-- 8. New Admin Flow RPCs + Manual Override Sync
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
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  if v_cfg.flow_phase <> 'lobby' or v_cfg.current_question_no <> 0 then
    return jsonb_build_object('ok', false, 'error', 'ALREADY_STARTED');
  end if;

  v_ends := v_now + (v_cfg.question_duration_s || ' seconds')::interval;

  update public.config
  set status = 'question_open',
      flow_phase = 'open',
      current_question_no = 1,
      question_started_at = v_now,
      question_ends_at = v_ends,
      phase_ends_at = null,
      paused = false,
      paused_remaining_ms = null,
      updated_at = v_now
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'START_ROUND', jsonb_build_object('auto_advance', v_cfg.auto_advance));

  return jsonb_build_object('ok', true, 'question_no', 1, 'question_ends_at', v_ends, 'server_now', v_now);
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
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;

  if p_paused = v_cfg.paused then
    return jsonb_build_object('ok', true, 'paused', v_cfg.paused, 'server_now', v_now);
  end if;

  if p_paused then
    if v_cfg.flow_phase = 'open' and v_cfg.question_ends_at is not null then
      v_rem_ms := greatest(1000, floor(extract(epoch from (v_cfg.question_ends_at - v_now)) * 1000)::int);
    elsif v_cfg.flow_phase in ('reveal', 'gap') and v_cfg.phase_ends_at is not null then
      v_rem_ms := greatest(1000, floor(extract(epoch from (v_cfg.phase_ends_at - v_now)) * 1000)::int);
    end if;

    update public.config
    set paused = true,
        paused_remaining_ms = v_rem_ms,
        updated_at = v_now
    where id = 1;

    insert into public.event_log (actor, action, detail)
    values ('admin:' || auth.uid()::text, 'PAUSE_EVENT', jsonb_build_object('flow_phase', v_cfg.flow_phase, 'remaining_ms', v_rem_ms));
  else
    v_rem_ms := coalesce(v_cfg.paused_remaining_ms, 5000);
    if v_cfg.flow_phase = 'open' then
      update public.config
      set paused = false,
          question_ends_at = v_now + (v_rem_ms || ' milliseconds')::interval,
          paused_remaining_ms = null,
          updated_at = v_now
      where id = 1;
    elsif v_cfg.flow_phase in ('reveal', 'gap') then
      update public.config
      set paused = false,
          phase_ends_at = v_now + (v_rem_ms || ' milliseconds')::interval,
          paused_remaining_ms = null,
          updated_at = v_now
      where id = 1;
    else
      update public.config
      set paused = false,
          paused_remaining_ms = null,
          updated_at = v_now
      where id = 1;
    end if;

    insert into public.event_log (actor, action, detail)
    values ('admin:' || auth.uid()::text, 'RESUME_EVENT', jsonb_build_object('flow_phase', v_cfg.flow_phase, 'restored_ms', v_rem_ms));
  end if;

  return jsonb_build_object('ok', true, 'paused', p_paused, 'server_now', v_now);
end;
$$;

create or replace function public.admin_update_flow_settings(
  p_auto_advance boolean default null,
  p_reveal_seconds int default null,
  p_gap_seconds int default null,
  p_min_open_seconds int default null,
  p_early_close boolean default null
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

  if p_reveal_seconds is not null and (p_reveal_seconds < 3 or p_reveal_seconds > 30) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_REVEAL_SECONDS');
  end if;
  if p_gap_seconds is not null and (p_gap_seconds < 2 or p_gap_seconds > 15) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_GAP_SECONDS');
  end if;
  if p_min_open_seconds is not null and (p_min_open_seconds < 5 or p_min_open_seconds > 30) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_MIN_OPEN_SECONDS');
  end if;

  update public.config
  set auto_advance = coalesce(p_auto_advance, auto_advance),
      reveal_seconds = coalesce(p_reveal_seconds, reveal_seconds),
      gap_seconds = coalesce(p_gap_seconds, gap_seconds),
      min_open_seconds = coalesce(p_min_open_seconds, min_open_seconds),
      early_close_when_all_locked = coalesce(p_early_close, early_close_when_all_locked),
      updated_at = now()
  where id = 1;

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'UPDATE_FLOW_SETTINGS',
    jsonb_build_object(
      'auto_advance', p_auto_advance,
      'reveal_seconds', p_reveal_seconds,
      'gap_seconds', p_gap_seconds,
      'min_open_seconds', p_min_open_seconds,
      'early_close_when_all_locked', p_early_close
    )
  );

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_skip_to_next()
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

  select * into v_cfg from public.config where id = 1 for update;

  if v_cfg.flow_phase = 'open' then
    update public.config
    set flow_phase = 'reveal',
        question_ends_at = v_now,
        phase_ends_at = v_now + (v_cfg.reveal_seconds || ' seconds')::interval,
        paused = false,
        paused_remaining_ms = null,
        updated_at = v_now
    where id = 1;
    perform public.get_cached_leaderboard(true);
  elsif v_cfg.flow_phase in ('reveal', 'gap') then
    update public.config
    set flow_phase = 'gap',
        phase_ends_at = v_now,
        paused = false,
        paused_remaining_ms = null,
        updated_at = v_now
    where id = 1;
    perform public.advance_event();
  end if;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'SKIP_TO_NEXT', jsonb_build_object('from_phase', v_cfg.flow_phase, 'question_no', v_cfg.current_question_no));

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

-- Keep manual overrides synced with flow_phase
create or replace function public.admin_open_question(
  p_question_no int,
  p_expected_current int
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_phase text;
  v_now timestamptz := now();
  v_ends timestamptz;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  v_phase := public.game_phase();

  if v_cfg.current_question_no <> p_expected_current then
    return jsonb_build_object('ok', false, 'error', 'STATE_MISMATCH');
  end if;
  if p_question_no <> v_cfg.current_question_no + 1 or p_question_no < 1 or p_question_no > 15 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_QUESTION_NO');
  end if;
  if v_phase not in ('lobby', 'closed') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_PHASE');
  end if;
  if v_phase = 'lobby' and p_question_no <> 1 then
    return jsonb_build_object('ok', false, 'error', 'MUST_START_AT_1');
  end if;
  if not exists (select 1 from public.questions where question_no = p_question_no) then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_MISSING');
  end if;

  v_ends := v_now + (v_cfg.question_duration_s || ' seconds')::interval;

  update public.config
  set status = 'question_open',
      flow_phase = 'open',
      current_question_no = p_question_no,
      question_started_at = v_now,
      question_ends_at = v_ends,
      phase_ends_at = null,
      paused = false,
      paused_remaining_ms = null,
      updated_at = v_now
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'OPEN_QUESTION', jsonb_build_object('question_no', p_question_no, 'duration_s', v_cfg.question_duration_s));

  return jsonb_build_object('ok', true, 'question_no', p_question_no, 'question_ends_at', v_ends, 'server_now', v_now);
end;
$$;

create or replace function public.admin_end_question()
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

  select * into v_cfg from public.config where id = 1 for update;
  if public.game_phase() <> 'open' then
    return jsonb_build_object('ok', false, 'error', 'NOT_OPEN');
  end if;

  update public.config
  set question_ends_at = v_now,
      flow_phase = 'reveal',
      phase_ends_at = case when auto_advance then v_now + (reveal_seconds || ' seconds')::interval else null end,
      paused = false,
      paused_remaining_ms = null,
      updated_at = v_now
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'END_QUESTION', jsonb_build_object('question_no', v_cfg.current_question_no));

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

create or replace function public.admin_finish()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_phase text;
  v_rows jsonb;
  v_total int;
  v_elim_count int;
  v_cutoff int;
  v_el jsonb;
  v_rank int;
  v_warn text := null;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  v_phase := public.game_phase();

  if v_phase = 'finished' then
    return jsonb_build_object('ok', true, 'already_finished', true, 'server_now', now());
  end if;

  if not (v_cfg.current_question_no = 15 and v_phase = 'closed') then
    return jsonb_build_object('ok', false, 'error', 'Q15_NOT_CLOSED');
  end if;

  v_rows := public.compute_leaderboard_rows(15, false);
  v_total := jsonb_array_length(v_rows);

  if v_total < v_cfg.eliminate_count + 1 then
    v_elim_count := 0;
    v_warn := 'FEWER_TEAMS_THAN_ELIMINATE_COUNT';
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
      paused_remaining_ms = null,
      updated_at = now()
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'FINISH_QUIZ', jsonb_build_object('total_teams', v_total, 'eliminated_count', v_elim_count, 'warning', v_warn));

  return jsonb_build_object('ok', true, 'total_teams', v_total, 'eliminated_count', v_elim_count, 'warning', v_warn, 'server_now', now());
end;
$$;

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

  if p_confirm is distinct from 'RESET' then
    return jsonb_build_object('ok', false, 'error', 'CONFIRM_REQUIRED');
  end if;

  delete from public.answers;
  update public.teams
  set final_rank = null,
      eliminated = null,
      tab_leaves = 0;

  update public.config
  set status = 'lobby',
      flow_phase = 'lobby',
      current_question_no = 0,
      question_started_at = null,
      question_ends_at = null,
      phase_ends_at = null,
      paused = false,
      paused_remaining_ms = null,
      final_revealed = false,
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

-- 9. Grants
grant execute on function public.advance_event() to anon, authenticated;
grant execute on function public.admin_start_round() to authenticated;
grant execute on function public.admin_set_pause(boolean) to authenticated;
grant execute on function public.admin_update_flow_settings(boolean, int, int, int, boolean) to authenticated;
grant execute on function public.admin_skip_to_next() to authenticated;

revoke all on function public.active_lock_summary(int) from public;

-- 10. Optional pg_cron backup driver (if pg_cron is enabled in Supabase)
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('the-instinct-auto-advance', '* * * * *', 'select public.advance_event();');
  end if;
exception
  when others then
    null;
end $$;


-- >>> 0005_reset_complete.sql
-- THE INSTINCT // ROUND 1 - Migration 0005: Complete Event Reset
-- Ensures admin_reset_event clears answers, round event_log entries, team results,
-- and all auto-advance/phase state cleanly, returning all clients to LOBBY.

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

  delete from public.answers where true;
  delete from public.event_log where true;

  update public.teams
  set final_rank = null,
      eliminated = null,
      tab_leaves = 0
  where true;

  update public.config
  set status = 'lobby',
      flow_phase = 'lobby',
      current_question_no = 0,
      question_started_at = null,
      question_ends_at = null,
      phase_ends_at = null,
      paused = false,
      paused_remaining_ms = null,
      final_revealed = false,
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


-- >>> 0006_safeupdate_where_clauses.sql
-- THE INSTINCT // ROUND 1 - Migration 0006: pg-safeupdate WHERE clauses
-- Fixes all unguarded DELETE and UPDATE statements in admin_reset_event()
-- and admin_import_questions() so Supabase pg-safeupdate allows them.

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
  delete from public.event_log where id is not null;
  delete from public.login_attempts where id is not null;

  update public.teams
  set final_rank = null,
      eliminated = null,
      tab_leaves = 0
  where id is not null;

  update public.config
  set status = 'lobby',
      flow_phase = 'lobby',
      current_question_no = 0,
      question_started_at = null,
      question_ends_at = null,
      phase_ends_at = null,
      paused = false,
      paused_remaining_ms = null,
      final_revealed = false,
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

create or replace function public.admin_import_questions(p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_row jsonb;
  v_qno int;
  v_opt char(1);
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.status <> 'lobby' or v_cfg.current_question_no > 0 then
    return jsonb_build_object('ok', false, 'error', 'QUIZ_ALREADY_STARTED');
  end if;

  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) <> 15 then
    return jsonb_build_object('ok', false, 'error', 'MUST_BE_15_ROWS');
  end if;

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_qno := (v_row->>'question_no')::int;
    v_opt := upper(trim(coalesce(v_row->>'correct_option', '')));
    if v_qno < 1 or v_qno > 15 or v_opt not in ('A', 'B', 'C', 'D') then
      return jsonb_build_object('ok', false, 'error', 'INVALID_ROW');
    end if;
    if trim(coalesce(v_row->>'body', '')) = ''
       or trim(coalesce(v_row->>'option_a', '')) = ''
       or trim(coalesce(v_row->>'option_b', '')) = ''
       or trim(coalesce(v_row->>'option_c', '')) = ''
       or trim(coalesce(v_row->>'option_d', '')) = ''
       or trim(coalesce(v_row->>'explanation', '')) = '' then
      return jsonb_build_object('ok', false, 'error', 'BLANK_FIELDS');
    end if;
  end loop;

  delete from public.question_keys where question_no is not null;
  delete from public.questions where id is not null;

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_qno := (v_row->>'question_no')::int;
    v_opt := upper(trim(v_row->>'correct_option'));

    insert into public.questions (question_no, body, option_a, option_b, option_c, option_d)
    values (
      v_qno,
      trim(v_row->>'body'),
      trim(v_row->>'option_a'),
      trim(v_row->>'option_b'),
      trim(v_row->>'option_c'),
      trim(v_row->>'option_d')
    );

    insert into public.question_keys (question_no, correct_option, explanation)
    values (v_qno, v_opt, trim(v_row->>'explanation'));
  end loop;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'IMPORT_QUESTIONS', jsonb_build_object('count', 15));

  return jsonb_build_object('ok', true, 'imported', 15);
end;
$$;


-- >>> 0007_self_paced_and_speed_scoring.sql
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


-- >>> 0008_reload_schema_cache.sql
-- THE INSTINCT // ROUND 1 - Migration 0008: Reload PostgREST Schema Cache
-- Run this after 0007_self_paced_and_speed_scoring.sql if PostgREST reports
-- "Could not find the function ... in the schema cache".

notify pgrst, 'reload schema';


-- >>> 0009_final_complete.sql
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


-- >>> 0010_dashboard_and_announcements.sql
-- THE INSTINCT // ROUND 1 - Migration 0010: Announcements, Practice/Tiebreak state,
-- Volunteer-safe dashboard, and schema_version v10.

create or replace function public.get_active_announcement()
returns text
language sql
stable
security definer
set search_path = public
as $$
  select message
  from public.announcements
  where active = true
  order by id desc
  limit 1;
$$;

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
  v_in_tiebreak boolean := false;
  v_tiebreak_q jsonb := null;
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
  from public.answers where team_id = v_team.id and question_no between 1 and 15;

  v_lb := public.get_cached_leaderboard(false);
  for v_entry in select value from jsonb_array_elements(v_lb) loop
    if (v_entry->>'team_id')::uuid = v_team.id then
      v_my_rank := (v_entry->>'rank')::int;
      v_my_points := (v_entry->>'points')::int;
      exit;
    end if;
  end loop;

  if v_cfg.tiebreak_active then
    v_in_tiebreak := exists (select 1 from public.tiebreak_audience where team_id = v_team.id);
    if v_in_tiebreak and not exists (select 1 from public.answers where team_id = v_team.id and question_no = 16) then
      select jsonb_build_object(
        'question_no', q.question_no,
        'body', q.body,
        'option_a', q.option_a,
        'option_b', q.option_b,
        'option_c', q.option_c,
        'option_d', q.option_d
      ) into v_tiebreak_q
      from public.questions q where q.question_no = 16;
    end if;
  end if;

  return jsonb_build_object(
    'ok', true,
    'flow_mode', v_cfg.flow_mode,
    'scoring_mode', v_cfg.scoring_mode,
    'base_points', v_cfg.base_points,
    'speed_bonus_max', v_cfg.speed_bonus_max,
    'phase', v_phase,
    'flow_phase', v_cfg.flow_phase,
    'practice_active', v_cfg.practice_active,
    'tiebreak_active', v_cfg.tiebreak_active,
    'in_tiebreak', v_in_tiebreak,
    'tiebreak_question', v_tiebreak_q,
    'announcement', public.get_active_announcement(),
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
    'members', v_team.members,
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

-- Staff (volunteer or admin) dashboard
create or replace function public.staff_get_dashboard()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text := public.staff_role();
  v_cfg public.config%rowtype;
  v_teams jsonb;
begin
  if v_role is null then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  if v_role = 'admin' then
    return public.admin_get_dashboard();
  end if;

  select * into v_cfg from public.config where id = 1;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', t.id,
        'team_code', t.team_code,
        'team_name', t.team_name,
        'members', t.members,
        'status', t.status,
        'checked_in', t.checked_in,
        'online', (t.session_token is not null and t.last_seen_at > now() - interval '45 seconds'),
        'last_seen_at', t.last_seen_at,
        'progress_status', coalesce(tp.status, 'not_started'),
        'current_index', coalesce(tp.current_index, 0)
      )
      order by t.team_name asc
    ),
    '[]'::jsonb
  )
  into v_teams
  from public.teams t
  left join public.team_progress tp on tp.team_id = t.id
  where t.is_test = false;

  return jsonb_build_object(
    'ok', true,
    'role', 'volunteer',
    'phase', public.game_phase(),
    'announcement', public.get_active_announcement(),
    'teams', v_teams,
    'server_now', now()
  );
end;
$$;

-- Update admin_get_dashboard to include recent event_log, client_errors, and announcement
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
  v_recent_log jsonb := '[]'::jsonb;
  v_client_errors jsonb := '[]'::jsonb;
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
        'college', t.college,
        'phone', t.phone,
        'checked_in', t.checked_in,
        'status', t.status,
        'is_test', t.is_test,
        'online', (t.session_token is not null and t.last_seen_at > now() - interval '45 seconds'),
        'stuck', (
          coalesce(tp.status, 'not_started') = 'in_progress'
          and (t.last_seen_at is null or t.last_seen_at < now() - interval '30 seconds')
        ),
        'has_session', (t.session_token is not null),
        'last_seen_at', t.last_seen_at,
        'tab_leaves', t.tab_leaves,
        'focus_loss_seconds', t.focus_loss_seconds,
        'final_rank', t.final_rank,
        'eliminated', t.eliminated,
        'progress_status', coalesce(tp.status, 'not_started'),
        'current_index', coalesce(tp.current_index, 0),
        'question_ends_at', tp.question_ends_at,
        'points', coalesce((
          select (el->>'points')::int from jsonb_array_elements(v_lb) el where (el->>'team_id')::uuid = t.id limit 1
        ), 0),
        'is_adjusted', coalesce((
          select (el->>'is_adjusted')::boolean from jsonb_array_elements(v_lb) el where (el->>'team_id')::uuid = t.id limit 1
        ), false),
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

  select count(*)::int into v_q_count from public.questions where question_no between 1 and 15;
  select count(*)::int into v_k_count from public.question_keys where question_no between 1 and 15;
  select count(*)::int into v_active_team_count from public.teams where status = 'active' and is_test = false;
  select count(*)::int into v_admin_count from public.admin_users;

  select coalesce(jsonb_agg(sub), '[]'::jsonb) into v_recent_log
  from (
    select id, at, actor, action, detail
    from public.event_log
    order by id desc
    limit 25
  ) sub;

  select coalesce(jsonb_agg(sub), '[]'::jsonb) into v_client_errors
  from (
    select id, at, route, message, detail
    from public.client_errors
    order by id desc
    limit 20
  ) sub;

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
    'role', 'admin',
    'server_now', now(),
    'phase', v_phase,
    'config', to_jsonb(v_cfg),
    'announcement', public.get_active_announcement(),
    'current_question', v_question,
    'not_locked_teams', v_not_locked,
    'teams', v_teams,
    'recent_log', v_recent_log,
    'client_errors', v_client_errors,
    'boundary_tie', v_boundary_tie,
    'schema_status', public.get_schema_status(),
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

grant execute on function public.staff_get_dashboard() to authenticated;
revoke all on function public.get_active_announcement() from public;

create or replace function public.get_schema_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_ver int := 0;
  v_required int := 10;
  v_expected text[] := array[
    'team_login', 'team_heartbeat', 'record_tab_leave', 'get_state',
    'get_current_question', 'submit_answer', 'get_leaderboard', 'get_final_result',
    'get_public_state', 'advance_event', 'team_begin_mission', 'team_advance',
    'get_round_review', 'report_client_error', 'submit_practice_answer',
    'admin_check_status', 'admin_get_dashboard', 'staff_get_dashboard', 'admin_start_round',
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

insert into public.schema_version (id, version, updated_at, note)
values (1, 10, now(), 'Final Master Schema v10')
on conflict (id) do update set
  version = excluded.version,
  updated_at = excluded.updated_at,
  note = excluded.note;

notify pgrst, 'reload schema';


-- >>> 0011_total_sweep_fixes.sql
-- THE INSTINCT // ROUND 1 - Migration 0011: Total Bug Sweep Root-Cause SQL Fixes
-- Fixes: overload cleanup, pg-safeupdate non-constant WHERE clauses, advance_event flow_mode guard,
-- pre-reveal score hiding, submit_answer KEY_MISSING/rate-limit order, compute_leaderboard_rows dynamic rank,
-- get_round_review shuffled options + adjustments, get_public_state announcements/tiebreak/practice,
-- admin_import_questions Q0/Q16 preservation, admin_import_teams college/phone, admin_update_team,
-- admin_upsert_staff admin_users sync, admin_boundary_override reason, admin_close_tiebreak, schema v11.

-- 1. Drop stale ambiguous function overloads
drop function if exists public.record_tab_leave(uuid);
drop function if exists public.admin_void_question(int, boolean);
drop function if exists public.admin_boundary_override(uuid, uuid);

-- Revoke PUBLIC on staff helpers missed in 0009
revoke all on function public.staff_role() from public;
revoke all on function public.is_staff() from public;

-- 2. Staff / Admin role helpers & management (fix deactivation/demotion of legacy admin_users)
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    case
      when exists (select 1 from public.staff_users s where s.user_id = auth.uid()) then
        exists (select 1 from public.staff_users s where s.user_id = auth.uid() and s.active = true and s.role = 'admin')
      else
        exists (select 1 from public.admin_users a where a.user_id = auth.uid())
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
declare
  v_active boolean := coalesce(p_active, true);
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if p_user_id is null then
    return jsonb_build_object('ok', false, 'error', 'INVALID_USER_ID');
  end if;
  if p_role not in ('admin', 'volunteer') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_ROLE');
  end if;
  if p_user_id = auth.uid() and (not v_active or p_role <> 'admin') then
    return jsonb_build_object('ok', false, 'error', 'CANNOT_DEMOTE_SELF');
  end if;

  insert into public.staff_users (user_id, email, role, active)
  values (p_user_id, nullif(trim(coalesce(p_email, '')), ''), p_role, v_active)
  on conflict (user_id) do update set
    email = coalesce(excluded.email, public.staff_users.email),
    role = excluded.role,
    active = excluded.active;

  if p_role = 'admin' and v_active then
    insert into public.admin_users (user_id) values (p_user_id) on conflict do nothing;
  else
    delete from public.admin_users where user_id = p_user_id;
  end if;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'UPSERT_STAFF', jsonb_build_object('target_user_id', p_user_id, 'role', p_role, 'active', v_active));

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

-- 3. Leaderboard dynamic ranking (preserve boundary tie overrides while re-ranking score changes)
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
      row_number() over (
        order by points desc, total_ms asc, coalesce(final_rank, 999999) asc, lower(team_name) asc, team_id asc
      )::int as rank,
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

-- 4. Guard advance_event() so pg_cron / clients cannot hijack self_paced rounds
create or replace function public.advance_event()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_now timestamptz := now();
  v_all_locked boolean := false;
  v_early_due boolean := false;
  v_timer_due boolean := false;
  v_next_q int;
  v_ends timestamptz;
  v_rows jsonb;
  v_total int;
  v_elim_count int;
  v_cutoff int;
  v_el jsonb;
  v_rank int;
  v_actor text := coalesce('user:' || auth.uid()::text, 'client:auto');
begin
  select * into v_cfg from public.config where id = 1 for update;

  if v_cfg.flow_mode <> 'synced' or v_cfg.paused or not v_cfg.auto_advance or v_cfg.flow_phase in ('lobby', 'finished') then
    return public.get_public_state();
  end if;

  if v_cfg.flow_phase = 'open' then
    v_timer_due := (v_now > v_cfg.question_ends_at);
    if not v_timer_due and v_cfg.early_close_when_all_locked then
      if v_now >= v_cfg.question_started_at + (v_cfg.min_open_seconds || ' seconds')::interval then
        select all_active_locked into v_all_locked
        from public.active_lock_summary(v_cfg.current_question_no);
        v_early_due := coalesce(v_all_locked, false);
      end if;
    end if;

    if v_timer_due or v_early_due then
      update public.config
      set flow_phase = 'reveal',
          question_ends_at = least(question_ends_at, v_now),
          phase_ends_at = v_now + (v_cfg.reveal_seconds || ' seconds')::interval,
          updated_at = v_now
      where id = 1;

      perform public.get_cached_leaderboard(true);

      insert into public.event_log (actor, action, detail)
      values (
        v_actor,
        'AUTO_ADVANCE',
        jsonb_build_object(
          'from', 'open',
          'to', 'reveal',
          'question_no', v_cfg.current_question_no,
          'reason', case when v_early_due then 'all_active_locked' else 'timer_expired' end
        )
      );
    end if;

  elsif v_cfg.flow_phase = 'reveal' then
    if v_cfg.phase_ends_at is not null and v_now >= v_cfg.phase_ends_at then
      update public.config
      set flow_phase = 'gap',
          phase_ends_at = v_now + (v_cfg.gap_seconds || ' seconds')::interval,
          updated_at = v_now
      where id = 1;

      insert into public.event_log (actor, action, detail)
      values (
        v_actor,
        'AUTO_ADVANCE',
        jsonb_build_object('from', 'reveal', 'to', 'gap', 'question_no', v_cfg.current_question_no)
      );
    end if;

  elsif v_cfg.flow_phase = 'gap' then
    if v_cfg.phase_ends_at is not null and v_now >= v_cfg.phase_ends_at then
      if v_cfg.current_question_no >= 15 then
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
            updated_at = v_now
        where id = 1;

        perform public.get_cached_leaderboard(true);

        insert into public.event_log (actor, action, detail)
        values (
          v_actor,
          'AUTO_ADVANCE',
          jsonb_build_object('from', 'gap', 'to', 'finished', 'question_no', 15)
        );
      else
        v_next_q := v_cfg.current_question_no + 1;
        v_ends := v_now + (v_cfg.question_duration_s || ' seconds')::interval;

        update public.config
        set status = 'question_open',
            flow_phase = 'open',
            current_question_no = v_next_q,
            question_started_at = v_now,
            question_ends_at = v_ends,
            phase_ends_at = null,
            updated_at = v_now
        where id = 1;

        insert into public.event_log (actor, action, detail)
        values (
          v_actor,
          'AUTO_ADVANCE',
          jsonb_build_object('from', 'gap', 'to', 'open', 'question_no', v_next_q)
        );
      end if;
    end if;
  end if;

  return public.get_public_state();
end;
$$;

-- 5. Fix team_advance (lock config before finalize, allow test-only rehearsal completion)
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
  v_has_real boolean := false;
  v_has_any boolean := false;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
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

  if v_cfg.round_ends_at is not null and v_now >= v_cfg.round_ends_at then
    if v_tp.status not in ('finished', 'timed_out') then
      for v_idx in greatest(1, v_tp.current_index)..15 loop
        v_qno := v_tp.question_order[v_idx];
        insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
        values (v_team.id, v_qno, null, v_now, v_dur_ms, false, 0, true)
        on conflict (team_id, question_no) do nothing;
      end loop;

      update public.team_progress
      set status = 'timed_out', current_index = 16, finished_at = v_now, updated_at = v_now
      where team_id = v_team.id;
    end if;
  elsif v_tp.status = 'in_progress' and v_tp.current_index between 1 and 15 then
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
        set status = 'finished', current_index = 16, finished_at = v_now, updated_at = v_now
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

  if v_cfg.round_ends_at is not null and v_now >= v_cfg.round_ends_at then
    select * into v_cfg from public.config where id = 1 for update;
    if v_cfg.status = 'question_open' then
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
      perform public.finalize_round_internal();
    end if;
  else
    select exists (select 1 from public.teams where status = 'active' and is_test = false) into v_has_real;
    select exists (select 1 from public.teams where status = 'active') into v_has_any;

    select count(*)::int into v_active_incomplete
    from public.teams t
    left join public.team_progress tp on tp.team_id = t.id
    where t.status = 'active'
      and (not v_has_real or t.is_test = false)
      and coalesce(tp.status, 'not_started') not in ('finished', 'timed_out');

    if v_active_incomplete = 0 and v_has_any then
      select * into v_cfg from public.config where id = 1 for update;
      if v_cfg.status = 'question_open' then
        perform public.finalize_round_internal();
      end if;
    end if;
  end if;

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

-- 6. Harden submit_answer, submit_practice_answer, submit_tiebreak_answer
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

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  -- Rate limit ONLY validated team tokens
  if not public.check_rate_limit('submit:' || p_token::text, 5, 1) then
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED', 'server_now', v_now);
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

    if v_correct_opt is null then
      return jsonb_build_object('ok', false, 'error', 'KEY_MISSING', 'server_now', v_now);
    end if;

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

  if v_correct_opt is null then
    return jsonb_build_object('ok', false, 'error', 'KEY_MISSING', 'server_now', v_now);
  end if;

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
  v_cfg public.config%rowtype;
  v_key public.question_keys%rowtype;
  v_opt char(1) := upper(trim(coalesce(p_option, '')));
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;
  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', now());
  end if;
  select * into v_cfg from public.config where id = 1;
  if not v_cfg.practice_active or v_cfg.status <> 'lobby' then
    return jsonb_build_object('ok', false, 'error', 'PRACTICE_NOT_ACTIVE', 'server_now', now());
  end if;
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
  v_cfg public.config%rowtype;
  v_opt char(1) := upper(trim(coalesce(p_option, '')));
  v_correct char(1);
  v_existing public.answers%rowtype;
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
  if not v_cfg.tiebreak_active then
    return jsonb_build_object('ok', false, 'error', 'TIEBREAK_NOT_ACTIVE', 'server_now', v_now);
  end if;
  if not exists (select 1 from public.tiebreak_audience where team_id = v_team.id) then
    return jsonb_build_object('ok', false, 'error', 'NOT_IN_TIEBREAK', 'server_now', v_now);
  end if;
  if v_opt not in ('A', 'B', 'C', 'D') then
    return jsonb_build_object('ok', false, 'error', 'INVALID_OPTION', 'server_now', v_now);
  end if;

  select * into v_existing from public.answers where team_id = v_team.id and question_no = 16;
  if found then
    return jsonb_build_object('ok', true, 'status', 'ALREADY_LOCKED', 'option', v_existing.selected_option, 'server_now', v_now);
  end if;

  select correct_option into v_correct from public.question_keys where question_no = 16;
  insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
  values (v_team.id, 16, v_opt, v_now, 0, (v_opt = v_correct), case when v_opt = v_correct then 1 else 0 end, false)
  on conflict (team_id, question_no) do nothing;

  return jsonb_build_object('ok', true, 'status', 'LOCKED', 'option', v_opt, 'server_now', v_now);
end;
$$;

-- 7. Fix pre-reveal score hiding, finished progress reading, and adjustments in get_state / get_leaderboard / get_current_question / get_round_review / get_public_state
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
  v_in_tiebreak boolean := false;
  v_tiebreak_q jsonb := null;
  v_hide_score boolean := false;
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
  elsif v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'finished' then
    select * into v_tp from public.team_progress where team_id = v_team.id;
  end if;

  v_phase := public.game_phase();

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
  from public.answers where team_id = v_team.id and question_no between 1 and 15;

  if v_team.is_test then
    v_lb := public.compute_leaderboard_rows(public.closed_question_count(), true);
  else
    v_lb := public.get_cached_leaderboard(false);
  end if;

  for v_entry in select value from jsonb_array_elements(v_lb) loop
    if (v_entry->>'team_id')::uuid = v_team.id then
      v_my_rank := (v_entry->>'rank')::int;
      v_my_points := (v_entry->>'points')::int;
      exit;
    end if;
  end loop;

  if v_cfg.flow_mode = 'self_paced' then
    v_hide_score := (v_cfg.status = 'question_open' and not v_cfg.show_leaderboard_during_round)
                    or (v_cfg.status = 'finished' and not v_cfg.results_open and not v_cfg.final_revealed);
  else
    v_hide_score := (v_phase = 'open' and not v_cfg.show_leaderboard_to_teams)
                    or (v_phase = 'closed' and not v_cfg.show_leaderboard_to_teams)
                    or (v_phase = 'finished' and not v_cfg.final_revealed and not v_cfg.show_leaderboard_to_teams);
  end if;

  if v_cfg.tiebreak_active then
    v_in_tiebreak := exists (select 1 from public.tiebreak_audience where team_id = v_team.id);
    if v_in_tiebreak and not exists (select 1 from public.answers where team_id = v_team.id and question_no = 16) then
      select jsonb_build_object(
        'question_no', q.question_no,
        'body', q.body,
        'option_a', q.option_a,
        'option_b', q.option_b,
        'option_c', q.option_c,
        'option_d', q.option_d
      ) into v_tiebreak_q
      from public.questions q where q.question_no = 16;
    end if;
  end if;

  return jsonb_build_object(
    'ok', true,
    'flow_mode', v_cfg.flow_mode,
    'scoring_mode', v_cfg.scoring_mode,
    'base_points', v_cfg.base_points,
    'speed_bonus_max', v_cfg.speed_bonus_max,
    'phase', v_phase,
    'flow_phase', v_cfg.flow_phase,
    'practice_active', v_cfg.practice_active,
    'tiebreak_active', v_cfg.tiebreak_active,
    'in_tiebreak', v_in_tiebreak,
    'tiebreak_question', v_tiebreak_q,
    'announcement', public.get_active_announcement(),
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
    'members', v_team.members,
    'team_status', coalesce(v_tp.status, 'not_started'),
    'team_index', coalesce(v_tp.current_index, 0),
    'answered_count', v_answered_count,
    'my_points', case when v_hide_score then null else v_my_points end,
    'my_rank', case when v_hide_score then null else v_my_rank end,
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

  if (v_cfg.flow_mode = 'self_paced'
      and ((v_cfg.status <> 'finished' and not v_cfg.show_leaderboard_during_round)
           or (v_cfg.status = 'finished' and not v_cfg.results_open and not v_cfg.final_revealed)))
     or (v_cfg.flow_mode = 'synced' and not v_cfg.show_leaderboard_to_teams and not v_cfg.final_revealed) then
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
  v_q public.questions%rowtype;
  v_key public.question_keys%rowtype;
  v_ans public.answers%rowtype;
  v_qa public.question_adjustments%rowtype;
  v_phase text;
  v_real_qno int;
  v_ord char(1)[];
  v_opts text[];
  v_now timestamptz := now();
  v_dur_ms int;
  v_void_mode text;
  v_is_corr boolean;
  v_pts int;
begin
  if p_token is null then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  select * into v_cfg from public.config where id = 1;
  v_dur_ms := v_cfg.question_duration_s * 1000;

  if v_cfg.practice_active and v_cfg.status = 'lobby' then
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

  if v_cfg.flow_mode = 'self_paced' then
    if v_cfg.status <> 'question_open' then
      return jsonb_build_object('ok', true, 'phase', public.game_phase(), 'question', null, 'server_now', v_now);
    end if;
    if v_cfg.paused then
      return jsonb_build_object('ok', false, 'error', 'PAUSED', 'server_now', v_now);
    end if;

    perform public.team_advance(p_token);
    select * into v_tp from public.team_progress where team_id = v_team.id;

    if v_tp.status in ('finished', 'timed_out') then
      return jsonb_build_object('ok', true, 'phase', 'finished', 'question', null, 'server_now', v_now);
    end if;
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
  select * into v_qa from public.question_adjustments where question_no = v_cfg.current_question_no;

  v_void_mode := coalesce(v_qa.void_mode, case when v_q.is_void then 'exclude' else 'none' end);
  v_is_corr := coalesce(v_ans.is_correct, false)
    or (v_ans.selected_option is not null and v_ans.selected_option = any(coalesce(v_qa.accepted_options, '{}')));

  if v_void_mode = 'exclude' then
    v_pts := 0;
  elsif v_void_mode = 'award_all' then
    v_pts := case when v_cfg.scoring_mode = 'flat' then v_cfg.base_points else v_cfg.base_points + v_cfg.speed_bonus_max end;
  else
    v_pts := public.calculate_question_points(
      v_is_corr, false, coalesce(v_ans.is_unanswered, v_ans.id is null),
      coalesce(v_ans.response_ms, v_dur_ms), v_dur_ms,
      v_cfg.scoring_mode, v_cfg.base_points, v_cfg.speed_bonus_max
    );
  end if;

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
    'my_points', v_pts
  );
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
        'option_a', case o.ord[1] when 'A' then q.option_a when 'B' then q.option_b when 'C' then q.option_c else q.option_d end,
        'option_b', case o.ord[2] when 'A' then q.option_a when 'B' then q.option_b when 'C' then q.option_c else q.option_d end,
        'option_c', case o.ord[3] when 'A' then q.option_a when 'B' then q.option_b when 'C' then q.option_c else q.option_d end,
        'option_d', case o.ord[4] when 'A' then q.option_a when 'B' then q.option_b when 'C' then q.option_c else q.option_d end,
        'is_void', (coalesce(qa.void_mode, case when q.is_void then 'exclude' else 'none' end) = 'exclude'),
        'selected_option', public.map_option_to_display(v_team.id, q.question_no, q.shuffle_options, a.selected_option),
        'correct_option', public.map_option_to_display(v_team.id, q.question_no, q.shuffle_options, k.correct_option),
        'explanation', k.explanation,
        'is_correct', (
          coalesce(qa.void_mode, 'none') = 'award_all'
          or coalesce(a.is_correct, false)
          or (a.selected_option is not null and a.selected_option = any(coalesce(qa.accepted_options, '{}')))
        ),
        'is_unanswered', coalesce(a.is_unanswered, a.id is null),
        'response_ms', coalesce(a.response_ms, v_dur_ms),
        'points', case
          when coalesce(qa.void_mode, case when q.is_void then 'exclude' else 'none' end) = 'exclude' then 0
          when coalesce(qa.void_mode, 'none') = 'award_all' then
            case when v_cfg.scoring_mode = 'flat' then v_cfg.base_points else v_cfg.base_points + v_cfg.speed_bonus_max end
          else public.calculate_question_points(
            (coalesce(a.is_correct, false) or (a.selected_option is not null and a.selected_option = any(coalesce(qa.accepted_options, '{}')))),
            false,
            coalesce(a.is_unanswered, a.id is null),
            coalesce(a.response_ms, v_dur_ms),
            v_dur_ms,
            v_cfg.scoring_mode,
            v_cfg.base_points,
            v_cfg.speed_bonus_max
          )
        end
      )
      order by ord.idx asc
    ),
    '[]'::jsonb
  )
  into v_rows
  from unnest(coalesce(v_tp.question_order, array[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15])) with ordinality as ord(qno, idx)
  join public.questions q on q.question_no = ord.qno
  join public.question_keys k on k.question_no = q.question_no
  left join public.answers a on a.team_id = v_team.id and a.question_no = q.question_no
  left join public.question_adjustments qa on qa.question_no = q.question_no
  cross join lateral (select public.option_order_for_team(v_team.id, q.question_no, q.shuffle_options) as ord) o;

  return jsonb_build_object('ok', true, 'items', v_rows, 'server_now', now());
end;
$$;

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
          'team_id', t.id,
          'team_name', t.team_name,
          'status', coalesce(tp.status, 'not_started'),
          'progress', case
            when coalesce(tp.status, 'not_started') in ('finished', 'timed_out') then 15
            when tp.current_index between 1 and 15 then tp.current_index - 1
            else 0
          end,
          'current_index', coalesce(tp.current_index, 0),
          'points', case
            when v_cfg.show_leaderboard_during_round or (v_cfg.status = 'finished' and (v_cfg.results_open or v_cfg.final_revealed)) then (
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

  if (v_cfg.flow_mode = 'synced' and (v_phase = 'closed' or v_cfg.final_revealed))
     or (v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'finished' and (v_cfg.results_open or v_cfg.final_revealed)) then
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'team_id', elem->>'team_id',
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
    'practice_active', v_cfg.practice_active,
    'tiebreak_active', v_cfg.tiebreak_active,
    'announcement', public.get_active_announcement(),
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

-- 8. Admin fixes: question import (preserve Q0/Q16), team import (college/phone), update team,
-- boundary override reason, tiebreak status/close, simulate_answers (self_paced progress),
-- export_answers dynamic points, end_round_now guard, skip_to_next manual mode, reset/purge non-constant WHERE
create or replace function public.admin_import_questions(p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_row jsonb;
  v_qno int;
  v_opt char(1);
  v_oa text;
  v_ob text;
  v_oc text;
  v_od text;
  v_pat text := '(all of the above|none of the above|none of these|both a and b|a and c|b and c|a and d|b and d|c and d|options? [a-d])';
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.status <> 'lobby' or v_cfg.current_question_no > 0 then
    return jsonb_build_object('ok', false, 'error', 'QUIZ_ALREADY_STARTED');
  end if;

  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) <> 15 then
    return jsonb_build_object('ok', false, 'error', 'MUST_BE_15_ROWS');
  end if;

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_qno := (v_row->>'question_no')::int;
    v_opt := upper(trim(coalesce(v_row->>'correct_option', '')));
    if v_qno < 1 or v_qno > 15 or v_opt not in ('A', 'B', 'C', 'D') then
      return jsonb_build_object('ok', false, 'error', 'INVALID_ROW');
    end if;
    if trim(coalesce(v_row->>'body', '')) = ''
       or trim(coalesce(v_row->>'option_a', '')) = ''
       or trim(coalesce(v_row->>'option_b', '')) = ''
       or trim(coalesce(v_row->>'option_c', '')) = ''
       or trim(coalesce(v_row->>'option_d', '')) = ''
       or trim(coalesce(v_row->>'explanation', '')) = '' then
      return jsonb_build_object('ok', false, 'error', 'BLANK_FIELDS');
    end if;
  end loop;

  -- Preserve Practice Q0 and Tiebreak Q16
  delete from public.question_keys where question_no between 1 and 15;
  delete from public.questions where question_no between 1 and 15 and id is not null;

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_qno := (v_row->>'question_no')::int;
    v_opt := upper(trim(v_row->>'correct_option'));
    v_oa := trim(v_row->>'option_a');
    v_ob := trim(v_row->>'option_b');
    v_oc := trim(v_row->>'option_c');
    v_od := trim(v_row->>'option_d');

    insert into public.questions (question_no, body, option_a, option_b, option_c, option_d, shuffle_options)
    values (
      v_qno,
      trim(v_row->>'body'),
      v_oa,
      v_ob,
      v_oc,
      v_od,
      not (v_oa ~* v_pat or v_ob ~* v_pat or v_oc ~* v_pat or v_od ~* v_pat)
    );

    insert into public.question_keys (question_no, correct_option, explanation)
    values (v_qno, v_opt, trim(v_row->>'explanation'));
  end loop;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'IMPORT_QUESTIONS', jsonb_build_object('count', 15));

  return jsonb_build_object('ok', true, 'imported', 15);
end;
$$;

create or replace function public.admin_import_teams(p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row jsonb;
  v_name text;
  v_members text;
  v_college text;
  v_phone text;
  v_code text;
  v_created int := 0;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  if jsonb_typeof(p_rows) <> 'array' then
    return jsonb_build_object('ok', false, 'error', 'INVALID_PAYLOAD');
  end if;

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_name := trim(coalesce(v_row->>'team_name', ''));
    v_members := nullif(left(trim(coalesce(v_row->>'members', '')), 200), '');
    v_college := nullif(left(trim(coalesce(v_row->>'college', '')), 120), '');
    v_phone := nullif(left(trim(coalesce(v_row->>'phone', '')), 30), '');
    if length(v_name) >= 1 and length(v_name) <= 80 then
      if not exists (select 1 from public.teams where lower(team_name) = lower(v_name)) then
        v_code := public.generate_team_code();
        insert into public.teams (team_code, team_name, members, college, phone)
        values (v_code, v_name, v_members, v_college, v_phone);
        v_created := v_created + 1;
      end if;
    end if;
  end loop;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'IMPORT_TEAMS', jsonb_build_object('count', v_created));

  return jsonb_build_object('ok', true, 'created', v_created);
end;
$$;

create or replace function public.admin_update_team(
  p_team_id uuid,
  p_team_name text,
  p_members text default null,
  p_college text default null,
  p_phone text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name text := trim(coalesce(p_team_name, ''));
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if length(v_name) < 1 or length(v_name) > 80 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_TEAM_NAME');
  end if;
  if exists (select 1 from public.teams where lower(team_name) = lower(v_name) and id <> p_team_id) then
    return jsonb_build_object('ok', false, 'error', 'DUPLICATE_TEAM_NAME');
  end if;

  update public.teams
  set team_name = v_name,
      members = nullif(left(trim(coalesce(p_members, '')), 200), ''),
      college = nullif(left(trim(coalesce(p_college, '')), 120), ''),
      phone = nullif(left(trim(coalesce(p_phone, '')), 30), '')
  where id = p_team_id;

  perform public.get_cached_leaderboard(true);
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'UPDATE_TEAM', jsonb_build_object('team_id', p_team_id, 'team_name', v_name));

  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_boundary_override(
  p_winner_team_id uuid,
  p_loser_team_id uuid,
  p_reason text default 'Host override'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_winner public.teams%rowtype;
  v_loser public.teams%rowtype;
  v_w_rank int;
  v_l_rank int;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  if v_reason is null then
    return jsonb_build_object('ok', false, 'error', 'REASON_REQUIRED');
  end if;

  select * into v_cfg from public.config where id = 1;
  if v_cfg.status <> 'finished' then
    return jsonb_build_object('ok', false, 'error', 'NOT_FINISHED');
  end if;

  select * into v_winner from public.teams where id = p_winner_team_id and status = 'active' and is_test = false;
  select * into v_loser from public.teams where id = p_loser_team_id and status = 'active' and is_test = false;

  if v_winner.id is null or v_loser.id is null then
    return jsonb_build_object('ok', false, 'error', 'TEAM_NOT_FOUND');
  end if;

  v_w_rank := v_winner.final_rank;
  v_l_rank := v_loser.final_rank;

  if v_w_rank is not null and v_l_rank is not null and v_w_rank > v_l_rank then
    update public.teams set final_rank = v_l_rank, eliminated = false where id = v_winner.id;
    update public.teams set final_rank = v_w_rank, eliminated = true where id = v_loser.id;
  else
    update public.teams set eliminated = false where id = v_winner.id;
    update public.teams set eliminated = true where id = v_loser.id;
  end if;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'BOUNDARY_OVERRIDE',
    jsonb_build_object('winner_team_id', p_winner_team_id, 'loser_team_id', p_loser_team_id, 'reason', v_reason)
  );

  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_get_tiebreak_status()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_rows jsonb := '[]'::jsonb;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  select * into v_cfg from public.config where id = 1;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'team_id', t.id,
        'team_name', t.team_name,
        'selected_option', a.selected_option,
        'is_correct', a.is_correct,
        'submitted_at', a.submitted_at
      )
      order by coalesce(a.is_correct, false) desc, a.submitted_at asc nulls last
    ),
    '[]'::jsonb
  )
  into v_rows
  from public.tiebreak_audience ta
  join public.teams t on t.id = ta.team_id
  left join public.answers a on a.team_id = ta.team_id and a.question_no = 16;

  return jsonb_build_object('ok', true, 'tiebreak_active', v_cfg.tiebreak_active, 'rows', v_rows, 'server_now', now());
end;
$$;

create or replace function public.admin_close_tiebreak()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;
  update public.config set tiebreak_active = false, updated_at = now() where id = 1;
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'CLOSE_TIEBREAK', '{}'::jsonb);
  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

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

  if not exists (select 1 from public.questions where question_no = 1) then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_MISSING');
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
        practice_active = false,
        updated_at = v_now
    where id = 1;
  else
    v_ends := v_now + (v_cfg.question_duration_s || ' seconds')::interval;
    update public.config
    set status = 'question_open',
        flow_phase = 'open',
        current_question_no = 1,
        round_started_at = null,
        round_ends_at = null,
        question_started_at = v_now,
        question_ends_at = v_ends,
        phase_ends_at = null,
        paused = false,
        paused_at = null,
        paused_remaining_ms = null,
        results_open = false,
        practice_active = false,
        updated_at = v_now
    where id = 1;
  end if;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'START_ROUND', jsonb_build_object('flow_mode', v_cfg.flow_mode, 'scoring_mode', v_cfg.scoring_mode));

  return jsonb_build_object('ok', true, 'round_ends_at', v_ends, 'server_now', v_now);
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
  if v_cfg.status <> 'question_open' then
    return jsonb_build_object('ok', false, 'error', 'ROUND_NOT_ACTIVE');
  end if;

  v_dur_ms := v_cfg.question_duration_s * 1000;

  if v_cfg.flow_mode = 'self_paced' then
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

create or replace function public.admin_skip_to_next()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_now timestamptz := now();
  v_next_q int;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1 for update;
  if v_cfg.flow_mode <> 'synced' then
    return jsonb_build_object('ok', false, 'error', 'SYNCED_ONLY');
  end if;

  if v_cfg.flow_phase = 'open' then
    update public.config
    set flow_phase = 'reveal',
        question_ends_at = v_now,
        phase_ends_at = v_now + (v_cfg.reveal_seconds || ' seconds')::interval,
        paused = false,
        paused_remaining_ms = null,
        updated_at = v_now
    where id = 1;
    perform public.get_cached_leaderboard(true);
  elsif v_cfg.flow_phase in ('reveal', 'gap') then
    if not v_cfg.auto_advance then
      if v_cfg.current_question_no >= 15 then
        perform public.finalize_round_internal();
      else
        v_next_q := v_cfg.current_question_no + 1;
        update public.config
        set status = 'question_open',
            flow_phase = 'open',
            current_question_no = v_next_q,
            question_started_at = v_now,
            question_ends_at = v_now + (v_cfg.question_duration_s || ' seconds')::interval,
            phase_ends_at = null,
            paused = false,
            paused_remaining_ms = null,
            updated_at = v_now
        where id = 1;
      end if;
    else
      update public.config
      set flow_phase = 'gap',
          phase_ends_at = v_now,
          paused = false,
          paused_remaining_ms = null,
          updated_at = v_now
      where id = 1;
      perform public.advance_event();
    end if;
  end if;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'SKIP_TO_NEXT', jsonb_build_object('from_phase', v_cfg.flow_phase, 'question_no', v_cfg.current_question_no));

  return jsonb_build_object('ok', true, 'server_now', v_now);
end;
$$;

create or replace function public.admin_export_answers(p_include_test boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_dur_ms int;
  v_rows jsonb;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1;
  v_dur_ms := v_cfg.question_duration_s * 1000;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'team_name', t.team_name,
        'team_code', t.team_code,
        'question_no', a.question_no,
        'selected_option', a.selected_option,
        'is_correct', (
          coalesce(qa.void_mode, 'none') = 'award_all'
          or a.is_correct
          or (a.selected_option is not null and a.selected_option = any(coalesce(qa.accepted_options, '{}')))
        ),
        'points', case
          when coalesce(qa.void_mode, case when q.is_void then 'exclude' else 'none' end) = 'exclude' then 0
          when coalesce(qa.void_mode, 'none') = 'award_all' then
            case when v_cfg.scoring_mode = 'flat' then v_cfg.base_points else v_cfg.base_points + v_cfg.speed_bonus_max end
          else public.calculate_question_points(
            (a.is_correct or (a.selected_option is not null and a.selected_option = any(coalesce(qa.accepted_options, '{}')))),
            false,
            coalesce(a.is_unanswered, false),
            a.response_ms,
            v_dur_ms,
            v_cfg.scoring_mode,
            v_cfg.base_points,
            v_cfg.speed_bonus_max
          )
        end,
        'response_ms', a.response_ms,
        'submitted_at', a.submitted_at
      )
      order by a.question_no asc, t.team_name asc
    ),
    '[]'::jsonb
  )
  into v_rows
  from public.answers a
  join public.teams t on t.id = a.team_id
  join public.questions q on q.question_no = a.question_no
  left join public.question_adjustments qa on qa.question_no = a.question_no
  where a.question_no between 1 and 15
    and (coalesce(p_include_test, false) or t.is_test = false);

  return jsonb_build_object('ok', true, 'rows', v_rows);
end;
$$;

create or replace function public.admin_simulate_answers(p_question_no int)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
  v_team record;
  v_opts text[] := array['A', 'B', 'C', 'D'];
  v_opt char(1);
  v_correct char(1);
  v_ms int;
  v_dur_ms int;
  v_pts int;
  v_count int := 0;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  select * into v_cfg from public.config where id = 1;
  v_dur_ms := v_cfg.question_duration_s * 1000;
  select correct_option into v_correct from public.question_keys where question_no = p_question_no;
  if v_correct is null then
    return jsonb_build_object('ok', false, 'error', 'QUESTION_NOT_FOUND');
  end if;

  for v_team in select id from public.teams where is_test = true and status = 'active' loop
    v_opt := v_opts[1 + floor(random() * 4)::int];
    v_ms := 1000 + floor(random() * greatest(1000, v_dur_ms - 2000))::int;
    v_pts := public.calculate_question_points((v_opt = v_correct), false, false, v_ms, v_dur_ms, v_cfg.scoring_mode, v_cfg.base_points, v_cfg.speed_bonus_max);
    insert into public.answers (team_id, question_no, selected_option, response_ms, is_correct, points, is_unanswered)
    values (v_team.id, p_question_no, v_opt, v_ms, (v_opt = v_correct), v_pts, false)
    on conflict (team_id, question_no) do nothing;

    if v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'question_open' then
      perform public.ensure_team_progress(v_team.id);
      if p_question_no >= 15 then
        update public.team_progress
        set status = 'finished', current_index = 16, finished_at = coalesce(finished_at, now()), updated_at = now()
        where team_id = v_team.id;
      else
        update public.team_progress
        set status = 'in_progress',
            current_index = greatest(current_index, p_question_no + 1),
            question_started_at = coalesce(question_started_at, now()),
            question_ends_at = coalesce(question_ends_at, now() + (v_dur_ms || ' milliseconds')::interval),
            updated_at = now()
        where team_id = v_team.id and status <> 'finished';
      end if;
    end if;

    v_count := v_count + 1;
  end loop;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'SIMULATE_ANSWERS', jsonb_build_object('question_no', p_question_no, 'teams', v_count));

  return jsonb_build_object('ok', true, 'simulated', v_count);
end;
$$;

create or replace function public.admin_delete_test_data()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted int;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'error', 'UNAUTHORIZED');
  end if;

  delete from public.teams where is_test = true;
  get diagnostics v_deleted = row_count;
  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'DELETE_TEST_DATA', jsonb_build_object('deleted_teams', v_deleted));

  return jsonb_build_object('ok', true, 'deleted_teams', v_deleted);
end;
$$;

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

  delete from public.answers where id is not null;
  delete from public.team_progress where team_id is not null;
  delete from public.score_adjustments where id is not null;
  delete from public.question_adjustments where question_no is not null;
  delete from public.event_snapshots where id is not null;
  delete from public.announcements where id is not null;
  delete from public.tiebreak_audience where team_id is not null;
  delete from public.client_errors where id is not null;
  delete from public.event_log where id is not null;
  delete from public.login_attempts where id is not null;
  delete from public.rate_limit_counters where bucket_key is not null;

  update public.questions set is_void = false where id is not null;

  update public.teams
  set final_rank = null,
      eliminated = null,
      tab_leaves = 0,
      focus_loss_seconds = 0,
      takeover_count = 0,
      takeover_window_start = null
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

create or replace function public.admin_purge_event_data(p_confirm text)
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
  if v_cfg.status not in ('lobby', 'finished') and not v_cfg.paused then
    return jsonb_build_object('ok', false, 'error', 'PAUSE_OR_FINISH_REQUIRED');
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
  delete from public.login_attempts where id is not null;
  delete from public.teams where id is not null;
  delete from public.rate_limit_counters where bucket_key is not null;

  update public.questions set is_void = false where id is not null;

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

-- 9. Update admin_get_dashboard (accurate admin_count) & get_schema_status (v11)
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
  v_recent_log jsonb := '[]'::jsonb;
  v_client_errors jsonb := '[]'::jsonb;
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
        'college', t.college,
        'phone', t.phone,
        'checked_in', t.checked_in,
        'status', t.status,
        'is_test', t.is_test,
        'online', (t.session_token is not null and t.last_seen_at > now() - interval '45 seconds'),
        'stuck', (
          coalesce(tp.status, 'not_started') = 'in_progress'
          and (t.last_seen_at is null or t.last_seen_at < now() - interval '30 seconds')
        ),
        'has_session', (t.session_token is not null),
        'last_seen_at', t.last_seen_at,
        'tab_leaves', t.tab_leaves,
        'focus_loss_seconds', t.focus_loss_seconds,
        'final_rank', t.final_rank,
        'eliminated', t.eliminated,
        'progress_status', coalesce(tp.status, 'not_started'),
        'current_index', coalesce(tp.current_index, 0),
        'question_ends_at', tp.question_ends_at,
        'points', coalesce((
          select (el->>'points')::int from jsonb_array_elements(v_lb) el where (el->>'team_id')::uuid = t.id limit 1
        ), 0),
        'is_adjusted', coalesce((
          select (el->>'is_adjusted')::boolean from jsonb_array_elements(v_lb) el where (el->>'team_id')::uuid = t.id limit 1
        ), false),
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

  select count(*)::int into v_q_count from public.questions where question_no between 1 and 15;
  select count(*)::int into v_k_count from public.question_keys where question_no between 1 and 15;
  select count(*)::int into v_active_team_count from public.teams where status = 'active' and is_test = false;

  select count(distinct uid)::int into v_admin_count
  from (
    select s.user_id as uid from public.staff_users s where s.active = true and s.role = 'admin'
    union
    select a.user_id as uid from public.admin_users a
    where not exists (select 1 from public.staff_users s2 where s2.user_id = a.user_id)
  ) admins;

  select coalesce(jsonb_agg(sub), '[]'::jsonb) into v_recent_log
  from (
    select id, at, actor, action, detail
    from public.event_log
    order by id desc
    limit 25
  ) sub;

  select coalesce(jsonb_agg(sub), '[]'::jsonb) into v_client_errors
  from (
    select id, at, route, message, detail
    from public.client_errors
    order by id desc
    limit 20
  ) sub;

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
    'role', 'admin',
    'server_now', now(),
    'phase', v_phase,
    'config', to_jsonb(v_cfg),
    'announcement', public.get_active_announcement(),
    'current_question', v_question,
    'not_locked_teams', v_not_locked,
    'teams', v_teams,
    'recent_log', v_recent_log,
    'client_errors', v_client_errors,
    'boundary_tie', v_boundary_tie,
    'schema_status', public.get_schema_status(),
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

create or replace function public.get_schema_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_ver int := 0;
  v_required int := 11;
  v_expected text[] := array[
    'team_login', 'team_heartbeat', 'record_tab_leave', 'get_state',
    'get_current_question', 'submit_answer', 'get_leaderboard', 'get_public_state',
    'advance_event', 'team_begin_mission', 'team_advance', 'get_round_review',
    'report_client_error', 'submit_practice_answer', 'submit_tiebreak_answer',
    'staff_check_status', 'staff_get_dashboard', 'staff_check_in_team', 'staff_release_session',
    'admin_check_status', 'admin_get_dashboard', 'admin_start_round', 'admin_set_pause',
    'admin_update_flow_settings', 'admin_skip_to_next', 'admin_open_question', 'admin_extend',
    'admin_extend_team', 'admin_end_question', 'admin_end_round_now', 'admin_finish',
    'admin_reveal_final', 'admin_open_results', 'admin_set_option', 'admin_update_scoring_and_mode',
    'admin_void_question', 'admin_add_accepted_answer', 'admin_adjust_score', 'admin_set_practice',
    'admin_post_announcement', 'admin_clear_announcement', 'admin_create_snapshot',
    'admin_purge_event_data', 'admin_reset_event', 'admin_create_team', 'admin_import_teams',
    'admin_update_team', 'admin_remove_team', 'admin_restore_team', 'admin_reset_device_lock',
    'admin_regenerate_code', 'admin_import_questions', 'admin_boundary_override',
    'admin_upsert_staff', 'admin_list_staff', 'admin_start_tiebreak', 'admin_get_tiebreak_status',
    'admin_close_tiebreak', 'admin_export_leaderboard', 'admin_export_answers',
    'admin_export_event_log', 'admin_create_test_teams', 'admin_simulate_answers',
    'admin_delete_test_data'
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

-- Grants for new RPCs
grant execute on function public.admin_update_team(uuid, text, text, text, text) to authenticated;
grant execute on function public.admin_boundary_override(uuid, uuid, text) to authenticated;
grant execute on function public.admin_get_tiebreak_status() to authenticated;
grant execute on function public.admin_close_tiebreak() to authenticated;

insert into public.schema_version (id, version, updated_at, note)
values (1, 11, now(), 'Total Bug Sweep Consolidated Schema v11')
on conflict (id) do update set
  version = excluded.version,
  updated_at = excluded.updated_at,
  note = excluded.note;

notify pgrst, 'reload schema';


-- >>> 0012_get_state_display_option.sql
-- THE INSTINCT // ROUND 1 - Migration 0012: Map synced locked_option to team display order in get_state()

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
  v_in_tiebreak boolean := false;
  v_tiebreak_q jsonb := null;
  v_hide_score boolean := false;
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
  elsif v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'finished' then
    select * into v_tp from public.team_progress where team_id = v_team.id;
  end if;

  v_phase := public.game_phase();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active' and is_test = false and last_seen_at > now() - interval '45 seconds';

  if v_cfg.flow_mode = 'synced' and v_cfg.current_question_no > 0 then
    select active_count, locked_count, all_active_locked
    into v_active_count, v_teams_locked, v_all_active_locked
    from public.active_lock_summary(v_cfg.current_question_no);

    -- Map canonical stored answer back into this team's display option order
    select public.map_option_to_display(v_team.id, q.question_no, q.shuffle_options, a.selected_option)
    into v_locked_option
    from public.answers a
    join public.questions q on q.question_no = a.question_no
    where a.team_id = v_team.id and a.question_no = v_cfg.current_question_no;
  end if;

  select count(*)::int into v_answered_count
  from public.answers where team_id = v_team.id and question_no between 1 and 15;

  if v_team.is_test then
    v_lb := public.compute_leaderboard_rows(public.closed_question_count(), true);
  else
    v_lb := public.get_cached_leaderboard(false);
  end if;

  for v_entry in select value from jsonb_array_elements(v_lb) loop
    if (v_entry->>'team_id')::uuid = v_team.id then
      v_my_rank := (v_entry->>'rank')::int;
      v_my_points := (v_entry->>'points')::int;
      exit;
    end if;
  end loop;

  if v_cfg.flow_mode = 'self_paced' then
    v_hide_score := (v_cfg.status = 'question_open' and not v_cfg.show_leaderboard_during_round)
                    or (v_cfg.status = 'finished' and not v_cfg.results_open and not v_cfg.final_revealed);
  else
    v_hide_score := (v_phase = 'open' and not v_cfg.show_leaderboard_to_teams)
                    or (v_phase = 'closed' and not v_cfg.show_leaderboard_to_teams)
                    or (v_phase = 'finished' and not v_cfg.final_revealed and not v_cfg.show_leaderboard_to_teams);
  end if;

  if v_cfg.tiebreak_active then
    v_in_tiebreak := exists (select 1 from public.tiebreak_audience where team_id = v_team.id);
    if v_in_tiebreak and not exists (select 1 from public.answers where team_id = v_team.id and question_no = 16) then
      select jsonb_build_object(
        'question_no', q.question_no,
        'body', q.body,
        'option_a', q.option_a,
        'option_b', q.option_b,
        'option_c', q.option_c,
        'option_d', q.option_d
      ) into v_tiebreak_q
      from public.questions q where q.question_no = 16;
    end if;
  end if;

  return jsonb_build_object(
    'ok', true,
    'flow_mode', v_cfg.flow_mode,
    'scoring_mode', v_cfg.scoring_mode,
    'base_points', v_cfg.base_points,
    'speed_bonus_max', v_cfg.speed_bonus_max,
    'phase', v_phase,
    'flow_phase', v_cfg.flow_phase,
    'practice_active', v_cfg.practice_active,
    'tiebreak_active', v_cfg.tiebreak_active,
    'in_tiebreak', v_in_tiebreak,
    'tiebreak_question', v_tiebreak_q,
    'announcement', public.get_active_announcement(),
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
    'members', v_team.members,
    'team_status', coalesce(v_tp.status, 'not_started'),
    'team_index', coalesce(v_tp.current_index, 0),
    'answered_count', v_answered_count,
    'my_points', case when v_hide_score then null else v_my_points end,
    'my_rank', case when v_hide_score then null else v_my_rank end,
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

create or replace function public.get_schema_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_ver int := 0;
  v_required int := 12;
  v_expected text[] := array[
    'team_login', 'team_heartbeat', 'record_tab_leave', 'get_state',
    'get_current_question', 'submit_answer', 'get_leaderboard', 'get_public_state',
    'advance_event', 'team_begin_mission', 'team_advance', 'get_round_review',
    'report_client_error', 'submit_practice_answer', 'submit_tiebreak_answer',
    'staff_check_status', 'staff_get_dashboard', 'staff_check_in_team', 'staff_release_session',
    'admin_check_status', 'admin_get_dashboard', 'admin_start_round', 'admin_set_pause',
    'admin_update_flow_settings', 'admin_skip_to_next', 'admin_open_question', 'admin_extend',
    'admin_extend_team', 'admin_end_question', 'admin_end_round_now', 'admin_finish',
    'admin_reveal_final', 'admin_open_results', 'admin_set_option', 'admin_update_scoring_and_mode',
    'admin_void_question', 'admin_add_accepted_answer', 'admin_adjust_score', 'admin_set_practice',
    'admin_post_announcement', 'admin_clear_announcement', 'admin_create_snapshot',
    'admin_purge_event_data', 'admin_reset_event', 'admin_create_team', 'admin_import_teams',
    'admin_update_team', 'admin_remove_team', 'admin_restore_team', 'admin_reset_device_lock',
    'admin_regenerate_code', 'admin_import_questions', 'admin_boundary_override',
    'admin_upsert_staff', 'admin_list_staff', 'admin_start_tiebreak', 'admin_get_tiebreak_status',
    'admin_close_tiebreak', 'admin_export_leaderboard', 'admin_export_answers',
    'admin_export_event_log', 'admin_create_test_teams', 'admin_simulate_answers',
    'admin_delete_test_data'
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

insert into public.schema_version (id, version, updated_at, note)
values (1, 12, now(), 'Sweep 2 get_state display option mapping v12')
on conflict (id) do update set
  version = excluded.version,
  updated_at = excluded.updated_at,
  note = excluded.note;

notify pgrst, 'reload schema';


-- >>> 0013_final_sweep_fixes.sql
-- 0013_final_sweep_fixes.sql
-- Locks question_duration_s once a round has started (preserving fair speed scoring),
-- prevents changing eliminate_count after eliminations are revealed,
-- resets timing fields to defaults inside admin_reset_event(),
-- and bumps consolidated schema version to 13.
-- NOTE: pg-safeupdate compliant (explicit non-constant WHERE clauses on all UPDATE/DELETE).

create or replace function public.admin_set_option(
  p_show_leaderboard boolean default null,
  p_auto_lock boolean default null,
  p_duration_s int default null,
  p_eliminate_count int default null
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

  if p_duration_s is not null and (p_duration_s < 10 or p_duration_s > 600) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_DURATION');
  end if;

  if p_eliminate_count is not null and p_eliminate_count < 0 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_ELIMINATE_COUNT');
  end if;

  select * into v_cfg from public.config where id = 1 for update;

  if p_duration_s is not null
     and p_duration_s is distinct from v_cfg.question_duration_s
     and v_cfg.status <> 'lobby' then
    return jsonb_build_object('ok', false, 'error', 'ROUND_ALREADY_STARTED');
  end if;

  if p_eliminate_count is not null
     and p_eliminate_count is distinct from v_cfg.eliminate_count
     and v_cfg.final_revealed then
    return jsonb_build_object('ok', false, 'error', 'ALREADY_REVEALED');
  end if;

  update public.config
  set show_leaderboard_to_teams = coalesce(p_show_leaderboard, show_leaderboard_to_teams),
      auto_lock_on_timeout = coalesce(p_auto_lock, auto_lock_on_timeout),
      question_duration_s = coalesce(p_duration_s, question_duration_s),
      eliminate_count = coalesce(p_eliminate_count, eliminate_count),
      updated_at = now()
  where id = 1;

  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'SET_OPTION',
    jsonb_build_object(
      'show_leaderboard_to_teams', p_show_leaderboard,
      'auto_lock_on_timeout', p_auto_lock,
      'question_duration_s', p_duration_s,
      'eliminate_count', p_eliminate_count
    )
  );

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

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

  delete from public.answers where id is not null;
  delete from public.team_progress where team_id is not null;
  delete from public.score_adjustments where id is not null;
  delete from public.question_adjustments where question_no is not null;
  delete from public.event_snapshots where id is not null;
  delete from public.announcements where id is not null;
  delete from public.tiebreak_audience where team_id is not null;
  delete from public.client_errors where id is not null;
  delete from public.event_log where id is not null;
  delete from public.login_attempts where id is not null;
  delete from public.rate_limit_counters where bucket_key is not null;

  update public.questions set is_void = false where id is not null;

  update public.teams
  set final_rank = null,
      eliminated = null,
      tab_leaves = 0,
      focus_loss_seconds = 0,
      takeover_count = 0,
      takeover_window_start = null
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
      practice_active = false,
      tiebreak_active = false,
      question_duration_s = 60,
      round_window_minutes = 20,
      transition_ms = 1500,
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

create or replace function public.get_schema_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_ver int := 0;
  v_required int := 13;
  v_expected text[] := array[
    'team_login', 'team_heartbeat', 'record_tab_leave', 'get_state',
    'get_current_question', 'submit_answer', 'get_leaderboard', 'get_public_state',
    'advance_event', 'team_begin_mission', 'team_advance', 'get_round_review',
    'report_client_error', 'submit_practice_answer', 'submit_tiebreak_answer',
    'staff_check_status', 'staff_get_dashboard', 'staff_check_in_team', 'staff_release_session',
    'admin_check_status', 'admin_get_dashboard', 'admin_start_round', 'admin_set_pause',
    'admin_update_flow_settings', 'admin_skip_to_next', 'admin_open_question', 'admin_extend',
    'admin_extend_team', 'admin_end_question', 'admin_end_round_now', 'admin_finish',
    'admin_reveal_final', 'admin_open_results', 'admin_set_option', 'admin_update_scoring_and_mode',
    'admin_void_question', 'admin_add_accepted_answer', 'admin_adjust_score', 'admin_set_practice',
    'admin_post_announcement', 'admin_clear_announcement', 'admin_create_snapshot',
    'admin_purge_event_data', 'admin_reset_event', 'admin_create_team', 'admin_import_teams',
    'admin_update_team', 'admin_remove_team', 'admin_restore_team', 'admin_reset_device_lock',
    'admin_regenerate_code', 'admin_import_questions', 'admin_boundary_override',
    'admin_upsert_staff', 'admin_list_staff', 'admin_start_tiebreak', 'admin_get_tiebreak_status',
    'admin_close_tiebreak', 'admin_export_leaderboard', 'admin_export_answers',
    'admin_export_event_log', 'admin_create_test_teams', 'admin_simulate_answers',
    'admin_delete_test_data'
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

grant execute on function public.admin_set_option(boolean, boolean, int, int) to authenticated;
grant execute on function public.admin_reset_event(text) to authenticated;
grant execute on function public.get_schema_status() to anon, authenticated;

insert into public.schema_version (id, version, updated_at, note)
values (1, 13, now(), 'Sweep 3 final fixes v13: duration lock after start and reset timing defaults')
on conflict (id) do update set
  version = excluded.version,
  updated_at = excluded.updated_at,
  note = excluded.note;

notify pgrst, 'reload schema';


-- >>> 0014_recompute_finished_placements.sql
-- 0014_recompute_finished_placements.sql
-- Keeps teams.final_rank and teams.eliminated synchronized if eliminate_count,
-- score adjustments, voided questions, or accepted alternatives are edited after
-- status = 'finished' and before final_revealed = true.
-- Also bumps consolidated schema version to 14.

create or replace function public.recompute_finished_placements(p_force boolean default false)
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
  if not p_force and (v_cfg.status <> 'finished' or v_cfg.final_revealed) then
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

  perform public.get_cached_leaderboard(true);
end;
$$;

revoke all on function public.recompute_finished_placements(boolean) from public;

create or replace function public.finalize_round_internal()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cfg public.config%rowtype;
begin
  select * into v_cfg from public.config where id = 1;
  if v_cfg.status = 'finished' then
    return;
  end if;

  perform public.recompute_finished_placements(true);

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

revoke all on function public.finalize_round_internal() from public;

create or replace function public.admin_reveal_final()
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
  if v_cfg.status <> 'finished' then
    return jsonb_build_object('ok', false, 'error', 'NOT_FINISHED');
  end if;

  if v_cfg.final_revealed then
    return jsonb_build_object('ok', true, 'already_revealed', true, 'server_now', now());
  end if;

  perform public.recompute_finished_placements(false);

  update public.config
  set final_revealed = true,
      updated_at = now()
  where id = 1;

  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'REVEAL_FINAL', '{}'::jsonb);

  return jsonb_build_object('ok', true, 'server_now', now());
end;
$$;

create or replace function public.admin_set_option(
  p_show_leaderboard boolean default null,
  p_auto_lock boolean default null,
  p_duration_s int default null,
  p_eliminate_count int default null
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

  if p_duration_s is not null and (p_duration_s < 10 or p_duration_s > 600) then
    return jsonb_build_object('ok', false, 'error', 'INVALID_DURATION');
  end if;

  if p_eliminate_count is not null and p_eliminate_count < 0 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_ELIMINATE_COUNT');
  end if;

  select * into v_cfg from public.config where id = 1 for update;

  if p_duration_s is not null
     and p_duration_s is distinct from v_cfg.question_duration_s
     and v_cfg.status <> 'lobby' then
    return jsonb_build_object('ok', false, 'error', 'ROUND_ALREADY_STARTED');
  end if;

  if p_eliminate_count is not null
     and p_eliminate_count is distinct from v_cfg.eliminate_count
     and v_cfg.final_revealed then
    return jsonb_build_object('ok', false, 'error', 'ALREADY_REVEALED');
  end if;

  update public.config
  set show_leaderboard_to_teams = coalesce(p_show_leaderboard, show_leaderboard_to_teams),
      auto_lock_on_timeout = coalesce(p_auto_lock, auto_lock_on_timeout),
      question_duration_s = coalesce(p_duration_s, question_duration_s),
      eliminate_count = coalesce(p_eliminate_count, eliminate_count),
      updated_at = now()
  where id = 1;

  perform public.recompute_finished_placements(false);
  perform public.get_cached_leaderboard(true);

  insert into public.event_log (actor, action, detail)
  values (
    'admin:' || auth.uid()::text,
    'SET_OPTION',
    jsonb_build_object(
      'show_leaderboard_to_teams', p_show_leaderboard,
      'auto_lock_on_timeout', p_auto_lock,
      'question_duration_s', p_duration_s,
      'eliminate_count', p_eliminate_count
    )
  );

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

  perform public.recompute_finished_placements(false);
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

  perform public.recompute_finished_placements(false);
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

  perform public.recompute_finished_placements(false);
  perform public.get_cached_leaderboard(true);
  insert into public.event_log (actor, action, detail)
  values ('admin:' || auth.uid()::text, 'ADJUST_SCORE', jsonb_build_object('team_id', p_team_id, 'delta', p_delta, 'reason', trim(p_reason)));
  return jsonb_build_object('ok', true, 'server_now', now());
end;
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
  v_required int := 14;
  v_expected text[] := array[
    'team_login', 'team_heartbeat', 'record_tab_leave', 'get_state',
    'get_current_question', 'submit_answer', 'get_leaderboard', 'get_public_state',
    'advance_event', 'team_begin_mission', 'team_advance', 'get_round_review',
    'report_client_error', 'submit_practice_answer', 'submit_tiebreak_answer',
    'staff_check_status', 'staff_get_dashboard', 'staff_check_in_team', 'staff_release_session',
    'admin_check_status', 'admin_get_dashboard', 'admin_start_round', 'admin_set_pause',
    'admin_update_flow_settings', 'admin_skip_to_next', 'admin_open_question', 'admin_extend',
    'admin_extend_team', 'admin_end_question', 'admin_end_round_now', 'admin_finish',
    'admin_reveal_final', 'admin_open_results', 'admin_set_option', 'admin_update_scoring_and_mode',
    'admin_void_question', 'admin_add_accepted_answer', 'admin_adjust_score', 'admin_set_practice',
    'admin_post_announcement', 'admin_clear_announcement', 'admin_create_snapshot',
    'admin_purge_event_data', 'admin_reset_event', 'admin_create_team', 'admin_import_teams',
    'admin_update_team', 'admin_remove_team', 'admin_restore_team', 'admin_reset_device_lock',
    'admin_regenerate_code', 'admin_import_questions', 'admin_boundary_override',
    'admin_upsert_staff', 'admin_list_staff', 'admin_start_tiebreak', 'admin_get_tiebreak_status',
    'admin_close_tiebreak', 'admin_export_leaderboard', 'admin_export_answers',
    'admin_export_event_log', 'admin_create_test_teams', 'admin_simulate_answers',
    'admin_delete_test_data'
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

grant execute on function public.admin_reveal_final() to authenticated;
grant execute on function public.admin_set_option(boolean, boolean, int, int) to authenticated;
grant execute on function public.admin_void_question(int, text, text) to authenticated;
grant execute on function public.admin_add_accepted_answer(int, text, text) to authenticated;
grant execute on function public.admin_adjust_score(uuid, int, text) to authenticated;
grant execute on function public.get_schema_status() to anon, authenticated;

insert into public.schema_version (id, version, updated_at, note)
values (1, 14, now(), 'Sweep 4 placement recomputation v14: sync ranks/eliminations on post-finish adjustments')
on conflict (id) do update set
  version = excluded.version,
  updated_at = excluded.updated_at,
  note = excluded.note;

notify pgrst, 'reload schema';


-- >>> 0015_security_hardening_privileges.sql
-- 0015_security_hardening_privileges.sql
-- Removes unused legacy get_final_result(uuid), revokes PUBLIC and anon EXECUTE
-- on every admin_* and staff_* RPC while keeping authenticated EXECUTE,
-- and bumps consolidated schema version to 15.

drop function if exists public.get_final_result(uuid);

do $$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure::text as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and (p.proname like 'admin\_%' escape '\' or p.proname like 'staff\_%' escape '\')
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
end $$;

create or replace function public.get_schema_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_ver int := 0;
  v_required int := 15;
  v_expected text[] := array[
    'team_login', 'team_heartbeat', 'record_tab_leave', 'get_state',
    'get_current_question', 'submit_answer', 'get_leaderboard', 'get_public_state',
    'advance_event', 'team_begin_mission', 'team_advance', 'get_round_review',
    'report_client_error', 'submit_practice_answer', 'submit_tiebreak_answer',
    'staff_check_status', 'staff_get_dashboard', 'staff_check_in_team', 'staff_release_session',
    'admin_check_status', 'admin_get_dashboard', 'admin_start_round', 'admin_set_pause',
    'admin_update_flow_settings', 'admin_skip_to_next', 'admin_open_question', 'admin_extend',
    'admin_extend_team', 'admin_end_question', 'admin_end_round_now', 'admin_finish',
    'admin_reveal_final', 'admin_open_results', 'admin_set_option', 'admin_update_scoring_and_mode',
    'admin_void_question', 'admin_add_accepted_answer', 'admin_adjust_score', 'admin_set_practice',
    'admin_post_announcement', 'admin_clear_announcement', 'admin_create_snapshot',
    'admin_purge_event_data', 'admin_reset_event', 'admin_create_team', 'admin_import_teams',
    'admin_update_team', 'admin_remove_team', 'admin_restore_team', 'admin_reset_device_lock',
    'admin_regenerate_code', 'admin_import_questions', 'admin_boundary_override',
    'admin_upsert_staff', 'admin_list_staff', 'admin_start_tiebreak', 'admin_get_tiebreak_status',
    'admin_close_tiebreak', 'admin_export_leaderboard', 'admin_export_answers',
    'admin_export_event_log', 'admin_create_test_teams', 'admin_simulate_answers',
    'admin_delete_test_data'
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

grant execute on function public.get_schema_status() to anon, authenticated;

insert into public.schema_version (id, version, updated_at, note)
values (1, 15, now(), 'Sweep 5 security hardening v15: drop legacy get_final_result & revoke PUBLIC on admin/staff RPCs')
on conflict (id) do update set
  version = excluded.version,
  updated_at = excluded.updated_at,
  note = excluded.note;

notify pgrst, 'reload schema';



-- Record a forfeited quiz question as unanswered through the normal answer lock.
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
  v_skip boolean := upper(trim(coalesce(p_option, ''))) = 'SKIP';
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

  select * into v_team from public.teams where session_token = p_token and status = 'active';
  if not found then
    return jsonb_build_object('ok', false, 'error', 'SESSION_REPLACED', 'server_now', v_now);
  end if;

  -- Rate limit ONLY validated team tokens
  if not public.check_rate_limit('submit:' || p_token::text, 5, 1) then
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED', 'server_now', v_now);
  end if;

  v_disp_opt := case when not v_skip then upper(trim(coalesce(p_option, ''))) end;
  if not v_skip and v_disp_opt not in ('A', 'B', 'C', 'D') then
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

  v_canon_opt := case when not v_skip then public.map_display_to_canonical(v_team.id, p_question_no, v_q.shuffle_options, v_disp_opt) end;
  v_dur_ms := v_cfg.question_duration_s * 1000;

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

    if not v_skip and v_correct_opt is null then
      return jsonb_build_object('ok', false, 'error', 'KEY_MISSING', 'server_now', v_now);
    end if;

    v_is_correct := not v_skip and v_canon_opt = v_correct_opt;
    v_response_ms := greatest(0, least(v_dur_ms, floor(extract(epoch from (v_now - v_tp.question_started_at)) * 1000)::int));
    v_points := public.calculate_question_points(v_is_correct, v_is_void, v_skip, v_response_ms, v_dur_ms, v_cfg.scoring_mode, v_cfg.base_points, v_cfg.speed_bonus_max);

    insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
    values (v_team.id, p_question_no, v_canon_opt, v_now, v_response_ms, v_is_correct, v_points, v_skip)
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

  if not v_skip and v_correct_opt is null then
    return jsonb_build_object('ok', false, 'error', 'KEY_MISSING', 'server_now', v_now);
  end if;

  v_is_correct := not v_skip and v_canon_opt = v_correct_opt;
  v_response_ms := greatest(0, least(v_dur_ms, floor(extract(epoch from (v_now - v_cfg.question_started_at)) * 1000)::int));
  v_points := public.calculate_question_points(v_is_correct, v_is_void, v_skip, v_response_ms, v_dur_ms, v_cfg.scoring_mode, v_cfg.base_points, v_cfg.speed_bonus_max);

  insert into public.answers (team_id, question_no, selected_option, submitted_at, response_ms, is_correct, points, is_unanswered)
  values (v_team.id, p_question_no, v_canon_opt, v_now, v_response_ms, v_is_correct, v_points, v_skip)
  on conflict (team_id, question_no) do nothing;

  select * into v_existing from public.answers where team_id = v_team.id and question_no = p_question_no;
  select all_active_locked into v_all_locked from public.active_lock_summary(p_question_no);

  if v_existing.selected_option is distinct from v_canon_opt then
    return jsonb_build_object(
      'ok', true, 'status', 'ALREADY_LOCKED',
      'option', public.map_option_to_display(v_team.id, p_question_no, v_q.shuffle_options, v_existing.selected_option),
      'all_active_locked', v_all_locked, 'server_now', v_now
    );
  end if;

  return jsonb_build_object('ok', true, 'status', 'LOCKED', 'option', v_disp_opt, 'all_active_locked', v_all_locked, 'server_now', v_now);
end;
$$;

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
  v_in_tiebreak boolean := false;
  v_tiebreak_q jsonb := null;
  v_hide_score boolean := false;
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
  elsif v_cfg.flow_mode = 'self_paced' and v_cfg.status = 'finished' then
    select * into v_tp from public.team_progress where team_id = v_team.id;
  end if;

  v_phase := public.game_phase();

  select count(*)::int into v_teams_joined
  from public.teams
  where status = 'active' and is_test = false and last_seen_at > now() - interval '45 seconds';

  if v_cfg.flow_mode = 'synced' and v_cfg.current_question_no > 0 then
    select active_count, locked_count, all_active_locked
    into v_active_count, v_teams_locked, v_all_active_locked
    from public.active_lock_summary(v_cfg.current_question_no);

    -- Map canonical stored answer back into this team's display option order
    select public.map_option_to_display(v_team.id, q.question_no, q.shuffle_options, a.selected_option)
    into v_locked_option
    from public.answers a
    join public.questions q on q.question_no = a.question_no
    where a.team_id = v_team.id and a.question_no = v_cfg.current_question_no;
  end if;

  select count(*)::int into v_answered_count
  from public.answers where team_id = v_team.id and question_no between 1 and 15;

  if v_team.is_test then
    v_lb := public.compute_leaderboard_rows(public.closed_question_count(), true);
  else
    v_lb := public.get_cached_leaderboard(false);
  end if;

  for v_entry in select value from jsonb_array_elements(v_lb) loop
    if (v_entry->>'team_id')::uuid = v_team.id then
      v_my_rank := (v_entry->>'rank')::int;
      v_my_points := (v_entry->>'points')::int;
      exit;
    end if;
  end loop;

  if v_cfg.flow_mode = 'self_paced' then
    v_hide_score := (v_cfg.status = 'question_open' and not v_cfg.show_leaderboard_during_round)
                    or (v_cfg.status = 'finished' and not v_cfg.results_open and not v_cfg.final_revealed);
  else
    v_hide_score := (v_phase = 'open' and not v_cfg.show_leaderboard_to_teams)
                    or (v_phase = 'closed' and not v_cfg.show_leaderboard_to_teams)
                    or (v_phase = 'finished' and not v_cfg.final_revealed and not v_cfg.show_leaderboard_to_teams);
  end if;

  if v_cfg.tiebreak_active then
    v_in_tiebreak := exists (select 1 from public.tiebreak_audience where team_id = v_team.id);
    if v_in_tiebreak and not exists (select 1 from public.answers where team_id = v_team.id and question_no = 16) then
      select jsonb_build_object(
        'question_no', q.question_no,
        'body', q.body,
        'option_a', q.option_a,
        'option_b', q.option_b,
        'option_c', q.option_c,
        'option_d', q.option_d
      ) into v_tiebreak_q
      from public.questions q where q.question_no = 16;
    end if;
  end if;

  return jsonb_build_object(
    'ok', true,
    'flow_mode', v_cfg.flow_mode,
    'scoring_mode', v_cfg.scoring_mode,
    'base_points', v_cfg.base_points,
    'speed_bonus_max', v_cfg.speed_bonus_max,
    'phase', v_phase,
    'flow_phase', v_cfg.flow_phase,
    'practice_active', v_cfg.practice_active,
    'tiebreak_active', v_cfg.tiebreak_active,
    'in_tiebreak', v_in_tiebreak,
    'tiebreak_question', v_tiebreak_q,
    'announcement', public.get_active_announcement(),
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
    'members', v_team.members,
    'team_status', coalesce(v_tp.status, 'not_started'),
    'team_index', coalesce(v_tp.current_index, 0),
    'answered_count', v_answered_count,
    'my_points', case when v_hide_score then null else v_my_points end,
    'my_rank', case when v_hide_score then null else v_my_rank end,
    'has_locked', (v_cfg.flow_mode = 'synced' and exists (
      select 1 from public.answers a
      where a.team_id = v_team.id and a.question_no = v_cfg.current_question_no
    )),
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

create or replace function public.get_schema_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_ver int := 0;
  v_required int := 16;
  v_expected text[] := array[
    'team_login', 'team_heartbeat', 'record_tab_leave', 'get_state',
    'get_current_question', 'submit_answer', 'get_leaderboard', 'get_public_state',
    'advance_event', 'team_begin_mission', 'team_advance', 'get_round_review',
    'report_client_error', 'submit_practice_answer', 'submit_tiebreak_answer',
    'staff_check_status', 'staff_get_dashboard', 'staff_check_in_team', 'staff_release_session',
    'admin_check_status', 'admin_get_dashboard', 'admin_start_round', 'admin_set_pause',
    'admin_update_flow_settings', 'admin_skip_to_next', 'admin_open_question', 'admin_extend',
    'admin_extend_team', 'admin_end_question', 'admin_end_round_now', 'admin_finish',
    'admin_reveal_final', 'admin_open_results', 'admin_set_option', 'admin_update_scoring_and_mode',
    'admin_void_question', 'admin_add_accepted_answer', 'admin_adjust_score', 'admin_set_practice',
    'admin_post_announcement', 'admin_clear_announcement', 'admin_create_snapshot',
    'admin_purge_event_data', 'admin_reset_event', 'admin_create_team', 'admin_import_teams',
    'admin_update_team', 'admin_remove_team', 'admin_restore_team', 'admin_reset_device_lock',
    'admin_regenerate_code', 'admin_import_questions', 'admin_boundary_override',
    'admin_upsert_staff', 'admin_list_staff', 'admin_start_tiebreak', 'admin_get_tiebreak_status',
    'admin_close_tiebreak', 'admin_export_leaderboard', 'admin_export_answers',
    'admin_export_event_log', 'admin_create_test_teams', 'admin_simulate_answers',
    'admin_delete_test_data'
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

insert into public.schema_version (id, version, updated_at, note)
values (1, 16, now(), 'Support forfeiting a live question')
on conflict (id) do update set
  version = excluded.version,
  updated_at = excluded.updated_at,
  note = excluded.note;

notify pgrst, 'reload schema';
