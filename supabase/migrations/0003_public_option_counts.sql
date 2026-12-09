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
