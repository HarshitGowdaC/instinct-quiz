import { useEffect, useRef, useState } from 'react';
import { sharedServerClock } from '../../lib/time';

interface TimerProps {
  endsAt: string | null | undefined;
  durationS: number;
  showHintAt10s?: boolean;
  hasLocked?: boolean;
  onExpire?: () => void;
  paused?: boolean;
  pausedRemainingMs?: number | null;
  size?: 'compact' | 'hero' | 'projector';
}

export function Timer({
  endsAt,
  durationS,
  showHintAt10s = false,
  hasLocked = false,
  onExpire,
  paused = false,
  pausedRemainingMs = null,
  size = 'hero',
}: TimerProps) {
  const [remainingMs, setRemainingMs] = useState<number>(() =>
    paused && pausedRemainingMs !== null && pausedRemainingMs !== undefined
      ? Math.max(0, pausedRemainingMs)
      : sharedServerClock.getRemainingMs(endsAt)
  );
  const onExpireRef = useRef(onExpire);
  onExpireRef.current = onExpire;
  const firedForRef = useRef<string | null>(null);

  useEffect(() => {
    if (paused) {
      if (pausedRemainingMs !== null && pausedRemainingMs !== undefined) {
        setRemainingMs(Math.max(0, pausedRemainingMs));
      }
      return;
    }
    firedForRef.current = null;
    const update = () => {
      const rem = sharedServerClock.getRemainingMs(endsAt);
      setRemainingMs(rem);
      if (rem <= 0 && endsAt && firedForRef.current !== endsAt) {
        firedForRef.current = endsAt;
        onExpireRef.current?.();
      }
    };

    update();
    const id = window.setInterval(update, 100);
    const onVis = () => {
      if (document.visibilityState === 'visible') {
        update();
      }
    };
    document.addEventListener('visibilitychange', onVis);
    return () => {
      window.clearInterval(id);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, [endsAt, paused, pausedRemainingMs]);

  const remainingSec = Math.ceil(remainingMs / 1000);
  const totalMs = Math.max(1000, durationS * 1000);
  const pct = Math.max(0, Math.min(100, (remainingMs / totalMs) * 100));

  const isRed = remainingSec <= 10 && remainingSec > 0;
  const textColor = isRed ? 'text-[var(--accent-red)] animate-urgent' : 'text-[var(--accent-amber)]';
  const barColor = isRed ? 'bg-[var(--accent-red)]' : 'bg-[var(--accent-amber)]';

  const digitSize =
    size === 'projector'
      ? 'text-[128px] leading-none'
      : size === 'hero'
      ? 'text-5xl sm:text-6xl leading-none'
      : 'text-3xl leading-none';

  return (
    <div className="w-full">
      <div className="flex items-baseline justify-between gap-2 mb-1.5">
        <span className="font-mono-tech text-[11px] font-bold uppercase tracking-widest text-[var(--text-muted)]">
          COUNTDOWN
        </span>
        <span
          className={`font-display tabular-nums inline-block min-w-[3.2ch] text-right ${
            paused ? 'text-[var(--accent-amber)]' : textColor
          } ${digitSize}`}
        >
          {paused ? 'PAUSED' : `${String(Math.max(0, remainingSec)).padStart(2, '0')}s`}
        </span>
      </div>

      <div className="w-full h-2 bg-[var(--bg-console)] border border-[var(--border-hairline)] overflow-hidden">
        <div
          className={`h-full transition-all duration-150 ${barColor}`}
          style={{ width: `${pct}%` }}
        />
      </div>

      {showHintAt10s && !hasLocked && remainingSec > 0 && remainingSec <= 10 && (
        <p className="mt-1.5 font-mono-tech text-[11px] font-bold text-[var(--accent-red)] uppercase tracking-wider">
          SELECT OPTION AND TAP LOCK ANSWER
        </p>
      )}
    </div>
  );
}
