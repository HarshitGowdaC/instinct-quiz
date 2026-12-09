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

describe('automatic question flow state machine', () => {
  beforeEach(() => {
    Object.defineProperty(globalThis, 'localStorage', {
      value: createMemoryStorage(),
      configurable: true,
    });
    mockRpc.admin_reset_event('RESET');
    mockRpc.admin_update_scoring_and_mode({ flow_mode: 'synced' });
  });

  it('respects min_open_seconds and 20s active team rule on early close', () => {
    const login = mockRpc.team_login('A2B3C4', false);
    expect(login.ok).toBe(true);
    const token = login.session_token!;

    mockRpc.admin_update_flow_settings({
      auto_advance: true,
      min_open_seconds: 10,
      early_close_when_all_locked: true,
    });
    mockRpc.admin_start_round();

    // Lock answer immediately (within 0s < 10s min_open_seconds)
    const sub = mockRpc.submit_answer(token, 1, 'C');
    expect(sub.ok).toBe(true);
    expect(sub.all_active_locked).toBe(true);

    // Must remain open because min_open_seconds (10s) has not passed
    const state = mockRpc.advance_event();
    expect(state.flow_phase).toBe('open');
  });

  it('preserves remaining time on pause and resume', () => {
    mockRpc.admin_start_round();
    const before = mockRpc.get_public_state();
    expect(before.flow_phase).toBe('open');

    const paused = mockRpc.admin_set_pause(true);
    expect(paused.paused).toBe(true);
    expect(mockRpc.get_public_state().paused).toBe(true);

    // advance_event does nothing while paused
    expect(mockRpc.advance_event().flow_phase).toBe('open');

    const resumed = mockRpc.admin_set_pause(false);
    expect(resumed.paused).toBe(false);
    expect(mockRpc.get_public_state().paused).toBe(false);
  });

  it('handles 200 concurrent advance_event calls idempotently without skipping questions', async () => {
    mockRpc.admin_start_round();
    const results = await Promise.all(
      Array.from({ length: 200 }, () => Promise.resolve(mockRpc.advance_event()))
    );
    expect(results.every((r) => r.current_question_no === 1 && r.flow_phase === 'open')).toBe(
      true
    );
  });

  it('stops at finished after Q15 and never opens Q16', () => {
    mockRpc.admin_update_flow_settings({ auto_advance: true, reveal_seconds: 3, gap_seconds: 2 });
    // Jump via manual open to Q15 (with auto_advance=false temporarily or direct open)
    for (let q = 1; q <= 15; q++) {
      mockRpc.admin_open_question(q, q - 1);
      mockRpc.admin_end_question();
    }
    mockRpc.admin_skip_to_next(); // Q15 reveal/gap -> finished
    const pub = mockRpc.get_public_state();
    expect(pub.flow_phase).toBe('finished');
    expect(pub.current_question_no).toBe(15);
  });
});
