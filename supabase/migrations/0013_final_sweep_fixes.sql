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
