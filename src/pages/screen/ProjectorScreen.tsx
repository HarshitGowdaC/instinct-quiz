import { useCallback, useEffect, useRef, useState } from 'react';
import { WarningIcon } from '../../components/EmergencyShell';
import { Badge, Timer } from '../../components/ui';
import { rpc } from '../../lib/rpc';
import { isMockMode, supabase } from '../../lib/supabase';
import { formatMs, sharedServerClock } from '../../lib/time';
import { useAutoAdvanceDriver } from '../../lib/useAutoAdvanceDriver';
import type { OptionLetter, PublicStateResponse } from '../../lib/types';

export default function ProjectorScreen() {
  const [data, setData] = useState<PublicStateResponse | null>(null);
  const [revealedCount, setRevealedCount] = useState(0);
  const [phaseRemSec, setPhaseRemSec] = useState(0);
  const [clockText, setClockText] = useState(() =>
    new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', second: '2-digit' })
  );
  const prevRanksRef = useRef<Record<string, number>>({});
  const [rankDeltas, setRankDeltas] = useState<Record<string, number>>({});

  useEffect(() => {
    document.title = 'THE INSTINCT // PROJECTOR';
    const id = window.setInterval(() => {
      setClockText(
        new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', second: '2-digit' })
      );
    }, 1000);
    return () => window.clearInterval(id);
  }, []);

  const fetchPublic = useCallback(async () => {
    try {
      const res = await rpc.getPublicState();
      if (res.ok) {
        setData((prev) => {
          if (
            prev &&
            res.leaderboard.length > 0 &&
            (prev.current_question_no !== res.current_question_no || prev.phase !== res.phase)
          ) {
            const deltas: Record<string, number> = {};
            res.leaderboard.forEach((row) => {
              const oldRank = prevRanksRef.current[row.team_name];
              if (oldRank !== undefined) {
                deltas[row.team_name] = oldRank - row.rank;
              }
            });
            setRankDeltas(deltas);
            const nextMap: Record<string, number> = {};
            res.leaderboard.forEach((row) => {
              nextMap[row.team_name] = row.rank;
            });
            prevRanksRef.current = nextMap;
          } else if (Object.keys(prevRanksRef.current).length === 0 && res.leaderboard.length > 0) {
            const nextMap: Record<string, number> = {};
            res.leaderboard.forEach((row) => {
              nextMap[row.team_name] = row.rank;
            });
            prevRanksRef.current = nextMap;
          }
          return res;
        });
      }
    } catch {
      // keep last state
    }
  }, []);

  useEffect(() => {
    void fetchPublic();
    const id = window.setInterval(() => void fetchPublic(), 2000);
    return () => window.clearInterval(id);
  }, [fetchPublic]);

  useEffect(() => {
    if (isMockMode || !supabase) return;
    const ch = supabase
      .channel('projector-config-watch')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'config' }, () => {
        void fetchPublic();
      })
      .subscribe();
    return () => {
      void supabase?.removeChannel(ch);
    };
  }, [fetchPublic]);

  useAutoAdvanceDriver({
    enabled: Boolean(data?.flow_mode !== 'self_paced' && data?.auto_advance),
    paused: Boolean(data?.paused),
    flowPhase: data?.flow_phase,
    questionNo: data?.current_question_no ?? 0,
    questionEndsAt: data?.question_ends_at,
    phaseEndsAt: data?.phase_ends_at,
    allActiveLocked: data?.all_active_locked,
    onAdvanced: () => void fetchPublic(),
  });

  useEffect(() => {
    if (!data?.phase_ends_at || data?.paused) return;
    const update = () => {
      setPhaseRemSec(Math.max(0, Math.ceil(sharedServerClock.getRemainingMs(data.phase_ends_at) / 1000)));
    };
    update();
    const id = window.setInterval(update, 150);
    return () => window.clearInterval(id);
  }, [data?.paused, data?.phase_ends_at]);

  // 800 ms spacing bottom-up reveal for elimination phase
  const totalLbRows = data?.leaderboard.length ?? 0;
  useEffect(() => {
    if (!data?.final_revealed || totalLbRows === 0) {
      setRevealedCount(0);
      return;
    }
    if (revealedCount >= totalLbRows) return;
    const id = window.setTimeout(() => {
      setRevealedCount((c) => Math.min(totalLbRows, c + 1));
    }, 800);
    return () => window.clearTimeout(id);
  }, [data?.final_revealed, revealedCount, totalLbRows]);

  const joinUrl = typeof window !== 'undefined' ? window.location.origin : '';
  const optionCounts = data?.option_counts ?? { A: 0, B: 0, C: 0, D: 0 };
  const maxOptCount = Math.max(1, optionCounts.A, optionCounts.B, optionCounts.C, optionCounts.D);

  return (
    <div className="h-dvh overflow-hidden flex flex-col bg-[var(--bg-console)] text-[var(--text-primary)] console-scanline">
      <header className="bg-[var(--bg-panel)] border-b border-[var(--border-hairline)] px-8 py-4 flex items-center justify-between">
        <div className="flex items-center gap-4">
          <WarningIcon className="w-8 h-8 text-[var(--accent-amber)]" />
          <span className="font-display text-3xl tracking-wider uppercase text-[var(--text-primary)]">
            THE INSTINCT // ROUND 1
          </span>
        </div>
        <div className="flex items-center gap-6">
          <span className="font-mono-tech text-xl font-bold text-[var(--text-muted)]">
            AWS SBG CLUB, DBIT
          </span>
          <span className="font-mono-tech text-2xl font-bold tabular-nums text-[var(--accent-amber)]">
            {clockText}
          </span>
        </div>
      </header>
      <div aria-hidden="true" className="w-full h-2 hazard-stripe opacity-85 shrink-0" />

      {data?.announcement && (
        <div className="bg-[var(--accent-amber)] text-[var(--bg-console)] px-8 py-3 font-mono-tech text-2xl font-bold uppercase text-center tracking-wider">
          HOST ANNOUNCEMENT: {data.announcement}
        </div>
      )}

      <main className="flex-1 max-w-[1720px] w-full mx-auto px-8 py-6 flex flex-col justify-center overflow-hidden">
        {!data ? (
          <div className="text-center font-display text-5xl uppercase text-[var(--text-muted)]">
            INITIALIZING CONSOLE...
          </div>
        ) : data.phase === 'lobby' ? (
          <div className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] p-12 space-y-10 text-center">
            <p className="font-mono-tech text-2xl font-bold uppercase tracking-[0.25em] text-[var(--accent-amber)]">
              EMERGENCY OPERATIONS // STANDBY
            </p>
            <h1 className="font-display text-[110px] uppercase leading-none text-[var(--text-primary)]">
              THE INSTINCT
            </h1>
            <div className="border border-[var(--accent-amber)] bg-[var(--bg-console)] p-8">
              <p className="font-mono-tech text-lg font-bold uppercase tracking-widest text-[var(--text-muted)] mb-2">
                CONNECT ON YOUR DEVICE
              </p>
              <p className="font-mono-tech text-4xl font-bold text-[var(--accent-amber)] break-all">
                {joinUrl}
              </p>
            </div>
            <div>
              <p className="font-mono-tech text-xl font-bold uppercase tracking-widest text-[var(--text-muted)]">
                UNITS ONLINE
              </p>
              <p className="font-display text-[96px] leading-none tabular-nums text-[var(--accent-green)]">
                {data.teams_joined}
              </p>
            </div>
          </div>
        ) : data.flow_mode === 'self_paced' && data.phase === 'open' ? (
          <div className="space-y-6 h-full max-h-[820px] flex flex-col">
            <div className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-6 py-4 flex items-center justify-between">
              <div>
                <p className="font-mono-tech text-sm uppercase tracking-widest text-[var(--accent-amber)]">
                  MISSION BOARD // SELF-PACED ROUND
                </p>
                <h1 className="font-display text-5xl uppercase text-[var(--text-primary)]">
                  LIVE UNIT PROGRESS
                </h1>
              </div>
              <div className="flex items-center gap-6">
                {data.paused ? (
                  <Badge tone="red" className="text-3xl px-5 py-2">
                    PAUSED
                  </Badge>
                ) : (
                  <Timer
                    endsAt={data.round_ends_at}
                    durationS={(data.round_window_minutes ?? 20) * 60}
                    size="compact"
                  />
                )}
              </div>
            </div>

            <div className="grid grid-cols-2 lg:grid-cols-4 gap-3 flex-1 overflow-hidden">
              {(data.mission_board ?? []).slice(0, 24).map((m) => {
                const done = m.status === 'finished' || m.status === 'timed_out';
                const pct = Math.round((m.progress / 15) * 100);
                return (
                  <div
                    key={m.team_name}
                    className={`border p-3.5 flex flex-col justify-between ${
                      done
                        ? 'border-[var(--accent-green)] bg-[var(--accent-green)]/10'
                        : 'border-[var(--border-hairline)] bg-[var(--bg-panel)]'
                    }`}
                  >
                    <div className="flex items-center justify-between gap-2">
                      <span className="font-bold text-lg truncate text-[var(--text-primary)]">
                        {m.team_name}
                      </span>
                      <span className="font-mono-tech text-sm font-bold shrink-0 text-[var(--accent-amber)]">
                        {done ? '✓ 15/15' : `Q ${m.progress}/15`}
                      </span>
                    </div>
                    <div className="mt-2 space-y-1">
                      <div className="h-2.5 bg-[var(--bg-console)] border border-[var(--border-hairline)]">
                        <div
                          className={`h-full transition-all duration-300 ${
                            done ? 'bg-[var(--accent-green)]' : 'bg-[var(--accent-amber)]'
                          }`}
                          style={{ width: `${pct}%` }}
                        />
                      </div>
                      {m.points !== null && (
                        <p className="font-mono-tech text-xs font-bold text-right text-[var(--text-muted)]">
                          {m.points} PTS
                        </p>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>
          </div>
        ) : data.flow_phase === 'gap' ? (
          <div className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] p-16 text-center space-y-6">
            <p className="font-mono-tech text-2xl font-bold uppercase tracking-widest text-[var(--text-muted)]">
              {data.current_question_no >= 15 ? 'FINALIZING ROUND IN' : 'NEXT SCENARIO IN'}
            </p>
            {data.paused ? (
              <Badge tone="amber" className="text-4xl px-8 py-3">
                PAUSED
              </Badge>
            ) : (
              <p className="font-display text-[160px] leading-none tabular-nums text-[var(--accent-amber)]">
                {phaseRemSec}
              </p>
            )}
            <p className="font-mono-tech text-2xl text-[var(--text-muted)]">
              {data.current_question_no >= 15
                ? 'Stand by for final standings'
                : `Question ${Math.min(15, data.current_question_no + 1)} of 15`}
            </p>
          </div>
        ) : data.phase === 'open' ? (
          <div className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] p-10 space-y-8">
            <div className="flex items-center justify-between border-b border-[var(--border-hairline)] pb-6">
              <h1 className="font-display text-7xl uppercase text-[var(--text-primary)]">
                SCENARIO {String(data.current_question_no).padStart(2, '0')} / 15
              </h1>
              <Badge tone="amber" className="text-2xl px-5 py-2">
                {data.paused ? 'PAUSED' : 'LIVE'}
              </Badge>
            </div>

            <Timer
              endsAt={data.question_ends_at}
              durationS={data.question_duration_s}
              paused={Boolean(data.paused)}
              size="projector"
            />

            <div className="border-t border-[var(--border-hairline)] pt-6 flex items-baseline justify-between">
              <span className="font-mono-tech text-3xl font-bold uppercase tracking-wider text-[var(--text-muted)]">
                ANSWERS LOCKED IN
              </span>
              <span className="font-display text-7xl tabular-nums text-[var(--accent-green)]">
                {data.teams_locked} / {data.active_teams_count ?? data.teams_joined}
              </span>
            </div>
          </div>
        ) : data.phase === 'closed' ? (
          <div className="space-y-4 h-full max-h-[820px] flex flex-col">
            {data.auto_advance && data.phase_ends_at && (
              <div className="border border-[var(--accent-amber)] bg-[var(--accent-amber)]/10 px-6 py-2.5 flex items-center justify-between font-mono-tech text-xl font-bold text-[var(--accent-amber)] uppercase">
                <span>{data.paused ? 'PAUSED' : `NEXT SCENARIO IN ${phaseRemSec} s`}</span>
                <span>QUESTION {data.current_question_no} OF 15</span>
              </div>
            )}
            <div className="grid grid-cols-12 gap-6 flex-1 overflow-hidden">
            {/* Left: Correct Option + Distribution Bar Chart */}
            <div className="col-span-5 border border-[var(--border-hairline)] bg-[var(--bg-panel)] p-6 flex flex-col justify-between">
              <div>
                <p className="font-mono-tech text-lg uppercase tracking-widest text-[var(--text-muted)]">
                  SCENARIO {String(data.current_question_no).padStart(2, '0')} CLOSED
                </p>
                {data.correct_option && (
                  <div className="mt-4 border border-[var(--accent-green)] bg-[var(--accent-green)]/12 p-6 flex items-center justify-between">
                    <span className="font-mono-tech text-2xl font-bold uppercase text-[var(--accent-green)]">
                      CORRECT OPTION
                    </span>
                    <span className="font-display text-8xl leading-none text-[var(--accent-green)]">
                      {data.correct_option}
                    </span>
                  </div>
                )}
              </div>

              <div className="space-y-4 mt-6">
                <p className="font-mono-tech text-lg font-bold uppercase tracking-wider text-[var(--text-muted)]">
                  RESPONSE DISTRIBUTION
                </p>
                {(['A', 'B', 'C', 'D'] as OptionLetter[]).map((opt) => {
                  const cnt = optionCounts[opt] ?? 0;
                  const pct = Math.round((cnt / maxOptCount) * 100);
                  const isCorrect = data.correct_option === opt;
                  return (
                    <div key={opt} className="space-y-1">
                      <div className="flex justify-between font-mono-tech text-xl font-bold">
                        <span className={isCorrect ? 'text-[var(--accent-green)]' : ''}>
                          OPTION {opt}
                        </span>
                        <span className="tabular-nums">{cnt}</span>
                      </div>
                      <div className="h-5 bg-[var(--bg-console)] border border-[var(--border-hairline)]">
                        <div
                          className={`h-full transition-all duration-300 ${
                            isCorrect ? 'bg-[var(--accent-green)]' : 'bg-[var(--accent-amber)]/75'
                          }`}
                          style={{ width: `${pct}%` }}
                        />
                      </div>
                    </div>
                  );
                })}
              </div>
            </div>

            {/* Right: Top 15 Leaderboard */}
            <div className="col-span-7 border border-[var(--border-hairline)] bg-[var(--bg-panel)] flex flex-col overflow-hidden">
              <div className="bg-[var(--bg-elevated)] border-b border-[var(--border-hairline)] px-6 py-3 flex justify-between font-mono-tech text-xl font-bold uppercase text-[var(--text-muted)]">
                <span>TOP 15 STANDINGS</span>
                <span>PTS / TIME</span>
              </div>
              <div className="divide-y divide-[var(--border-hairline)] flex-1 overflow-hidden">
                {data.leaderboard.slice(0, 15).map((row) => {
                  const delta = rankDeltas[row.team_name] ?? 0;
                  return (
                    <div
                      key={row.team_name}
                      className="px-6 py-2 flex items-center justify-between text-2xl font-bold transition-all duration-200"
                    >
                      <div className="flex items-center gap-4 min-w-0">
                        <span className="w-12 tabular-nums font-mono-tech text-[var(--accent-amber)]">
                          #{row.rank}
                        </span>
                        <span className="truncate">{row.team_name}</span>
                        {delta !== 0 && (
                          <span
                            className={`font-mono-tech text-base ${
                              delta > 0 ? 'text-[var(--accent-green)]' : 'text-[var(--accent-red)]'
                            }`}
                          >
                            {delta > 0 ? `▲${delta}` : `▼${Math.abs(delta)}`}
                          </span>
                        )}
                      </div>
                      <span className="font-mono-tech tabular-nums shrink-0 text-xl">
                        {row.points} pts · {formatMs(row.total_ms)}
                      </span>
                    </div>
                  );
                })}
              </div>
            </div>
            </div>
          </div>
        ) : !data.final_revealed ? (
          <div className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] p-16 text-center space-y-6">
            <Badge tone="amber" className="text-xl px-4 py-1.5">
              ROUND 1 COMPLETE
            </Badge>
            <h1 className="font-display text-8xl uppercase text-[var(--text-primary)]">
              Verifying results
            </h1>
            <p className="font-mono-tech text-2xl text-[var(--text-muted)]">
              Stand by for final disposition.
            </p>
          </div>
        ) : (
          <div className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] flex flex-col h-full max-h-[820px] overflow-hidden">
            <div className="bg-[var(--bg-elevated)] border-b border-[var(--border-hairline)] px-6 py-4 flex items-center justify-between">
              <h1 className="font-display text-5xl uppercase text-[var(--text-primary)]">
                FINAL DISPOSITION
              </h1>
              <Badge tone="red" className="text-lg px-4 py-1">
                BOTTOM {data.eliminate_count} ELIMINATED
              </Badge>
            </div>
            <div className="divide-y divide-[var(--border-hairline)] flex-1 overflow-hidden">
              {data.leaderboard.slice(0, 18).map((row, idx, arr) => {
                const reverseIdx = arr.length - 1 - idx;
                const isShown = reverseIdx < revealedCount;
                return (
                  <div
                    key={row.team_name}
                    className={`px-6 py-2 flex items-center justify-between gap-4 text-2xl font-bold transition-all duration-200 ${
                      isShown ? 'opacity-100' : 'opacity-15'
                    }`}
                  >
                    <div className="flex items-center gap-4 min-w-0">
                      <span className="w-12 tabular-nums font-mono-tech text-[var(--accent-amber)]">
                        #{row.rank}
                      </span>
                      <span
                        className={`truncate ${
                          isShown && row.eliminated
                            ? 'line-through text-[var(--text-muted)]'
                            : 'text-[var(--text-primary)]'
                        }`}
                      >
                        {row.team_name}
                      </span>
                    </div>
                    <div className="flex items-center gap-4 shrink-0">
                      <span className="font-mono-tech tabular-nums text-xl">
                        {row.points} pts · {formatMs(row.total_ms)}
                      </span>
                      {isShown && row.eliminated !== null && row.eliminated !== undefined && (
                        <Badge tone={row.eliminated ? 'red' : 'green'} className="text-sm px-3 py-1">
                          {row.eliminated ? 'ELIMINATED' : 'SAFE'}
                        </Badge>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>
          </div>
        )}
      </main>
    </div>
  );
}
