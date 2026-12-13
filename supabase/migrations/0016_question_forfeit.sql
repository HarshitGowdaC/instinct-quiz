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
