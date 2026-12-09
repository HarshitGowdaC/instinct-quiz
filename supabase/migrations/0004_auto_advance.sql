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
