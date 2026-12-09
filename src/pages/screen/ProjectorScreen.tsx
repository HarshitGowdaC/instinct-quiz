import { useCallback, useEffect, useState } from 'react';
import { CountdownTimer } from '../../components/CountdownTimer';
import { WarningIcon } from '../../components/EmergencyShell';
import { HazardBar } from '../../components/HazardBar';
import { formatMs } from '../../lib/time';
import { rpc } from '../../lib/rpc';
import { isMockMode, supabase } from '../../lib/supabase';
import type { PublicStateResponse } from '../../lib/types';

export default function ProjectorScreen() {
  const [data, setData] = useState<PublicStateResponse | null>(null);
  const [revealedCount, setRevealedCount] = useState(0);

  const fetchPublic = useCallback(async () => {
    try {
      const res = await rpc.getPublicState();
      if (res.ok) setData(res);
    } catch {
      // keep last known state on transient network blip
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

  // Suspenseful bottom-up row reveal when final_revealed becomes true
  const totalLbRows = data?.leaderboard.length ?? 0;
  useEffect(() => {
    if (!data?.final_revealed || totalLbRows === 0) {
      setRevealedCount(0);
      return;
    }
    if (revealedCount >= totalLbRows) return;
    const id = window.setTimeout(() => {
      setRevealedCount((c) => Math.min(totalLbRows, c + 1));
    }, 350);
    return () => window.clearTimeout(id);
  }, [data?.final_revealed, revealedCount, totalLbRows]);

  const joinUrl = typeof window !== 'undefined' ? window.location.origin : '';

  return (
    <div className="min-h-dvh flex flex-col bg-white text-black">
      <header className="bg-black text-white px-6 py-3 flex items-center justify-between border-b-2 border-black">
        <div className="flex items-center gap-3">
          <WarningIcon className="w-6 h-6" />
          <span className="text-sm sm:text-base font-bold tracking-widest uppercase">
            EMERGENCY ALERT // SURVIVAL PROTOCOL ACTIVE
          </span>
        </div>
        <span className="text-sm font-bold uppercase tracking-wider">THE INSTINCT // ROUND 1</span>
      </header>
      <HazardBar />

      <main className="flex-1 max-w-6xl w-full mx-auto px-6 py-8 flex flex-col justify-center">
        {!data ? (
          <div className="text-center font-display text-4xl uppercase">CONNECTING...</div>
        ) : data.phase === 'lobby' ? (
          <div className="border-8 border-black p-8 sm:p-12 space-y-8 text-center">
            <p className="text-base font-bold uppercase tracking-[0.25em]">
              AWS SBG CLUB, DBIT // CRISIS SURVIVAL
            </p>
            <h1 className="font-display text-7xl sm:text-8xl uppercase leading-none">
              THE INSTINCT
            </h1>
            <div className="border-4 border-black bg-black text-white p-6">
              <p className="text-xs font-bold uppercase tracking-widest mb-2">JOIN ON YOUR DEVICE</p>
              <p className="font-mono text-2xl sm:text-4xl font-bold break-all">{joinUrl}</p>
            </div>
            <div className="pt-2">
              <p className="text-sm font-bold uppercase tracking-widest">TEAMS READY</p>
              <p className="font-display text-7xl">{data.teams_joined}</p>
            </div>
          </div>
        ) : data.phase === 'open' ? (
          <div className="border-8 border-black p-8 sm:p-12 space-y-8">
            <div className="flex items-center justify-between border-b-4 border-black pb-4">
              <h1 className="font-display text-5xl sm:text-7xl uppercase">
                QUESTION {data.current_question_no} / 15
              </h1>
              <span className="bg-black text-white px-4 py-2 font-display text-3xl uppercase">
                LIVE
              </span>
            </div>

            <CountdownTimer
              endsAt={data.question_ends_at}
              durationS={data.question_duration_s}
              size="projector"
            />

            <div className="border-t-4 border-black pt-6 flex items-baseline justify-between">
              <span className="text-xl font-bold uppercase tracking-wider">LOCKED IN</span>
              <span className="font-display text-6xl">
                {data.teams_locked} / {data.teams_joined}
              </span>
            </div>
          </div>
        ) : data.phase === 'closed' ? (
          <div className="space-y-6">
            <div className="border-4 border-black p-6 flex flex-wrap items-center justify-between gap-4">
              <div>
                <p className="text-xs font-bold uppercase tracking-widest">ROUND UPDATE</p>
                <h1 className="font-display text-5xl uppercase">
                  QUESTION {data.current_question_no} CLOSED
                </h1>
              </div>
              {data.correct_option && (
                <div className="bg-black text-white px-6 py-3 text-center">
                  <p className="text-xs font-bold uppercase">CORRECT OPTION</p>
                  <p className="font-display text-5xl">{data.correct_option}</p>
                </div>
              )}
            </div>

            <div className="border-4 border-black bg-white">
              <div className="bg-black text-white px-5 py-3 text-sm font-bold uppercase flex justify-between">
                <span>TOP 10 STANDINGS</span>
                <span>POINTS / TIME</span>
              </div>
              <div className="divide-y-2 divide-black">
                {data.leaderboard.slice(0, 10).map((row) => (
                  <div
                    key={`${row.rank}-${row.team_name}`}
                    className="px-5 py-3 flex items-center justify-between text-lg sm:text-xl font-bold transition-all"
                  >
                    <div className="flex items-center gap-4 min-w-0">
                      <span className="w-10 tabular-nums">#{row.rank}</span>
                      <span className="truncate">{row.team_name}</span>
                    </div>
                    <span className="tabular-nums shrink-0">
                      {row.points} pts · {formatMs(row.total_ms)}
                    </span>
                  </div>
                ))}
              </div>
            </div>
          </div>
        ) : !data.final_revealed ? (
          <div className="border-8 border-black p-12 text-center space-y-4">
            <p className="text-sm font-bold uppercase tracking-widest">ROUND 1 COMPLETE</p>
            <h1 className="font-display text-6xl sm:text-7xl uppercase">Verifying results</h1>
            <p className="text-base font-bold">Stand by for final disposition.</p>
          </div>
        ) : (
          <div className="space-y-4">
            <div className="border-4 border-black bg-black text-white p-5 flex items-center justify-between">
              <h1 className="font-display text-4xl sm:text-5xl uppercase">FINAL DISPOSITION</h1>
              <span className="text-sm font-bold uppercase">
                BOTTOM {data.eliminate_count} ELIMINATED
              </span>
            </div>
            <div className="border-4 border-black bg-white divide-y-2 divide-black">
              {data.leaderboard.map((row, idx) => {
                // Reveal from the bottom up
                const reverseIdx = data.leaderboard.length - 1 - idx;
                const isShown = reverseIdx < revealedCount;
                return (
                  <div
                    key={`${row.rank}-${row.team_name}`}
                    className={`px-5 py-3 flex items-center justify-between gap-4 text-lg font-bold transition-all ${
                      isShown ? 'opacity-100' : 'opacity-15'
                    }`}
                  >
                    <div className="flex items-center gap-4 min-w-0">
                      <span className="w-10 tabular-nums">#{row.rank}</span>
                      <span
                        className={`truncate ${
                          isShown && row.eliminated ? 'line-through opacity-65' : ''
                        }`}
                      >
                        {row.team_name}
                      </span>
                    </div>
                    <div className="flex items-center gap-3 shrink-0">
                      <span className="tabular-nums">
                        {row.points} pts · {formatMs(row.total_ms)}
                      </span>
                      {isShown && row.eliminated !== null && row.eliminated !== undefined && (
                        <span
                          className={`px-2.5 py-1 text-xs uppercase border-2 border-black ${
                            row.eliminated ? 'bg-white text-black' : 'bg-black text-white'
                          }`}
                        >
                          {row.eliminated ? 'ELIMINATED' : 'ADVANCE'}
                        </span>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>
          </div>
        )}
      </main>

      <footer className="border-t-2 border-black px-6 py-3 text-xs font-bold tracking-wider flex justify-between">
        <span>THE INSTINCT // ROUND 1</span>
        <span>AWS SBG CLUB, DBIT</span>
      </footer>
    </div>
  );
}
