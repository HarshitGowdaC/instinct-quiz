import { useEffect, useState } from 'react';
import { Badge, Panel } from '../../components/ui';
import { sharedServerClock } from '../../lib/time';

interface GapScreenProps {
  currentQuestionNo: number;
  phaseEndsAt?: string | null;
  paused?: boolean;
  pausedRemainingMs?: number | null;
}

export function GapScreen({
  currentQuestionNo,
  phaseEndsAt,
  paused = false,
  pausedRemainingMs = null,
}: GapScreenProps) {
  const [remSec, setRemSec] = useState<number>(() =>
    paused && pausedRemainingMs !== null && pausedRemainingMs !== undefined
      ? Math.max(0, Math.ceil(pausedRemainingMs / 1000))
      : Math.max(1, Math.ceil(sharedServerClock.getRemainingMs(phaseEndsAt) / 1000))
  );

  useEffect(() => {
    if (paused) {
      if (pausedRemainingMs !== null && pausedRemainingMs !== undefined) {
        setRemSec(Math.max(0, Math.ceil(pausedRemainingMs / 1000)));
      }
      return;
    }
    if (!phaseEndsAt) return;
    const update = () => {
      setRemSec(Math.max(0, Math.ceil(sharedServerClock.getRemainingMs(phaseEndsAt) / 1000)));
    };
    update();
    const id = window.setInterval(update, 100);
    return () => window.clearInterval(id);
  }, [paused, pausedRemainingMs, phaseEndsAt]);

  const nextQ = Math.min(15, currentQuestionNo + 1);
  const isFinal = currentQuestionNo >= 15;

  return (
    <Panel label={isFinal ? 'FINALIZING ROUND' : `PREPARING QUESTION ${nextQ} OF 15`}>
      <div className="py-10 text-center space-y-4">
        <p className="font-mono-tech text-xs font-bold uppercase tracking-widest text-[var(--text-muted)]">
          {isFinal ? 'COMPUTING FINAL DISPOSITION IN' : 'NEXT SCENARIO IN'}
        </p>
        {paused ? (
          <Badge tone="amber" className="text-lg px-4 py-1.5">
            PAUSED
          </Badge>
        ) : (
          <p className="font-display text-8xl leading-none tabular-nums text-[var(--accent-amber)]">
            {remSec}
          </p>
        )}
        <p className="font-mono-tech text-xs text-[var(--text-muted)]">
          {isFinal ? 'Stand by for verification.' : `Question ${nextQ} of 15`}
        </p>
      </div>
    </Panel>
  );
}
