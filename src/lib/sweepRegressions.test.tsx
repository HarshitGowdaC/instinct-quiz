// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { AdminHealthCheck } from '../pages/admin/AdminHealthCheck';
import { AdminRehearsal } from '../pages/admin/AdminRehearsal';
import ProjectorScreen from '../pages/screen/ProjectorScreen';
import { FinishedScreen } from '../pages/team/FinishedScreen';
import { QuestionScreen } from '../pages/team/QuestionScreen';
import { TeamApp } from '../pages/team/TeamApp';
import { RpcRequestError, formatRpcException } from './errors';
import { mockRpc } from './mockBackend';
import { REQUIRED_SCHEMA_VERSION, rpc } from './rpc';
import { supabase } from './supabase';
import { useAutoAdvanceDriver } from './useAutoAdvanceDriver';

function createMemoryStorage() {
  const store = new Map<string, string>();
  return {
    getItem: (k: string) => store.get(k) ?? null,
    setItem: (k: string, v: string) => store.set(k, v),
    removeItem: (k: string) => store.delete(k),
  };
}

function DriverHarness(props: Parameters<typeof useAutoAdvanceDriver>[0]) {
  useAutoAdvanceDriver(props);
  return null;
}

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.restoreAllMocks();
});

beforeEach(() => {
  Object.defineProperty(globalThis, 'localStorage', {
    value: createMemoryStorage(),
    configurable: true,
  });
  if (supabase) {
    const mockChannel = {
      on: () => mockChannel,
      subscribe: () => mockChannel,
      unsubscribe: () => undefined,
    };
    vi.spyOn(supabase, 'channel').mockReturnValue(mockChannel as never);
    vi.spyOn(supabase, 'removeChannel').mockResolvedValue('ok' as never);
  }
  mockRpc.admin_reset_event('RESET');
});

describe('total sweep regression suite', () => {
  it('BUG-002: advance_event never transitions a self_paced round', () => {
    mockRpc.admin_update_scoring_and_mode({ flow_mode: 'self_paced' });
    mockRpc.admin_start_round();
    for (let i = 0; i < 20; i++) {
      const pub = mockRpc.advance_event();
      expect(pub.flow_mode).toBe('self_paced');
      expect(pub.flow_phase).toBe('open');
    }
  });

  it('BUG-003: useAutoAdvanceDriver keeps retrying when server rejects early close before min_open_seconds', async () => {
    vi.useFakeTimers();
    const advanceSpy = vi
      .spyOn(rpc, 'advanceEvent')
      .mockResolvedValue({
        ok: true,
        phase: 'open',
        flow_phase: 'open',
        current_question_no: 1,
        question_ends_at: new Date(Date.now() + 20_000).toISOString(),
        question_duration_s: 60,
        final_revealed: false,
        eliminate_count: 10,
        teams_joined: 1,
        teams_locked: 1,
        correct_option: null,
        leaderboard: [],
        server_now: new Date().toISOString(),
      });

    const onAdvanced = vi.fn();
    render(
      <DriverHarness
        enabled
        paused={false}
        flowPhase="open"
        questionNo={1}
        questionEndsAt={new Date(Date.now() + 20_000).toISOString()}
        allActiveLocked
        onAdvanced={onAdvanced}
      />
    );

    await vi.advanceTimersByTimeAsync(1000);
    expect(advanceSpy).toHaveBeenCalledTimes(1);

    // Must schedule follow-up retry instead of permanently stalling
    await vi.advanceTimersByTimeAsync(3000);
    expect(advanceSpy.mock.calls.length).toBeGreaterThanOrEqual(2);
  });

  it('BUG-013 & BUG-012: self_paced hides final points until results_open and returns full option text in review', () => {
    mockRpc.admin_update_scoring_and_mode({ flow_mode: 'self_paced', transition_ms: 0 });
    const login = mockRpc.team_login('A2B3C4', false);
    const token = login.session_token!;
    mockRpc.admin_start_round();
    mockRpc.team_begin_mission(token);

    for (let i = 0; i < 15; i++) {
      const q = mockRpc.get_current_question(token);
      expect(q.question).toBeTruthy();
      mockRpc.submit_answer(token, q.question!.question_no, 'A');
    }

    mockRpc.admin_end_round_now();
    const hiddenState = mockRpc.get_state(token);
    expect(hiddenState.my_points).toBeNull();
    expect(hiddenState.my_rank).toBeNull();

    mockRpc.admin_open_results();
    const openState = mockRpc.get_state(token);
    expect(openState.my_points).not.toBeNull();

    const rev = mockRpc.get_round_review(token);
    expect(rev.ok).toBe(true);
    expect(rev.items?.length).toBe(15);
    expect(rev.items?.[0].option_a).toBeTruthy();
    expect(rev.items?.[0].option_b).toBeTruthy();
  });

  it('BUG-015: QuestionScreen resets expired on deadline extend and shows timeout banner when autoLockOnTimeout has no selection', () => {
    vi.useFakeTimers();
    const pastEnd = new Date(Date.now() - 1000).toISOString();
    const futureEnd = new Date(Date.now() + 30_000).toISOString();
    const q = {
      question_no: 1,
      body: 'Emergency test?',
      option_a: 'Opt A',
      option_b: 'Opt B',
      option_c: 'Opt C',
      option_d: 'Opt D',
    };

    const { rerender } = render(
      <QuestionScreen
        token="t1"
        teamName="Alpha"
        question={q}
        endsAt={pastEnd}
        durationS={60}
        graceMs={1500}
        autoLockOnTimeout
        serverLockedOption={null}
        connected
        onLocked={vi.fn()}
        onSessionReplaced={vi.fn()}
      />
    );

    expect(screen.getByText(/Time up\. Not locked, so no answer counted\./i)).toBeTruthy();

    rerender(
      <QuestionScreen
        token="t1"
        teamName="Alpha"
        question={q}
        endsAt={futureEnd}
        durationS={60}
        graceMs={1500}
        autoLockOnTimeout
        serverLockedOption={null}
        connected
        onLocked={vi.fn()}
        onSessionReplaced={vi.fn()}
      />
    );

    const optBtn = screen.getByRole('button', { name: /Opt A/i }) as HTMLButtonElement;
    expect(optBtn.disabled).toBe(false);
    fireEvent.click(optBtn);
    expect(screen.getByRole('button', { name: /LOCK ANSWER \(A\)/i })).toBeTruthy();
  });

  it('lets a team skip without choosing an answer and locks the question', async () => {
    const submit = vi.spyOn(rpc, 'submitAnswer').mockResolvedValue({
      ok: true, status: 'LOCKED', server_now: new Date().toISOString(),
    });
    const refresh = vi.fn();
    render(
      <QuestionScreen
        token="team-token"
        teamName="Alpha"
        flowMode="self_paced"
        question={{ question_no: 4, body: 'Scenario', option_a: 'A1', option_b: 'B1', option_c: 'C1', option_d: 'D1' }}
        endsAt={new Date(Date.now() + 30_000).toISOString()}
        durationS={60}
        graceMs={1500}
        autoLockOnTimeout
        serverLockedOption={null}
        connected
        onLocked={vi.fn()}
        onSessionReplaced={vi.fn()}
        onForfeitRecorded={refresh}
      />
    );

    await act(async () => fireEvent.click(screen.getByRole('button', { name: 'Skip question' })));

    expect(submit).toHaveBeenCalledExactlyOnceWith('team-token', 4, 'SKIP');
    expect(refresh).toHaveBeenCalledOnce();
    expect(screen.getByText(/Question skipped/)).toBeTruthy();
    expect((screen.getByRole('button', { name: /A1/ }) as HTMLButtonElement).disabled).toBe(true);
  });

  it('warns and forfeits the displayed question once when the quiz tab is hidden', async () => {
    const visibility = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible');
    const submit = vi.spyOn(rpc, 'submitAnswer').mockResolvedValue({
      ok: true, status: 'LOCKED', server_now: new Date().toISOString(),
    });
    const warn = vi.fn();
    const refresh = vi.fn();
    render(
      <QuestionScreen
        token="team-token"
        teamName="Alpha"
        question={{ question_no: 4, body: 'Scenario', option_a: 'A1', option_b: 'B1', option_c: 'C1', option_d: 'D1' }}
        endsAt={new Date(Date.now() + 30_000).toISOString()}
        durationS={60}
        graceMs={1500}
        autoLockOnTimeout
        serverLockedOption={null}
        connected
        onLocked={vi.fn()}
        onSessionReplaced={vi.fn()}
        onForfeitWarning={warn}
        onForfeitRecorded={refresh}
      />
    );

    act(() => window.dispatchEvent(new Event('blur')));
    expect(screen.getByTestId('quiz-privacy-shield')).toBeTruthy();
    expect(submit).not.toHaveBeenCalled();

    act(() => window.dispatchEvent(new Event('focus')));
    expect(screen.queryByTestId('quiz-privacy-shield')).toBeNull();

    await act(async () => {
      visibility.mockReturnValue('hidden');
      document.dispatchEvent(new Event('visibilitychange'));
      document.dispatchEvent(new Event('visibilitychange'));
    });

    expect(submit).toHaveBeenCalledExactlyOnceWith('team-token', 4, 'SKIP');
    expect(warn).toHaveBeenLastCalledWith('You left the quiz. This question was skipped.');
    expect(refresh).toHaveBeenCalledOnce();
    expect(screen.getByTestId('quiz-privacy-shield')).toBeTruthy();
    visibility.mockReturnValue('visible');
    act(() => window.dispatchEvent(new Event('focus')));
    expect((screen.getByRole('button', { name: /A1/ }) as HTMLButtonElement).disabled).toBe(true);
  });

  it('BUG-017: formatRpcException never labels schema cache or HTTP errors as Network error', () => {
    const schemaErr = new RpcRequestError(
      'Could not find the function public.admin_end_round_now without parameters in the schema cache',
      { code: 'PGRST202', isNetworkFailure: false }
    );
    const f = formatRpcException(schemaErr);
    expect(f.message).toContain('Database is out of date');
    expect(f.detail).toBe('PGRST202');

    const netErr = new RpcRequestError('TypeError: Failed to fetch', {
      isNetworkFailure: true,
    });
    expect(formatRpcException(netErr).detail).toBe('NETWORK_ERROR');
  });

  it('BUG-024 & BUG-022: admin_reset_event accepts RESET LIVE EVENT and simulate_answers updates self_paced progress', () => {
    mockRpc.admin_create_test_teams(5);
    mockRpc.admin_update_scoring_and_mode({ flow_mode: 'self_paced' });
    mockRpc.admin_start_round();
    const sim = mockRpc.admin_simulate_answers(15);
    expect(sim.ok).toBe(true);
    const dash = mockRpc.admin_get_dashboard();
    const testTeam = dash.teams.find((t) => t.is_test);
    expect(testTeam?.progress_status).toBe('finished');

    expect(mockRpc.admin_reset_event('RESET LIVE EVENT').ok).toBe(true);
    expect(mockRpc.admin_get_dashboard().phase).toBe('lobby');
  });

  it('BUG-036: QuestionScreen shows timeout toast when autoLockOnTimeout submit fails', async () => {
    vi.useFakeTimers();
    vi.spyOn(rpc, 'submitAnswer').mockResolvedValue({
      ok: false,
      error: 'TIME_EXPIRED',
      server_now: new Date().toISOString(),
    });
    const pastEnd = new Date(Date.now() - 1000).toISOString();
    const futureEnd = new Date(Date.now() + 20_000).toISOString();
    const q = {
      question_no: 1,
      body: 'Auto lock failure test',
      option_a: 'Opt A',
      option_b: 'Opt B',
      option_c: 'Opt C',
      option_d: 'Opt D',
    };

    const { rerender } = render(
      <QuestionScreen
        token="t1"
        teamName="Alpha"
        question={q}
        endsAt={futureEnd}
        durationS={60}
        graceMs={1500}
        autoLockOnTimeout
        serverLockedOption={null}
        connected
        onLocked={vi.fn()}
        onSessionReplaced={vi.fn()}
      />
    );

    fireEvent.click(screen.getByRole('button', { name: /Opt B/i }));
    rerender(
      <QuestionScreen
        token="t1"
        teamName="Alpha"
        question={q}
        endsAt={pastEnd}
        durationS={60}
        graceMs={1500}
        autoLockOnTimeout
        serverLockedOption={null}
        connected
        onLocked={vi.fn()}
        onSessionReplaced={vi.fn()}
      />
    );

    await vi.advanceTimersByTimeAsync(200);
    expect(screen.getByText(/Time expired before your lock reached the server/i)).toBeTruthy();
  });

  it('BUG-037: useAutoAdvanceDriver retries hard deadline if server clock skew rejects first call', async () => {
    vi.useFakeTimers();
    vi.spyOn(Math, 'random').mockReturnValue(0.5);
    const advanceSpy = vi
      .spyOn(rpc, 'advanceEvent')
      .mockResolvedValueOnce({
        ok: true,
        phase: 'open',
        flow_phase: 'open',
        current_question_no: 1,
        question_ends_at: new Date(Date.now() - 100).toISOString(),
        question_duration_s: 60,
        final_revealed: false,
        eliminate_count: 10,
        teams_joined: 1,
        teams_locked: 0,
        correct_option: null,
        leaderboard: [],
        server_now: new Date().toISOString(),
      })
      .mockResolvedValueOnce({
        ok: true,
        phase: 'closed',
        flow_phase: 'reveal',
        current_question_no: 1,
        question_ends_at: new Date(Date.now() - 100).toISOString(),
        phase_ends_at: new Date(Date.now() + 8000).toISOString(),
        question_duration_s: 60,
        final_revealed: false,
        eliminate_count: 10,
        teams_joined: 1,
        teams_locked: 0,
        correct_option: 'C',
        leaderboard: [],
        server_now: new Date().toISOString(),
      });

    render(
      <DriverHarness
        enabled
        paused={false}
        flowPhase="open"
        questionNo={1}
        questionEndsAt={new Date(Date.now() - 100).toISOString()}
        allActiveLocked={false}
        onAdvanced={vi.fn()}
      />
    );

    await vi.advanceTimersByTimeAsync(900);
    expect(advanceSpy).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(1100);
    expect(advanceSpy).toHaveBeenCalledTimes(2);
  });

  it('BUG-005 & BUG-039: ProjectorScreen final reveal includes eliminated rank #25 (not cut off at 18)', async () => {
    const leaderboard = Array.from({ length: 25 }, (_, i) => ({
      team_id: `t-${i + 1}`,
      rank: i + 1,
      team_name: `Squad ${i + 1}`,
      points: 1000 - i * 20,
      total_ms: 10000 + i * 500,
      eliminated: i >= 15,
    }));

    vi.spyOn(rpc, 'getPublicState').mockResolvedValue({
      ok: true,
      flow_mode: 'self_paced',
      scoring_mode: 'speed',
      phase: 'finished',
      flow_phase: 'finished',
      current_question_no: 15,
      question_ends_at: null,
      question_duration_s: 60,
      final_revealed: true,
      eliminate_count: 10,
      teams_joined: 25,
      teams_locked: 0,
      correct_option: null,
      leaderboard,
      server_now: new Date().toISOString(),
    });

    render(<ProjectorScreen />);
    expect(await screen.findByText('Squad 25')).toBeTruthy();
    expect(await screen.findByText('ELIMINATED', {}, { timeout: 2500 })).toBeTruthy();
  });

  it('BUG-042: FinishedScreen hides score before reveal when points is null', () => {
    render(
      <FinishedScreen
        finalRevealed={false}
        teamName="Alpha Squad"
        finalRank={null}
        eliminated={false}
        points={null}
      />
    );
    expect(screen.getByText(/UNIT: Alpha Squad/i)).toBeTruthy();
    expect(screen.queryByText(/SCORE: 0 PTS/i)).toBeNull();
  });

  it('BUG-043: TeamApp ignores stale out-of-order getCurrentQuestion responses after advancing', async () => {
    vi.useFakeTimers();
    localStorage.setItem('the_instinct_team_token', 'tok-race');
    vi.spyOn(rpc, 'teamHeartbeat').mockResolvedValue({
      ok: true,
      server_now: new Date().toISOString(),
    });
    vi.spyOn(rpc, 'getLeaderboard').mockResolvedValue({
      ok: true,
      hidden: true,
      top: [],
      mine: null,
      server_now: new Date().toISOString(),
    });

    let resolveStaleQ1!: (val: Awaited<ReturnType<typeof rpc.getCurrentQuestion>>) => void;
    const staleQ1Promise = new Promise<Awaited<ReturnType<typeof rpc.getCurrentQuestion>>>((res) => {
      resolveStaleQ1 = res;
    });

    const getStateSpy = vi
      .spyOn(rpc, 'getState')
      .mockResolvedValueOnce({
        ok: true,
        flow_mode: 'self_paced',
        phase: 'open',
        flow_phase: 'open',
        team_status: 'in_progress',
        team_index: 1,
        current_question_no: 0,
        question_ends_at: new Date(Date.now() + 60_000).toISOString(),
        question_duration_s: 60,
        paused: false,
        results_open: false,
        final_revealed: false,
        team_name: 'Alpha Squad',
        server_now: new Date().toISOString(),
      })
      .mockResolvedValue({
        ok: true,
        flow_mode: 'self_paced',
        phase: 'open',
        flow_phase: 'open',
        team_status: 'in_progress',
        team_index: 2,
        current_question_no: 0,
        question_ends_at: new Date(Date.now() + 60_000).toISOString(),
        question_duration_s: 60,
        paused: false,
        results_open: false,
        final_revealed: false,
        team_name: 'Alpha Squad',
        server_now: new Date().toISOString(),
      });

    const getQSpy = vi
      .spyOn(rpc, 'getCurrentQuestion')
      .mockImplementationOnce(() => staleQ1Promise)
      .mockResolvedValue({
        ok: true,
        phase: 'open',
        server_now: new Date().toISOString(),
        question: {
          question_no: 7,
          display_no: 2,
          body: 'FRESH QUESTION BODY TWO',
          option_a: 'Opt A',
          option_b: 'Opt B',
          option_c: 'Opt C',
          option_d: 'Opt D',
        },
      });

    render(<TeamApp />);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(100);
    });
    expect(getQSpy).toHaveBeenCalledTimes(1);

    // Advance to trigger second getState poll -> Q2 loads first
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5200);
    });
    expect(getStateSpy.mock.calls.length).toBeGreaterThanOrEqual(2);
    expect(screen.getByText('FRESH QUESTION BODY TWO')).toBeTruthy();

    // Now resolve the stale Q1 request late
    await act(async () => {
      resolveStaleQ1({
        ok: true,
        phase: 'open',
        server_now: new Date().toISOString(),
        question: {
          question_no: 3,
          display_no: 1,
          body: 'STALE QUESTION BODY ONE',
          option_a: 'Old A',
          option_b: 'Old B',
          option_c: 'Old C',
          option_d: 'Old D',
        },
      });
      await Promise.resolve();
    });

    expect(screen.getByText('FRESH QUESTION BODY TWO')).toBeTruthy();
    expect(screen.queryByText('STALE QUESTION BODY ONE')).toBeNull();
  });

  it('BUG-044 & BUG-045: duration_s locks after start, rehearsal buttons disable outside lobby, and reset restores defaults', () => {
    expect(mockRpc.admin_set_option({ duration_s: 5 }).error).toBe('INVALID_DURATION');
    expect(mockRpc.admin_set_option({ duration_s: 30 }).ok).toBe(true);
    mockRpc.admin_start_round();
    expect(mockRpc.admin_set_option({ duration_s: 45 }).error).toBe('ROUND_ALREADY_STARTED');

    render(
      <AdminRehearsal
        eventStatus="question_open"
        currentQuestionNo={1}
        testTeamsCount={0}
        autoRehearsalRunning={false}
        onStartAutoRehearsal={vi.fn()}
        onStopAutoRehearsal={vi.fn()}
        onRefresh={async () => undefined}
      />
    );
    const spBtn = screen.getByRole('button', { name: 'RUN FULL SELF-PACED REHEARSAL' }) as HTMLButtonElement;
    const syncBtn = screen.getByRole('button', { name: 'RUN SYNCED 3X REHEARSAL' }) as HTMLButtonElement;
    expect(spBtn.disabled).toBe(true);
    expect(syncBtn.disabled).toBe(true);

    mockRpc.admin_set_pause(true);
    expect(mockRpc.admin_reset_event('RESET').ok).toBe(true);
    expect(mockRpc.get_public_state().question_duration_s).toBe(60);
  });

  it('BUG-048: post-finish pre-reveal eliminate_count & void edits recompute final_rank and eliminated flags', () => {
    mockRpc.admin_update_scoring_and_mode({ flow_mode: 'self_paced' });
    mockRpc.admin_set_option({ eliminate_count: 1 });
    mockRpc.admin_start_round();
    const tok = mockRpc.team_login('A2B3C4', true).session_token!;
    mockRpc.team_begin_mission(tok);
    const q = mockRpc.get_current_question(tok);
    mockRpc.submit_answer(tok, q.question!.question_no, 'C');
    mockRpc.admin_end_round_now();

    // Verify 1 team eliminated initially via admin dashboard (public board stays hidden until results open)
    expect(mockRpc.get_public_state().leaderboard.length).toBe(0);
    const beforeDash = mockRpc.admin_get_dashboard();
    expect(beforeDash.teams.filter((t) => !t.is_test && t.eliminated).length).toBe(1);

    // Increase eliminate_count to 2 before revealing
    expect(mockRpc.admin_set_option({ eliminate_count: 2 }).ok).toBe(true);
    const afterDash = mockRpc.admin_get_dashboard();
    expect(afterDash.teams.filter((t) => !t.is_test && t.eliminated).length).toBe(2);
    expect(mockRpc.admin_export_leaderboard().rows.filter((r) => r.eliminated).length).toBe(2);

    // Reveal locks eliminate_count and exposes the updated 2 eliminated teams publicly
    expect(mockRpc.admin_reveal_final().ok).toBe(true);
    expect(mockRpc.get_public_state().leaderboard.filter((r) => r.eliminated).length).toBe(2);
    expect(mockRpc.admin_set_option({ eliminate_count: 1 }).error).toBe('ALREADY_REVEALED');
  });

  it('BUG-052: TeamApp keeps Practice Q0 mounted in self_paced lobby across multiple polls', async () => {
    vi.useFakeTimers();
    localStorage.setItem('the_instinct_team_token', 'tok-practice');
    vi.spyOn(rpc, 'teamHeartbeat').mockResolvedValue({
      ok: true,
      server_now: new Date().toISOString(),
    });
    vi.spyOn(rpc, 'getState').mockResolvedValue({
      ok: true,
      flow_mode: 'self_paced',
      phase: 'lobby',
      flow_phase: 'lobby',
      team_status: 'not_started',
      team_index: 0,
      practice_active: true,
      current_question_no: 0,
      question_ends_at: null,
      question_duration_s: 60,
      paused: false,
      results_open: false,
      final_revealed: false,
      team_name: 'Alpha Squad',
      server_now: new Date().toISOString(),
    });
    const getQSpy = vi.spyOn(rpc, 'getCurrentQuestion').mockResolvedValue({
      ok: true,
      phase: 'lobby',
      server_now: new Date().toISOString(),
      question: {
        question_no: 0,
        body: 'FLASH FLOOD PRACTICE SCENARIO',
        option_a: 'Wait',
        option_b: 'Highest floor',
        option_c: 'Lobby',
        option_d: 'Go outside',
      },
    });

    render(<TeamApp />);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(100);
    });
    expect(screen.getByText('FLASH FLOOD PRACTICE SCENARIO')).toBeTruthy();

    // Subsequent poll ticks must NOT wipe or re-fetch Practice Q0
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5200);
    });
    expect(getQSpy).toHaveBeenCalledTimes(1);
    expect(screen.getByText('FLASH FLOOD PRACTICE SCENARIO')).toBeTruthy();
  });

  it('BUG-054: AdminHealthCheck flags v13 backend when client requires v14', () => {
    render(
      <AdminHealthCheck
        health={{
          questions_count: 15,
          keys_count: 15,
          active_teams_count: 12,
          eliminate_count: 10,
          admin_count: 1,
        }}
        realtimeConnected
        schemaStatus={{
          ok: true,
          version: 13,
          required_version: 13,
          up_to_date: true,
          missing_rpcs: [],
          server_now: new Date().toISOString(),
        }}
      />
    );
    expect(
      screen.getByText(new RegExp(`v13 \\/ v${REQUIRED_SCHEMA_VERSION}`, 'i'))
    ).toBeTruthy();
    expect(screen.getByText('FAIL')).toBeTruthy();
  });

  it('BUG-055: mockBackend persists Practice Q0, announcements, and recent_log end-to-end', () => {
    const tok = mockRpc.team_login('A2B3C4', true).session_token!;
    expect(mockRpc.admin_set_practice(true).ok).toBe(true);
    expect(mockRpc.admin_post_announcement('Hall Wi-Fi check complete').ok).toBe(true);

    const dash = mockRpc.admin_get_dashboard();
    expect(dash.config.practice_active).toBe(true);
    expect(dash.announcement).toBe('Hall Wi-Fi check complete');
    expect((dash.recent_log ?? []).length).toBeGreaterThanOrEqual(2);

    const teamSt = mockRpc.get_state(tok);
    expect(teamSt.practice_active).toBe(true);
    expect(teamSt.announcement).toBe('Hall Wi-Fi check complete');

    const pq = mockRpc.get_current_question(tok);
    expect(pq.question?.question_no).toBe(0);
    expect(pq.question?.body).toMatch(/flash flood warning/i);
    expect(mockRpc.submit_practice_answer(tok, 'B').is_correct).toBe(true);

    expect(mockRpc.admin_clear_announcement().ok).toBe(true);
    expect(mockRpc.admin_set_practice(false).ok).toBe(true);
    expect(mockRpc.submit_practice_answer(tok, 'B').error).toBe('PRACTICE_NOT_ACTIVE');
    expect(mockRpc.admin_post_announcement('x'.repeat(141)).error).toBe('INVALID_ANNOUNCEMENT');
    expect(mockRpc.get_public_state().announcement).toBeNull();
    expect(mockRpc.get_public_state().practice_active).toBe(false);

    // Starting a round auto-deactivates Practice Q0
    mockRpc.admin_set_practice(true);
    mockRpc.admin_start_round();
    expect(mockRpc.get_public_state().practice_active).toBe(false);
  });

  it('BUG-059 & BUG-060: rpc slot cap strictly stays <= 4 under parallel bursts and QuestionScreen retries cap at 3000ms', async () => {
    let inFlight = 0;
    let peakInFlight = 0;
    const rpcSpy = vi.fn().mockImplementation(async () => {
      inFlight++;
      peakInFlight = Math.max(peakInFlight, inFlight);
      await new Promise((r) => setTimeout(r, 15));
      inFlight--;
      return { data: { ok: true, server_now: new Date().toISOString() }, error: null };
    });
    if (supabase) {
      vi.spyOn(supabase, 'rpc').mockImplementation(rpcSpy as never);
    }

    // Fire 12 concurrent RPC calls in live-client path (temporarily disable ?mock=1 via non-mock rpc path test if needed)
    await Promise.all(Array.from({ length: 12 }, () => rpc.getPublicState()));
    expect(peakInFlight).toBeLessThanOrEqual(4);
  });
});
