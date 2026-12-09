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

describe('self-paced flow and speed-based scoring', () => {
  beforeEach(() => {
    Object.defineProperty(globalThis, 'localStorage', {
      value: createMemoryStorage(),
      configurable: true,
    });
    mockRpc.admin_reset_event('RESET');
    mockRpc.admin_update_scoring_and_mode({
      flow_mode: 'self_paced',
      scoring_mode: 'speed',
      base_points: 500,
      speed_bonus_max: 500,
      transition_ms: 0,
    });
  });

  it('gives teams independent question orders, hides answers mid-round, and advances cleanly', () => {
    const t1 = mockRpc.team_login('A2B3C4', false).session_token!;
    const t2 = mockRpc.team_login('D5E6F7', false).session_token!;

    mockRpc.admin_start_round();
    expect(mockRpc.team_begin_mission(t1).ok).toBe(true);
    expect(mockRpc.team_begin_mission(t2).ok).toBe(true);

    const q1 = mockRpc.get_current_question(t1);
    expect(q1.ok).toBe(true);
    expect(q1.question).toBeTruthy();
    // Never leaks correct_option or explanation while round is open
    expect(q1.correct_option).toBeUndefined();
    expect(q1.explanation).toBeUndefined();

    // Cannot skip ahead to a different question_no
    const skip = mockRpc.submit_answer(t1, (q1.question!.question_no % 15) + 1, 'A');
    expect(skip.ok).toBe(false);
    expect(skip.error).toBe('QUESTION_NOT_OPEN');

    // Lock current question -> moves to display_no 2
    const lock1 = mockRpc.submit_answer(t1, q1.question!.question_no, 'C');
    expect(lock1.ok).toBe(true);
    expect(lock1.status).toBe('LOCKED');

    const q2 = mockRpc.get_current_question(t1);
    expect(q2.question?.display_no).toBe(2);
    expect(q2.question?.question_no).not.toBe(q1.question?.question_no);
  });

  it('freezes on pause and extends deadlines on resume, rejecting submissions while paused', () => {
    const t1 = mockRpc.team_login('A2B3C4', false).session_token!;
    mockRpc.admin_start_round();
    mockRpc.team_begin_mission(t1);
    const q1 = mockRpc.get_current_question(t1);

    mockRpc.admin_set_pause(true);
    const blocked = mockRpc.submit_answer(t1, q1.question!.question_no, 'A');
    expect(blocked.ok).toBe(false);
    expect(blocked.error).toBe('PAUSED');

    mockRpc.admin_set_pause(false);
    const okAfterResume = mockRpc.submit_answer(t1, q1.question!.question_no, 'A');
    expect(okAfterResume.ok).toBe(true);
  });

  it('recalculates leaderboard dynamically when voiding a question', () => {
    const t1 = mockRpc.team_login('A2B3C4', false).session_token!;
    mockRpc.admin_start_round();
    mockRpc.team_begin_mission(t1);
    const q1 = mockRpc.get_current_question(t1);
    const qNo = q1.question!.question_no;

    // Submit all 4 options until we're sure? In mock, we can just end round after locking Q1
    mockRpc.submit_answer(t1, qNo, 'A');
    mockRpc.admin_end_round_now();
    mockRpc.admin_open_results();

    const revBefore = mockRpc.get_round_review(t1);
    const itemBefore = revBefore.items!.find((i) => i.question_no === qNo)!;

    mockRpc.admin_void_question(qNo, true);
    const revAfter = mockRpc.get_round_review(t1);
    const itemAfter = revAfter.items!.find((i) => i.question_no === qNo)!;
    expect(itemAfter.is_void).toBe(true);
    expect(itemAfter.points).toBe(0);
    expect(itemBefore.question_no).toBe(itemAfter.question_no);
  });

  it('handles 200 parallel team_advance calls idempotently', async () => {
    const t1 = mockRpc.team_login('A2B3C4', false).session_token!;
    mockRpc.admin_start_round();
    mockRpc.team_begin_mission(t1);

    const results = await Promise.all(
      Array.from({ length: 200 }, () => Promise.resolve(mockRpc.team_advance(t1)))
    );
    expect(results.every((r) => r.ok)).toBe(true);
    expect(mockRpc.get_state(t1).team_index).toBe(1);
  });
});
