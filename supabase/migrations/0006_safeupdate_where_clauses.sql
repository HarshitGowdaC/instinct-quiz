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
