import { isLikelyNetworkFailure, RpcRequestError } from './errors';
import { isMockMode, supabase } from './supabase';
import { sharedServerClock } from './time';
import type { ParsedQuestionRow, ParsedTeamRow } from './csv';
import type {
  AdminDashboardResponse,
  CurrentQuestionResponse,
  FlowMode,
  LeaderboardResponse,
  OptionLetter,
  PublicStateResponse,
  RoundReviewItem,
  SchemaStatusResponse,
  ScoringMode,
  StaffUserRow,
  SubmitAnswerResponse,
  TeamStateResponse,
  TiebreakRow,
} from './types';

export const REQUIRED_SCHEMA_VERSION = 14;

async function getMockRpc() {
  const mod = await import('./mockBackend');
  return mod.mockRpc;
}

const MAX_CONCURRENT_RPCS = 4;
let activeRpcCount = 0;
const rpcWaitQueue: Array<() => void> = [];

async function acquireRpcSlot(): Promise<void> {
  if (activeRpcCount < MAX_CONCURRENT_RPCS) {
    activeRpcCount++;
    return;
  }
  await new Promise<void>((resolve) => rpcWaitQueue.push(resolve));
  activeRpcCount++;
}

function releaseRpcSlot(): void {
  activeRpcCount = Math.max(0, activeRpcCount - 1);
  const next = rpcWaitQueue.shift();
  if (next) next();
}

async function callRpc<T>(
  fnName: string,
  params?: Record<string, unknown>,
  retries = 0
): Promise<T> {
  if (!supabase) {
    throw new Error('SUPABASE_NOT_CONFIGURED');
  }

  let lastError: RpcRequestError | null = null;
  for (let attempt = 0; attempt <= retries; attempt++) {
    await acquireRpcSlot();
    try {
      const sendMs = Date.now();
      const { data, error } = await supabase.rpc(fnName, params ?? {});
      const receiptMs = Date.now();
      if (error) {
        const msg = error.message || `RPC ${fnName} failed`;
        throw new RpcRequestError(msg, {
          code: error.code,
          isNetworkFailure: isLikelyNetworkFailure(new Error(msg)),
        });
      }
      const result = data as T;
      if (
        result &&
        typeof result === 'object' &&
        'server_now' in result &&
        typeof (result as { server_now?: unknown }).server_now === 'string'
      ) {
        sharedServerClock.recordSample(
          (result as { server_now: string }).server_now,
          sendMs,
          receiptMs
        );
      }
      return result;
    } catch (err) {
      lastError =
        err instanceof RpcRequestError
          ? err
          : new RpcRequestError(err instanceof Error ? err.message : `RPC ${fnName} failed`, {
              isNetworkFailure: isLikelyNetworkFailure(err),
            });
      if (attempt < retries && (lastError.isNetworkFailure || /500|502|503|504|429|timeout|rate limit/i.test(lastError.message))) {
        const backoff = Math.min(3000, 350 * Math.pow(2, attempt) + Math.floor(Math.random() * 250));
        await new Promise((r) => setTimeout(r, backoff));
      } else {
        break;
      }
    } finally {
      releaseRpcSlot();
    }
  }
  throw lastError ?? new RpcRequestError(`RPC ${fnName} failed`, { isNetworkFailure: false });
}

export const rpc = {
  async teamLogin(code: string, takeover = false) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).team_login(code, takeover);
    }
    return callRpc<{
      ok: boolean;
      error?: string;
      team_name?: string;
      session_token?: string;
      team_id?: string;
      server_now: string;
    }>('team_login', { p_code: code, p_takeover: takeover });
  },

  async teamHeartbeat(token: string) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).team_heartbeat(token);
    return callRpc<{
      ok: boolean;
      error?: string;
      phase?: string;
      current_question_no?: number;
      question_ends_at?: string | null;
      final_revealed?: boolean;
      show_leaderboard_to_teams?: boolean;
      auto_lock_on_timeout?: boolean;
      teams_joined?: number;
      server_now: string;
    }>('team_heartbeat', { p_token: token });
  },

  async recordTabLeave(token: string, seconds = 0) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).record_tab_leave(token);
    return callRpc<{ ok: boolean; error?: string; server_now: string }>('record_tab_leave', {
      p_token: token,
      p_seconds: seconds,
    });
  },

  async getSchemaStatus(): Promise<SchemaStatusResponse> {
    if (import.meta.env.DEV && isMockMode) {
      return {
        ok: true,
        version: REQUIRED_SCHEMA_VERSION,
        required_version: REQUIRED_SCHEMA_VERSION,
        up_to_date: true,
        missing_rpcs: [],
        server_now: new Date().toISOString(),
      };
    }
    return callRpc<SchemaStatusResponse>('get_schema_status');
  },

  async reportClientError(route: string, message: string, detail?: string) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean }>('report_client_error', {
      p_route: route,
      p_message: message,
      p_detail: detail ?? null,
    });
  },

  async submitPracticeAnswer(token: string, option: OptionLetter) {
    if (import.meta.env.DEV && isMockMode) {
      return {
        ok: true,
        is_correct: option === 'B',
        correct_option: 'B' as OptionLetter,
        explanation: 'Moving immediately to the highest floor keeps you above rising floodwater.',
        server_now: new Date().toISOString(),
      };
    }
    return callRpc<{
      ok: boolean;
      error?: string;
      is_correct?: boolean;
      correct_option?: OptionLetter;
      explanation?: string;
      server_now: string;
    }>('submit_practice_answer', { p_token: token, p_option: option });
  },

  async submitTiebreakAnswer(token: string, option: OptionLetter) {
    if (import.meta.env.DEV && isMockMode) {
      return { ok: true, status: 'LOCKED', server_now: new Date().toISOString() };
    }
    return callRpc<{ ok: boolean; error?: string; status?: string; server_now: string }>(
      'submit_tiebreak_answer',
      { p_token: token, p_option: option }
    );
  },

  async getState(token: string): Promise<TeamStateResponse> {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).get_state(token);
    return callRpc<TeamStateResponse>('get_state', { p_token: token }, 2);
  },

  async getCurrentQuestion(token: string): Promise<CurrentQuestionResponse> {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).get_current_question(token);
    return callRpc<CurrentQuestionResponse>('get_current_question', { p_token: token }, 2);
  },

  async submitAnswer(
    token: string,
    questionNo: number,
    option: OptionLetter
  ): Promise<SubmitAnswerResponse> {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).submit_answer(token, questionNo, option);
    }
    return callRpc<SubmitAnswerResponse>('submit_answer', {
      p_token: token,
      p_question_no: questionNo,
      p_option: option,
    });
  },

  async getLeaderboard(token: string): Promise<LeaderboardResponse> {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).get_leaderboard(token);
    return callRpc<LeaderboardResponse>('get_leaderboard', { p_token: token }, 2);
  },

  async teamBeginMission(token: string) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).team_begin_mission(token);
    return callRpc<{ ok: boolean; error?: string; server_now: string }>('team_begin_mission', {
      p_token: token,
    });
  },

  async teamAdvance(token: string) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).team_advance(token);
    return callRpc<{ ok: boolean; error?: string; server_now: string }>('team_advance', {
      p_token: token,
    });
  },

  async getRoundReview(token: string) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).get_round_review(token);
    return callRpc<{ ok: boolean; error?: string; items?: RoundReviewItem[]; server_now: string }>(
      'get_round_review',
      { p_token: token }
    );
  },

  async getPublicState(): Promise<PublicStateResponse> {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).get_public_state();
    return callRpc<PublicStateResponse>('get_public_state', undefined, 2);
  },

  async advanceEvent(): Promise<PublicStateResponse> {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).advance_event();
    return callRpc<PublicStateResponse>('advance_event', undefined, 1);
  },

  async adminCheckStatus(): Promise<{ ok: boolean; is_admin: boolean }> {
    if (import.meta.env.DEV && isMockMode) {
      return { ok: true, is_admin: (await getMockRpc()).admin_is_signed_in() };
    }
    return callRpc<{ ok: boolean; is_admin: boolean; server_now: string }>('admin_check_status');
  },

  async adminGetDashboard(): Promise<AdminDashboardResponse> {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_get_dashboard();
    return callRpc<AdminDashboardResponse>('admin_get_dashboard');
  },

  async adminOpenQuestion(questionNo: number, expectedCurrent: number) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_open_question(questionNo, expectedCurrent);
    }
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_open_question', {
      p_question_no: questionNo,
      p_expected_current: expectedCurrent,
    });
  },

  async adminStartRound() {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_start_round();
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_start_round');
  },

  async adminSetPause(paused: boolean) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_set_pause(paused);
    return callRpc<{ ok: boolean; error?: string; paused?: boolean; server_now?: string }>(
      'admin_set_pause',
      { p_paused: paused }
    );
  },

  async adminUpdateFlowSettings(opts: {
    auto_advance?: boolean;
    reveal_seconds?: number;
    gap_seconds?: number;
    min_open_seconds?: number;
    early_close_when_all_locked?: boolean;
  }) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_update_flow_settings(opts);
    }
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>(
      'admin_update_flow_settings',
      {
        p_auto_advance: opts.auto_advance ?? null,
        p_reveal_seconds: opts.reveal_seconds ?? null,
        p_gap_seconds: opts.gap_seconds ?? null,
        p_min_open_seconds: opts.min_open_seconds ?? null,
        p_early_close: opts.early_close_when_all_locked ?? null,
      }
    );
  },

  async adminSkipToNext() {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_skip_to_next();
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_skip_to_next');
  },

  async adminExtendTeam(teamId: string, seconds: number, reason: string) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_extend_team(teamId, seconds, reason);
    }
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_extend_team', {
      p_team_id: teamId,
      p_seconds: seconds,
      p_reason: reason,
    });
  },

  async adminEndRoundNow() {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_end_round_now();
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_end_round_now');
  },

  async adminOpenResults() {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_open_results();
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_open_results');
  },

  async adminUpdateScoringAndMode(opts: {
    flow_mode?: FlowMode;
    scoring_mode?: ScoringMode;
    base_points?: number;
    speed_bonus_max?: number;
    round_window_minutes?: number;
    transition_ms?: number;
    show_leaderboard_during_round?: boolean;
  }) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_update_scoring_and_mode(opts);
    }
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>(
      'admin_update_scoring_and_mode',
      {
        p_flow_mode: opts.flow_mode ?? null,
        p_scoring_mode: opts.scoring_mode ?? null,
        p_base_points: opts.base_points ?? null,
        p_speed_bonus_max: opts.speed_bonus_max ?? null,
        p_round_window_minutes: opts.round_window_minutes ?? null,
        p_transition_ms: opts.transition_ms ?? null,
        p_show_leaderboard_during_round: opts.show_leaderboard_during_round ?? null,
      }
    );
  },

  async adminVoidQuestion(
    questionNo: number,
    mode: 'none' | 'exclude' | 'award_all' | boolean,
    reason = 'Host adjustment'
  ) {
    const modeStr = typeof mode === 'boolean' ? (mode ? 'exclude' : 'none') : mode;
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_void_question(questionNo, modeStr === 'exclude');
    }
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_void_question', {
      p_question_no: questionNo,
      p_mode: modeStr,
      p_reason: reason,
    });
  },

  async adminUpdateTeam(
    teamId: string,
    teamName: string,
    members?: string,
    college?: string,
    phone?: string
  ) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_update_team(teamId, teamName, members, college, phone);
    }
    return callRpc<{ ok: boolean; error?: string }>('admin_update_team', {
      p_team_id: teamId,
      p_team_name: teamName,
      p_members: members ?? null,
      p_college: college ?? null,
      p_phone: phone ?? null,
    });
  },

  async adminGetTiebreakStatus() {
    if (import.meta.env.DEV && isMockMode) {
      return { ok: true, tiebreak_active: false, rows: [] as TiebreakRow[] };
    }
    return callRpc<{ ok: boolean; error?: string; tiebreak_active?: boolean; rows?: TiebreakRow[] }>(
      'admin_get_tiebreak_status'
    );
  },

  async adminCloseTiebreak() {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_close_tiebreak');
  },

  async staffCheckStatus() {
    if (import.meta.env.DEV && isMockMode) {
      const isSigned = (await getMockRpc()).admin_is_signed_in();
      return { ok: true, role: isSigned ? 'admin' : null, is_admin: isSigned, is_staff: isSigned };
    }
    return callRpc<{ ok: boolean; role: 'admin' | 'volunteer' | null; is_admin: boolean; is_staff: boolean }>(
      'staff_check_status'
    );
  },

  async staffGetDashboard() {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_get_dashboard();
    }
    return callRpc<AdminDashboardResponse>('staff_get_dashboard');
  },

  async staffCheckInTeam(teamId: string, checkedIn: boolean) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('staff_check_in_team', {
      p_team_id: teamId,
      p_checked_in: checkedIn,
    });
  },

  async staffReleaseSession(teamId: string) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_reset_device_lock(teamId);
    }
    return callRpc<{ ok: boolean; error?: string }>('staff_release_session', {
      p_team_id: teamId,
    });
  },

  async adminUpsertStaff(userId: string, email: string, role: 'admin' | 'volunteer', active = true) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_upsert_staff', {
      p_user_id: userId,
      p_email: email,
      p_role: role,
      p_active: active,
    });
  },

  async adminListStaff() {
    if (import.meta.env.DEV && isMockMode) {
      return { ok: true, rows: [] as StaffUserRow[] };
    }
    return callRpc<{ ok: boolean; error?: string; rows?: StaffUserRow[] }>('admin_list_staff');
  },

  async adminPostAnnouncement(message: string) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_post_announcement', {
      p_message: message,
    });
  },

  async adminClearAnnouncement() {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_clear_announcement');
  },

  async adminAddAcceptedAnswer(questionNo: number, option: OptionLetter, reason: string) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_add_accepted_answer', {
      p_question_no: questionNo,
      p_option: option,
      p_reason: reason,
    });
  },

  async adminAdjustScore(teamId: string, delta: number, reason: string) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_adjust_score', {
      p_team_id: teamId,
      p_delta: delta,
      p_reason: reason,
    });
  },

  async adminSetPractice(active: boolean) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_set_practice', { p_active: active });
  },

  async adminCreateSnapshot(label: string) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_create_snapshot', { p_label: label });
  },

  async adminPurgeEventData(confirm: string) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_purge_event_data', {
      p_confirm: confirm,
    });
  },

  async adminStartTiebreak(opts: {
    team_ids: string[];
    body: string;
    option_a: string;
    option_b: string;
    option_c: string;
    option_d: string;
    correct_option: OptionLetter;
  }) {
    if (import.meta.env.DEV && isMockMode) return { ok: true };
    return callRpc<{ ok: boolean; error?: string }>('admin_start_tiebreak', {
      p_team_ids: opts.team_ids,
      p_body: opts.body,
      p_option_a: opts.option_a,
      p_option_b: opts.option_b,
      p_option_c: opts.option_c,
      p_option_d: opts.option_d,
      p_correct_option: opts.correct_option,
    });
  },

  async adminExtend(seconds: number) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_extend(seconds);
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_extend', {
      p_seconds: seconds,
    });
  },

  async adminEndQuestion() {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_end_question();
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_end_question');
  },

  async adminFinish() {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_finish();
    return callRpc<{
      ok: boolean;
      error?: string;
      warning?: string | null;
      eliminated_count?: number;
      server_now?: string;
    }>('admin_finish');
  },

  async adminRevealFinal() {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_reveal_final();
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_reveal_final');
  },

  async adminSetOption(opts: {
    show_leaderboard?: boolean;
    auto_lock?: boolean;
    duration_s?: number;
    eliminate_count?: number;
  }) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_set_option(opts);
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_set_option', {
      p_show_leaderboard: opts.show_leaderboard ?? null,
      p_auto_lock: opts.auto_lock ?? null,
      p_duration_s: opts.duration_s ?? null,
      p_eliminate_count: opts.eliminate_count ?? null,
    });
  },

  async adminResetEvent(confirm: string) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_reset_event(confirm);
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_reset_event', {
      p_confirm: confirm,
    });
  },

  async adminCreateTeam(
    teamName: string,
    members?: string
  ): Promise<{ ok: boolean; error?: string; team_code?: string }> {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_create_team(teamName, members);
    }
    return callRpc<{ ok: boolean; error?: string; team_code?: string }>('admin_create_team', {
      p_team_name: teamName,
      p_members: members ?? null,
    });
  },

  async adminImportTeams(
    rows: ParsedTeamRow[]
  ): Promise<{ ok: boolean; error?: string; created?: number }> {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_import_teams(rows);
    return callRpc<{ ok: boolean; error?: string; created?: number }>('admin_import_teams', {
      p_rows: rows,
    });
  },

  async adminRemoveTeam(teamId: string) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_remove_team(teamId);
    return callRpc<{ ok: boolean; error?: string }>('admin_remove_team', { p_team_id: teamId });
  },

  async adminRestoreTeam(teamId: string) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_restore_team(teamId);
    return callRpc<{ ok: boolean; error?: string }>('admin_restore_team', { p_team_id: teamId });
  },

  async adminResetDeviceLock(teamId: string) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_reset_device_lock(teamId);
    }
    return callRpc<{ ok: boolean; error?: string }>('admin_reset_device_lock', {
      p_team_id: teamId,
    });
  },

  async adminRegenerateCode(teamId: string) {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_regenerate_code(teamId);
    return callRpc<{ ok: boolean; error?: string; team_code?: string }>('admin_regenerate_code', {
      p_team_id: teamId,
    });
  },

  async adminImportQuestions(rows: ParsedQuestionRow[]) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_import_questions(rows);
    }
    return callRpc<{ ok: boolean; error?: string; imported?: number }>('admin_import_questions', {
      p_rows: rows,
    });
  },

  async adminBoundaryOverride(winnerTeamId: string, loserTeamId: string, reason = 'Host override') {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_boundary_override(winnerTeamId, loserTeamId);
    }
    return callRpc<{ ok: boolean; error?: string }>('admin_boundary_override', {
      p_winner_team_id: winnerTeamId,
      p_loser_team_id: loserTeamId,
      p_reason: reason,
    });
  },

  async adminExportLeaderboard(
    includeTest = false
  ): Promise<{ ok: boolean; error?: string; rows?: unknown[] }> {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_export_leaderboard(includeTest);
    }
    return callRpc<{ ok: boolean; error?: string; rows?: unknown[] }>('admin_export_leaderboard', {
      p_include_test: includeTest,
    });
  },

  async adminExportAnswers(
    includeTest = false
  ): Promise<{ ok: boolean; error?: string; rows?: unknown[] }> {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_export_answers(includeTest);
    }
    return callRpc<{ ok: boolean; error?: string; rows?: unknown[] }>('admin_export_answers', {
      p_include_test: includeTest,
    });
  },

  async adminExportEventLog(): Promise<{ ok: boolean; error?: string; rows?: unknown[] }> {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_export_event_log();
    return callRpc<{ ok: boolean; error?: string; rows?: unknown[] }>('admin_export_event_log');
  },

  async adminCreateTestTeams(
    count: number
  ): Promise<{ ok: boolean; error?: string; created?: number }> {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_create_test_teams(count);
    }
    return callRpc<{ ok: boolean; error?: string; created?: number }>('admin_create_test_teams', {
      p_count: count,
    });
  },

  async adminSimulateAnswers(questionNo: number) {
    if (import.meta.env.DEV && isMockMode) {
      return (await getMockRpc()).admin_simulate_answers(questionNo);
    }
    return callRpc<{ ok: boolean; error?: string; simulated?: number }>('admin_simulate_answers', {
      p_question_no: questionNo,
    });
  },

  async adminDeleteTestData() {
    if (import.meta.env.DEV && isMockMode) return (await getMockRpc()).admin_delete_test_data();
    return callRpc<{ ok: boolean; error?: string; deleted_teams?: number }>(
      'admin_delete_test_data'
    );
  },
};
