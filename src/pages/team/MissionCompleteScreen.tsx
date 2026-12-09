import { useEffect, useState } from 'react';
import { LeaderboardTable } from '../../components/LeaderboardTable';
import { Badge, OptionCard, Panel, Stat } from '../../components/ui';
import { rpc } from '../../lib/rpc';
import { formatMs } from '../../lib/time';
import type { LeaderboardEntry, RoundReviewItem } from '../../lib/types';

interface MissionCompleteScreenProps {
  token: string;
  teamName: string;
  answeredCount: number;
  roundFinished: boolean;
  resultsOpen: boolean;
  finalRevealed: boolean;
  finalRank: number | null;
  eliminated: boolean;
  points: number | null;
  leaderboardTop: LeaderboardEntry[];
  leaderboardMine: LeaderboardEntry | null;
  teamId?: string;
}

export function MissionCompleteScreen({
  token,
  teamName,
  answeredCount,
  roundFinished,
  resultsOpen,
  finalRevealed,
  finalRank,
  eliminated,
  points,
  leaderboardTop,
  leaderboardMine,
  teamId,
}: MissionCompleteScreenProps) {
  const [review, setReview] = useState<RoundReviewItem[] | null>(null);

  useEffect(() => {
    if (!roundFinished || !resultsOpen) return;
    let active = true;
    void rpc
      .getRoundReview(token)
      .then((res) => {
        if (active && res.ok && res.items) setReview(res.items);
      })
      .catch(() => undefined);
    return () => {
      active = false;
    };
  }, [resultsOpen, roundFinished, token]);

  return (
    <div className="space-y-4">
      {finalRevealed ? (
        <div
          className={`border p-6 space-y-5 ${
            eliminated
              ? 'border-[var(--accent-red)] bg-[var(--accent-red)]/12'
              : 'border-[var(--accent-green)] bg-[var(--accent-green)]/12'
          }`}
        >
          <div className="flex items-center justify-between border-b border-current/25 pb-3">
            <Badge tone={eliminated ? 'red' : 'green'}>
              {eliminated ? 'ELIMINATED' : 'SAFE // ADVANCE'}
            </Badge>
            <span className="font-mono-tech text-xs font-bold uppercase">{teamName}</span>
          </div>
          <h1
            className={`font-display text-4xl sm:text-5xl uppercase leading-tight ${
              eliminated ? 'text-[var(--accent-red)]' : 'text-[var(--accent-green)]'
            }`}
          >
            {eliminated
              ? 'Your mission ends here. Thank you for playing.'
              : 'YOU HAVE REACHED THE SAFE POINT. Proceed to Round 2.'}
          </h1>
          <div className="grid grid-cols-2 gap-4 border-t border-current/25 pt-4">
            <Stat label="FINAL RANK" value={`#${finalRank ?? '-'}`} />
            <Stat
              label="TOTAL POINTS"
              value={points ?? 0}
              accent={eliminated ? 'red' : 'green'}
            />
          </div>
        </div>
      ) : (
        <Panel
          label="MISSION COMPLETE"
          rightSlot={<Badge tone="green">{answeredCount} / 15 RECORDED</Badge>}
        >
          <div className="py-4 text-center space-y-3">
            <h1 className="font-display text-3xl sm:text-4xl uppercase text-[var(--text-primary)]">
              MISSION COMPLETE
            </h1>
            <p className="text-sm text-[var(--text-muted)]">
              {roundFinished
                ? 'Round finished. Waiting for host to open results and elimination disposition.'
                : 'Waiting for results. All units are completing their scenarios.'}
            </p>
            {points !== null && (
              <p className="font-mono-tech text-sm font-bold text-[var(--accent-amber)]">
                CURRENT TOTAL: {points} PTS
              </p>
            )}
          </div>
        </Panel>
      )}

      {roundFinished && resultsOpen && leaderboardTop.length > 0 && (
        <LeaderboardTable
          rows={leaderboardTop}
          myTeamId={teamId}
          myRow={leaderboardMine}
          showElimination={finalRevealed}
        />
      )}

      {roundFinished && resultsOpen && review && (
        <Panel label="SCENARIO-BY-SCENARIO REVIEW">
          <div className="space-y-4">
            {review.map((item) => (
              <div
                key={item.question_no}
                className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-3.5 space-y-2"
              >
                <div className="flex items-center justify-between gap-2">
                  <span className="font-mono-tech text-xs font-bold text-[var(--accent-amber)]">
                    Q{item.display_no} (#{item.question_no})
                  </span>
                  <div className="flex items-center gap-2">
                    {item.is_void ? (
                      <Badge tone="neutral">VOIDED</Badge>
                    ) : (
                      <Badge tone={item.is_correct ? 'green' : 'red'}>
                        {item.is_correct
                          ? `+${item.points} PTS`
                          : item.is_unanswered
                          ? 'UNANSWERED · 0'
                          : 'WRONG · 0'}
                      </Badge>
                    )}
                    <span className="font-mono-tech text-[11px] text-[var(--text-muted)] tabular-nums">
                      {formatMs(item.response_ms)}
                    </span>
                  </div>
                </div>
                <p className="text-sm font-medium text-[var(--text-primary)]">{item.body}</p>
                <div className="text-xs font-mono-tech text-[var(--text-muted)] flex flex-wrap gap-3">
                  <span>YOUR PICK: {item.selected_option ?? '—'}</span>
                  <span className="text-[var(--accent-green)]">
                    CORRECT: {item.correct_option}
                  </span>
                </div>
                <p className="text-xs text-[var(--text-muted)] leading-relaxed">
                  {item.explanation}
                </p>
                <OptionCard
                  letter={item.correct_option}
                  text="Verified Answer Key"
                  selected={false}
                  locked={false}
                  correct
                  dimmed={false}
                  disabled
                  onSelect={() => undefined}
                />
              </div>
            ))}
          </div>
        </Panel>
      )}
    </div>
  );
}
