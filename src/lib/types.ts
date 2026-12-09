export type GamePhase = 'lobby' | 'open' | 'closed' | 'finished';

export type OptionLetter = 'A' | 'B' | 'C' | 'D';

export interface LeaderboardEntry {
  rank: number;
  team_id?: string;
  team_name: string;
  points: number;
  total_ms: number;
  is_test?: boolean;
  eliminated?: boolean | null;
}

export interface TeamSession {
  session_token: string;
  team_id: string;
  team_name: string;
}

export interface TeamStateResponse {
  ok: boolean;
  error?: string;
  phase?: GamePhase;
  current_question_no?: number;
  question_ends_at?: string | null;
  question_duration_s?: number;
  grace_ms?: number;
  server_now: string;
  team_id?: string;
  team_name?: string;
  my_points?: number;
  my_rank?: number | null;
  has_locked?: boolean;
  locked_option?: OptionLetter | null;
  teams_joined?: number;
  show_leaderboard_to_teams?: boolean;
  auto_lock_on_timeout?: boolean;
  final_revealed?: boolean;
  final_result?: {
    final_rank: number | null;
    eliminated: boolean;
    points: number;
  } | null;
}

export interface QuestionPayload {
  question_no: number;
  body: string;
  option_a: string;
  option_b: string;
  option_c: string;
  option_d: string;
}

export interface CurrentQuestionResponse {
  ok: boolean;
  error?: string;
  phase?: GamePhase;
  server_now: string;
  question?: QuestionPayload | null;
  my_selected_option?: OptionLetter | null;
  correct_option?: OptionLetter;
  explanation?: string;
  my_points?: number;
}

export interface SubmitAnswerResponse {
  ok: boolean;
  error?: string;
  status?: 'LOCKED' | 'ALREADY_LOCKED';
  option?: OptionLetter;
  server_now: string;
}

export interface LeaderboardResponse {
  ok: boolean;
  error?: string;
  hidden?: boolean;
  top?: LeaderboardEntry[];
  mine?: LeaderboardEntry | null;
  server_now: string;
}

export interface FinalResultResponse {
  ok: boolean;
  error?: string;
  team_name?: string;
  final_rank?: number | null;
  eliminated?: boolean;
  points?: number;
  total_ms?: number;
  server_now: string;
}

export interface PublicStateResponse {
  ok: boolean;
  phase: GamePhase;
  current_question_no: number;
  question_ends_at: string | null;
  question_duration_s: number;
  final_revealed: boolean;
  eliminate_count: number;
  teams_joined: number;
  teams_locked: number;
  correct_option: OptionLetter | null;
  leaderboard: LeaderboardEntry[];
  server_now: string;
}

export interface AdminTeamRow {
  id: string;
  team_code: string;
  team_name: string;
  members: string | null;
  status: 'active' | 'removed';
  is_test: boolean;
  online: boolean;
  has_session: boolean;
  last_seen_at: string | null;
  tab_leaves: number;
  final_rank: number | null;
  eliminated: boolean | null;
  points: number;
  rank: number | null;
}

export interface AdminConfig {
  id: number;
  status: 'lobby' | 'question_open' | 'finished';
  current_question_no: number;
  question_started_at: string | null;
  question_ends_at: string | null;
  question_duration_s: number;
  grace_ms: number;
  eliminate_count: number;
  auto_lock_on_timeout: boolean;
  show_leaderboard_to_teams: boolean;
  final_revealed: boolean;
  updated_at: string;
}

export interface AdminQuestionDetail extends QuestionPayload {
  correct_option: OptionLetter;
  explanation: string;
}

export interface AdminDashboardResponse {
  ok: boolean;
  error?: string;
  server_now: string;
  phase: GamePhase;
  config: AdminConfig;
  current_question: AdminQuestionDetail | null;
  not_locked_teams: string[];
  teams: AdminTeamRow[];
  boundary_tie: {
    advancing_team: LeaderboardEntry;
    eliminated_team: LeaderboardEntry;
  } | null;
  health: {
    questions_count: number;
    keys_count: number;
    active_teams_count: number;
    eliminate_count: number;
    admin_count: number;
  };
}
