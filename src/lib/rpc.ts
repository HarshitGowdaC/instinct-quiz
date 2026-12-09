import { isMockMode, supabase } from './supabase';
import { sharedServerClock } from './time';
import { mockRpc } from './mockBackend';
import type { ParsedQuestionRow, ParsedTeamRow } from './csv';
import type {
  AdminDashboardResponse,
  CurrentQuestionResponse,
  FinalResultResponse,
  LeaderboardResponse,
  OptionLetter,
  PublicStateResponse,
  SubmitAnswerResponse,
  TeamStateResponse,
} from './types';

async function callRpc<T>(
  fnName: string,
  params?: Record<string, unknown>
): Promise<T> {
  if (!supabase) {
    throw new Error('SUPABASE_NOT_CONFIGURED');
  }
  const sendMs = Date.now();
  const { data, error } = await supabase.rpc(fnName, params ?? {});
  const receiptMs = Date.now();
  if (error) {
    throw new Error(error.message || `RPC ${fnName} failed`);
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
}

export const rpc = {
  async teamLogin(code: string, takeover = false) {
    if (isMockMode) {
      return mockRpc.team_login(code, takeover);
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
    if (isMockMode) return mockRpc.team_heartbeat(token);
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

  async recordTabLeave(token: string) {
    if (isMockMode) return mockRpc.record_tab_leave(token);
    return callRpc<{ ok: boolean; error?: string; server_now: string }>('record_tab_leave', {
      p_token: token,
    });
  },

  async getState(token: string): Promise<TeamStateResponse> {
    if (isMockMode) return mockRpc.get_state(token);
    return callRpc<TeamStateResponse>('get_state', { p_token: token });
  },

  async getCurrentQuestion(token: string): Promise<CurrentQuestionResponse> {
    if (isMockMode) return mockRpc.get_current_question(token);
    return callRpc<CurrentQuestionResponse>('get_current_question', { p_token: token });
  },

  async submitAnswer(
    token: string,
    questionNo: number,
    option: OptionLetter
  ): Promise<SubmitAnswerResponse> {
    if (isMockMode) return mockRpc.submit_answer(token, questionNo, option);
    return callRpc<SubmitAnswerResponse>('submit_answer', {
      p_token: token,
      p_question_no: questionNo,
      p_option: option,
    });
  },

  async getLeaderboard(token: string): Promise<LeaderboardResponse> {
    if (isMockMode) return mockRpc.get_leaderboard(token);
    return callRpc<LeaderboardResponse>('get_leaderboard', { p_token: token });
  },

  async getFinalResult(token: string): Promise<FinalResultResponse> {
    if (isMockMode) return mockRpc.get_final_result(token);
    return callRpc<FinalResultResponse>('get_final_result', { p_token: token });
  },

  async getPublicState(): Promise<PublicStateResponse> {
    if (isMockMode) return mockRpc.get_public_state();
    return callRpc<PublicStateResponse>('get_public_state');
  },

  async adminCheckStatus(): Promise<{ ok: boolean; is_admin: boolean }> {
    if (isMockMode) return { ok: true, is_admin: mockRpc.admin_is_signed_in() };
    return callRpc<{ ok: boolean; is_admin: boolean; server_now: string }>('admin_check_status');
  },

  async adminGetDashboard(): Promise<AdminDashboardResponse> {
    if (isMockMode) return mockRpc.admin_get_dashboard();
    return callRpc<AdminDashboardResponse>('admin_get_dashboard');
  },

  async adminOpenQuestion(questionNo: number, expectedCurrent: number) {
    if (isMockMode) return mockRpc.admin_open_question(questionNo, expectedCurrent);
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_open_question', {
      p_question_no: questionNo,
      p_expected_current: expectedCurrent,
    });
  },

  async adminExtend(seconds: number) {
    if (isMockMode) return mockRpc.admin_extend(seconds);
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_extend', {
      p_seconds: seconds,
    });
  },

  async adminEndQuestion() {
    if (isMockMode) return mockRpc.admin_end_question();
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_end_question');
  },

  async adminFinish() {
    if (isMockMode) return mockRpc.admin_finish();
    return callRpc<{
      ok: boolean;
      error?: string;
      warning?: string | null;
      eliminated_count?: number;
      server_now?: string;
    }>('admin_finish');
  },

  async adminRevealFinal() {
    if (isMockMode) return mockRpc.admin_reveal_final();
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_reveal_final');
  },

  async adminSetOption(opts: {
    show_leaderboard?: boolean;
    auto_lock?: boolean;
    duration_s?: number;
    eliminate_count?: number;
  }) {
    if (isMockMode) return mockRpc.admin_set_option(opts);
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_set_option', {
      p_show_leaderboard: opts.show_leaderboard ?? null,
      p_auto_lock: opts.auto_lock ?? null,
      p_duration_s: opts.duration_s ?? null,
      p_eliminate_count: opts.eliminate_count ?? null,
    });
  },

  async adminResetEvent(confirm: string) {
    if (isMockMode) return mockRpc.admin_reset_event(confirm);
    return callRpc<{ ok: boolean; error?: string; server_now?: string }>('admin_reset_event', {
      p_confirm: confirm,
    });
  },

  async adminCreateTeam(
    teamName: string,
    members?: string
  ): Promise<{ ok: boolean; error?: string; team_code?: string }> {
    if (isMockMode) return mockRpc.admin_create_team(teamName, members);
    return callRpc<{ ok: boolean; error?: string; team_code?: string }>('admin_create_team', {
      p_team_name: teamName,
      p_members: members ?? null,
    });
  },

  async adminImportTeams(
    rows: ParsedTeamRow[]
  ): Promise<{ ok: boolean; error?: string; created?: number }> {
    if (isMockMode) return mockRpc.admin_import_teams(rows);
    return callRpc<{ ok: boolean; error?: string; created?: number }>('admin_import_teams', {
      p_rows: rows,
    });
  },

  async adminRemoveTeam(teamId: string) {
    if (isMockMode) return mockRpc.admin_remove_team(teamId);
    return callRpc<{ ok: boolean; error?: string }>('admin_remove_team', { p_team_id: teamId });
  },

  async adminRestoreTeam(teamId: string) {
    if (isMockMode) return mockRpc.admin_restore_team(teamId);
    return callRpc<{ ok: boolean; error?: string }>('admin_restore_team', { p_team_id: teamId });
  },

  async adminResetDeviceLock(teamId: string) {
    if (isMockMode) return mockRpc.admin_reset_device_lock(teamId);
    return callRpc<{ ok: boolean; error?: string }>('admin_reset_device_lock', {
      p_team_id: teamId,
    });
  },

  async adminRegenerateCode(teamId: string) {
    if (isMockMode) return mockRpc.admin_regenerate_code(teamId);
    return callRpc<{ ok: boolean; error?: string; team_code?: string }>('admin_regenerate_code', {
      p_team_id: teamId,
    });
  },

  async adminImportQuestions(rows: ParsedQuestionRow[]) {
    if (isMockMode) return mockRpc.admin_import_questions(rows);
    return callRpc<{ ok: boolean; error?: string; imported?: number }>('admin_import_questions', {
      p_rows: rows,
    });
  },

  async adminBoundaryOverride(winnerTeamId: string, loserTeamId: string) {
    if (isMockMode) return mockRpc.admin_boundary_override(winnerTeamId, loserTeamId);
    return callRpc<{ ok: boolean; error?: string }>('admin_boundary_override', {
      p_winner_team_id: winnerTeamId,
      p_loser_team_id: loserTeamId,
    });
  },

  async adminExportLeaderboard(includeTest = false) {
    if (isMockMode) return mockRpc.admin_export_leaderboard(includeTest);
    return callRpc<{ ok: boolean; error?: string; rows?: unknown[] }>('admin_export_leaderboard', {
      p_include_test: includeTest,
    });
  },

  async adminExportAnswers(includeTest = false) {
    if (isMockMode) return mockRpc.admin_export_answers(includeTest);
    return callRpc<{ ok: boolean; error?: string; rows?: unknown[] }>('admin_export_answers', {
      p_include_test: includeTest,
    });
  },

  async adminExportEventLog() {
    if (isMockMode) return mockRpc.admin_export_event_log();
    return callRpc<{ ok: boolean; error?: string; rows?: unknown[] }>('admin_export_event_log');
  },

  async adminCreateTestTeams(count: number) {
    if (isMockMode) return mockRpc.admin_create_test_teams(count);
    return callRpc<{ ok: boolean; error?: string; created?: number }>('admin_create_test_teams', {
      p_count: count,
    });
  },

  async adminSimulateAnswers(questionNo: number) {
    if (isMockMode) return mockRpc.admin_simulate_answers(questionNo);
    return callRpc<{ ok: boolean; error?: string; simulated?: number }>('admin_simulate_answers', {
      p_question_no: questionNo,
    });
  },

  async adminDeleteTestData() {
    if (isMockMode) return mockRpc.admin_delete_test_data();
    return callRpc<{ ok: boolean; error?: string; deleted_teams?: number }>(
      'admin_delete_test_data'
    );
  },
};
