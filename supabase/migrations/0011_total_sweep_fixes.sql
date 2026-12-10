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
