import { calculateSpeedPoints } from './scoring';
import type {
  AdminDashboardResponse,
  AdminQuestionDetail,
  AdminTeamRow,
  CurrentQuestionResponse,
  FlowMode,
  FlowPhase,
  GamePhase,
  LeaderboardEntry,
  LeaderboardResponse,
  MissionBoardRow,
  OptionLetter,
  PublicStateResponse,
  RoundReviewItem,
  ScoringMode,
  SubmitAnswerResponse,
  TeamProgressStatus,
  TeamStateResponse,
} from './types';
import type { ParsedQuestionRow, ParsedTeamRow } from './csv';

const MOCK_STORAGE_KEY = 'the_instinct_mock_state_v2';

interface MockAnswer {
  team_id: string;
  question_no: number;
  selected_option: OptionLetter | null;
  submitted_at: string;
  response_ms: number;
  is_correct: boolean;
  is_unanswered?: boolean;
  points: number;
}

interface MockTeamProgress {
  team_id: string;
  question_order: number[];
  current_index: number;
  question_started_at: string | null;
  question_ends_at: string | null;
  extra_ms: number;
  status: TeamProgressStatus;
  started_at: string | null;
  finished_at: string | null;
}

interface MockTeam {
  id: string;
  team_code: string;
  team_name: string;
  members: string | null;
  session_token: string | null;
  last_seen_at: string | null;
  status: 'active' | 'removed';
  final_rank: number | null;
  eliminated: boolean | null;
  tab_leaves: number;
  is_test: boolean;
}

interface MockEventLog {
  id: number;
  at: string;
  actor: string;
  action: string;
  detail: Record<string, unknown>;
}

interface MockDb {
  config: {
    id: number;
    status: 'lobby' | 'question_open' | 'finished';
    flow_mode: FlowMode;
    scoring_mode: ScoringMode;
    base_points: number;
    speed_bonus_max: number;
    round_window_minutes: number;
    transition_ms: number;
    show_leaderboard_during_round: boolean;
    results_open: boolean;
    round_started_at: string | null;
    round_ends_at: string | null;
    paused_at: string | null;
    flow_phase: FlowPhase;
    current_question_no: number;
    question_started_at: string | null;
    question_ends_at: string | null;
    phase_ends_at: string | null;
    question_duration_s: number;
    reveal_seconds: number;
    gap_seconds: number;
    min_open_seconds: number;
    auto_advance: boolean;
    early_close_when_all_locked: boolean;
    paused: boolean;
    paused_remaining_ms: number | null;
    grace_ms: number;
    eliminate_count: number;
    auto_lock_on_timeout: boolean;
    show_leaderboard_to_teams: boolean;
    final_revealed: boolean;
    practice_active: boolean;
    announcement: string | null;
    updated_at: string;
  };
  teams: MockTeam[];
  team_progress: MockTeamProgress[];
  questions: (AdminQuestionDetail & { is_void?: boolean })[];
  answers: MockAnswer[];
  event_log: MockEventLog[];
  admin_signed_in: boolean;
}

const DEFAULT_QUESTIONS: AdminQuestionDetail[] = [
  {
    question_no: 1,
    body: 'A landslide has blocked your bus on a hill road at night. A passenger has a suspected broken leg, and a blind bend lies just behind you. What do you do first?',
    option_a: 'Carry the injured passenger out to open ground.',
    option_b: 'Dig out the door so everyone can leave.',
    option_c: 'Place a warning marker behind the bend, then keep the injured still.',
    option_d: 'Send two people uphill to find help.',
    correct_option: 'C',
    explanation:
      'The biggest immediate risk is another vehicle hitting the bus from the blind bend, and the injured person should not be moved.',
  },
  {
    question_no: 2,
    body: 'An earthquake starts while you sit mid-row in a lecture hall, 10 metres from the exit. What do you do?',
    option_a: 'Drop under a sturdy bench, cover your head and neck, and hold on.',
    option_b: 'Sprint for the exit before the shaking grows.',
    option_c: 'Move to the doorway and brace there.',
    option_d: 'Rush to the staircase to leave the building.',
    correct_option: 'A',
    explanation:
      'Most injuries happen from falling objects and from moving during shaking. Crowded exits and stairs are dangerous.',
  },
  {
    question_no: 3,
    body: 'A nearby tank is leaking chlorine gas and you are in a four-storey building. What is your best move?',
    option_a: 'Go to the basement to shelter.',
    option_b: 'Open all windows to let fresh air in.',
    option_c: 'Run along the road in the direction the wind is blowing.',
    option_d: 'Move to an upper floor, close windows and seal gaps with tape or wet cloth.',
    correct_option: 'D',
    explanation:
      'Chlorine is heavier than air and sinks into low spaces. Upper floors with sealed windows keep the gas out.',
  },
];

function createInitialDb(): MockDb {
  const fullQuestions: AdminQuestionDetail[] = [];
  for (let i = 1; i <= 15; i++) {
    const base = DEFAULT_QUESTIONS[(i - 1) % DEFAULT_QUESTIONS.length];
    fullQuestions.push({
      ...base,
      question_no: i,
      body: i <= 3 ? base.body : `[Q${i}] ${base.body}`,
    });
  }

  return {
    config: {
      id: 1,
      status: 'lobby',
      flow_mode: 'self_paced',
      scoring_mode: 'speed',
      base_points: 500,
      speed_bonus_max: 500,
      round_window_minutes: 20,
      transition_ms: 1500,
      show_leaderboard_during_round: false,
      results_open: false,
      round_started_at: null,
      round_ends_at: null,
      paused_at: null,
      flow_phase: 'lobby',
      current_question_no: 0,
      question_started_at: null,
      question_ends_at: null,
      phase_ends_at: null,
      question_duration_s: 60,
      reveal_seconds: 8,
      gap_seconds: 4,
      min_open_seconds: 10,
      auto_advance: true,
      early_close_when_all_locked: true,
      paused: false,
      paused_remaining_ms: null,
      grace_ms: 1500,
      eliminate_count: 2,
      auto_lock_on_timeout: false,
      show_leaderboard_to_teams: true,
      final_revealed: false,
      practice_active: false,
      announcement: null,
      updated_at: new Date().toISOString(),
    },
    teams: [
      {
        id: '11111111-1111-1111-1111-111111111111',
        team_code: 'A2B3C4',
        team_name: 'Alpha Squad',
        members: 'Aarav, Diya, Kabir',
        session_token: null,
        last_seen_at: null,
        status: 'active',
        final_rank: null,
        eliminated: null,
        tab_leaves: 0,
        is_test: false,
      },
      {
        id: '22222222-2222-2222-2222-222222222222',
        team_code: 'D5E6F7',
        team_name: 'Bravo Unit',
        members: 'Rohan, Meera, Sid',
        session_token: null,
        last_seen_at: null,
        status: 'active',
        final_rank: null,
        eliminated: null,
        tab_leaves: 0,
        is_test: false,
      },
      {
        id: '33333333-3333-3333-3333-333333333333',
        team_code: 'G8H9J2',
        team_name: 'Charlie Rescue',
        members: 'Neha, Dev, Tara',
        session_token: null,
        last_seen_at: null,
        status: 'active',
        final_rank: null,
        eliminated: null,
        tab_leaves: 0,
        is_test: false,
      },
      {
        id: '44444444-4444-4444-4444-444444444444',
        team_code: 'K3M4N5',
        team_name: 'Delta Force',
        members: 'Vikram, Anya, Om',
        session_token: null,
        last_seen_at: null,
        status: 'active',
        final_rank: null,
        eliminated: null,
        tab_leaves: 0,
        is_test: false,
      },
    ],
    team_progress: [],
    questions: fullQuestions,
    answers: [],
    event_log: [],
    admin_signed_in: false,
  };
}

function loadDb(): MockDb {
  try {
    const raw = localStorage.getItem(MOCK_STORAGE_KEY);
    if (!raw) {
      const db = createInitialDb();
      localStorage.setItem(MOCK_STORAGE_KEY, JSON.stringify(db));
      return db;
    }
    return JSON.parse(raw) as MockDb;
  } catch {
    return createInitialDb();
  }
}

function saveDb(db: MockDb): void {
  localStorage.setItem(MOCK_STORAGE_KEY, JSON.stringify(db));
}

function getPhase(db: MockDb): GamePhase {
  if (db.config.flow_phase === 'lobby' || db.config.status === 'lobby') return 'lobby';
  if (db.config.flow_phase === 'finished' || db.config.status === 'finished') return 'finished';
  if (
    db.config.flow_phase === 'open' &&
    (db.config.paused || (db.config.question_ends_at && Date.now() <= Date.parse(db.config.question_ends_at)))
  ) {
    return 'open';
  }
  return 'closed';
}

function getActiveLockSummary(db: MockDb, qNo: number) {
  const active = db.teams.filter(
    (t) =>
      t.status === 'active' &&
      !t.is_test &&
      t.last_seen_at &&
      Date.now() - Date.parse(t.last_seen_at) <= 20000
  );
  const lockedAll =
    qNo > 0
      ? db.answers.filter((a) => {
          const t = db.teams.find((tm) => tm.id === a.team_id);
          return a.question_no === qNo && t?.status === 'active' && !t.is_test;
        }).length
      : 0;
  const lockedActive = active.filter((t) =>
    db.answers.some((a) => a.team_id === t.id && a.question_no === qNo)
  ).length;
  return {
    active_count: active.length,
    locked_count: lockedAll,
    all_active_locked: active.length >= 1 && lockedActive === active.length,
  };
}

function getClosedCount(db: MockDb): number {
  const phase = getPhase(db);
  if (phase === 'lobby') return 0;
  if (phase === 'open') return Math.max(0, db.config.current_question_no - 1);
  return db.config.current_question_no;
}

function genOrder(): number[] {
  const arr = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
  for (let i = arr.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [arr[i], arr[j]] = [arr[j], arr[i]];
  }
  return arr;
}

function ensureProgress(db: MockDb, teamId: string): MockTeamProgress {
  let tp = db.team_progress.find((p) => p.team_id === teamId);
  if (!tp) {
    tp = {
      team_id: teamId,
      question_order: genOrder(),
      current_index: 0,
      question_started_at: null,
      question_ends_at: null,
      extra_ms: 0,
      status: 'not_started',
      started_at: null,
      finished_at: null,
    };
    db.team_progress.push(tp);
  }
  return tp;
}

function finalizeMockRound(db: MockDb) {
  if (db.config.status === 'finished') return;
  recomputeFinishedPlacements(db, true);
  db.config.status = 'finished';
  db.config.flow_phase = 'finished';
  db.config.phase_ends_at = null;
  db.config.paused = false;
  db.config.paused_at = null;
  db.config.paused_remaining_ms = null;
}

function recomputeFinishedPlacements(db: MockDb, force = false) {
  if (!force && (db.config.status !== 'finished' || db.config.final_revealed)) return;
  const lb = computeLeaderboard(db, false);
  const elim = lb.length < db.config.eliminate_count + 1 ? 0 : db.config.eliminate_count;
  const cutoff = lb.length - elim;
  db.teams.forEach((t) => {
    if (t.is_test) {
      t.final_rank = null;
      t.eliminated = null;
    }
  });
  lb.forEach((entry) => {
    const t = db.teams.find((tm) => tm.id === entry.team_id);
    if (t) {
      t.final_rank = entry.rank;
      t.eliminated = elim > 0 && entry.rank > cutoff;
    }
  });
}

function advanceTeamLazy(db: MockDb, teamId: string, now: number) {
  if (
    db.config.flow_mode !== 'self_paced' ||
    db.config.status !== 'question_open' ||
    db.config.paused
  ) {
    return;
  }
  const tp = ensureProgress(db, teamId);
  const durMs = db.config.question_duration_s * 1000;
  const roundEnds = db.config.round_ends_at ? Date.parse(db.config.round_ends_at) : null;

  if (roundEnds !== null && now >= roundEnds) {
    if (tp.status !== 'finished' && tp.status !== 'timed_out') {
      for (let idx = Math.max(1, tp.current_index); idx <= 15; idx++) {
        const qNo = tp.question_order[idx - 1];
        if (!db.answers.some((a) => a.team_id === teamId && a.question_no === qNo)) {
          db.answers.push({
            team_id: teamId,
            question_no: qNo,
            selected_option: null,
            submitted_at: new Date(now).toISOString(),
            response_ms: durMs,
            is_correct: false,
            is_unanswered: true,
            points: 0,
          });
        }
      }
      tp.status = 'timed_out';
      tp.current_index = 16;
      tp.finished_at = new Date(now).toISOString();
    }
  } else if (tp.status === 'in_progress' && tp.current_index >= 1 && tp.current_index <= 15) {
    while (
      tp.status === 'in_progress' &&
      tp.current_index >= 1 &&
      tp.current_index <= 15 &&
      tp.question_ends_at &&
      now > Date.parse(tp.question_ends_at) + db.config.grace_ms
    ) {
      const qNo = tp.question_order[tp.current_index - 1];
      if (!db.answers.some((a) => a.team_id === teamId && a.question_no === qNo)) {
        db.answers.push({
          team_id: teamId,
          question_no: qNo,
          selected_option: null,
          submitted_at: new Date(now).toISOString(),
          response_ms: durMs,
          is_correct: false,
          is_unanswered: true,
          points: 0,
        });
      }
      if (tp.current_index >= 15) {
        tp.status = 'finished';
        tp.current_index = 16;
        tp.finished_at = new Date(now).toISOString();
      } else {
        const nextStart = Date.parse(tp.question_ends_at) + db.config.grace_ms;
        tp.current_index += 1;
        tp.question_started_at = new Date(nextStart).toISOString();
        tp.question_ends_at = new Date(nextStart + durMs).toISOString();
      }
    }
  }

  const activeNonTest = db.teams.filter((t) => t.status === 'active' && !t.is_test);
  const completionCohort =
    activeNonTest.length > 0 ? activeNonTest : db.teams.filter((t) => t.status === 'active');
  if (
    completionCohort.length > 0 &&
    completionCohort.every((t) => {
      const p = db.team_progress.find((pr) => pr.team_id === t.id);
      return p && (p.status === 'finished' || p.status === 'timed_out');
    })
  ) {
    finalizeMockRound(db);
  }
}

function computeLeaderboard(db: MockDb, includeTest = false): LeaderboardEntry[] {
  const closed = getClosedCount(db);
  const durMs = db.config.question_duration_s * 1000;
  const rows = db.teams
    .filter((t) => t.status === 'active' && (includeTest || !t.is_test))
    .map((t) => {
      const ans = db.answers.filter(
        (a) =>
          a.team_id === t.id &&
          (db.config.flow_mode === 'self_paced' || a.question_no <= closed)
      );
      const points = ans.reduce((sum, a) => {
        const q = db.questions.find((qq) => qq.question_no === a.question_no);
        return (
          sum +
          calculateSpeedPoints({
            isCorrect: a.is_correct,
            isVoid: Boolean(q?.is_void),
            isUnanswered: Boolean(a.is_unanswered),
            responseMs: a.response_ms,
            durationMs: durMs,
            scoringMode: db.config.scoring_mode,
            basePoints: db.config.base_points,
            speedBonusMax: db.config.speed_bonus_max,
          })
        );
      }, 0);
      const answeredMs = ans.reduce((sum, a) => sum + a.response_ms, 0);
      const missingMs =
        db.config.flow_mode === 'self_paced' ? 0 : Math.max(0, closed - ans.length) * durMs;
      return {
        team_id: t.id,
        team_name: t.team_name,
        points,
        total_ms: answeredMs + missingMs,
        is_test: t.is_test,
        eliminated: t.eliminated,
        final_rank: t.final_rank,
      };
    });

  rows.sort((a, b) => {
    if (b.points !== a.points) return b.points - a.points;
    if (a.total_ms !== b.total_ms) return a.total_ms - b.total_ms;
    const ra = a.final_rank ?? 999999;
    const rb = b.final_rank ?? 999999;
    if (ra !== rb) return ra - rb;
    return a.team_name.localeCompare(b.team_name);
  });

  return rows.map((r, idx) => {
    const isTied = rows.some(
      (other, oIdx) => oIdx !== idx && other.points === r.points && other.total_ms === r.total_ms
    );
    return {
      rank: idx + 1,
      team_id: r.team_id,
      team_name: r.team_name,
      points: r.points,
      total_ms: r.total_ms,
      is_test: r.is_test,
      eliminated: r.eliminated,
      is_tied: isTied,
    };
  });
}

function normalizeCode(code: string): string {
  return code
    .trim()
    .toUpperCase()
    .replace(/[\s-]+/g, '')
    .replace(/O/g, '0')
    .replace(/[IL]/g, '1');
}

function genCode(): string {
  const alpha = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  let out = '';
  for (let i = 0; i < 6; i++) {
    out += alpha[Math.floor(Math.random() * alpha.length)];
  }
  return out;
}

function logEvent(db: MockDb, actor: string, action: string, detail: Record<string, unknown> = {}) {
  db.event_log.push({
    id: db.event_log.length + 1,
    at: new Date().toISOString(),
    actor,
    action,
    detail,
  });
}

export const mockRpc = {
  team_login(code: string, takeover = false) {
    const db = loadDb();
    const norm = normalizeCode(code);
    const team = db.teams.find((t) => t.team_code === norm && t.status === 'active');
    if (!team) {
      return { ok: false, error: 'INVALID_CODE', server_now: new Date().toISOString() };
    }
    const recent =
      team.session_token &&
      team.last_seen_at &&
      Date.now() - Date.parse(team.last_seen_at) < 45000;
    if (recent && !takeover) {
      return {
        ok: false,
        error: 'ACTIVE_ELSEWHERE',
        team_name: team.team_name,
        server_now: new Date().toISOString(),
      };
    }
    const token = crypto.randomUUID();
    team.session_token = token;
    team.last_seen_at = new Date().toISOString();
    logEvent(db, `team:${team.team_code}`, recent ? 'TEAM_TAKEOVER' : 'TEAM_LOGIN', {
      team_name: team.team_name,
    });
    saveDb(db);
    return {
      ok: true,
      session_token: token,
      team_id: team.id,
      team_name: team.team_name,
      server_now: new Date().toISOString(),
    };
  },

  team_heartbeat(token: string) {
    const db = loadDb();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    team.last_seen_at = new Date().toISOString();
    saveDb(db);
    return {
      ok: true,
      phase: getPhase(db),
      current_question_no: db.config.current_question_no,
      question_ends_at: db.config.question_ends_at,
      final_revealed: db.config.final_revealed,
      show_leaderboard_to_teams: db.config.show_leaderboard_to_teams,
      auto_lock_on_timeout: db.config.auto_lock_on_timeout,
      teams_joined: db.teams.filter(
        (t) =>
          t.status === 'active' &&
          !t.is_test &&
          t.last_seen_at &&
          Date.now() - Date.parse(t.last_seen_at) < 45000
      ).length,
      server_now: new Date().toISOString(),
    };
  },

  record_tab_leave(token: string) {
    const db = loadDb();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    team.tab_leaves += 1;
    saveDb(db);
    return { ok: true, server_now: new Date().toISOString() };
  },

  team_begin_mission(token: string) {
    const db = loadDb();
    const now = Date.now();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date(now).toISOString() };
    if (db.config.flow_mode !== 'self_paced' || db.config.status !== 'question_open') {
      return { ok: false, error: 'ROUND_NOT_ACTIVE', server_now: new Date(now).toISOString() };
    }
    if (db.config.paused) {
      return { ok: false, error: 'PAUSED', server_now: new Date(now).toISOString() };
    }
    const tp = ensureProgress(db, team.id);
    if (tp.status === 'not_started') {
      tp.status = 'in_progress';
      tp.current_index = 1;
      tp.started_at = new Date(now).toISOString();
      tp.question_started_at = new Date(now).toISOString();
      tp.question_ends_at = new Date(now + db.config.question_duration_s * 1000).toISOString();
      saveDb(db);
    }
    return { ok: true, server_now: new Date(now).toISOString() };
  },

  team_advance(token: string) {
    const db = loadDb();
    const now = Date.now();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date(now).toISOString() };
    advanceTeamLazy(db, team.id, now);
    saveDb(db);
    return { ok: true, server_now: new Date(now).toISOString() };
  },

  get_round_review(token: string): { ok: boolean; error?: string; items?: RoundReviewItem[]; server_now: string } {
    const db = loadDb();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    if (db.config.status !== 'finished' || (db.config.flow_mode === 'self_paced' && !db.config.results_open)) {
      return { ok: false, error: 'RESULTS_NOT_OPEN', server_now: new Date().toISOString() };
    }
    const tp = ensureProgress(db, team.id);
    const durMs = db.config.question_duration_s * 1000;
    const items: RoundReviewItem[] = tp.question_order.map((qNo, idx) => {
      const q = db.questions.find((qq) => qq.question_no === qNo)!;
      const a = db.answers.find((aa) => aa.team_id === team.id && aa.question_no === qNo);
      const responseMs = a?.response_ms ?? durMs;
      const isUnanswered = a ? Boolean(a.is_unanswered) : true;
      const isCorrect = a ? a.is_correct : false;
      return {
        display_no: idx + 1,
        question_no: q.question_no,
        body: q.body,
        option_a: q.option_a,
        option_b: q.option_b,
        option_c: q.option_c,
        option_d: q.option_d,
        is_void: Boolean(q.is_void),
        selected_option: a?.selected_option ?? null,
        correct_option: q.correct_option,
        explanation: q.explanation,
        is_correct: isCorrect,
        is_unanswered: isUnanswered,
        response_ms: responseMs,
        points: calculateSpeedPoints({
          isCorrect,
          isVoid: Boolean(q.is_void),
          isUnanswered,
          responseMs,
          durationMs: durMs,
          scoringMode: db.config.scoring_mode,
          basePoints: db.config.base_points,
          speedBonusMax: db.config.speed_bonus_max,
        }),
      };
    });
    return { ok: true, items, server_now: new Date().toISOString() };
  },

  get_state(token: string): TeamStateResponse {
    const db = loadDb();
    const now = Date.now();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    if (db.config.flow_mode === 'self_paced' && db.config.status === 'question_open') {
      advanceTeamLazy(db, team.id, now);
      saveDb(db);
    }
    const tp = ensureProgress(db, team.id);
    const phase = getPhase(db);
    const lb = computeLeaderboard(db, team.is_test);
    const mine = lb.find((e) => e.team_id === team.id);
    const locked = db.answers.find(
      (a) => a.team_id === team.id && a.question_no === db.config.current_question_no
    );
    const myPoints = mine?.points ?? 0;
    const hidePoints =
      db.config.flow_mode === 'self_paced'
        ? (db.config.status === 'question_open' && !db.config.show_leaderboard_during_round) ||
          (db.config.status === 'finished' && !db.config.results_open && !db.config.final_revealed)
        : (!db.config.show_leaderboard_to_teams &&
            (phase === 'open' || phase === 'closed' || (phase === 'finished' && !db.config.final_revealed)));

    const lockSummary = getActiveLockSummary(db, db.config.current_question_no);
    return {
      ok: true,
      flow_mode: db.config.flow_mode,
      scoring_mode: db.config.scoring_mode,
      base_points: db.config.base_points,
      speed_bonus_max: db.config.speed_bonus_max,
      phase,
      flow_phase: db.config.flow_phase,
      current_question_no:
        db.config.flow_mode === 'self_paced' && tp.current_index >= 1 && tp.current_index <= 15
          ? tp.current_index
          : db.config.current_question_no,
      question_ends_at:
        db.config.flow_mode === 'self_paced' ? tp.question_ends_at : db.config.question_ends_at,
      question_started_at:
        db.config.flow_mode === 'self_paced'
          ? tp.question_started_at
          : db.config.question_started_at,
      round_started_at: db.config.round_started_at,
      round_ends_at: db.config.round_ends_at,
      round_window_minutes: db.config.round_window_minutes,
      phase_ends_at: db.config.phase_ends_at,
      question_duration_s: db.config.question_duration_s,
      reveal_seconds: db.config.reveal_seconds,
      gap_seconds: db.config.gap_seconds,
      auto_advance: db.config.auto_advance,
      paused: db.config.paused,
      paused_remaining_ms: db.config.paused_remaining_ms,
      grace_ms: db.config.grace_ms,
      server_now: new Date().toISOString(),
      team_id: team.id,
      team_name: team.team_name,
      team_status: tp.status,
      team_index: tp.current_index,
      answered_count: db.answers.filter((a) => a.team_id === team.id).length,
      my_points: hidePoints ? null : myPoints,
      my_rank: hidePoints ? null : mine?.rank ?? null,
      has_locked: Boolean(locked),
      locked_option: locked?.selected_option ?? null,
      teams_joined: db.teams.filter(
        (t) =>
          t.status === 'active' &&
          !t.is_test &&
          t.last_seen_at &&
          Date.now() - Date.parse(t.last_seen_at) < 45000
      ).length,
      active_teams_count: lockSummary.active_count,
      teams_locked: lockSummary.locked_count,
      all_active_locked: lockSummary.all_active_locked,
      show_leaderboard_to_teams: db.config.show_leaderboard_to_teams,
      show_leaderboard_during_round: db.config.show_leaderboard_during_round,
      auto_lock_on_timeout: db.config.auto_lock_on_timeout,
      practice_active: Boolean(db.config.practice_active),
      announcement: db.config.announcement ?? null,
      results_open: db.config.results_open,
      final_revealed: db.config.final_revealed,
      final_result: db.config.final_revealed
        ? {
            final_rank: team.final_rank ?? mine?.rank ?? null,
            eliminated: Boolean(team.eliminated),
            points: myPoints,
          }
        : null,
    };
  },

  get_current_question(token: string): CurrentQuestionResponse {
    const db = loadDb();
    const now = Date.now();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };

    if (getPhase(db) === 'lobby' && db.config.practice_active) {
      return {
        ok: true,
        phase: 'lobby',
        server_now: new Date().toISOString(),
        question: {
          question_no: 0,
          display_no: 0,
          body: 'A flash flood warning is issued while your team is in a ground-floor classroom. What do you do first?',
          option_a: 'Wait for the water to rise before acting.',
          option_b: 'Move to the highest floor and stay there.',
          option_c: 'Collect your belongings from the lobby.',
          option_d: 'Go outside to check the water level.',
        },
      };
    }

    if (db.config.flow_mode === 'self_paced') {
      if (db.config.status !== 'question_open') {
        return { ok: true, phase: getPhase(db), question: null, server_now: new Date().toISOString() };
      }
      if (db.config.paused) {
        return { ok: false, error: 'PAUSED', server_now: new Date().toISOString() };
      }
      advanceTeamLazy(db, team.id, now);
      saveDb(db);
      const tp = ensureProgress(db, team.id);
      if (tp.status !== 'in_progress' || tp.current_index < 1 || tp.current_index > 15) {
        return { ok: true, phase: 'lobby', question: null, server_now: new Date().toISOString() };
      }
      if (tp.question_started_at && Date.parse(tp.question_started_at) > now) {
        return {
          ok: true,
          phase: 'open',
          in_transition: true,
          next_starts_at: tp.question_started_at,
          team_index: tp.current_index,
          question: null,
          server_now: new Date().toISOString(),
        };
      }
      const realQNo = tp.question_order[tp.current_index - 1];
      const q = db.questions.find((item) => item.question_no === realQNo);
      if (!q) return { ok: false, error: 'QUESTION_NOT_FOUND', server_now: new Date().toISOString() };
      return {
        ok: true,
        phase: 'open',
        in_transition: false,
        team_index: tp.current_index,
        question_ends_at: tp.question_ends_at ?? undefined,
        server_now: new Date().toISOString(),
        question: {
          question_no: q.question_no,
          display_no: tp.current_index,
          body: q.body,
          option_a: q.option_a,
          option_b: q.option_b,
          option_c: q.option_c,
          option_d: q.option_d,
        },
        my_selected_option: null,
      };
    }

    const phase = getPhase(db);
    if ((phase !== 'open' && phase !== 'closed') || db.config.current_question_no < 1) {
      return { ok: true, phase, question: null, server_now: new Date().toISOString() };
    }
    const q = db.questions.find((item) => item.question_no === db.config.current_question_no);
    if (!q) return { ok: false, error: 'QUESTION_NOT_FOUND', server_now: new Date().toISOString() };
    const ans = db.answers.find((a) => a.team_id === team.id && a.question_no === q.question_no);

    if (phase === 'open') {
      return {
        ok: true,
        phase: 'open',
        server_now: new Date().toISOString(),
        question: {
          question_no: q.question_no,
          body: q.body,
          option_a: q.option_a,
          option_b: q.option_b,
          option_c: q.option_c,
          option_d: q.option_d,
        },
        my_selected_option: ans?.selected_option ?? null,
      };
    }

    return {
      ok: true,
      phase: 'closed',
      server_now: new Date().toISOString(),
      question: {
        question_no: q.question_no,
        body: q.body,
        option_a: q.option_a,
        option_b: q.option_b,
        option_c: q.option_c,
        option_d: q.option_d,
      },
      correct_option: q.correct_option,
      explanation: q.explanation,
      my_selected_option: ans?.selected_option ?? null,
      my_points: ans
        ? calculateSpeedPoints({
            isCorrect: ans.is_correct,
            isVoid: Boolean(q.is_void),
            isUnanswered: Boolean(ans.is_unanswered),
            responseMs: ans.response_ms,
            durationMs: db.config.question_duration_s * 1000,
            scoringMode: db.config.scoring_mode,
            basePoints: db.config.base_points,
            speedBonusMax: db.config.speed_bonus_max,
          })
        : 0,
    };
  },

  submit_answer(token: string, questionNo: number, option: OptionLetter | 'SKIP'): SubmitAnswerResponse {
    const selectedOption = option === 'SKIP' ? null : option;
    const db = loadDb();
    const now = Date.now();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date(now).toISOString() };
    if (db.config.paused) {
      return { ok: false, error: 'PAUSED', server_now: new Date(now).toISOString() };
    }
    const durMs = db.config.question_duration_s * 1000;

    if (db.config.flow_mode === 'self_paced') {
      if (db.config.status !== 'question_open') {
        return { ok: false, error: 'QUESTION_NOT_OPEN', server_now: new Date(now).toISOString() };
      }
      advanceTeamLazy(db, team.id, now);
      const tp = ensureProgress(db, team.id);
      if (tp.status !== 'in_progress' || tp.current_index < 1 || tp.current_index > 15) {
        saveDb(db);
        return { ok: false, error: 'QUESTION_NOT_OPEN', server_now: new Date(now).toISOString() };
      }
      if (questionNo !== tp.question_order[tp.current_index - 1]) {
        return { ok: false, error: 'QUESTION_NOT_OPEN', server_now: new Date(now).toISOString() };
      }
      if (tp.question_started_at && now < Date.parse(tp.question_started_at)) {
        return { ok: false, error: 'IN_TRANSITION', server_now: new Date(now).toISOString() };
      }
      const existing = db.answers.find((a) => a.team_id === team.id && a.question_no === questionNo);
      if (existing) {
        return {
          ok: true,
          status: 'ALREADY_LOCKED',
          option: existing.selected_option ?? undefined,
          server_now: new Date(now).toISOString(),
        };
      }
      if (tp.question_ends_at && now > Date.parse(tp.question_ends_at) + db.config.grace_ms) {
        advanceTeamLazy(db, team.id, now);
        saveDb(db);
        return { ok: false, error: 'TIME_EXPIRED', server_now: new Date(now).toISOString() };
      }
      const q = db.questions.find((item) => item.question_no === questionNo);
      if (!q) return { ok: false, error: 'KEY_MISSING', server_now: new Date(now).toISOString() };
      const isCorrect = selectedOption === q.correct_option;
      const startedAt = tp.question_started_at ? Date.parse(tp.question_started_at) : now;
      const responseMs = Math.max(0, Math.min(durMs, now - startedAt));
      const pts = calculateSpeedPoints({
        isCorrect,
        isVoid: Boolean(q.is_void),
        isUnanswered: selectedOption === null,
        responseMs,
        durationMs: durMs,
        scoringMode: db.config.scoring_mode,
        basePoints: db.config.base_points,
        speedBonusMax: db.config.speed_bonus_max,
      });
      db.answers.push({
        team_id: team.id,
        question_no: questionNo,
        selected_option: selectedOption,
        submitted_at: new Date(now).toISOString(),
        response_ms: responseMs,
        is_correct: isCorrect,
        is_unanswered: selectedOption === null,
        points: pts,
      });
      if (tp.current_index >= 15) {
        tp.status = 'finished';
        tp.current_index = 16;
        tp.finished_at = new Date(now).toISOString();
        advanceTeamLazy(db, team.id, now);
      } else {
        const nextStart = now + db.config.transition_ms;
        tp.current_index += 1;
        tp.question_started_at = new Date(nextStart).toISOString();
        tp.question_ends_at = new Date(nextStart + durMs).toISOString();
      }
      saveDb(db);
      return { ok: true, status: 'LOCKED', option: selectedOption ?? undefined, server_now: new Date(now).toISOString() };
    }

    if (
      db.config.status !== 'question_open' ||
      db.config.flow_phase !== 'open' ||
      questionNo !== db.config.current_question_no
    ) {
      return { ok: false, error: 'QUESTION_NOT_OPEN', server_now: new Date(now).toISOString() };
    }
    const existing = db.answers.find((a) => a.team_id === team.id && a.question_no === questionNo);
    if (existing) {
      return {
        ok: true,
        status: 'ALREADY_LOCKED',
        option: existing.selected_option ?? undefined,
        server_now: new Date(now).toISOString(),
      };
    }
    const endsAt = Date.parse(db.config.question_ends_at ?? '');
    if (now > endsAt + db.config.grace_ms) {
      return { ok: false, error: 'TIME_EXPIRED', server_now: new Date(now).toISOString() };
    }
    const q = db.questions.find((item) => item.question_no === questionNo);
    if (!q) return { ok: false, error: 'KEY_MISSING', server_now: new Date(now).toISOString() };

    const isCorrect = selectedOption === q.correct_option;
    const startedAt = Date.parse(db.config.question_started_at ?? '') || now;
    const responseMs = Math.max(0, Math.min(durMs, now - startedAt));
    db.answers.push({
      team_id: team.id,
      question_no: questionNo,
      selected_option: selectedOption,
      submitted_at: new Date(now).toISOString(),
      response_ms: responseMs,
      is_correct: isCorrect,
      is_unanswered: selectedOption === null,
      points: calculateSpeedPoints({
        isCorrect,
        isVoid: Boolean(q.is_void),
        isUnanswered: selectedOption === null,
        responseMs,
        durationMs: durMs,
        scoringMode: db.config.scoring_mode,
        basePoints: db.config.base_points,
        speedBonusMax: db.config.speed_bonus_max,
      }),
    });
    saveDb(db);
    const lockSummary = getActiveLockSummary(db, questionNo);
    return {
      ok: true,
      status: 'LOCKED',
      option: selectedOption ?? undefined,
      all_active_locked: lockSummary.all_active_locked,
      server_now: new Date(now).toISOString(),
    };
  },

  get_leaderboard(token: string): LeaderboardResponse {
    const db = loadDb();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    const hidden =
      (db.config.flow_mode === 'self_paced' &&
        ((db.config.status !== 'finished' && !db.config.show_leaderboard_during_round) ||
          (db.config.status === 'finished' && !db.config.results_open && !db.config.final_revealed))) ||
      (db.config.flow_mode === 'synced' &&
        !db.config.show_leaderboard_to_teams &&
        !db.config.final_revealed);
    if (hidden) {
      return { ok: true, hidden: true, top: [], mine: null, server_now: new Date().toISOString() };
    }
    const all = computeLeaderboard(db, false);
    return {
      ok: true,
      hidden: false,
      top: all.slice(0, 10),
      mine: all.find((e) => e.team_id === team.id) ?? null,
      server_now: new Date().toISOString(),
    };
  },

  get_public_state(): PublicStateResponse {
    const db = loadDb();
    const phase = getPhase(db);
    const q = db.questions.find((item) => item.question_no === db.config.current_question_no);
    const lb =
      phase === 'closed' ||
      phase === 'finished' ||
      (db.config.flow_mode === 'self_paced' && db.config.show_leaderboard_during_round)
        ? computeLeaderboard(db, false)
        : [];
    let optionCounts: Record<OptionLetter, number> | null = null;
    if (phase === 'closed' && db.config.current_question_no > 0) {
      optionCounts = { A: 0, B: 0, C: 0, D: 0 };
      db.answers
        .filter((a) => {
          const t = db.teams.find((tm) => tm.id === a.team_id);
          return (
            a.question_no === db.config.current_question_no &&
            t?.status === 'active' &&
            !t.is_test &&
            a.selected_option !== null
          );
        })
        .forEach((a) => {
          if (a.selected_option) optionCounts![a.selected_option] += 1;
        });
    }
    const lbPublic =
      (db.config.flow_mode === 'synced' && (phase === 'closed' || db.config.final_revealed)) ||
      (db.config.flow_mode === 'self_paced' &&
        db.config.status === 'finished' &&
        (db.config.results_open || db.config.final_revealed))
        ? computeLeaderboard(db, false)
        : [];
    const missionBoard: MissionBoardRow[] =
      db.config.flow_mode === 'self_paced'
        ? db.teams
            .filter((t) => t.status === 'active' && !t.is_test)
            .map((t) => {
              const tp = ensureProgress(db, t.id);
              const progress =
                tp.status === 'finished' || tp.status === 'timed_out'
                  ? 15
                  : tp.current_index >= 1 && tp.current_index <= 15
                  ? tp.current_index - 1
                  : 0;
              const entry =
                db.config.show_leaderboard_during_round ||
                (db.config.status === 'finished' && (db.config.results_open || db.config.final_revealed))
                  ? lb.find((e) => e.team_id === t.id)
                  : undefined;
              return {
                team_id: t.id,
                team_name: t.team_name,
                status: tp.status,
                progress,
                current_index: tp.current_index,
                points: entry ? entry.points : null,
              };
            })
            .sort((a, b) => b.progress - a.progress || a.team_name.localeCompare(b.team_name))
        : [];
    const lockSummary = getActiveLockSummary(db, db.config.current_question_no);
    return {
      ok: true,
      flow_mode: db.config.flow_mode,
      scoring_mode: db.config.scoring_mode,
      phase,
      flow_phase: db.config.flow_phase,
      current_question_no: db.config.current_question_no,
      question_ends_at: db.config.question_ends_at,
      round_started_at: db.config.round_started_at,
      round_ends_at: db.config.round_ends_at,
      round_window_minutes: db.config.round_window_minutes,
      phase_ends_at: db.config.phase_ends_at,
      question_duration_s: db.config.question_duration_s,
      reveal_seconds: db.config.reveal_seconds,
      gap_seconds: db.config.gap_seconds,
      min_open_seconds: db.config.min_open_seconds,
      auto_advance: db.config.auto_advance,
      early_close_when_all_locked: db.config.early_close_when_all_locked,
      paused: db.config.paused,
      paused_remaining_ms: db.config.paused_remaining_ms,
      show_leaderboard_during_round: db.config.show_leaderboard_during_round,
      results_open: db.config.results_open,
      final_revealed: db.config.final_revealed,
      practice_active: Boolean(db.config.practice_active),
      announcement: db.config.announcement ?? null,
      eliminate_count: db.config.eliminate_count,
      teams_joined: db.teams.filter(
        (t) =>
          t.status === 'active' &&
          !t.is_test &&
          t.last_seen_at &&
          Date.now() - Date.parse(t.last_seen_at) < 45000
      ).length,
      active_teams_count: lockSummary.active_count,
      teams_locked: lockSummary.locked_count,
      all_active_locked: lockSummary.all_active_locked,
      correct_option: db.config.flow_mode === 'synced' && phase === 'closed' && q ? q.correct_option : null,
      option_counts: db.config.flow_mode === 'synced' ? optionCounts : null,
      mission_board: missionBoard,
      leaderboard: lbPublic.map((e) => ({
        rank: e.rank,
        team_name: e.team_name,
        points: e.points,
        total_ms: e.total_ms,
        is_tied: e.is_tied,
        eliminated: db.config.final_revealed ? e.eliminated : null,
      })),
      server_now: new Date().toISOString(),
    };
  },

  admin_sign_in() {
    const db = loadDb();
    db.admin_signed_in = true;
    saveDb(db);
    return { ok: true };
  },

  admin_sign_out() {
    const db = loadDb();
    db.admin_signed_in = false;
    saveDb(db);
  },

  admin_is_signed_in() {
    return loadDb().admin_signed_in;
  },

  admin_get_dashboard(): AdminDashboardResponse {
    const db = loadDb();
    const phase = getPhase(db);
    const q = db.questions.find((i) => i.question_no === db.config.current_question_no) ?? null;
    const lbAll = computeLeaderboard(db, true);
    const lbNonTest = computeLeaderboard(db, false);
    const teams: AdminTeamRow[] = db.teams.map((t) => {
      const entry = lbAll.find((e) => e.team_id === t.id);
      const tp = db.team_progress.find((p) => p.team_id === t.id);
      return {
        id: t.id,
        team_code: t.team_code,
        team_name: t.team_name,
        members: t.members,
        status: t.status,
        is_test: t.is_test,
        online: Boolean(
          t.session_token && t.last_seen_at && Date.now() - Date.parse(t.last_seen_at) < 45000
        ),
        has_session: Boolean(t.session_token),
        last_seen_at: t.last_seen_at,
        tab_leaves: t.tab_leaves,
        final_rank: t.final_rank,
        eliminated: t.eliminated,
        progress_status: tp?.status ?? 'not_started',
        current_index: tp?.current_index ?? 0,
        question_ends_at: tp?.question_ends_at ?? null,
        points: entry?.points ?? 0,
        rank: entry?.rank ?? null,
      };
    });

    const notLocked =
      db.config.current_question_no > 0
        ? db.teams
            .filter(
              (t) =>
                t.status === 'active' &&
                !t.is_test &&
                !db.answers.some(
                  (a) => a.team_id === t.id && a.question_no === db.config.current_question_no
                )
            )
            .map((t) => t.team_name)
        : [];

    let boundaryTie: AdminDashboardResponse['boundary_tie'] = null;
    if (
      phase === 'finished' &&
      db.config.eliminate_count > 0 &&
      lbNonTest.length >= db.config.eliminate_count + 1
    ) {
      const adv = lbNonTest[lbNonTest.length - db.config.eliminate_count - 1];
      const elim = lbNonTest[lbNonTest.length - db.config.eliminate_count];
      if (adv.points === elim.points && adv.total_ms === elim.total_ms) {
        boundaryTie = { advancing_team: adv, eliminated_team: elim };
      }
    }

    return {
      ok: true,
      server_now: new Date().toISOString(),
      phase,
      config: { ...db.config, practice_active: Boolean(db.config.practice_active) },
      current_question: q,
      not_locked_teams: notLocked,
      teams,
      boundary_tie: boundaryTie,
      announcement: db.config.announcement ?? null,
      recent_log: [...db.event_log].slice(-50).reverse(),
      health: {
        questions_count: db.questions.length,
        keys_count: db.questions.length,
        active_teams_count: db.teams.filter((t) => t.status === 'active' && !t.is_test).length,
        eliminate_count: db.config.eliminate_count,
        admin_count: 1,
      },
    };
  },

  admin_open_question(questionNo: number, expectedCurrent: number) {
    const db = loadDb();
    const phase = getPhase(db);
    if (db.config.current_question_no !== expectedCurrent) {
      return { ok: false, error: 'STATE_MISMATCH' };
    }
    if (phase !== 'lobby' && phase !== 'closed') {
      return { ok: false, error: 'INVALID_PHASE' };
    }
    const now = Date.now();
    db.config.status = 'question_open';
    db.config.flow_phase = 'open';
    db.config.current_question_no = questionNo;
    db.config.question_started_at = new Date(now).toISOString();
    db.config.question_ends_at = new Date(now + db.config.question_duration_s * 1000).toISOString();
    db.config.phase_ends_at = null;
    db.config.paused = false;
    db.config.paused_remaining_ms = null;
    db.config.updated_at = new Date(now).toISOString();
    logEvent(db, 'admin:mock', 'OPEN_QUESTION', { question_no: questionNo });
    saveDb(db);
    return { ok: true };
  },

  advance_event(): PublicStateResponse {
    const db = loadDb();
    const now = Date.now();
    if (
      db.config.flow_mode !== 'synced' ||
      db.config.paused ||
      !db.config.auto_advance ||
      db.config.flow_phase === 'lobby' ||
      db.config.flow_phase === 'finished'
    ) {
      return this.get_public_state();
    }

    if (db.config.flow_phase === 'open') {
      const endsMs = db.config.question_ends_at ? Date.parse(db.config.question_ends_at) : 0;
      const startedMs = db.config.question_started_at ? Date.parse(db.config.question_started_at) : 0;
      const timerDue = now > endsMs;
      const lockSummary = getActiveLockSummary(db, db.config.current_question_no);
      const earlyDue =
        !timerDue &&
        db.config.early_close_when_all_locked &&
        now >= startedMs + db.config.min_open_seconds * 1000 &&
        lockSummary.all_active_locked;

      if (timerDue || earlyDue) {
        db.config.flow_phase = 'reveal';
        db.config.question_ends_at = new Date(Math.min(endsMs || now, now)).toISOString();
        db.config.phase_ends_at = new Date(now + db.config.reveal_seconds * 1000).toISOString();
        db.config.updated_at = new Date(now).toISOString();
        logEvent(db, 'client:auto', 'AUTO_ADVANCE', {
          from: 'open',
          to: 'reveal',
          question_no: db.config.current_question_no,
        });
        saveDb(db);
      }
    } else if (db.config.flow_phase === 'reveal') {
      const phaseEnds = db.config.phase_ends_at ? Date.parse(db.config.phase_ends_at) : 0;
      if (phaseEnds && now >= phaseEnds) {
        db.config.flow_phase = 'gap';
        db.config.phase_ends_at = new Date(now + db.config.gap_seconds * 1000).toISOString();
        db.config.updated_at = new Date(now).toISOString();
        logEvent(db, 'client:auto', 'AUTO_ADVANCE', {
          from: 'reveal',
          to: 'gap',
          question_no: db.config.current_question_no,
        });
        saveDb(db);
      }
    } else if (db.config.flow_phase === 'gap') {
      const phaseEnds = db.config.phase_ends_at ? Date.parse(db.config.phase_ends_at) : 0;
      if (phaseEnds && now >= phaseEnds) {
        if (db.config.current_question_no >= 15) {
          const lb = computeLeaderboard(db, false);
          const elim = lb.length < db.config.eliminate_count + 1 ? 0 : db.config.eliminate_count;
          const cutoff = lb.length - elim;
          lb.forEach((entry) => {
            const t = db.teams.find((tm) => tm.id === entry.team_id);
            if (t) {
              t.final_rank = entry.rank;
              t.eliminated = elim > 0 && entry.rank > cutoff;
            }
          });
          db.config.status = 'finished';
          db.config.flow_phase = 'finished';
          db.config.phase_ends_at = null;
          db.config.updated_at = new Date(now).toISOString();
          logEvent(db, 'client:auto', 'AUTO_ADVANCE', {
            from: 'gap',
            to: 'finished',
            question_no: 15,
          });
          saveDb(db);
        } else {
          const nextQ = db.config.current_question_no + 1;
          db.config.status = 'question_open';
          db.config.flow_phase = 'open';
          db.config.current_question_no = nextQ;
          db.config.question_started_at = new Date(now).toISOString();
          db.config.question_ends_at = new Date(
            now + db.config.question_duration_s * 1000
          ).toISOString();
          db.config.phase_ends_at = null;
          db.config.updated_at = new Date(now).toISOString();
          logEvent(db, 'client:auto', 'AUTO_ADVANCE', {
            from: 'gap',
            to: 'open',
            question_no: nextQ,
          });
          saveDb(db);
        }
      }
    }
    return this.get_public_state();
  },

  admin_start_round() {
    const db = loadDb();
    if (db.config.flow_phase !== 'lobby' || db.config.status !== 'lobby') {
      return { ok: false, error: 'ALREADY_STARTED' };
    }
    const now = Date.now();
    db.config.practice_active = false;
    if (db.config.flow_mode === 'self_paced') {
      const ends = new Date(now + db.config.round_window_minutes * 60_000).toISOString();
      db.team_progress = db.teams
        .filter((t) => t.status === 'active')
        .map((t) => ({
          team_id: t.id,
          question_order: genOrder(),
          current_index: 0,
          question_started_at: null,
          question_ends_at: null,
          extra_ms: 0,
          status: 'not_started' as const,
          started_at: null,
          finished_at: null,
        }));
      db.config.status = 'question_open';
      db.config.flow_phase = 'open';
      db.config.current_question_no = 1;
      db.config.round_started_at = new Date(now).toISOString();
      db.config.round_ends_at = ends;
      db.config.question_started_at = new Date(now).toISOString();
      db.config.question_ends_at = ends;
      db.config.phase_ends_at = null;
      db.config.paused = false;
      db.config.paused_at = null;
      db.config.paused_remaining_ms = null;
      db.config.results_open = false;
    } else {
      db.config.status = 'question_open';
      db.config.flow_phase = 'open';
      db.config.current_question_no = 1;
      db.config.question_started_at = new Date(now).toISOString();
      db.config.question_ends_at = new Date(now + db.config.question_duration_s * 1000).toISOString();
      db.config.phase_ends_at = null;
      db.config.paused = false;
      db.config.paused_at = null;
      db.config.paused_remaining_ms = null;
    }
    logEvent(db, 'admin:mock', 'START_ROUND', { flow_mode: db.config.flow_mode });
    saveDb(db);
    return { ok: true };
  },

  admin_set_pause(paused: boolean) {
    const db = loadDb();
    const now = Date.now();
    if (paused === db.config.paused) return { ok: true, paused };
    if (db.config.flow_mode === 'self_paced') {
      if (paused) {
        db.config.paused = true;
        db.config.paused_at = new Date(now).toISOString();
      } else {
        const pauseLen = db.config.paused_at ? Math.max(0, now - Date.parse(db.config.paused_at)) : 0;
        db.config.paused = false;
        db.config.paused_at = null;
        if (db.config.round_ends_at) {
          db.config.round_ends_at = new Date(Date.parse(db.config.round_ends_at) + pauseLen).toISOString();
        }
        db.team_progress.forEach((tp) => {
          if (tp.status === 'in_progress') {
            if (tp.question_started_at) {
              tp.question_started_at = new Date(Date.parse(tp.question_started_at) + pauseLen).toISOString();
            }
            if (tp.question_ends_at) {
              tp.question_ends_at = new Date(Date.parse(tp.question_ends_at) + pauseLen).toISOString();
            }
          }
        });
      }
      logEvent(db, 'admin:mock', paused ? 'PAUSE_EVENT' : 'RESUME_EVENT');
      saveDb(db);
      return { ok: true, paused };
    }
    if (paused) {
      let remMs = 0;
      if (db.config.flow_phase === 'open' && db.config.question_ends_at) {
        remMs = Math.max(1000, Date.parse(db.config.question_ends_at) - now);
      } else if (
        (db.config.flow_phase === 'reveal' || db.config.flow_phase === 'gap') &&
        db.config.phase_ends_at
      ) {
        remMs = Math.max(1000, Date.parse(db.config.phase_ends_at) - now);
      }
      db.config.paused = true;
      db.config.paused_remaining_ms = remMs;
    } else {
      const remMs = db.config.paused_remaining_ms ?? 5000;
      db.config.paused = false;
      db.config.paused_remaining_ms = null;
      if (db.config.flow_phase === 'open') {
        db.config.question_ends_at = new Date(now + remMs).toISOString();
      } else if (db.config.flow_phase === 'reveal' || db.config.flow_phase === 'gap') {
        db.config.phase_ends_at = new Date(now + remMs).toISOString();
      }
    }
    logEvent(db, 'admin:mock', paused ? 'PAUSE_EVENT' : 'RESUME_EVENT');
    saveDb(db);
    return { ok: true, paused };
  },

  admin_update_flow_settings(opts: {
    auto_advance?: boolean;
    reveal_seconds?: number;
    gap_seconds?: number;
    min_open_seconds?: number;
    early_close_when_all_locked?: boolean;
  }) {
    const db = loadDb();
    if (opts.auto_advance !== undefined) db.config.auto_advance = opts.auto_advance;
    if (opts.reveal_seconds !== undefined) db.config.reveal_seconds = opts.reveal_seconds;
    if (opts.gap_seconds !== undefined) db.config.gap_seconds = opts.gap_seconds;
    if (opts.min_open_seconds !== undefined) db.config.min_open_seconds = opts.min_open_seconds;
    if (opts.early_close_when_all_locked !== undefined) {
      db.config.early_close_when_all_locked = opts.early_close_when_all_locked;
    }
    saveDb(db);
    return { ok: true };
  },

  admin_skip_to_next() {
    const db = loadDb();
    if (db.config.flow_mode !== 'synced') {
      return { ok: false, error: 'SYNCED_ONLY' };
    }
    const now = Date.now();
    if (db.config.flow_phase === 'open') {
      db.config.flow_phase = 'reveal';
      db.config.question_ends_at = new Date(now).toISOString();
      db.config.phase_ends_at = new Date(now + db.config.reveal_seconds * 1000).toISOString();
      db.config.paused = false;
      db.config.paused_remaining_ms = null;
      saveDb(db);
    } else if (db.config.flow_phase === 'reveal' || db.config.flow_phase === 'gap') {
      if (!db.config.auto_advance) {
        if (db.config.current_question_no >= 15) {
          finalizeMockRound(db);
        } else {
          db.config.status = 'question_open';
          db.config.flow_phase = 'open';
          db.config.current_question_no += 1;
          db.config.question_started_at = new Date(now).toISOString();
          db.config.question_ends_at = new Date(
            now + db.config.question_duration_s * 1000
          ).toISOString();
          db.config.phase_ends_at = null;
          db.config.paused = false;
          db.config.paused_remaining_ms = null;
        }
        saveDb(db);
      } else {
        db.config.flow_phase = 'gap';
        db.config.phase_ends_at = new Date(now).toISOString();
        db.config.paused = false;
        db.config.paused_remaining_ms = null;
        saveDb(db);
        this.advance_event();
      }
    }
    return { ok: true };
  },

  admin_extend(seconds: number) {
    const db = loadDb();
    if (db.config.flow_mode === 'self_paced' && db.config.status === 'question_open') {
      if (db.config.round_ends_at) {
        db.config.round_ends_at = new Date(Date.parse(db.config.round_ends_at) + seconds * 1000).toISOString();
      }
      db.team_progress.forEach((tp) => {
        if (tp.status === 'in_progress' && tp.question_ends_at) {
          tp.question_ends_at = new Date(Date.parse(tp.question_ends_at) + seconds * 1000).toISOString();
          tp.extra_ms += seconds * 1000;
        }
      });
      logEvent(db, 'admin:mock', 'EXTEND_ALL_TEAMS', { seconds });
      saveDb(db);
      return { ok: true };
    }
    if (getPhase(db) !== 'open' || !db.config.question_ends_at) {
      return { ok: false, error: 'NOT_OPEN' };
    }
    const next = Date.parse(db.config.question_ends_at) + seconds * 1000;
    db.config.question_ends_at = new Date(next).toISOString();
    logEvent(db, 'admin:mock', 'EXTEND_TIMER', { seconds });
    saveDb(db);
    return { ok: true };
  },

  admin_extend_team(teamId: string, seconds: number, reason: string) {
    const db = loadDb();
    const tp = db.team_progress.find((p) => p.team_id === teamId && p.status === 'in_progress');
    if (tp && tp.question_ends_at) {
      tp.question_ends_at = new Date(Date.parse(tp.question_ends_at) + seconds * 1000).toISOString();
      tp.extra_ms += seconds * 1000;
    }
    logEvent(db, 'admin:mock', 'EXTEND_TEAM', { team_id: teamId, seconds, reason });
    saveDb(db);
    return { ok: true };
  },

  admin_end_round_now() {
    const db = loadDb();
    if (db.config.status !== 'question_open') {
      return { ok: false, error: 'ROUND_NOT_ACTIVE' };
    }
    const now = Date.now();
    const durMs = db.config.question_duration_s * 1000;
    if (db.config.flow_mode === 'self_paced' && db.config.status === 'question_open') {
      db.teams
        .filter((t) => t.status === 'active')
        .forEach((t) => {
          const tp = ensureProgress(db, t.id);
          if (tp.status === 'not_started' || tp.status === 'in_progress') {
            for (let idx = Math.max(1, tp.current_index); idx <= 15; idx++) {
              const qNo = tp.question_order[idx - 1];
              if (!db.answers.some((a) => a.team_id === t.id && a.question_no === qNo)) {
                db.answers.push({
                  team_id: t.id,
                  question_no: qNo,
                  selected_option: null,
                  submitted_at: new Date(now).toISOString(),
                  response_ms: durMs,
                  is_correct: false,
                  is_unanswered: true,
                  points: 0,
                });
              }
            }
            tp.status = 'timed_out';
            tp.current_index = 16;
            tp.finished_at = new Date(now).toISOString();
          }
        });
    }
    finalizeMockRound(db);
    logEvent(db, 'admin:mock', 'END_ROUND_NOW');
    saveDb(db);
    return { ok: true };
  },

  admin_open_results() {
    const db = loadDb();
    db.config.results_open = true;
    logEvent(db, 'admin:mock', 'OPEN_RESULTS');
    saveDb(db);
    return { ok: true };
  },

  admin_update_scoring_and_mode(opts: {
    flow_mode?: FlowMode;
    scoring_mode?: ScoringMode;
    base_points?: number;
    speed_bonus_max?: number;
    round_window_minutes?: number;
    transition_ms?: number;
    show_leaderboard_during_round?: boolean;
  }) {
    const db = loadDb();
    if (
      (opts.flow_mode || opts.scoring_mode || opts.base_points !== undefined || opts.speed_bonus_max !== undefined) &&
      db.config.status !== 'lobby'
    ) {
      return { ok: false, error: 'ROUND_ALREADY_STARTED' };
    }
    if (opts.flow_mode) db.config.flow_mode = opts.flow_mode;
    if (opts.scoring_mode) db.config.scoring_mode = opts.scoring_mode;
    if (opts.base_points !== undefined) db.config.base_points = opts.base_points;
    if (opts.speed_bonus_max !== undefined) db.config.speed_bonus_max = opts.speed_bonus_max;
    if (opts.round_window_minutes !== undefined) db.config.round_window_minutes = opts.round_window_minutes;
    if (opts.transition_ms !== undefined) db.config.transition_ms = opts.transition_ms;
    if (opts.show_leaderboard_during_round !== undefined) {
      db.config.show_leaderboard_during_round = opts.show_leaderboard_during_round;
    }
    saveDb(db);
    return { ok: true };
  },

  admin_void_question(questionNo: number, isVoid: boolean) {
    const db = loadDb();
    const q = db.questions.find((qq) => qq.question_no === questionNo);
    if (q) q.is_void = isVoid;
    recomputeFinishedPlacements(db);
    saveDb(db);
    return { ok: true };
  },

  admin_end_question() {
    const db = loadDb();
    if (getPhase(db) !== 'open') return { ok: false, error: 'NOT_OPEN' };
    const now = Date.now();
    db.config.question_ends_at = new Date(now).toISOString();
    db.config.flow_phase = 'reveal';
    db.config.phase_ends_at = db.config.auto_advance
      ? new Date(now + db.config.reveal_seconds * 1000).toISOString()
      : null;
    db.config.paused = false;
    db.config.paused_remaining_ms = null;
    logEvent(db, 'admin:mock', 'END_QUESTION', { question_no: db.config.current_question_no });
    saveDb(db);
    return { ok: true };
  },

  admin_finish() {
    const db = loadDb();
    const phase = getPhase(db);
    if (phase === 'finished') return { ok: true, already_finished: true };
    if (!(db.config.current_question_no === 15 && phase === 'closed')) {
      return { ok: false, error: 'Q15_NOT_CLOSED' };
    }
    recomputeFinishedPlacements(db, true);
    const lb = computeLeaderboard(db, false);
    const elim = lb.length < db.config.eliminate_count + 1 ? 0 : db.config.eliminate_count;
    db.config.status = 'finished';
    db.config.flow_phase = 'finished';
    db.config.phase_ends_at = null;
    db.config.paused = false;
    db.config.paused_remaining_ms = null;
    logEvent(db, 'admin:mock', 'FINISH_QUIZ', { total_teams: lb.length, eliminated_count: elim });
    saveDb(db);
    return { ok: true, eliminated_count: elim };
  },

  admin_reveal_final() {
    const db = loadDb();
    if (db.config.status !== 'finished') return { ok: false, error: 'NOT_FINISHED' };
    recomputeFinishedPlacements(db);
    db.config.final_revealed = true;
    logEvent(db, 'admin:mock', 'REVEAL_FINAL');
    saveDb(db);
    return { ok: true };
  },

  admin_set_option(opts: {
    show_leaderboard?: boolean;
    auto_lock?: boolean;
    duration_s?: number;
    eliminate_count?: number;
  }) {
    const db = loadDb();
    if (
      opts.duration_s !== undefined &&
      (!Number.isFinite(opts.duration_s) || opts.duration_s < 10 || opts.duration_s > 600)
    ) {
      return { ok: false, error: 'INVALID_DURATION' };
    }
    if (
      opts.duration_s !== undefined &&
      opts.duration_s !== db.config.question_duration_s &&
      db.config.status !== 'lobby'
    ) {
      return { ok: false, error: 'ROUND_ALREADY_STARTED' };
    }
    if (opts.eliminate_count !== undefined && opts.eliminate_count < 0) {
      return { ok: false, error: 'INVALID_ELIMINATE_COUNT' };
    }
    if (
      opts.eliminate_count !== undefined &&
      opts.eliminate_count !== db.config.eliminate_count &&
      db.config.final_revealed
    ) {
      return { ok: false, error: 'ALREADY_REVEALED' };
    }
    if (opts.show_leaderboard !== undefined)
      db.config.show_leaderboard_to_teams = opts.show_leaderboard;
    if (opts.auto_lock !== undefined) db.config.auto_lock_on_timeout = opts.auto_lock;
    if (opts.duration_s !== undefined) db.config.question_duration_s = opts.duration_s;
    if (opts.eliminate_count !== undefined) db.config.eliminate_count = opts.eliminate_count;
    recomputeFinishedPlacements(db);
    saveDb(db);
    return { ok: true };
  },

  admin_reset_event(confirm: string) {
    const db = loadDb();
    const norm = confirm.trim().toUpperCase();
    const isLive = db.config.status !== 'lobby' || db.config.final_revealed;
    if (isLive ? norm !== 'RESET' && norm !== 'RESET LIVE EVENT' : norm !== 'RESET') {
      return { ok: false, error: 'CONFIRM_REQUIRED' };
    }
    db.answers = [];
    db.team_progress = [];
    db.event_log = [];
    db.questions.forEach((q) => {
      q.is_void = false;
    });
    db.teams.forEach((t) => {
      t.final_rank = null;
      t.eliminated = null;
      t.tab_leaves = 0;
    });
    db.config.status = 'lobby';
    db.config.flow_phase = 'lobby';
    db.config.current_question_no = 0;
    db.config.round_started_at = null;
    db.config.round_ends_at = null;
    db.config.question_started_at = null;
    db.config.question_ends_at = null;
    db.config.phase_ends_at = null;
    db.config.paused = false;
    db.config.paused_at = null;
    db.config.paused_remaining_ms = null;
    db.config.final_revealed = false;
    db.config.results_open = false;
    db.config.practice_active = false;
    db.config.announcement = null;
    db.config.question_duration_s = 60;
    db.config.round_window_minutes = 20;
    db.config.transition_ms = 1500;
    db.config.auto_advance = true;
    db.config.reveal_seconds = 8;
    db.config.gap_seconds = 4;
    db.config.min_open_seconds = 10;
    db.config.early_close_when_all_locked = true;
    logEvent(db, 'admin:mock', 'RESET_EVENT');
    saveDb(db);
    return { ok: true };
  },

  admin_create_team(name: string, members?: string) {
    const db = loadDb();
    const code = genCode();
    db.teams.push({
      id: crypto.randomUUID(),
      team_code: code,
      team_name: name.trim(),
      members: members?.trim() || null,
      session_token: null,
      last_seen_at: null,
      status: 'active',
      final_rank: null,
      eliminated: null,
      tab_leaves: 0,
      is_test: false,
    });
    saveDb(db);
    return { ok: true, team_code: code };
  },

  admin_import_teams(rows: ParsedTeamRow[]) {
    const db = loadDb();
    rows.forEach((r) => {
      db.teams.push({
        id: crypto.randomUUID(),
        team_code: genCode(),
        team_name: r.team_name,
        members: r.members || null,
        session_token: null,
        last_seen_at: null,
        status: 'active',
        final_rank: null,
        eliminated: null,
        tab_leaves: 0,
        is_test: false,
      });
    });
    saveDb(db);
    return { ok: true, created: rows.length };
  },

  admin_update_team(
    id: string,
    teamName: string,
    members?: string,
    _college?: string,
    _phone?: string
  ) {
    void _college;
    void _phone;
    const db = loadDb();
    const t = db.teams.find((tm) => tm.id === id);
    if (!t) return { ok: false, error: 'TEAM_NOT_FOUND' };
    t.team_name = teamName.trim();
    t.members = members?.trim() || null;
    saveDb(db);
    return { ok: true };
  },

  admin_remove_team(id: string) {
    const db = loadDb();
    const t = db.teams.find((tm) => tm.id === id);
    if (t) {
      t.status = 'removed';
      t.session_token = null;
    }
    saveDb(db);
    return { ok: true };
  },

  admin_restore_team(id: string) {
    const db = loadDb();
    const t = db.teams.find((tm) => tm.id === id);
    if (t) t.status = 'active';
    saveDb(db);
    return { ok: true };
  },

  admin_reset_device_lock(id: string) {
    const db = loadDb();
    const t = db.teams.find((tm) => tm.id === id);
    if (t) {
      t.session_token = null;
      t.last_seen_at = null;
    }
    saveDb(db);
    return { ok: true };
  },

  admin_regenerate_code(id: string) {
    const db = loadDb();
    const t = db.teams.find((tm) => tm.id === id);
    const code = genCode();
    if (t) {
      t.team_code = code;
      t.session_token = null;
    }
    saveDb(db);
    return { ok: true, team_code: code };
  },

  admin_import_questions(rows: ParsedQuestionRow[]) {
    const db = loadDb();
    if (db.config.status !== 'lobby' || db.config.current_question_no > 0) {
      return { ok: false, error: 'QUIZ_ALREADY_STARTED' };
    }
    db.questions = rows.map((r) => ({ ...r }));
    saveDb(db);
    return { ok: true, imported: rows.length };
  },

  admin_boundary_override(winnerId: string, loserId: string) {
    const db = loadDb();
    const w = db.teams.find((t) => t.id === winnerId);
    const l = db.teams.find((t) => t.id === loserId);
    if (!w || !l) return { ok: false, error: 'TEAM_NOT_FOUND' };
    const wr = w.final_rank;
    const lr = l.final_rank;
    if (wr && lr && wr > lr) {
      w.final_rank = lr;
      l.final_rank = wr;
    }
    w.eliminated = false;
    l.eliminated = true;
    saveDb(db);
    return { ok: true };
  },

  admin_export_leaderboard(includeTest = false) {
    const db = loadDb();
    return { ok: true, rows: computeLeaderboard(db, includeTest) };
  },

  admin_export_answers(includeTest = false) {
    const db = loadDb();
    const rows = db.answers
      .map((a) => {
        const t = db.teams.find((tm) => tm.id === a.team_id);
        if (!t || (!includeTest && t.is_test)) return null;
        return {
          team_name: t.team_name,
          team_code: t.team_code,
          question_no: a.question_no,
          selected_option: a.selected_option,
          is_correct: a.is_correct,
          points: a.points,
          response_ms: a.response_ms,
          submitted_at: a.submitted_at,
        };
      })
      .filter(Boolean);
    return { ok: true, rows };
  },

  admin_export_event_log() {
    const db = loadDb();
    return { ok: true, rows: db.event_log };
  },

  admin_set_practice(active: boolean) {
    const db = loadDb();
    db.config.practice_active = Boolean(active);
    logEvent(db, 'admin:mock', 'SET_PRACTICE', { active: Boolean(active) });
    saveDb(db);
    return { ok: true };
  },

  submit_practice_answer(token: string, option: OptionLetter) {
    const db = loadDb();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) {
      return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    }
    if (!db.config.practice_active || db.config.status !== 'lobby') {
      return { ok: false, error: 'PRACTICE_NOT_ACTIVE', server_now: new Date().toISOString() };
    }
    return {
      ok: true,
      is_correct: option === 'B',
      correct_option: 'B' as OptionLetter,
      explanation: 'Moving immediately to the highest floor keeps you above rising floodwater.',
      server_now: new Date().toISOString(),
    };
  },

  admin_post_announcement(message: string) {
    const db = loadDb();
    const trimmed = message.trim();
    if (!trimmed || trimmed.length > 140) {
      return { ok: false, error: 'INVALID_ANNOUNCEMENT' };
    }
    db.config.announcement = trimmed;
    logEvent(db, 'admin:mock', 'POST_ANNOUNCEMENT', { message: trimmed });
    saveDb(db);
    return { ok: true };
  },

  admin_clear_announcement() {
    const db = loadDb();
    db.config.announcement = null;
    logEvent(db, 'admin:mock', 'CLEAR_ANNOUNCEMENT');
    saveDb(db);
    return { ok: true };
  },

  admin_create_test_teams(count: number) {
    const db = loadDb();
    const existing = db.teams.filter((t) => t.is_test).length;
    for (let i = 1; i <= count; i++) {
      db.teams.push({
        id: crypto.randomUUID(),
        team_code: genCode(),
        team_name: `TEST ${String(existing + i).padStart(2, '0')}`,
        members: null,
        session_token: crypto.randomUUID(),
        last_seen_at: new Date().toISOString(),
        status: 'active',
        final_rank: null,
        eliminated: null,
        tab_leaves: 0,
        is_test: true,
      });
    }
    saveDb(db);
    return { ok: true, created: count };
  },

  admin_simulate_answers(questionNo: number) {
    const db = loadDb();
    const q = db.questions.find((item) => item.question_no === questionNo);
    if (!q) return { ok: false, error: 'QUESTION_NOT_FOUND' };
    const opts: OptionLetter[] = ['A', 'B', 'C', 'D'];
    const durMs = db.config.question_duration_s * 1000;
    let count = 0;
    db.teams
      .filter((t) => t.is_test && t.status === 'active')
      .forEach((t) => {
        if (!db.answers.some((a) => a.team_id === t.id && a.question_no === questionNo)) {
          const opt = opts[Math.floor(Math.random() * 4)];
          const isCorrect = opt === q.correct_option;
          const responseMs = 1000 + Math.floor(Math.random() * Math.max(1000, durMs - 2000));
          db.answers.push({
            team_id: t.id,
            question_no: questionNo,
            selected_option: opt,
            submitted_at: new Date().toISOString(),
            response_ms: responseMs,
            is_correct: isCorrect,
            is_unanswered: false,
            points: calculateSpeedPoints({
              isCorrect,
              isVoid: Boolean(q.is_void),
              isUnanswered: false,
              responseMs,
              durationMs: durMs,
              scoringMode: db.config.scoring_mode,
              basePoints: db.config.base_points,
              speedBonusMax: db.config.speed_bonus_max,
            }),
          });
        }
        if (db.config.flow_mode === 'self_paced' && db.config.status === 'question_open') {
          const tp = ensureProgress(db, t.id);
          if (questionNo >= 15) {
            tp.status = 'finished';
            tp.current_index = 16;
            tp.finished_at = tp.finished_at ?? new Date().toISOString();
          } else if (tp.status !== 'finished') {
            tp.status = 'in_progress';
            tp.current_index = Math.max(tp.current_index, questionNo + 1);
            tp.question_started_at = tp.question_started_at ?? new Date().toISOString();
            tp.question_ends_at = tp.question_ends_at ?? new Date(Date.now() + durMs).toISOString();
          }
        }
        count++;
      });
    saveDb(db);
    return { ok: true, simulated: count };
  },

  admin_delete_test_data() {
    const db = loadDb();
    const testIds = new Set(db.teams.filter((t) => t.is_test).map((t) => t.id));
    db.teams = db.teams.filter((t) => !t.is_test);
    db.answers = db.answers.filter((a) => !testIds.has(a.team_id));
    db.team_progress = db.team_progress.filter((p) => !testIds.has(p.team_id));
    saveDb(db);
    return { ok: true, deleted_teams: testIds.size };
  },
};
