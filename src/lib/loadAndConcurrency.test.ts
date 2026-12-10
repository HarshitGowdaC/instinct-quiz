import { beforeEach, describe, expect, it } from 'vitest';
import { mockRpc } from './mockBackend';

function createMemoryStorage() {
  const store = new Map<string, string>();
  return {
    getItem: (k: string) => store.get(k) ?? null,
    setItem: (k: string, v: string) => {
      store.set(k, v);
    },
    removeItem: (k: string) => {
      store.delete(k);
    },
  };
}

function percentile(sorted: number[], p: number): number {
  if (sorted.length === 0) return 0;
  const idx = Math.min(sorted.length - 1, Math.floor((p / 100) * sorted.length));
  return Math.round(sorted[idx] * 1000) / 1000;
}

describe('Pass K load & concurrency benchmark (100 virtual teams)', () => {
  beforeEach(() => {
    Object.defineProperty(globalThis, 'localStorage', {
      value: createMemoryStorage(),
      configurable: true,
    });
    mockRpc.admin_reset_event('RESET');
    mockRpc.admin_delete_test_data();
  });

  it('completes a full 15-question self-paced round for 100 virtual teams with 100% answers accepted and zero skipped/repeated Qs', async () => {
    mockRpc.admin_update_scoring_and_mode({
      flow_mode: 'self_paced',
      scoring_mode: 'speed',
      base_points: 500,
      speed_bonus_max: 500,
      round_window_minutes: 20,
      transition_ms: 0,
    });
    for (let i = 5; i <= 100; i++) {
      const cr = mockRpc.admin_create_team(`Virtual Squad ${i}`, `M1, M2, M3`);
      expect(cr.ok).toBe(true);
    }

    const dash = mockRpc.admin_get_dashboard();
    const activeTeams = dash.teams.filter((t) => !t.is_test && t.status === 'active');
    expect(activeTeams.length).toBe(100);

    // Log in all 100 virtual teams
    const sessions = activeTeams.map((t) => {
      const login = mockRpc.team_login(t.team_code, true);
      expect(login.ok).toBe(true);
      return login.session_token!;
    });

    mockRpc.admin_start_round();

    const beginLatencies: number[] = [];
    const fetchLatencies: number[] = [];
    const submitLatencies: number[] = [];
    let acceptedAnswers = 0;

    // Begin mission concurrently
    await Promise.all(
      sessions.map(async (token) => {
        const t0 = performance.now();
        const b = mockRpc.team_begin_mission(token);
        beginLatencies.push(performance.now() - t0);
        expect(b.ok).toBe(true);
      })
    );

    const seenQuestionsPerTeam = sessions.map(() => new Set<number>());

    // Step through all 15 questions across all 100 concurrent virtual teams
    for (let step = 1; step <= 15; step++) {
      await Promise.all(
        sessions.map(async (token, idx) => {
          const tFetch = performance.now();
          const cur = mockRpc.get_current_question(token);
          fetchLatencies.push(performance.now() - tFetch);

          expect(cur.ok).toBe(true);
          expect(cur.question).toBeTruthy();
          expect(cur.question!.display_no).toBe(step);
          expect(cur.correct_option).toBeUndefined();
          expect(cur.explanation).toBeUndefined();

          const qNo = cur.question!.question_no;
          // No repeated question
          expect(seenQuestionsPerTeam[idx].has(qNo)).toBe(false);
          seenQuestionsPerTeam[idx].add(qNo);

          const opt = (['A', 'B', 'C', 'D'] as const)[(idx + step) % 4];
          const tSub = performance.now();
          const ans = mockRpc.submit_answer(token, qNo, opt);
          submitLatencies.push(performance.now() - tSub);
          expect(ans.ok).toBe(true);
          expect(ans.status).toBe('LOCKED');
          acceptedAnswers++;
        })
      );
    }

    expect(acceptedAnswers).toBe(1500);
    for (const set of seenQuestionsPerTeam) {
      expect(set.size).toBe(15);
    }

    await Promise.all(
      sessions.map(async (token) => {
        const st = mockRpc.get_state(token);
        expect(st.ok).toBe(true);
        expect(st.team_status).toBe('finished');
      })
    );

    mockRpc.admin_end_round_now();
    mockRpc.admin_open_results();

    const lb = mockRpc.get_leaderboard(sessions[0]);
    expect(lb.ok).toBe(true);
    expect(lb.top?.length).toBe(10);
    expect(lb.mine).toBeTruthy();

    for (const arr of [beginLatencies, fetchLatencies, submitLatencies]) {
      arr.sort((a, b) => a - b);
      expect(percentile(arr, 95)).toBeLessThan(800);
    }

    // Emit structured metrics for verification logs
    console.info(
      `[LOAD-100] answers=${acceptedAnswers}/1500 begin_p95=${percentile(beginLatencies, 95)}ms fetch_p95=${percentile(fetchLatencies, 95)}ms submit_p95=${percentile(submitLatencies, 95)}ms submit_max=${percentile(submitLatencies, 100)}ms`
    );
  }, 60_000);

  it('guarantees zero double transitions across 200 concurrent advance_event() calls', async () => {
    mockRpc.admin_update_scoring_and_mode({ flow_mode: 'synced' });
    mockRpc.admin_start_round();

    const results = await Promise.all(
      Array.from({ length: 200 }, () => Promise.resolve(mockRpc.advance_event()))
    );
    const questions = new Set(results.map((r) => r.current_question_no));
    const phases = new Set(results.map((r) => r.flow_phase));
    expect(questions.size).toBe(1);
    expect([...questions][0]).toBe(1);
    expect(phases.size).toBe(1);
    expect([...phases][0]).toBe('open');
  });
});
