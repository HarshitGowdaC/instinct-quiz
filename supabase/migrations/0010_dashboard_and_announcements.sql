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
