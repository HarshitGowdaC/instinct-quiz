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
