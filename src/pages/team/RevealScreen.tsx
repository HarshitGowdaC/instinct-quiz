import { useEffect, useState } from 'react';
import { LeaderboardTable } from '../../components/LeaderboardTable';
import { Badge, OptionCard, Panel } from '../../components/ui';
import { sharedServerClock } from '../../lib/time';
import type { LeaderboardEntry, OptionLetter, QuestionPayload } from '../../lib/types';

interface RevealScreenProps {
  question: QuestionPayload | null;
  correctOption?: OptionLetter;
  explanation?: string;
  mySelected?: OptionLetter | null;
  myPoints?: number;
  showLeaderboard: boolean;
  leaderboardTop: LeaderboardEntry[];
  leaderboardMine: LeaderboardEntry | null;
  teamId?: string;
  autoAdvance?: boolean;
  phaseEndsAt?: string | null;
  paused?: boolean;
  pausedRemainingMs?: number | null;
}

const OPTIONS: { key: OptionLetter; field: keyof QuestionPayload }[] = [
  { key: 'A', field: 'option_a' },
  { key: 'B', field: 'option_b' },
  { key: 'C', field: 'option_c' },
  { key: 'D', field: 'option_d' },
];

export function RevealScreen({
  question,
  correctOption,
  explanation,
  mySelected,
  myPoints = 0,
  showLeaderboard,
  leaderboardTop,
  leaderboardMine,
  teamId,
  autoAdvance = false,
  phaseEndsAt,
  paused = false,
  pausedRemainingMs = null,
}: RevealScreenProps) {
  const earned = myPoints > 0;
  const [remSec, setRemSec] = useState<number>(() =>
    paused && pausedRemainingMs !== null && pausedRemainingMs !== undefined
      ? Math.max(0, Math.ceil(pausedRemainingMs / 1000))
      : Math.ceil(sharedServerClock.getRemainingMs(phaseEndsAt) / 1000)
  );

  useEffect(() => {
    if (paused) {
      if (pausedRemainingMs !== null && pausedRemainingMs !== undefined) {
        setRemSec(Math.max(0, Math.ceil(pausedRemainingMs / 1000)));
      }
      return;
    }
    if (!autoAdvance || !phaseEndsAt) return;
    const update = () => {
      setRemSec(Math.max(0, Math.ceil(sharedServerClock.getRemainingMs(phaseEndsAt) / 1000)));
    };
    update();
    const id = window.setInterval(update, 150);
    return () => window.clearInterval(id);
  }, [autoAdvance, paused, pausedRemainingMs, phaseEndsAt]);

  return (
    <div className="space-y-4">
      <Panel
        label={
          question ? `Question ${question.question_no} of 15 // CLOSED` : 'SCENARIO CLOSED'
        }
        rightSlot={
          <Badge tone={earned ? 'green' : 'red'}>
            +{myPoints} PTS {leaderboardMine ? `· RANK #${leaderboardMine.rank}` : ''}
          </Badge>
        }
      >
        <div className="space-y-4">
          {question && (
            <>
              <p className="font-sans-body text-[17px] font-semibold leading-snug text-[var(--text-primary)]">
                {question.body}
              </p>
              <div className="space-y-2">
                {OPTIONS.map(({ key, field }) => {
                  const isCorrect = key === correctOption;
                  const isMine = key === mySelected;
                  return (
                    <OptionCard
                      key={key}
                      letter={key}
                      text={String(question[field])}
                      selected={isMine && !isCorrect}
                      locked={false}
                      correct={isCorrect}
                      dimmed={!isCorrect && !isMine}
                      disabled
                      onSelect={() => undefined}
                    />
                  );
                })}
              </div>
            </>
          )}

          {explanation && (
            <div className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-3.5 text-sm leading-relaxed">
              <span className="font-mono-tech text-[11px] font-bold uppercase tracking-widest text-[var(--accent-amber)] block mb-1">
                DEBRIEF
              </span>
              <p className="text-[var(--text-primary)]">{explanation}</p>
            </div>
          )}

          <div className="border-t border-[var(--border-hairline)] pt-3 flex items-center justify-center gap-2 font-mono-tech text-xs uppercase tracking-wider">
            {paused ? (
              <Badge tone="amber">PAUSED</Badge>
            ) : autoAdvance && phaseEndsAt ? (
              <span className="text-[var(--accent-amber)] font-bold tabular-nums">
                Next scenario in {remSec} s
              </span>
            ) : (
              <span className="text-[var(--text-muted)]">
                Waiting for the host to open the next scenario...
              </span>
            )}
          </div>
        </div>
      </Panel>

      {showLeaderboard && (
        <LeaderboardTable rows={leaderboardTop} myTeamId={teamId} myRow={leaderboardMine} />
      )}
    </div>
  );
}
