import type {
  AdminDashboardResponse,
  AdminQuestionDetail,
  AdminTeamRow,
  CurrentQuestionResponse,
  FinalResultResponse,
  GamePhase,
  LeaderboardEntry,
  LeaderboardResponse,
  OptionLetter,
  PublicStateResponse,
  SubmitAnswerResponse,
  TeamStateResponse,
} from './types';
import type { ParsedQuestionRow, ParsedTeamRow } from './csv';

const MOCK_STORAGE_KEY = 'the_instinct_mock_state_v1';

interface MockAnswer {
  team_id: string;
  question_no: number;
  selected_option: OptionLetter;
  submitted_at: string;
  response_ms: number;
  is_correct: boolean;
  points: number;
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
  };
  teams: MockTeam[];
  questions: AdminQuestionDetail[];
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
      current_question_no: 0,
      question_started_at: null,
      question_ends_at: null,
      question_duration_s: 60,
      grace_ms: 1500,
      eliminate_count: 2,
      auto_lock_on_timeout: false,
      show_leaderboard_to_teams: true,
      final_revealed: false,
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
  if (db.config.status === 'lobby') return 'lobby';
  if (db.config.status === 'finished') return 'finished';
  if (db.config.question_ends_at && Date.now() <= Date.parse(db.config.question_ends_at)) {
    return 'open';
  }
  return 'closed';
}

function getClosedCount(db: MockDb): number {
  const phase = getPhase(db);
  if (phase === 'lobby') return 0;
  if (phase === 'open') return Math.max(0, db.config.current_question_no - 1);
  return db.config.current_question_no;
}

function computeLeaderboard(db: MockDb, includeTest = false): LeaderboardEntry[] {
  const closed = getClosedCount(db);
  const rows = db.teams
    .filter((t) => t.status === 'active' && (includeTest || !t.is_test))
    .map((t) => {
      const ans = db.answers.filter((a) => a.team_id === t.id && a.question_no <= closed);
      const points = ans.reduce((sum, a) => sum + a.points, 0);
      const answeredMs = ans.reduce((sum, a) => sum + a.response_ms, 0);
      const missingMs = Math.max(0, closed - ans.length) * 60000;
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
    return a.team_name.localeCompare(b.team_name);
  });

  return rows.map((r, idx) => ({
    rank: r.final_rank ?? idx + 1,
    team_id: r.team_id,
    team_name: r.team_name,
    points: r.points,
    total_ms: r.total_ms,
    is_test: r.is_test,
    eliminated: r.eliminated,
  }));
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

  get_state(token: string): TeamStateResponse {
    const db = loadDb();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    const phase = getPhase(db);
    const closed = getClosedCount(db);
    const lb = computeLeaderboard(db, false);
    const mine = lb.find((e) => e.team_id === team.id);
    const locked = db.answers.find(
      (a) => a.team_id === team.id && a.question_no === db.config.current_question_no
    );
    const myPoints = db.answers
      .filter((a) => a.team_id === team.id && a.question_no <= closed)
      .reduce((s, a) => s + a.points, 0);

    return {
      ok: true,
      phase,
      current_question_no: db.config.current_question_no,
      question_ends_at: db.config.question_ends_at,
      question_duration_s: db.config.question_duration_s,
      grace_ms: db.config.grace_ms,
      server_now: new Date().toISOString(),
      team_id: team.id,
      team_name: team.team_name,
      my_points: myPoints,
      my_rank: mine?.rank ?? null,
      has_locked: Boolean(locked),
      locked_option: locked?.selected_option ?? null,
      teams_joined: db.teams.filter(
        (t) =>
          t.status === 'active' &&
          !t.is_test &&
          t.last_seen_at &&
          Date.now() - Date.parse(t.last_seen_at) < 45000
      ).length,
      show_leaderboard_to_teams: db.config.show_leaderboard_to_teams,
      auto_lock_on_timeout: db.config.auto_lock_on_timeout,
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
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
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
      my_points: ans?.points ?? 0,
    };
  },

  submit_answer(token: string, questionNo: number, option: OptionLetter): SubmitAnswerResponse {
    const db = loadDb();
    const now = Date.now();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date(now).toISOString() };
    if (db.config.status !== 'question_open' || questionNo !== db.config.current_question_no) {
      return { ok: false, error: 'QUESTION_NOT_OPEN', server_now: new Date(now).toISOString() };
    }
    const existing = db.answers.find((a) => a.team_id === team.id && a.question_no === questionNo);
    if (existing) {
      return {
        ok: true,
        status: 'ALREADY_LOCKED',
        option: existing.selected_option,
        server_now: new Date(now).toISOString(),
      };
    }
    const endsAt = Date.parse(db.config.question_ends_at ?? '');
    if (now > endsAt + db.config.grace_ms) {
      return { ok: false, error: 'TIME_EXPIRED', server_now: new Date(now).toISOString() };
    }
    const q = db.questions.find((item) => item.question_no === questionNo);
    if (!q) return { ok: false, error: 'KEY_MISSING', server_now: new Date(now).toISOString() };

    const isCorrect = option === q.correct_option;
    const startedAt = Date.parse(db.config.question_started_at ?? '') || now;
    const responseMs = Math.max(0, Math.min(db.config.question_duration_s * 1000, now - startedAt));
    db.answers.push({
      team_id: team.id,
      question_no: questionNo,
      selected_option: option,
      submitted_at: new Date(now).toISOString(),
      response_ms: responseMs,
      is_correct: isCorrect,
      points: isCorrect ? 10 : 0,
    });
    saveDb(db);
    return { ok: true, status: 'LOCKED', option, server_now: new Date(now).toISOString() };
  },

  get_leaderboard(token: string): LeaderboardResponse {
    const db = loadDb();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    if (!db.config.show_leaderboard_to_teams) {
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

  get_final_result(token: string): FinalResultResponse {
    const db = loadDb();
    const team = db.teams.find((t) => t.session_token === token && t.status === 'active');
    if (!team) return { ok: false, error: 'SESSION_REPLACED', server_now: new Date().toISOString() };
    if (!db.config.final_revealed) {
      return { ok: false, error: 'NOT_REVEALED', server_now: new Date().toISOString() };
    }
    const ans = db.answers.filter((a) => a.team_id === team.id);
    const points = ans.reduce((s, a) => s + a.points, 0);
    const totalMs =
      ans.reduce((s, a) => s + a.response_ms, 0) + Math.max(0, 15 - ans.length) * 60000;
    return {
      ok: true,
      team_name: team.team_name,
      final_rank: team.final_rank,
      eliminated: Boolean(team.eliminated),
      points,
      total_ms: totalMs,
      server_now: new Date().toISOString(),
    };
  },

  get_public_state(): PublicStateResponse {
    const db = loadDb();
    const phase = getPhase(db);
    const q = db.questions.find((item) => item.question_no === db.config.current_question_no);
    const lb = phase === 'closed' || phase === 'finished' ? computeLeaderboard(db, false) : [];
    return {
      ok: true,
      phase,
      current_question_no: db.config.current_question_no,
      question_ends_at: db.config.question_ends_at,
      question_duration_s: db.config.question_duration_s,
      final_revealed: db.config.final_revealed,
      eliminate_count: db.config.eliminate_count,
      teams_joined: db.teams.filter(
        (t) =>
          t.status === 'active' &&
          !t.is_test &&
          t.last_seen_at &&
          Date.now() - Date.parse(t.last_seen_at) < 45000
      ).length,
      teams_locked:
        db.config.current_question_no > 0
          ? db.answers.filter((a) => {
              const t = db.teams.find((tm) => tm.id === a.team_id);
              return (
                a.question_no === db.config.current_question_no &&
                t?.status === 'active' &&
                !t.is_test
              );
            }).length
          : 0,
      correct_option: phase === 'closed' && q ? q.correct_option : null,
      leaderboard: lb.map((e) => ({
        rank: e.rank,
        team_name: e.team_name,
        points: e.points,
        total_ms: e.total_ms,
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
      config: db.config,
      current_question: q,
      not_locked_teams: notLocked,
      teams,
      boundary_tie: boundaryTie,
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
    db.config.current_question_no = questionNo;
    db.config.question_started_at = new Date(now).toISOString();
    db.config.question_ends_at = new Date(now + db.config.question_duration_s * 1000).toISOString();
    db.config.updated_at = new Date(now).toISOString();
    logEvent(db, 'admin:mock', 'OPEN_QUESTION', { question_no: questionNo });
    saveDb(db);
    return { ok: true };
  },

  admin_extend(seconds: number) {
    const db = loadDb();
    if (getPhase(db) !== 'open' || !db.config.question_ends_at) {
      return { ok: false, error: 'NOT_OPEN' };
    }
    const next = Date.parse(db.config.question_ends_at) + seconds * 1000;
    db.config.question_ends_at = new Date(next).toISOString();
    logEvent(db, 'admin:mock', 'EXTEND_TIMER', { seconds });
    saveDb(db);
    return { ok: true };
  },

  admin_end_question() {
    const db = loadDb();
    if (getPhase(db) !== 'open') return { ok: false, error: 'NOT_OPEN' };
    db.config.question_ends_at = new Date().toISOString();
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
    logEvent(db, 'admin:mock', 'FINISH_QUIZ', { total_teams: lb.length, eliminated_count: elim });
    saveDb(db);
    return { ok: true, eliminated_count: elim };
  },

  admin_reveal_final() {
    const db = loadDb();
    if (db.config.status !== 'finished') return { ok: false, error: 'NOT_FINISHED' };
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
    if (opts.show_leaderboard !== undefined)
      db.config.show_leaderboard_to_teams = opts.show_leaderboard;
    if (opts.auto_lock !== undefined) db.config.auto_lock_on_timeout = opts.auto_lock;
    if (opts.duration_s !== undefined) db.config.question_duration_s = opts.duration_s;
    if (opts.eliminate_count !== undefined) db.config.eliminate_count = opts.eliminate_count;
    saveDb(db);
    return { ok: true };
  },

  admin_reset_event(confirm: string) {
    if (confirm !== 'RESET') return { ok: false, error: 'CONFIRM_REQUIRED' };
    const db = loadDb();
    db.answers = [];
    db.teams.forEach((t) => {
      t.final_rank = null;
      t.eliminated = null;
      t.tab_leaves = 0;
    });
    db.config.status = 'lobby';
    db.config.current_question_no = 0;
    db.config.question_started_at = null;
    db.config.question_ends_at = null;
    db.config.final_revealed = false;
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
    let count = 0;
    db.teams
      .filter((t) => t.is_test && t.status === 'active')
      .forEach((t) => {
        if (db.answers.some((a) => a.team_id === t.id && a.question_no === questionNo)) return;
        const opt = opts[Math.floor(Math.random() * 4)];
        const isCorrect = opt === q.correct_option;
        db.answers.push({
          team_id: t.id,
          question_no: questionNo,
          selected_option: opt,
          submitted_at: new Date().toISOString(),
          response_ms: 1000 + Math.floor(Math.random() * 35000),
          is_correct: isCorrect,
          points: isCorrect ? 10 : 0,
        });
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
    saveDb(db);
    return { ok: true, deleted_teams: testIds.size };
  },
};
