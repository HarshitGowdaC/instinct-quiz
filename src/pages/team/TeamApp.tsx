import { useCallback, useEffect, useRef, useState } from 'react';
import { EmergencyShell } from '../../components/EmergencyShell';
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
import { FinishedScreen } from './FinishedScreen';
import { LobbyScreen } from './LobbyScreen';
import { LoginScreen } from './LoginScreen';
import { QuestionScreen } from './QuestionScreen';
import { RevealScreen } from './RevealScreen';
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
  const [reconnecting, setReconnecting] = useState(false);
  const [state, setState] = useState<TeamStateResponse | null>(null);
  const [questionData, setQuestionData] = useState<CurrentQuestionResponse | null>(null);
  const [leaderboard, setLeaderboard] = useState<LeaderboardResponse | null>(null);
  const lastFetchedQKey = useRef<string>('');

  const handleSessionReplaced = useCallback(() => {
    setSessionReplaced(true);
    try {
      localStorage.removeItem(TOKEN_KEY);
    } catch {
      // ignore
    }
    setToken(null);
  }, []);

  const fetchState = useCallback(async () => {
    if (!token) return;
    try {
      const res = await rpc.getState(token);
      setReconnecting(false);
      if (!res.ok) {
        if (res.error === 'SESSION_REPLACED') {
          handleSessionReplaced();
        }
        return;
      }
      setState(res);

      const qKey = `${res.phase}:${res.current_question_no}`;
      if ((res.phase === 'open' || res.phase === 'closed') && lastFetchedQKey.current !== qKey) {
        lastFetchedQKey.current = qKey;
        // 0-400ms random jitter to avoid thundering herd on question open
        const jitter = res.phase === 'open' ? Math.floor(Math.random() * 400) : 0;
        window.setTimeout(async () => {
          try {
            const qRes = await rpc.getCurrentQuestion(token);
            if (qRes.ok) {
              setQuestionData(qRes);
            } else if (qRes.error === 'SESSION_REPLACED') {
              handleSessionReplaced();
            }
          } catch {
            lastFetchedQKey.current = '';
          }
        }, jitter);
      }

      if (res.phase === 'closed' && res.show_leaderboard_to_teams) {
        try {
          const lbRes = await rpc.getLeaderboard(token);
          if (lbRes.ok) setLeaderboard(lbRes);
        } catch {
          // ignore transient error
        }
      }
    } catch {
      setReconnecting(true);
    }
  }, [handleSessionReplaced, token]);

  // Initial load + adaptive polling fallback (4s +/- 1s jitter, paused in last 5s)
  useEffect(() => {
    if (!token) return;
    void fetchState();

    let timer: number;
    const scheduleNext = () => {
      const jitter = 3000 + Math.floor(Math.random() * 2000);
      timer = window.setTimeout(() => {
        const rem = sharedServerClock.getRemainingMs(state?.question_ends_at);
        const inLast5s = state?.phase === 'open' && rem > 0 && rem <= 5000;
        if (!inLast5s) {
          void fetchState();
        }
        scheduleNext();
      }, jitter);
    };
    scheduleNext();

    return () => window.clearTimeout(timer);
  }, [fetchState, state?.phase, state?.question_ends_at, token]);

  // Realtime subscription on config
  useEffect(() => {
    if (!token || isMockMode || !supabase) return;
    const channel = supabase
      .channel('team-config-watch')
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'config' },
        () => {
          void fetchState();
        }
      )
      .subscribe();

    return () => {
      void supabase?.removeChannel(channel);
    };
  }, [fetchState, token]);

  // Heartbeat every 10s
  useEffect(() => {
    if (!token) return;
    const sendBeat = async () => {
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

  // Visibility change tracking + instant timer resync
  useEffect(() => {
    if (!token) return;
    const onVis = () => {
      if (document.visibilityState === 'hidden') {
        void rpc.recordTabLeave(token).catch(() => undefined);
      } else {
        void fetchState();
      }
    };
    document.addEventListener('visibilitychange', onVis);
    return () => document.removeEventListener('visibilitychange', onVis);
  }, [fetchState, token]);

  // beforeunload guard during open question
  useEffect(() => {
    if (state?.phase !== 'open') return;
    const handler = (e: BeforeUnloadEvent) => {
      e.preventDefault();
      e.returnValue = '';
    };
    window.addEventListener('beforeunload', handler);
    return () => window.removeEventListener('beforeunload', handler);
  }, [state?.phase]);

  // Wake Lock API while playing
  useEffect(() => {
    if (!token || !('wakeLock' in navigator)) return;
    let wakeLock: WakeLockSentinel | null = null;
    const acquire = async () => {
      try {
        wakeLock = await navigator.wakeLock.request('screen');
      } catch {
        // ignore unsupported/battery saver
      }
    };
    void acquire();
    return () => {
      void wakeLock?.release().catch(() => undefined);
    };
  }, [token]);

  const handleLoginSuccess = (session: TeamSession) => {
    try {
      localStorage.setItem(TOKEN_KEY, session.session_token);
    } catch {
      // ignore
    }
    setSessionReplaced(false);
    lastFetchedQKey.current = '';
    setToken(session.session_token);
  };

  const handleLocked = (opt: OptionLetter) => {
    setState((prev) => (prev ? { ...prev, has_locked: true, locked_option: opt } : prev));
  };

  const rightBadge = state?.team_name ? (
    <span className="text-[11px] font-bold uppercase border border-white px-2 py-0.5">
      {state.team_name} · {state.my_points ?? 0} PTS
    </span>
  ) : undefined;

  return (
    <EmergencyShell rightBadge={rightBadge} reconnecting={reconnecting}>
      {sessionReplaced ? (
        <TakenOverScreen onTakeOverAgain={() => setSessionReplaced(false)} />
      ) : !token ? (
        <LoginScreen onSuccess={handleLoginSuccess} />
      ) : !state ? (
        <div className="border-4 border-black bg-white p-6 text-center font-bold text-sm uppercase">
          CONNECTING TO MISSION CONTROL...
        </div>
      ) : state.phase === 'lobby' ? (
        <LobbyScreen
          teamName={state.team_name || 'TEAM'}
          teamsJoined={state.teams_joined ?? 0}
          connected={!reconnecting}
        />
      ) : state.phase === 'open' ? (
        <QuestionScreen
          token={token}
          question={questionData?.question ?? null}
          endsAt={state.question_ends_at}
          durationS={state.question_duration_s ?? 60}
          graceMs={state.grace_ms ?? 1500}
          autoLockOnTimeout={Boolean(state.auto_lock_on_timeout)}
          serverLockedOption={state.locked_option ?? questionData?.my_selected_option ?? null}
          onLocked={handleLocked}
          onSessionReplaced={handleSessionReplaced}
        />
      ) : state.phase === 'closed' ? (
        <RevealScreen
          question={questionData?.question ?? null}
          correctOption={questionData?.correct_option}
          explanation={questionData?.explanation}
          mySelected={questionData?.my_selected_option ?? state.locked_option}
          myPoints={questionData?.my_points ?? 0}
          showLeaderboard={Boolean(state.show_leaderboard_to_teams)}
          leaderboardTop={leaderboard?.top ?? []}
          leaderboardMine={leaderboard?.mine ?? null}
          teamId={state.team_id}
        />
      ) : (
        <FinishedScreen
          finalRevealed={Boolean(state.final_revealed)}
          teamName={state.team_name || 'TEAM'}
          finalRank={state.final_result?.final_rank ?? state.my_rank ?? null}
          eliminated={Boolean(state.final_result?.eliminated)}
          points={state.final_result?.points ?? state.my_points ?? 0}
        />
      )}
    </EmergencyShell>
  );
}
