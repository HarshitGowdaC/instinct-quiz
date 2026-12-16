import { useCallback, useEffect, useRef, useState } from 'react';
import { EmergencyShell } from '../../components/EmergencyShell';
import { Badge, Button, Panel, Toast } from '../../components/ui';
import { formatRpcException, formatTeamError, type FormattedError } from '../../lib/errors';
import { rpc } from '../../lib/rpc';
import { isMockMode, supabase } from '../../lib/supabase';
import { sharedServerClock } from '../../lib/time';
import type {
  CurrentQuestionResponse,
  LeaderboardResponse,
  OptionLetter,
  TeamSession,
  TeamStateResponse,
} from '../../lib/types';
import { useAutoAdvanceDriver } from '../../lib/useAutoAdvanceDriver';
import { BeginMissionScreen } from './BeginMissionScreen';
import { FinishedScreen } from './FinishedScreen';
import { GapScreen } from './GapScreen';
import { LobbyScreen } from './LobbyScreen';
import { LoginScreen } from './LoginScreen';
import { MissionCompleteScreen } from './MissionCompleteScreen';
import { PracticeScreen } from './PracticeScreen';
import { QuestionScreen } from './QuestionScreen';
import { RevealScreen } from './RevealScreen';
import { RulesScreen } from './RulesScreen';
import { TakenOverScreen } from './TakenOverScreen';

const TOKEN_KEY = 'the_instinct_team_token';

export function TeamApp() {
  const [token, setToken] = useState<string | null>(() => {
    try {
      return localStorage.getItem(TOKEN_KEY);
    } catch {
      return null;
    }
  });
  const [sessionReplaced, setSessionReplaced] = useState(false);
  const [forfeitWarning, setForfeitWarning] = useState<string | null>(null);
  const [reconnecting, setReconnecting] = useState(false);
  const [loadError, setLoadError] = useState<FormattedError | null>(null);
  const [retrying, setRetrying] = useState(false);
  const [showRules, setShowRules] = useState(false);
  const [latencyMs, setLatencyMs] = useState<number | null>(null);
  const [state, setState] = useState<TeamStateResponse | null>(null);
  const [questionData, setQuestionData] = useState<CurrentQuestionResponse | null>(null);
  const [questionError, setQuestionError] = useState<FormattedError | null>(null);
  const [leaderboard, setLeaderboard] = useState<LeaderboardResponse | null>(null);
  const [tiebreakBusy, setTiebreakBusy] = useState(false);
  const [tiebreakLockedOpt, setTiebreakLockedOpt] = useState<OptionLetter | null>(null);
  const [tiebreakError, setTiebreakError] = useState<string | null>(null);

  const stateRef = useRef<TeamStateResponse | null>(null);
  stateRef.current = state;
  const lastFetchedQKey = useRef<string>('');
  const hiddenSinceRef = useRef<number | null>(null);
  const fetchTimersRef = useRef<number[]>([]);

  const clearScheduledQuestionFetches = useCallback(() => {
    for (const id of fetchTimersRef.current) window.clearTimeout(id);
    fetchTimersRef.current = [];
  }, []);

  const isPollingPaused = () =>
    document.visibilityState === 'hidden' &&
    hiddenSinceRef.current !== null &&
    Date.now() - hiddenSinceRef.current > 60_000;

  useEffect(() => {
    document.title = 'Instinct · WayOut';
    return () => clearScheduledQuestionFetches();
  }, [clearScheduledQuestionFetches]);

  const handleSessionReplaced = useCallback(() => {
    clearScheduledQuestionFetches();
    lastFetchedQKey.current = '';
    setSessionReplaced(true);
    setState(null);
    setQuestionData(null);
    setQuestionError(null);
    setLeaderboard(null);
    setLoadError(null);
    try {
      localStorage.removeItem(TOKEN_KEY);
    } catch {
      // ignore
    }
    setToken(null);
  }, [clearScheduledQuestionFetches]);

  const fetchState = useCallback(async () => {
    if (!token) return;
    const t0 = performance.now();
    try {
      const res = await rpc.getState(token);
      setLatencyMs(Math.round(performance.now() - t0));
      setReconnecting(false);
      setLoadError(null);
      if (!res.ok) {
        if (res.error === 'SESSION_REPLACED') {
          handleSessionReplaced();
        } else {
          setLoadError(formatTeamError(res.error, false));
        }
        return;
      }

      setState(res);

      if (
        (res.phase === 'lobby' && !res.practice_active) ||
        (res.flow_mode === 'self_paced' && !res.practice_active && res.team_status !== 'in_progress')
      ) {
        lastFetchedQKey.current = '';
        setQuestionData(null);
        setQuestionError(null);
      }
      if (res.phase === 'lobby') {
        setLeaderboard(null);
      }
      if (!res.in_tiebreak) {
        setTiebreakLockedOpt(null);
        setTiebreakError(null);
      }

      const qKey =
        res.practice_active && res.phase === 'lobby'
          ? 'practice:0'
          : res.flow_mode === 'self_paced'
          ? `sp:${res.team_status}:${res.team_index}:${res.question_started_at ?? ''}`
          : `${res.phase}:${res.current_question_no}`;

      const needsQuestion =
        (res.practice_active && res.phase === 'lobby') ||
        (res.flow_mode === 'self_paced' &&
          res.team_status === 'in_progress' &&
          res.phase === 'open' &&
          !res.paused) ||
        (res.flow_mode !== 'self_paced' && (res.phase === 'open' || res.phase === 'closed'));

      if (needsQuestion && lastFetchedQKey.current !== qKey) {
        lastFetchedQKey.current = qKey;
        clearScheduledQuestionFetches();
        // Clear previous question payload immediately so old question/lock never flashes on next Q
        setQuestionData(null);
        setQuestionError(null);

        const jitter =
          res.flow_mode === 'self_paced'
            ? 0
            : res.phase === 'open'
            ? Math.floor(Math.random() * 400)
            : 0;

        const qTimer = window.setTimeout(async () => {
          try {
            const qRes = await rpc.getCurrentQuestion(token);
            if (lastFetchedQKey.current !== qKey) return;
            if (qRes.ok) {
              setQuestionData(qRes);
              setQuestionError(null);
              if (qRes.in_transition && qRes.next_starts_at) {
                const waitMs = Math.max(
                  150,
                  sharedServerClock.getRemainingMs(qRes.next_starts_at) + 60
                );
                const tNext = window.setTimeout(() => {
                  lastFetchedQKey.current = '';
                  void fetchState();
                }, Math.min(waitMs, 5000));
                fetchTimersRef.current.push(tNext);
              }
            } else if (qRes.error === 'SESSION_REPLACED') {
              handleSessionReplaced();
            } else if (qRes.error !== 'PAUSED') {
              lastFetchedQKey.current = '';
              setQuestionError(formatTeamError(qRes.error, false));
            }
          } catch (err) {
            if (lastFetchedQKey.current !== qKey) return;
            lastFetchedQKey.current = '';
            setQuestionError(formatRpcException(err, 'Failed to load scenario.'));
          }
        }, jitter);
        fetchTimersRef.current.push(qTimer);
      }

      const shouldFetchLb =
        (res.flow_mode === 'self_paced' &&
          ((res.phase === 'finished' && (res.results_open || res.final_revealed)) ||
            (res.phase !== 'finished' && res.show_leaderboard_during_round))) ||
        (res.flow_mode !== 'self_paced' &&
          ((res.phase === 'closed' && res.show_leaderboard_to_teams) || res.final_revealed));

      if (shouldFetchLb) {
        try {
          const lbRes = await rpc.getLeaderboard(token);
          if (lbRes.ok) {
            setLeaderboard(lbRes);
          } else if (lbRes.error === 'SESSION_REPLACED') {
            handleSessionReplaced();
          }
        } catch {
          // keep previous leaderboard while background poll retries
        }
      }
    } catch (err) {
      setReconnecting(true);
      if (!stateRef.current) {
        setLoadError(formatRpcException(err, 'Could not reach mission control.'));
      }
    }
  }, [clearScheduledQuestionFetches, handleSessionReplaced, token]);

  useEffect(() => {
    if (!token) return;
    void fetchState();

    let timer: number;
    const scheduleNext = () => {
      const jitter = 3000 + Math.floor(Math.random() * 2000); // 4s +/- 1s fallback
      timer = window.setTimeout(() => {
        if (!isPollingPaused()) {
          void fetchState();
        }
        scheduleNext();
      }, jitter);
    };
    scheduleNext();

    return () => window.clearTimeout(timer);
  }, [fetchState, token]);

  useEffect(() => {
    if (!token || isMockMode || !supabase) return;
    const channel = supabase
      .channel('team-config-watch')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'config' }, () => {
        void fetchState();
      })
      .subscribe();

    return () => {
      void supabase?.removeChannel(channel);
    };
  }, [fetchState, token]);

  useEffect(() => {
    if (!token) return;
    const sendBeat = async () => {
      if (isPollingPaused()) return;
      try {
        const res = await rpc.teamHeartbeat(token);
        if (!res.ok && res.error === 'SESSION_REPLACED') {
          handleSessionReplaced();
        }
      } catch {
        setReconnecting(true);
      }
    };
    void sendBeat();
    const id = window.setInterval(() => void sendBeat(), 10000);
    return () => window.clearInterval(id);
  }, [handleSessionReplaced, token]);

  useEffect(() => {
    if (!token) return;
    const onVis = () => {
      if (document.visibilityState === 'hidden') {
        hiddenSinceRef.current = Date.now();
        void rpc.recordTabLeave(token, 0).catch(() => undefined);
      } else {
        const lostSec = hiddenSinceRef.current
          ? Math.max(1, Math.round((Date.now() - hiddenSinceRef.current) / 1000))
          : 0;
        hiddenSinceRef.current = null;
        if (lostSec > 0) {
          void rpc.recordTabLeave(token, lostSec).catch(() => undefined);
        }
        void fetchState();
      }
    };
    document.addEventListener('visibilitychange', onVis);
    return () => document.removeEventListener('visibilitychange', onVis);
  }, [fetchState, token]);

  useEffect(() => {
    if (state?.phase !== 'open') return;
    const handler = (e: BeforeUnloadEvent) => {
      e.preventDefault();
      e.returnValue = '';
    };
    window.addEventListener('beforeunload', handler);
    return () => window.removeEventListener('beforeunload', handler);
  }, [state?.phase]);

  useEffect(() => {
    if (!token || !('wakeLock' in navigator)) return;
    let cancelled = false;
    let wakeLock: WakeLockSentinel | null = null;
    const acquire = async () => {
      if (document.visibilityState !== 'visible') return;
      try {
        const sentinel = await navigator.wakeLock.request('screen');
        if (cancelled) {
          void sentinel.release().catch(() => undefined);
        } else {
          wakeLock = sentinel;
        }
      } catch {
        // ignore unsupported
      }
    };
    const onVis = () => {
      if (document.visibilityState === 'visible') void acquire();
    };
    void acquire();
    document.addEventListener('visibilitychange', onVis);
    return () => {
      cancelled = true;
      document.removeEventListener('visibilitychange', onVis);
      void wakeLock?.release().catch(() => undefined);
    };
  }, [token]);

  const handleLoginSuccess = (session: TeamSession) => {
    try {
      localStorage.setItem(TOKEN_KEY, session.session_token);
    } catch {
      // ignore
    }
    clearScheduledQuestionFetches();
    setSessionReplaced(false);
    setForfeitWarning(null);
    setLoadError(null);
    lastFetchedQKey.current = '';
    setToken(session.session_token);
  };

  const handleLocked = (opt: OptionLetter, allActiveLocked?: boolean) => {
    setState((prev) =>
      prev
        ? {
            ...prev,
            has_locked: true,
            locked_option: opt,
            all_active_locked: allActiveLocked ?? prev.all_active_locked,
          }
        : prev
    );
    if (stateRef.current?.flow_mode === 'self_paced') {
      lastFetchedQKey.current = '';
      void fetchState();
    }
  };

  const refreshAfterForfeit = useCallback(() => {
    lastFetchedQKey.current = '';
    void fetchState();
  }, [fetchState]);

  useAutoAdvanceDriver({
    enabled: Boolean(token && state?.flow_mode !== 'self_paced' && state?.auto_advance),
    paused: Boolean(state?.paused),
    flowPhase: state?.flow_phase,
    questionNo: state?.current_question_no ?? 0,
    questionEndsAt: state?.question_ends_at,
    phaseEndsAt: state?.phase_ends_at,
    allActiveLocked: state?.all_active_locked,
    onAdvanced: () => void fetchState(),
  });

  const handleTiebreakSubmit = async (opt: OptionLetter) => {
    if (!token || tiebreakBusy || tiebreakLockedOpt) return;
    setTiebreakBusy(true);
    setTiebreakError(null);
    try {
      const res = await rpc.submitTiebreakAnswer(token, opt);
      if (res.ok) {
        setTiebreakLockedOpt(opt);
        void fetchState();
      } else if (res.error === 'SESSION_REPLACED') {
        handleSessionReplaced();
      } else {
        setTiebreakError(formatTeamError(res.error, false).message);
      }
    } catch (err) {
      setTiebreakError(formatRpcException(err, 'Failed to lock tiebreaker answer.').message);
    } finally {
      setTiebreakBusy(false);
    }
  };

  const rightBadge = state?.team_name ? (
    <Badge tone="amber">
      {state.team_name}
      {state.my_points !== null && state.my_points !== undefined
        ? ` · ${state.my_points} PTS`
        : ''}
    </Badge>
  ) : undefined;

  const syncedLockedOpt =
    state?.flow_mode !== 'self_paced' && state?.phase === 'open'
      ? state.locked_option ??
        (questionData?.question?.question_no === state.current_question_no
          ? questionData?.my_selected_option
          : null) ??
        null
      : null;

  return (
    <EmergencyShell participant rightBadge={rightBadge} reconnecting={reconnecting} landing={!token && !sessionReplaced}>
      {token && forfeitWarning && (
        <div className="mb-4 flex flex-wrap items-center gap-2">
          <Toast tone="red" message={forfeitWarning} />
          <Button type="button" size="sm" variant="secondary" onClick={() => setForfeitWarning(null)}>
            Dismiss warning
          </Button>
        </div>
      )}
      {state?.announcement && (
        <div className="mb-3">
          <Toast tone="amber" message={`HOST: ${state.announcement}`} />
        </div>
      )}
      {sessionReplaced ? (
        <TakenOverScreen onTakeOverAgain={() => setSessionReplaced(false)} />
      ) : !token ? (
        <LoginScreen onSuccess={handleLoginSuccess} />
      ) : showRules ? (
        <RulesScreen
          durationS={state?.question_duration_s ?? 60}
          scoringMode={state?.scoring_mode ?? 'speed'}
          basePoints={state?.base_points ?? 500}
          speedBonusMax={state?.speed_bonus_max ?? 500}
          onClose={() => setShowRules(false)}
        />
      ) : !state ? (
        loadError ? (
          <Panel label="CONNECTION ERROR">
            <div className="space-y-4 text-center py-4">
              <p className="text-sm text-[var(--accent-red)] font-bold">
                {loadError.message}
                {loadError.detail ? ` (Details: ${loadError.detail})` : ''}
              </p>
              <Button
                type="button"
                fullWidth
                disabled={retrying}
                onClick={() => {
                  setRetrying(true);
                  void fetchState().finally(() => setRetrying(false));
                }}
              >
                {retrying ? 'RETRYING...' : 'RETRY'}
              </Button>
            </div>
          </Panel>
        ) : (
          <Panel label="CONNECTING">
            <div className="py-8 space-y-3 animate-pulse">
              <div className="h-5 bg-[var(--bg-elevated)] w-2/3 mx-auto" />
              <div className="h-3 bg-[var(--bg-elevated)] w-1/2 mx-auto" />
            </div>
          </Panel>
        )
      ) : state.practice_active && state.phase === 'lobby' ? (
        questionData?.question ? (
          <PracticeScreen
            token={token}
            question={questionData.question}
            onSessionReplaced={handleSessionReplaced}
          />
        ) : (
          <Panel label="LOADING PRACTICE DRILL">
            <div className="py-8 space-y-3 animate-pulse">
              <div className="h-4 bg-[var(--bg-elevated)] w-3/4 mx-auto" />
              <div className="h-4 bg-[var(--bg-elevated)] w-1/2 mx-auto" />
            </div>
          </Panel>
        )
      ) : state.in_tiebreak && state.tiebreak_question ? (
        <Panel
          label="TIEBREAKER SCENARIO"
          rightSlot={
            tiebreakLockedOpt ? (
              <Badge tone="green">LOCKED: {tiebreakLockedOpt}</Badge>
            ) : (
              <Badge tone="red">SUDDEN DEATH</Badge>
            )
          }
        >
          <div className="space-y-4">
            <p className="font-sans-body text-[18px] font-semibold">
              {state.tiebreak_question.body}
            </p>
            {tiebreakError && <Toast tone="red" message={tiebreakError} />}
            <div className="grid grid-cols-1 gap-2">
              {(['A', 'B', 'C', 'D'] as const).map((opt) => {
                const field = `option_${opt.toLowerCase()}` as keyof typeof state.tiebreak_question;
                return (
                  <Button
                    key={opt}
                    type="button"
                    variant={tiebreakLockedOpt === opt ? 'safe' : 'secondary'}
                    disabled={tiebreakBusy || tiebreakLockedOpt !== null}
                    onClick={() => void handleTiebreakSubmit(opt)}
                  >
                    {opt}. {String(state.tiebreak_question?.[field])}
                  </Button>
                );
              })}
            </div>
            {tiebreakLockedOpt && (
              <Toast tone="green" message="Tiebreaker answer locked. Stand by for host decision." />
            )}
          </div>
        </Panel>
      ) : state.flow_mode === 'self_paced' ? (
        state.phase === 'lobby' ? (
          <LobbyScreen
            teamName={state.team_name || 'TEAM'}
            members={state.members}
            teamsJoined={state.teams_joined ?? 0}
            connected={!reconnecting}
            onOpenRules={() => setShowRules(true)}
          />
        ) : state.phase === 'finished' ||
          state.team_status === 'finished' ||
          state.team_status === 'timed_out' ? (
          <MissionCompleteScreen
            token={token}
            teamName={state.team_name || 'TEAM'}
            answeredCount={state.answered_count ?? 0}
            roundFinished={state.phase === 'finished'}
            resultsOpen={Boolean(state.results_open)}
            finalRevealed={Boolean(state.final_revealed)}
            finalRank={state.final_result?.final_rank ?? state.my_rank ?? null}
            eliminated={Boolean(state.final_result?.eliminated)}
            points={state.final_result?.points ?? state.my_points ?? null}
            leaderboardTop={leaderboard?.top ?? []}
            leaderboardMine={leaderboard?.mine ?? null}
            teamId={state.team_id}
            onSessionReplaced={handleSessionReplaced}
          />
        ) : state.team_status === 'not_started' ? (
          <BeginMissionScreen
            token={token}
            teamName={state.team_name || 'TEAM'}
            durationS={state.question_duration_s ?? 60}
            basePoints={state.base_points ?? 500}
            speedBonusMax={state.speed_bonus_max ?? 500}
            scoringMode={state.scoring_mode ?? 'speed'}
            paused={Boolean(state.paused)}
            onStarted={() => {
              lastFetchedQKey.current = '';
              void fetchState();
            }}
            onSessionReplaced={handleSessionReplaced}
          />
        ) : state.paused && !questionData?.question ? (
          <Panel label={`SCENARIO PAUSED // Q${state.team_index ?? 1} OF 15`}>
            <div className="py-8 text-center space-y-3">
              <Badge tone="amber">PAUSED BY HOST</Badge>
              <p className="font-sans-body text-base text-[var(--text-primary)]">
                The quiz is paused by the host. Your timer is frozen — stand by.
              </p>
            </div>
          </Panel>
        ) : questionData?.in_transition ? (
          <Panel label="NEXT SCENARIO">
            <div className="py-10 text-center space-y-2">
              <p className="font-display text-4xl uppercase text-[var(--accent-amber)]">
                Next scenario...
              </p>
              <p className="font-mono-tech text-xs text-[var(--text-muted)]">
                Preparing Question {state.team_index ?? 1} of 15
              </p>
            </div>
          </Panel>
        ) : questionError && !questionData?.question ? (
          <Panel label="SCENARIO LOAD ERROR">
            <div className="space-y-4 text-center py-4">
              <p className="text-sm text-[var(--accent-red)] font-bold">
                {questionError.message}
                {questionError.detail ? ` (Details: ${questionError.detail})` : ''}
              </p>
              <Button
                type="button"
                fullWidth
                onClick={() => {
                  lastFetchedQKey.current = '';
                  setQuestionError(null);
                  void fetchState();
                }}
              >
                RETRY SCENARIO
              </Button>
            </div>
          </Panel>
        ) : (
          <QuestionScreen
            key={`sp:${state.team_index ?? 0}`}
            token={token}
            teamName={state.team_name || 'TEAM'}
            flowMode="self_paced"
            displayNo={state.team_index}
            question={
              questionData?.question?.display_no === state.team_index
                ? questionData?.question ?? null
                : null
            }
            endsAt={state.question_ends_at}
            durationS={state.question_duration_s ?? 60}
            graceMs={state.grace_ms ?? 1500}
            autoLockOnTimeout={Boolean(state.auto_lock_on_timeout)}
            serverLockedOption={null}
            onForfeitWarning={setForfeitWarning}
            onForfeitRecorded={refreshAfterForfeit}
            connected={!reconnecting}
            latencyMs={latencyMs}
            paused={Boolean(state.paused)}
            pausedRemainingMs={state.paused_remaining_ms}
            onLocked={handleLocked}
            onSessionReplaced={handleSessionReplaced}
          />
        )
      ) : state.flow_phase === 'gap' ? (
        <GapScreen
          currentQuestionNo={state.current_question_no ?? 0}
          phaseEndsAt={state.phase_ends_at}
          paused={Boolean(state.paused)}
          pausedRemainingMs={state.paused_remaining_ms}
        />
      ) : state.phase === 'lobby' ? (
        <LobbyScreen
          teamName={state.team_name || 'TEAM'}
          members={state.members}
          teamsJoined={state.teams_joined ?? 0}
          connected={!reconnecting}
          onOpenRules={() => setShowRules(true)}
        />
      ) : state.phase === 'open' ? (
        questionError && !questionData?.question ? (
          <Panel label="SCENARIO LOAD ERROR">
            <div className="space-y-4 text-center py-4">
              <p className="text-sm text-[var(--accent-red)] font-bold">
                {questionError.message}
                {questionError.detail ? ` (Details: ${questionError.detail})` : ''}
              </p>
              <Button
                type="button"
                fullWidth
                onClick={() => {
                  lastFetchedQKey.current = '';
                  setQuestionError(null);
                  void fetchState();
                }}
              >
                RETRY SCENARIO
              </Button>
            </div>
          </Panel>
        ) : (
          <QuestionScreen
            key={`sync:${state.current_question_no ?? 0}`}
            token={token}
            teamName={state.team_name || 'TEAM'}
            question={
              questionData?.question?.question_no === state.current_question_no
                ? questionData?.question ?? null
                : null
            }
            endsAt={state.question_ends_at}
            durationS={state.question_duration_s ?? 60}
            graceMs={state.grace_ms ?? 1500}
            autoLockOnTimeout={Boolean(state.auto_lock_on_timeout)}
            serverLockedOption={syncedLockedOpt}
            serverHasLocked={Boolean(state.has_locked)}
            onForfeitWarning={setForfeitWarning}
            onForfeitRecorded={refreshAfterForfeit}
            connected={!reconnecting}
            latencyMs={latencyMs}
            paused={Boolean(state.paused)}
            pausedRemainingMs={state.paused_remaining_ms}
            teamsLocked={state.teams_locked ?? 0}
            activeTeamsCount={state.active_teams_count ?? state.teams_joined ?? 0}
            onLocked={handleLocked}
            onSessionReplaced={handleSessionReplaced}
          />
        )
      ) : state.phase === 'closed' ? (
        <RevealScreen
          question={
            questionData?.question?.question_no === state.current_question_no
              ? questionData?.question ?? null
              : null
          }
          correctOption={
            questionData?.question?.question_no === state.current_question_no
              ? questionData?.correct_option
              : undefined
          }
          explanation={
            questionData?.question?.question_no === state.current_question_no
              ? questionData?.explanation
              : undefined
          }
          mySelected={
            questionData?.question?.question_no === state.current_question_no
              ? questionData?.my_selected_option ?? state.locked_option
              : state.locked_option
          }
          myPoints={
            questionData?.question?.question_no === state.current_question_no
              ? questionData?.my_points ?? 0
              : 0
          }
          showLeaderboard={Boolean(state.show_leaderboard_to_teams)}
          leaderboardTop={leaderboard?.top ?? []}
          leaderboardMine={leaderboard?.mine ?? null}
          teamId={state.team_id}
          autoAdvance={Boolean(state.auto_advance)}
          phaseEndsAt={state.phase_ends_at}
          paused={Boolean(state.paused)}
          pausedRemainingMs={state.paused_remaining_ms}
        />
      ) : (
        <FinishedScreen
          finalRevealed={Boolean(state.final_revealed)}
          teamName={state.team_name || 'TEAM'}
          finalRank={state.final_result?.final_rank ?? state.my_rank ?? null}
          eliminated={Boolean(state.final_result?.eliminated)}
          points={state.final_result?.points ?? state.my_points ?? null}
        />
      )}
    </EmergencyShell>
  );
}
