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
