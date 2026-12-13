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
