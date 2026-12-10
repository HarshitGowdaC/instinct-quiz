export type GamePhase = 'lobby' | 'open' | 'closed' | 'finished';
export type FlowPhase = 'lobby' | 'open' | 'reveal' | 'gap' | 'finished';
export type FlowMode = 'self_paced' | 'synced';
export type ScoringMode = 'speed' | 'flat';
export type TeamProgressStatus = 'not_started' | 'in_progress' | 'finished' | 'timed_out';

export type OptionLetter = 'A' | 'B' | 'C' | 'D';

export interface LeaderboardEntry {
  rank: number;
  team_id?: string;
  team_name: string;
  points: number;
  total_ms: number;
  is_test?: boolean;
  eliminated?: boolean | null;
  is_adjusted?: boolean;
  is_tied?: boolean;
}

export interface SchemaStatusResponse {
  ok: boolean;
  version: number;
  required_version: number;
  up_to_date: boolean;
  missing_rpcs: string[];
  server_now: string;
}

export interface StaffUserRow {
  user_id: string;
  email: string | null;
  role: 'admin' | 'volunteer';
  active: boolean;
  created_at: string;
}

export interface ClientErrorRow {
  id: number;
  at: string;
  route: string;
  message: string;
  detail: string | null;
}

export interface EventLogRow {
  id: number;
  at: string;
  actor: string;
  action: string;
  detail: Record<string, unknown>;
}

export interface TeamSession {
  session_token: string;
  team_id: string;
  team_name: string;
}

export interface TeamStateResponse {
  ok: boolean;
  error?: string;
  flow_mode?: FlowMode;
  scoring_mode?: ScoringMode;
  base_points?: number;
  speed_bonus_max?: number;
  phase?: GamePhase;
  flow_phase?: FlowPhase;
  current_question_no?: number;
  question_ends_at?: string | null;
  question_started_at?: string | null;
  practice_active?: boolean;
  tiebreak_active?: boolean;
  round_started_at?: string | null;
  round_ends_at?: string | null;
  round_window_minutes?: number;
  phase_ends_at?: string | null;
  question_duration_s?: number;
  reveal_seconds?: number;
  gap_seconds?: number;
  auto_advance?: boolean;
  paused?: boolean;
  paused_remaining_ms?: number | null;
  grace_ms?: number;
  server_now: string;
  team_id?: string;
  team_name?: string;
  team_status?: TeamProgressStatus;
  team_index?: number;
  answered_count?: number;
  my_points?: number | null;
  my_rank?: number | null;
  has_locked?: boolean;
  locked_option?: OptionLetter | null;
  teams_joined?: number;
  active_teams_count?: number;
  teams_locked?: number;
  all_active_locked?: boolean;
  show_leaderboard_to_teams?: boolean;
  show_leaderboard_during_round?: boolean;
  auto_lock_on_timeout?: boolean;
  results_open?: boolean;
  in_tiebreak?: boolean;
  tiebreak_question?: QuestionPayload | null;
  announcement?: string | null;
  final_revealed?: boolean;
  members?: string | null;
  final_result?: {
    final_rank: number | null;
    eliminated: boolean;
    points: number;
  } | null;
}

export interface QuestionPayload {
  question_no: number;
  display_no?: number;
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
  in_transition?: boolean;
  next_starts_at?: string;
  team_index?: number;
  question_ends_at?: string;
  server_now: string;
  question?: QuestionPayload | null;
  my_selected_option?: OptionLetter | null;
  correct_option?: OptionLetter;
  explanation?: string;
  my_points?: number;
}

export interface RoundReviewItem {
  display_no: number;
  question_no: number;
  body: string;
  option_a?: string;
  option_b?: string;
  option_c?: string;
  option_d?: string;
  is_void: boolean;
  selected_option: OptionLetter | null;
  correct_option: OptionLetter;
  explanation: string;
  is_correct: boolean;
  is_unanswered: boolean;
  response_ms: number;
  points: number;
}

export interface MissionBoardRow {
  team_id?: string;
  team_name: string;
  status: TeamProgressStatus;
  progress: number;
  current_index: number;
  points: number | null;
}

export interface SubmitAnswerResponse {
  ok: boolean;
  error?: string;
  status?: 'LOCKED' | 'ALREADY_LOCKED';
  option?: OptionLetter;
  all_active_locked?: boolean;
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
  flow_mode?: FlowMode;
  scoring_mode?: ScoringMode;
  phase: GamePhase;
  flow_phase?: FlowPhase;
  current_question_no: number;
  question_ends_at: string | null;
  practice_active?: boolean;
  tiebreak_active?: boolean;
  round_started_at?: string | null;
  round_ends_at?: string | null;
  round_window_minutes?: number;
  phase_ends_at?: string | null;
  question_duration_s: number;
  reveal_seconds?: number;
  gap_seconds?: number;
  min_open_seconds?: number;
  auto_advance?: boolean;
  early_close_when_all_locked?: boolean;
  paused?: boolean;
  paused_remaining_ms?: number | null;
  show_leaderboard_during_round?: boolean;
  results_open?: boolean;
  announcement?: string | null;
  final_revealed: boolean;
  eliminate_count: number;
  teams_joined: number;
  active_teams_count?: number;
  teams_locked: number;
  all_active_locked?: boolean;
  correct_option: OptionLetter | null;
  option_counts?: Record<OptionLetter, number> | null;
  mission_board?: MissionBoardRow[];
  leaderboard: LeaderboardEntry[];
  server_now: string;
}

export interface AdminTeamRow {
  id: string;
  team_code: string;
  team_name: string;
  members: string | null;
  college?: string | null;
  phone?: string | null;
  checked_in?: boolean;
  status: 'active' | 'removed';
  is_test: boolean;
  online: boolean;
  stuck?: boolean;
  has_session: boolean;
  last_seen_at: string | null;
  tab_leaves: number;
  focus_loss_seconds?: number;
  final_rank: number | null;
  eliminated: boolean | null;
  progress_status?: TeamProgressStatus;
  current_index?: number;
  question_ends_at?: string | null;
  points: number;
  is_adjusted?: boolean;
  rank: number | null;
}

export interface AdminConfig {
  id: number;
  status: 'lobby' | 'question_open' | 'finished';
  flow_mode?: FlowMode;
  scoring_mode?: ScoringMode;
  base_points?: number;
  speed_bonus_max?: number;
  round_window_minutes?: number;
  transition_ms?: number;
  show_leaderboard_during_round?: boolean;
  results_open?: boolean;
  practice_active?: boolean;
  tiebreak_active?: boolean;
  round_started_at?: string | null;
  round_ends_at?: string | null;
  paused_at?: string | null;
  flow_phase?: FlowPhase;
  current_question_no: number;
  question_started_at: string | null;
  question_ends_at: string | null;
  phase_ends_at?: string | null;
  question_duration_s: number;
  reveal_seconds?: number;
  gap_seconds?: number;
  min_open_seconds?: number;
  auto_advance?: boolean;
  early_close_when_all_locked?: boolean;
  paused?: boolean;
  paused_remaining_ms?: number | null;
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
  is_void?: boolean;
}

export interface TiebreakRow {
  team_id: string;
  team_name: string;
  selected_option: OptionLetter | null;
  is_correct: boolean | null;
  submitted_at: string | null;
}

export interface AdminDashboardResponse {
  ok: boolean;
  role?: 'admin' | 'volunteer';
  error?: string;
  server_now: string;
  phase: GamePhase;
  config: AdminConfig;
  announcement?: string | null;
  current_question: AdminQuestionDetail | null;
  not_locked_teams: string[];
  teams: AdminTeamRow[];
  recent_log?: EventLogRow[];
  client_errors?: ClientErrorRow[];
  schema_status?: SchemaStatusResponse;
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
